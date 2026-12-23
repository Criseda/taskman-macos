// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Synchronization
import Testing

@testable import TaskManKit

/// Real signals, sent only to children these tests start.
@Suite("Ending tasks: real processes")
struct TaskEnderLiveTests {
    /// Starts a child and reads it as the list would.
    static func child(_ path: String = "/bin/sleep", _ arguments: [String] = ["60"]) throws -> (Process, ProcessSample)
    {
        let child = try spawn(path, arguments)
        let sample = try #require(ProcessSampler().sample().first { $0.pid == child.processIdentifier })
        return (child, sample)
    }

    static func ender(timeout: Duration = .seconds(5)) -> TaskEnder {
        var ender = TaskEnder { _, _ in nil }
        ender.timeout = timeout
        return ender
    }

    @Test("End task sends SIGTERM, Force end SIGKILL", arguments: [(EndMode.end, SIGTERM), (.force, SIGKILL)])
    func endsAProcess(mode: EndMode, signal: Int32) async throws {
        let (child, sample) = try Self.child()
        defer { kill(child.processIdentifier, SIGKILL) }
        let results = await Self.ender().end([EndRequest(process: sample)], mode: mode)
        #expect(results.map(\.leader) == [.ended])
        #expect(results.first?.problem == nil)
        try child.waitForExit()
        #expect(child.terminationReason == .uncaughtSignal)
        #expect(child.terminationStatus == signal)
    }

    @Test("a reused pid is refused: with another start time nothing is sent", arguments: [EndMode.end, .force])
    func reusedPID(mode: EndMode) async throws {
        var (child, sample) = try Self.child()
        defer { child.terminate() }
        sample.usage?.startTime -= 1
        let results = await Self.ender().end([EndRequest(process: sample)], mode: mode)
        #expect(results.map(\.leader) == [.alreadyExited])
        try await Task.sleep(for: .milliseconds(100))
        #expect(child.isRunning)
    }

    @Test("a process that exited after the list was drawn is reported as such")
    func alreadyExited() async throws {
        let (child, sample) = try Self.child()
        child.terminate()
        try child.waitForExit()
        let result = try #require(await Self.ender().end([EndRequest(process: sample)], mode: .end).first)
        #expect(result.leader == .alreadyExited)
        #expect(result.problem?.outcome.message() == "Has already exited")
    }

    @Test("a process that ignores SIGTERM is still running; Force end ends it")
    func ignoresTerm() async throws {
        // Bounded, so that an interrupted run cannot leave it looping for good.
        let script = "trap '' TERM; for i in {1..1200}; do /bin/sleep 0.05; done"
        let (child, sample) = try Self.child("/bin/bash", ["-c", script])
        defer { kill(child.processIdentifier, SIGKILL) }
        try await Task.sleep(for: .milliseconds(200))  // until bash has set its trap
        let request = EndRequest(process: sample)
        #expect(await Self.ender(timeout: .milliseconds(300)).end([request], mode: .end).first?.leader == .stillRunning)
        #expect(child.isRunning)
        #expect(await Self.ender().end([request], mode: .force).first?.leader == .ended)
    }

    @Test("a process that called exec is still the same process")
    func execKeepsIdentity() async throws {
        let (child, sample) = try Self.child("/bin/bash", ["-c", "/bin/sleep 0.4; exec /bin/sleep 60"])
        defer { kill(child.processIdentifier, SIGKILL) }
        #expect(sample.name == "bash")
        try await Task.sleep(for: .milliseconds(800))
        let now = try #require(ProcessSampler().sample().first { $0.pid == sample.pid })
        #expect(now.name == "sleep")
        #expect(await Self.ender().end([EndRequest(process: sample)], mode: .end).first?.leader == .ended)
    }

    /// Until its parent collects the exit status, a killed process still answers `kill(pid, 0)` and
    /// `proc_pid_rusage`. An app started by one that never does must not be reported as running.
    @Test("an exited process whose parent has not collected it counts as gone")
    func zombie() throws {
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
        defer { arguments.forEach { free($0) } }
        try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, &arguments, nil) == 0)
        defer { waitpid(pid, nil, 0) }
        #expect(ProcessControl.system.live(pid)?.startTime != nil)
        kill(pid, SIGKILL)
        var info = siginfo_t()
        try #require(waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0)  // waits, without collecting it
        #expect(kill(pid, 0) == 0)
        #expect(ProcessControl.system.live(pid) == nil)
    }

    @Test("launchd: another user's process, found but without a start time")
    func launchd() {
        #expect(ProcessControl.system.live(1) == ProcessControl.Live(startTime: nil))
    }
}

