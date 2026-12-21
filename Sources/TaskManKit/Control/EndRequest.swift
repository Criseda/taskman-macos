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
    /// The rest of the group; empty for a single process.
    public var members: [EndTarget]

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

    /// The outermost `.app` bundle an executable is in.
    static func appBundle(of path: String) -> String? {
        path.range(of: ".app/").map { path[..<$0.upperBound].dropLast().description }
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
