// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// What happened to one process.
public enum EndOutcome: Sendable, Equatable {
    /// It was asked, or killed, and has exited.
    case ended
    /// It was gone before anything was sent, or its pid now belongs to another process. Nothing was sent.
    case alreadyExited
    /// It was asked but still runs: it may be asking about unsaved work, or not responding.
    case stillRunning
    /// Restart: it has exited, but launchd has not started it again.
    case notRestarted
    /// Nothing was sent, because the group's app or leader did not end.
    case leftAlone
    /// Another user's process: needs the admin helper (v1.1). Nothing was sent.
    case notOwned(uid_t)
    /// macOS refused, although the process belongs to the current user.
    case notPermitted

    /// What to show the user; nil when there is nothing to report.
    public func message(userName: (uid_t) -> String = UserNames.shared.name) -> String? {
        switch self {
        case .ended: nil
        case .alreadyExited: "Has already exited"
        case .stillRunning: "Still running"
        case .notRestarted: "Ended, but macOS has not started it again"
        case .leftAlone: "Not ended"
        case .notOwned(let uid): "Owned by \(userName(uid)) — not supported yet"
        case .notPermitted: "macOS does not allow ending it — not supported yet"
        }
    }
}

/// What came of one request.
public struct EndResult: Sendable {
    public var request: EndRequest
    public var leader: EndOutcome
    /// In the order of `request.members`.
    public var members: [EndOutcome]

    /// The first thing worth telling the user: the leader's problem, or else a member's. A member that had
    /// already exited is no problem: helpers leave with their app.
    public var problem: (target: EndTarget, outcome: EndOutcome)? {
        if leader != .ended { return (request.leader, leader) }
        for (target, outcome) in zip(request.members, members) where outcome != .ended && outcome != .alreadyExited {
            return (target, outcome)
        }
        return nil
    }
}

/// The system calls `TaskEnder` makes, replaceable in tests.
struct ProcessControl: Sendable {
    /// A live process. `startTime` is nil for other users' processes.
    struct Live: Sendable, Equatable {
        var startTime: UInt64?
    }

    /// The process that has this pid now; nil when there is none.
    var live: @Sendable (pid_t) -> Live?
    /// Sends a signal; returns 0 or `errno`.
    var signal: @Sendable (pid_t, Int32) -> Int32
    /// Whether a process of this user runs the executable at this path.
    var runs: @Sendable (String, uid_t) -> Bool

    static let system = ProcessControl(
        live: { pid in
            // Finds no process once it has exited. `proc_pid_rusage` and `kill(pid, 0)` still do, with the same
            // start time, until its parent collects the exit status.
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) > 0 else { return nil }
            // The same call and field as `ProcessSampler`, so the two start times can be compared.
            var usage = rusage_info_v2()
            let r = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            return Live(startTime: r == 0 ? usage.ri_proc_start_abstime : nil)
        },
        signal: { pid, signal in kill(pid, signal) == 0 ? 0 : errno },
        runs: { path, uid in
            var pids = [pid_t](repeating: 0, count: 8192)
            let bytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            return pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).contains { pid in
                let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
                return length > 0
                    && path.utf8.elementsEqual(buffer.prefix(Int(length)).lazy.map(UInt8.init(bitPattern:)))
            }
        })
}

/// Ends processes, and only the ones the list showed (SPEC 4.5).
///
/// The list can be seconds old, or older while it is Paused, and a sheet may have been open since. So just before
/// each process is ended, its pid must still have the start time the list showed; otherwise nothing is sent.
/// (Between that check and the signal lie microseconds; macOS comes back to a pid only after about 100,000 others.)
public struct TaskEnder: Sendable {
    /// Asks an app to quit, or kills it (`NSRunningApplication.terminate()` and `forceTerminate()`: TaskManKit
    /// does not use AppKit). Returns whether the request was sent, or nil when the pid is not an app, which then
    /// gets a signal. Called off the main thread.
    public typealias QuitApp = @Sendable (pid_t, EndMode) -> Bool?