/// A scripted process table: nothing here reaches a real process.
final class FakeSystem: Sendable {
    struct State {
        var live: [pid_t: UInt64?] = [:]
        /// What was sent, in order: "TERM 5", "KILL 5", "quit 5", "force quit 5".
        var log: [String] = []
    }
    let state: Mutex<State>
    /// Pids that `quitApp` treats as apps, and whether each one quits when asked.
    let apps: [pid_t: Bool]
    let signalErrors: [pid_t: Int32]
    /// Pids that leave when another one does.
    let followers: [pid_t: [pid_t]]
    /// Whether launchd starts a process again.
    let restarts: Bool
    /// Pids that ignore SIGTERM.
    let stubborn: Set<pid_t>

    init(
        _ processes: [ProcessSample], apps: [pid_t: Bool] = [:], signalErrors: [pid_t: Int32] = [:],
        followers: [pid_t: [pid_t]] = [:], restarts: Bool = true, stubborn: Set<pid_t> = []
    ) {
        var live: [pid_t: UInt64?] = [:]
        for p in processes { live.updateValue(p.usage?.startTime, forKey: p.pid) }
        state = Mutex(State(live: live))
        self.apps = apps
        self.signalErrors = signalErrors
        self.followers = followers
        self.restarts = restarts
        self.stubborn = stubborn
    }

    var log: [String] { state.withLock { $0.log } }

    /// The pid now belongs to a process that started later.
    func reuse(_ pid: pid_t) { state.withLock { $0.live[pid] = .some(999_999) } }

    private func exit(_ pid: pid_t, _ state: inout State) {
        for p in [pid] + (followers[pid] ?? []) { state.live.removeValue(forKey: p) }
    }

    func ender(ownPID: pid_t = 9_999) -> TaskEnder {
        var ender = TaskEnder { [self] pid, mode in
            guard let quits = apps[pid] else { return nil }
            state.withLock {
                $0.log.append(mode == .end ? "quit \(pid)" : "force quit \(pid)")
                if quits || mode == .force { exit(pid, &$0) }
            }
            return true
        }
        ender.control = ProcessControl(
            live: { [self] pid in state.withLock { $0.live[pid].map { .init(startTime: $0) } } },
            signal: { [self] pid, signal in
                state.withLock {
                    $0.log.append("\(signal == SIGKILL ? "KILL" : "TERM") \(pid)")
                    if let error = signalErrors[pid] { return error }
                    if signal == SIGKILL || !stubborn.contains(pid) { exit(pid, &$0) }
                    return 0
                }
            },
            runs: { [restarts] _, _ in restarts })
        ender.currentUID = GroupingTests.me
        ender.ownPID = ownPID
        ender.timeout = .milliseconds(60)
        ender.grace = .milliseconds(20)
        ender.restartTimeout = .milliseconds(60)
        return ender
    }
}

@Suite("Ending tasks: rules")
struct TaskEnderRuleTests {
    static func process(_ pid: pid_t, uid: uid_t = GroupingTests.me) -> ProcessSample {
        ProcessSample(
            pid: pid, ppid: 1, uid: uid, name: "p\(pid)", path: "/opt/a/p\(pid)", coalitionID: 7,
            usage: uid == GroupingTests.me
                ? ProcessUsage(
                    cpuTimeNanos: 0, footprintBytes: 0, diskBytesRead: 0, diskBytesWritten: 0,
                    startTime: 1_000 + UInt64(max(pid, 0)))
                : nil)
    }

    /// The group of an app, or without `app` of a coalition, led by the first process.
    static func group(_ processes: [ProcessSample], app: Bool = true, ownPID: pid_t = 9_999) throws -> EndRequest {
        let leader = processes[0].pid
        let group = ProcessGroup(
            section: app ? .apps : .background, name: "A", app: app ? RunningApp(pid: leader, name: "A") : nil,
            leader: leader, members: processes.map(\.pid), coalitionID: 7)
        return try #require(EndRequest(group: group, processes: processes, ownPID: ownPID))
    }

    // MARK: What a request covers

    @Test("a group's request: the leader, then its members, without kernel_task, launchd and TaskMan")
    func groupMembers() throws {
        let processes = [5, 0, 1, 6, 42, 7].map { Self.process($0) }
        let request = try Self.group(processes, ownPID: 42)
        #expect(request.name == "A")
        #expect(request.isApp)
        #expect(request.leader.pid == 5)
        #expect(request.members.map(\.pid) == [6, 7])
        #expect(request.members.map(\.startTime) == [1_006, 1_007])
    }

