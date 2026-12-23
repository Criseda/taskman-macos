// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// How to end a task (SPEC 4.5).
public enum EndMode: Sendable, Equatable {
    /// End task: asks. Apps get a quit request and may offer to save; other processes get SIGTERM.
    case end
    /// Force end: SIGKILL. Unsaved work is lost.
    case force

    var signal: Int32 { self == .end ? SIGTERM : SIGKILL }
}

/// One process to end, as the list showed it. The start time tells it from a later process with the same pid.
public struct EndTarget: Sendable, Equatable {
    public var pid: pid_t
    public var name: String
    public var uid: uid_t
    /// In Mach ticks; nil when the list had none (other users' processes). Without one nothing is ended.
    public var startTime: UInt64?
    public var ppid: pid_t
    public var path: String?
    /// True in a process tree for an app that can be asked to quit: what it started ends only once it has quit.
    public var isApp = false

    public init(_ process: ProcessSample) {
        pid = process.pid
        name = process.name
        uid = process.uid
        startTime = process.usage?.startTime
        ppid = process.ppid
        path = process.path
    }
}

/// What ending one selected row covers. Made when the user picks the command, so a sheet names exactly what is
/// ended afterwards; `TaskEnder` checks each process again just before ending it.
public struct EndRequest: Sendable, Equatable {
    /// The row's name: the app's, or the process's.
    public var name: String
    /// True for an app, menu-bar apps included, with its group: the rest of the group is ended only once the app has quit.
    public var isApp: Bool
    /// The app's bundle, without a trailing slash.
    public var bundlePath: String?
    /// The process the row stands for.
    public var leader: EndTarget
    /// The rest of the group, or of the process tree; empty for a single process.
    public var members: [EndTarget]
    /// True for End Process Tree: `members` are what the leader started, directly or through others.
    public var isTree = false
    /// True when launchd starts the leader again once it has ended: Restart takes the place of End task and Force end (`restarting`).
    public var restarts = false

    /// One process, on either page.
    public init(process: ProcessSample) {
        name = process.name
        isApp = false
        leader = EndTarget(process)
        members = []
    }

    /// A group row of the Processes page. `processes` is the snapshot the row was drawn from. Nil when the
    /// group's leader is not in it.
    ///
    /// `kernel_task`, `launchd` and TaskMan itself (`ownPID`) are never ended as part of a group.
    public init?(group: ProcessGroup, processes: [ProcessSample], ownPID: pid_t = getpid()) {
        let wanted = Set(group.members)
        var byPID: [pid_t: ProcessSample] = [:]
        for p in processes where wanted.contains(p.pid) { byPID[p.pid] = p }
        guard let leader = byPID[group.leader] else { return nil }
        name = group.name
        // Menu-bar apps are grouped without an app (only apps with a Dock icon have one), but end like one.
        bundlePath = group.app?.bundlePath ?? leader.path.flatMap(Self.appBundle)
        isApp = group.app != nil || bundlePath != nil
        self.leader = EndTarget(leader)
        members = group.members.compactMap { pid in
            guard pid != group.leader, pid > 1, pid != ownPID else { return nil }
            return byPID[pid].map(EndTarget.init)
        }
    }

    /// A selected row of the Processes page. `groups` are the listing's, by leader; `byPID` is `processes` by pid.
    ///
    /// An app's main process, listed inside its expanded group, stands for the whole app: ending it ends the app, so
    /// the same question comes first. Without an app the leader is only the lowest pid, and is ended alone.
    public static func row(
        _ id: GroupRowID, groups: [pid_t: ProcessGroup], processes: [ProcessSample], byPID: [pid_t: ProcessSample]
    ) -> EndRequest? {
        switch id {
        case .section: return nil
        case .group(let leader): return groups[leader].flatMap { EndRequest(group: $0, processes: processes) }
        case .member(let pid):
            if let group = groups[pid], let app = EndRequest(group: group, processes: processes), app.isApp {
                return app
            }
            return byPID[pid].map(EndRequest.init(process:))
        }
    }

    /// End Process Tree on the selected `pids` (SPEC 4.5): each with all its descendants, parents before children. A
    /// selected process inside another selected one's tree ends with that tree.
    ///
    /// As in a group, `kernel_task`, `launchd` and TaskMan itself (`ownPID`) are never ended as part of a tree.
    /// - apps: the running apps that can be asked to quit. Not told by path: a helper or a command-line tool inside a
    ///   bundle is no app, and must not keep what it started.
    public static func trees(
        of pids: [pid_t], processes: [ProcessSample], apps: Set<pid_t>, ownPID: pid_t = getpid()
    ) -> [EndRequest] {
        var byPID: [pid_t: ProcessSample] = [:]
        var children: [pid_t: [ProcessSample]] = [:]
        for p in processes {
            byPID[p.pid] = p
            children[p.ppid, default: []].append(p)
        }
        let selected = Set(pids)
        return pids.compactMap { pid in
            guard let root = byPID[pid],
                selected.isDisjoint(with: ProcessListing.ancestors(of: pid, in: byPID))
            else { return nil }
            var request = EndRequest(process: root)
            request.isTree = true
            request.isApp = apps.contains(pid)
            request.leader.isApp = request.isApp
            // Parent pids are cached, so a stale one can lead round in a circle: each process is taken once.
            var seen: Set<pid_t> = [pid]
            var next = [pid]
            while !next.isEmpty {
                let found = next.flatMap { children[$0] ?? [] }.filter { seen.insert($0.pid).inserted }
                for p in found where p.pid > 1 && p.pid != ownPID {
                    var target = EndTarget(p)
                    target.isApp = apps.contains(p.pid)
                    request.members.append(target)
                }
                next = found.map(\.pid)
            }
            return request
        }
    }

    /// The request as Restart if launchd starts its leader again: only that process ends, and nothing else of its
    /// group or tree. `programs` are `RestartedAgents.programs`.
    public func restarting(ifIn programs: Set<String>, currentUID: uid_t = getuid()) -> EndRequest {
        guard leader.uid == currentUID, leader.ppid == 1, let path = leader.path, programs.contains(path)
        else { return self }
        var request = self
        request.members = []
        request.isTree = false
        request.restarts = true
        return request
    }

    /// True when it covers `loginwindow`, which runs as the user and holds the login session.
    public var endsSession: Bool {
        ([leader] + members).contains {
            $0.path == "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
        }
    }

    /// The outermost `.app` bundle an executable is in. Not one inside a framework: Homebrew's `python3` runs from
    /// `Python.framework/…/Python.app`, and is no app.
    static func appBundle(of path: String) -> String? {
        guard let app = path.range(of: ".app/"), !path[..<app.lowerBound].contains(".framework/") else { return nil }
        return path[..<app.upperBound].dropLast().description
    }

    /// Several selected rows, with each process in one request only. A group and its own leader are one request;
    /// a member selected beside its group keeps a request of its own, so it ends even if the app does not quit.
    public static func withoutOverlap(_ requests: [EndRequest]) -> [EndRequest] {
        var groupLeaders = Set<pid_t>()
        for r in requests where !r.members.isEmpty { groupLeaders.insert(r.leader.pid) }
        var leaders = Set<pid_t>()
        var kept = requests.filter { r in
            if r.members.isEmpty && groupLeaders.contains(r.leader.pid) { return false }
            return leaders.insert(r.leader.pid).inserted
        }
        for i in kept.indices { kept[i].members.removeAll { leaders.contains($0.pid) } }
        return kept
    }
}