    /// How long to wait for a process to exit before reporting that it still runs.
    var timeout: Duration = .seconds(5)
    /// How long an app's helpers get to exit by themselves after it quit, before they are ended.
    var grace: Duration = .seconds(1)
    /// How long launchd gets to start a process again. It does so at once, but holds back one that ran for less than
    /// 10 s (7.9 s measured, 2026-12-23, macOS 27.3).
    var restartTimeout: Duration = .seconds(12)
    var control = ProcessControl.system
    var currentUID = getuid()
    var ownPID = getpid()
    private let quitApp: QuitApp

    public init(quitApp: @escaping QuitApp) {
        self.quitApp = quitApp
    }

    /// Ends every request, all at once: an app that asks about unsaved work holds up no other. TaskMan itself, if
    /// selected, goes last. Returns one result per request, in order, without requests that repeat another's
    /// processes. Runs off the caller's actor.
    @concurrent
    public func end(_ requests: [EndRequest], mode: EndMode) async -> [EndResult] {
        let requests = EndRequest.withoutOverlap(requests)
        var results = [EndResult?](repeating: nil, count: requests.count)
        await withTaskGroup(of: (Int, EndResult).self) { group in
            for (i, request) in requests.enumerated() where request.leader.pid != ownPID {
                group.addTask { (i, await end(request, mode: mode)) }
            }
            for await (i, result) in group { results[i] = result }
        }
        for (i, request) in requests.enumerated() where request.leader.pid == ownPID {
            results[i] = await end(request, mode: mode)
        }
        return results.compactMap { $0 }
    }

    private func end(_ request: EndRequest, mode: EndMode) async -> EndResult {
        func leaderOnly(_ outcome: EndOutcome) -> EndResult {
            EndResult(request: request, leader: outcome, members: request.members.map { _ in .leftAlone })
        }

        if request.restarts { return leaderOnly(await endForRestart(request.leader, mode: mode)) }
        if request.isTree { return await endTree(request, mode: mode) }

        let refused = send(to: request.leader, mode: mode)
        switch refused {
        case nil: break
        // Without an app, the leader is only the group's lowest pid: the others do not depend on it. But nothing
        // in a group led by another user is ended, also once that leader has exited: nobody was asked about it.
        case .alreadyExited where !request.isApp && request.leader.uid == currentUID: break
        case .some(let outcome): return leaderOnly(outcome)
        }

        // An app may ask about unsaved work, and the user may cancel. Its helpers must outlive that.
        if request.isApp && mode == .end {
            guard await exited([request.leader], within: timeout) else { return leaderOnly(.stillRunning) }
            _ = await exited(request.members, within: grace)
        }

        let sent = request.members.map { send(to: $0, mode: mode) }
        // Other users' members are waited for too: a terminal's root `login` leaves with the terminal.
        _ = await exited([request.leader] + request.members, within: timeout)
        return EndResult(
            request: request,
            leader: refused ?? (isRunning(request.leader) ? .stillRunning : .ended),
            members: zip(request.members, sent).map { target, refused in
                guard isRunning(target) else { return refused == nil ? .ended : .alreadyExited }
                return refused ?? .stillRunning
            })
    }

    /// Ends a process tree. Everything ends at once, because an interactive shell ignores SIGTERM and must not keep what
    /// it started. Only what an app started waits until that app has quit: it may ask about unsaved work, and the user
    /// may cancel.
    private func endTree(_ request: EndRequest, mode: EndMode) async -> EndResult {
        guard request.leader.uid == currentUID else {
            return EndResult(
                request: request, leader: isRunning(request.leader) ? .notOwned(request.leader.uid) : .alreadyExited,
                members: request.members.map { _ in .leftAlone })
        }
        let targets = [request.leader] + request.members
        var byPID: [pid_t: EndTarget] = [:]
        for t in targets { byPID[t.pid] = t }
        /// The nearest app above `target` in the tree.
        func app(above target: EndTarget) -> pid_t? {
            var visited: Set<pid_t> = [target.pid]
            var next = target
            while next.pid != request.leader.pid, visited.insert(next.ppid).inserted, let parent = byPID[next.ppid] {
                if parent.isApp { return parent.pid }
                next = parent
            }
            return nil
        }
        var waiting: [pid_t: [EndTarget]] = [:]
        var first: [EndTarget] = []
        for t in targets {
            if mode == .end, let app = app(above: t) { waiting[app, default: []].append(t) } else { first.append(t) }
        }
        let outcomes = await end(first, waiting: waiting, mode: mode)
        return EndResult(
            request: request, leader: outcomes[request.leader.pid] ?? .leftAlone,
            members: request.members.map { outcomes[$0.pid] ?? .leftAlone })
    }