    @Test("fixtures: ending an app covers exactly its group", arguments: GroupingFixture.names)
    func fixtureGroups(_ name: String) throws {
        let fixture = try GroupingFixture.load(name)
        let grouping = Grouping(processes: fixture.samples, apps: fixture.apps)
        for (app, expected) in fixture.expected {
            let group = try #require(grouping.groups(in: .apps).first { $0.name == app })
            let request = try #require(EndRequest(group: group, processes: fixture.samples, ownPID: -1))
            #expect(Set([request.leader.pid] + request.members.map(\.pid)) == Set(expected), "\(name): \(app)")
        }
    }

    @Test("a group whose leader is not in the snapshot makes no request; a missing member is left out")
    func missingProcesses() {
        let group = ProcessGroup(section: .background, name: "A", app: nil, leader: 5, members: [5, 6], coalitionID: 7)
        #expect(EndRequest(group: group, processes: [Self.process(6)]) == nil)
        #expect(EndRequest(group: group, processes: [Self.process(5)])?.members.isEmpty == true)
    }

    @Test("rows selected together: each process is in one request")
    func overlap() throws {
        let group = try Self.group([5, 6, 7].map { Self.process($0) })
        let leaderRow = EndRequest(process: Self.process(5)), memberRow = EndRequest(process: Self.process(7))
        let kept = EndRequest.withoutOverlap([leaderRow, group, memberRow, memberRow])
        #expect(kept.map(\.leader.pid) == [5, 7])
        #expect(kept[0].members.map(\.pid) == [6])
    }

    @Test("an app's main process inside its group stands for the app; without an app, the leader is ended alone")
    func leaderRow() throws {
        let processes = [5, 6].map { Self.process($0) }
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) })
        func row(_ id: GroupRowID, app: Bool) -> EndRequest? {
            let group = ProcessGroup(
                section: app ? .apps : .background, name: "A", app: app ? RunningApp(pid: 5, name: "A") : nil,
                leader: 5, members: [5, 6], coalitionID: 7)
            return EndRequest.row(id, groups: [5: group], processes: processes, byPID: byPID)
        }
        let app = try #require(row(.group(5), app: true))
        #expect(app.members.map(\.pid) == [6])
        #expect(row(.member(5), app: true) == app)
        #expect(row(.member(6), app: true) == EndRequest(process: processes[1]))
        #expect(row(.member(5), app: false) == EndRequest(process: processes[0]))
        #expect(row(.group(5), app: false)?.members.map(\.pid) == [6])
        #expect(row(.section(.apps), app: true) == nil)
    }

    @Test("Homebrew's Python runs from an .app inside a framework, but is no app; Chrome's helpers are Chrome's")
    func bundleInFramework() {
        let python =
            "/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        #expect(EndRequest.appBundle(of: python) == nil)
        let helper = "/Applications/C.app/Contents/Frameworks/C.framework/Helpers/H.app/Contents/MacOS/H"
        #expect(EndRequest.appBundle(of: helper) == "/Applications/C.app")
    }

    // MARK: Apps

    @Test("an app is asked to quit first; its helpers are ended once it has")
    func appThenHelpers() async throws {
        let processes = [5, 6, 7].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: true], followers: [5: [6]])
        let result = try #require(await system.ender().end([Self.group(processes)], mode: .end).first)
        #expect(system.log == ["quit 5", "TERM 7"])  // 6 left with the app
        #expect(result.leader == .ended)
        #expect(result.members == [.alreadyExited, .ended])
        #expect(result.problem == nil)
    }

    @Test("an app that does not quit (it may be asking about unsaved work) keeps its helpers")
    func appStaysOpen() async throws {
        let processes = [5, 6].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: false])
        let result = try #require(await system.ender().end([Self.group(processes)], mode: .end).first)
        #expect(system.log == ["quit 5"])
        #expect(result.leader == .stillRunning)
        #expect(result.members == [.leftAlone])
    }

    @Test("Force end kills the app and its group")
    func forceEndsGroup() async throws {
        let processes = [5, 6].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: false])
        let result = try #require(await system.ender().end([Self.group(processes)], mode: .force).first)
        #expect(system.log == ["force quit 5", "KILL 6"])
        #expect(result.leader == .ended)
        #expect(result.members == [.ended])
    }

    @Test("an app whose pid was reused: nothing in its group is ended")
    func reusedApp() async throws {
        let processes = [5, 6].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: true])
        system.reuse(5)
        for mode in [EndMode.end, .force] {
            let result = try #require(await system.ender().end([Self.group(processes)], mode: mode).first)
            #expect(result.leader == .alreadyExited)
            #expect(result.members == [.leftAlone])
        }
        #expect(system.log.isEmpty)
    }

    @Test("a member whose pid was reused is left out; the rest of the group ends")
    func reusedMember() async throws {
        let processes = [5, 6, 7].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: true])
        system.reuse(6)
        let result = try #require(await system.ender().end([Self.group(processes)], mode: .end).first)
        #expect(system.log == ["quit 5", "TERM 7"])
        #expect(result.members == [.alreadyExited, .ended])
    }

    // MARK: Other users' processes and refusals

    @Test("another user's process: nothing is sent, and the message names the owner")
    func otherUser() async throws {
        let processes = [Self.process(80, uid: 0), Self.process(81)]
        let system = FakeSystem(processes)
        let requests = [EndRequest(process: processes[0]), try Self.group(processes, app: false)]
        for request in requests {
            let result = try #require(await system.ender().end([request], mode: .force).first)
            #expect(result.leader == .notOwned(0))
            #expect(result.problem?.outcome.message() == "Owned by root — not supported yet")
        }
        #expect(system.log.isEmpty)
    }

    @Test(
        "another user's leader that has exited: the rest of its group is left alone", arguments: [EndMode.end, .force])
    func otherUserExited(mode: EndMode) async throws {
        let processes = [Self.process(80, uid: 0), Self.process(81)]
        let system = FakeSystem([processes[1]])
        let result = try #require(
            await system.ender().end([Self.group(processes, app: false)], mode: mode).first)
        #expect(result.leader == .alreadyExited)
        #expect(result.members == [.leftAlone])
        #expect(system.log.isEmpty)
    }

    @Test("a root helper that leaves with its app is no problem; one that stays is reported")
    func rootMember() async throws {
        let processes = [Self.process(5), Self.process(6, uid: 0)]
        let leaves = FakeSystem(processes, apps: [5: true], followers: [5: [6]])
        let gone = try #require(await leaves.ender().end([Self.group(processes)], mode: .end).first)
        #expect(gone.problem == nil)

        let stays = FakeSystem(processes, apps: [5: true])
        let left = try #require(await stays.ender().end([Self.group(processes)], mode: .end).first)
        #expect(left.leader == .ended)
        #expect(left.problem?.target.pid == 6)
        #expect(left.problem?.outcome == .notOwned(0))
        #expect(stays.log == ["quit 5"])
    }

    @Test("a refused signal (EPERM) is reported, and one to a process that just left (ESRCH) as already exited")
    func signalErrors() async {
        let processes = [5, 6].map { Self.process($0) }
        let system = FakeSystem(processes, signalErrors: [5: EPERM, 6: ESRCH])
        let results = await system.ender().end(processes.map(EndRequest.init(process:)), mode: .end)
        #expect(results.map(\.leader) == [.notPermitted, .alreadyExited])
    }

    @Test("pids that mean more than one process, and launchd, are never signalled", arguments: [-1, 0, 1] as [pid_t])
    func specialPIDs(pid: pid_t) async {
        let process = Self.process(pid)
        let system = FakeSystem([process])
        let results = await system.ender().end([EndRequest(process: process)], mode: .force)
        #expect(results.map(\.leader) == [.notPermitted])
        #expect(system.log.isEmpty)
    }

    @Test("without a start time in the list, nothing is sent")
    func unknownStartTime() async {
        var process = Self.process(5)
        let system = FakeSystem([process])
        process.usage = nil
        let results = await system.ender().end([EndRequest(process: process)], mode: .end)
        #expect(results.map(\.leader) == [.alreadyExited])
        #expect(system.log.isEmpty)
    }

    // MARK: Groups without an app, and several rows

    @Test("without an app, the group's other processes end even when its lowest pid has exited")
    func groupWithoutApp() async throws {
        let processes = [5, 6].map { Self.process($0) }
        let system = FakeSystem(processes)
        system.reuse(5)
        let result = try #require(await system.ender().end([Self.group(processes, app: false)], mode: .end).first)
        #expect(system.log == ["TERM 6"])
        #expect(result.leader == .alreadyExited)
        #expect(result.members == [.ended])
    }

    @Test("several rows: results in order, one app that stays open holds up no other, TaskMan goes last")
    func severalRows() async {
        let processes = [42, 5, 6].map { Self.process($0) }
        let system = FakeSystem(processes, apps: [5: false])
        let results = await system.ender(ownPID: 42).end(processes.map(EndRequest.init(process:)), mode: .end)
        #expect(results.map(\.request.leader.pid) == [42, 5, 6])
        #expect(results.map(\.leader) == [.ended, .stillRunning, .ended])
        #expect(system.log.last == "TERM 42")
        #expect(Set(system.log) == ["quit 5", "TERM 6", "TERM 42"])
    }
}