    /// Ends `targets` at once, and what waits for each of them once it has gone. What is not in the result was left alone.
    private func end(
        _ targets: [EndTarget], waiting: [pid_t: [EndTarget]], mode: EndMode
    ) async -> [pid_t: EndOutcome] {
        let sent = targets.map { ($0, send(to: $0, mode: mode)) }
        return await withTaskGroup(of: [pid_t: EndOutcome].self) { group in
            for (target, refused) in sent {
                group.addTask {
                    guard await exited([target], within: timeout) else { return [target.pid: refused ?? .stillRunning] }
                    var outcomes = [target.pid: refused == nil ? EndOutcome.ended : .alreadyExited]
                    if let next = waiting[target.pid] {
                        _ = await exited(next, within: grace)
                        outcomes.merge(await end(next, waiting: waiting, mode: mode)) { $1 }
                    }
                    return outcomes
                }
            }
            return await group.reduce(into: [:]) { $0.merge($1) { $1 } }
        }
    }

    /// Ends a process that launchd then starts again. With a signal, also when it is an app: Finder asked to quit exits
    /// successfully, and launchd would leave it closed. One that does not leave in time is killed: rows with Restart
    /// have no Force end, and launchd does the same with its jobs.
    private func endForRestart(_ target: EndTarget, mode: EndMode) async -> EndOutcome {
        if let refused = send(to: target, mode: mode, asApp: false) { return refused }
        if await exited([target], within: timeout) { return .ended }
        // Exited just now is as good as killed.
        if let refused = send(to: target, mode: .force, asApp: false), refused != .alreadyExited { return refused }
        return await exited([target], within: timeout) ? .ended : .stillRunning
    }

    /// Of the results of `end`, the ones Restart ended and launchd has not started again in time, as `notRestarted`.
    /// Apart from `end`, because nothing is left to end by then: TaskMan may quit meanwhile.
    @concurrent
    public func notRestarted(_ results: [EndResult]) async -> [EndResult] {
        var missing = results.filter { $0.request.restarts && $0.leader == .ended }
        let deadline = ContinuousClock.now + restartTimeout
        while true {
            missing.removeAll { result in
                result.request.leader.path.map { control.runs($0, result.request.leader.uid) } ?? false
            }
            guard !missing.isEmpty, ContinuousClock.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return missing.map { EndResult(request: $0.request, leader: .notRestarted, members: $0.members) }
    }

    /// Ends one process if it is still the one the list showed. Returns nil once the request is sent, or why not.
    /// - asApp: whether an app is asked to quit; otherwise it gets a signal like any process.
    private func send(to target: EndTarget, mode: EndMode, asApp: Bool = true) -> EndOutcome? {
        guard isRunning(target) else { return .alreadyExited }
        guard target.uid == currentUID else { return .notOwned(target.uid) }
        // To `kill`, 0 and negative pids mean whole groups of processes; 1 is launchd.
        guard target.pid > 1 else { return .notPermitted }
        // Nothing to tell it from another process by.
        guard target.startTime != nil else { return .alreadyExited }

        if asApp, let sent = quitApp(target.pid, mode) {
            return sent ? nil : isRunning(target) ? .stillRunning : .alreadyExited
        }
        switch control.signal(target.pid, mode.signal) {
        case 0: return nil
        case ESRCH: return .alreadyExited
        default: return .notPermitted
        }
    }

    /// True while the pid still belongs to the process the list showed. For other users' processes, which have no
    /// start time, while it belongs to any process of another user.
    private func isRunning(_ target: EndTarget) -> Bool {
        guard let live = control.live(target.pid) else { return false }
        return live.startTime == target.startTime
    }

    /// Waits until every target has exited, for at most `limit`. False when one still runs.
    private func exited(_ targets: [EndTarget], within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while targets.contains(where: isRunning) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
