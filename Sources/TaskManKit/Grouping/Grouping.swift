// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// A running app, as the app target reads it from `NSWorkspace.shared.runningApplications`: TaskManKit does
/// not use AppKit, so the app target passes this list in.
public struct RunningApp: Sendable, Equatable, Codable {
    public var pid: pid_t
    public var name: String
    public var bundleID: String?
    /// The `.app` bundle's path, without a trailing slash.
    public var bundlePath: String?

    public init(pid: pid_t, name: String, bundleID: String? = nil, bundlePath: String? = nil) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
        self.bundlePath = bundlePath
    }
}

/// Why a process is in its group. App steps are tried in this order (SPEC 4.1, decision D4).
public enum GroupingReason: String, Sendable, Equatable, Codable {
    /// The process is the app.
    case app
    /// Step 1: macOS holds the app responsible for it (current user's processes only).
    case responsible
    /// Step 2: it is in the app's resource coalition. Catches helpers of other users, such as a terminal's
    /// root `login`.
    case coalition
    /// Step 3: its executable is inside the app's bundle.
    case bundlePath
    /// No app: grouped with the rest of its resource coalition, in "Background processes" or "macOS".
    case noApp
}

/// The Apps tab's sections (SPEC 4.1).
public enum GroupSection: String, Sendable, Equatable, CaseIterable {
    case apps
    /// Processes without an app that are not part of macOS.
    case background
    /// Processes without an app whose leader runs from macOS's own locations (`isMacOSPath`).
    case macOS

    /// The order sections are listed in.
    var order: Int {
        switch self {
        case .apps: 0
        case .background: 1
        case .macOS: 2
        }
    }
}

/// One row of the Apps tab: an app with its helpers, or a process without an app with the rest of its
/// resource coalition.
public struct ProcessGroup: Sendable, Equatable, Identifiable {
    /// The leader's pid: the app, or for a group without an app, its lowest pid.
    public var id: pid_t { leader }
    public var section: GroupSection
    /// The app's name, or the leader's process name.
    public var name: String
    /// Nil outside the apps section.
    public var app: RunningApp?
    public var leader: pid_t
    /// The leader first, then the others by pid.
    public var members: [pid_t]
    /// The leader's resource coalition, whose totals the group row shows (SPEC 4.1).
    public var coalitionID: UInt64?
}

/// Processes grouped under their apps, then the rest by resource coalition (SPEC 4.1, decision D4).
public struct Grouping: Sendable {
    /// Apps first, then background processes, then macOS; by leader pid inside each section. Sorting for
    /// display is the UI's job.
    public let groups: [ProcessGroup]
    /// Why each process is in its group, by pid.
    public let reasons: [pid_t: GroupingReason]

    /// Groups `processes`. `apps` are the apps that get their own group; any not in `processes` (it quit
    /// between the two reads) are ignored.
    public init(processes: [ProcessSample], apps: [RunningApp]) {
        var index: [pid_t: Int] = [:]  // into processes
        index.reserveCapacity(processes.count)
        for (i, p) in processes.enumerated() { index[p.pid] = i }

        var appByPID: [pid_t: RunningApp] = [:]
        for app in apps where index[app.pid] != nil { appByPID[app.pid] = app }

        // An app launched from a terminal shares the terminal's coalition. The coalition then goes to the app
        // with the lowest pid, which started first and so made the coalition: the terminal.
        var appByCoalition: [UInt64: pid_t] = [:]
        for pid in appByPID.keys.sorted() {
            if let i = index[pid], let id = processes[i].coalitionID, appByCoalition[id] == nil {
                appByCoalition[id] = pid
            }
        }

        // Longest first, so an app inside another app's bundle gets its own helpers.
        let bundles: [(prefix: String, pid: pid_t)] =
            appByPID.values.compactMap { app in app.bundlePath.map { ($0 + "/", app.pid) } }
            .sorted { $0.prefix.count > $1.prefix.count }

        var members: [pid_t: [pid_t]] = [:]  // by app pid
        var reasons: [pid_t: GroupingReason] = [:]
        reasons.reserveCapacity(processes.count)
        var noApp: [UInt64?: [pid_t]] = [:]  // by coalition; nil: no coalition, each process its own group
        var loners: [pid_t] = []

        for p in processes {
            let found: (pid_t, GroupingReason)? =
                if appByPID[p.pid] != nil {
                    (p.pid, .app)
                } else if let r = p.responsiblePID, r != p.pid, appByPID[r] != nil {
                    (r, .responsible)
                } else if let id = p.coalitionID, let app = appByCoalition[id] {
                    (app, .coalition)
                } else if let path = p.path, let app = Self.bundleApp(of: path, in: bundles) {
                    (app, .bundlePath)
                } else {
                    nil
                }
            if let (app, reason) = found {
                members[app, default: []].append(p.pid)
                reasons[p.pid] = reason
            } else {
                reasons[p.pid] = .noApp
                if let id = p.coalitionID { noApp[id, default: []].append(p.pid) } else { loners.append(p.pid) }
            }
        }

        var appGroups: [ProcessGroup] = []
        for (pid, pids) in members {
            let app = appByPID[pid]!
            appGroups.append(
                ProcessGroup(
                    section: .apps, name: app.name, app: app, leader: pid, members: Self.ordered(pids, leader: pid),
                    coalitionID: index[pid].flatMap { processes[$0].coalitionID }))
        }

        var groups = appGroups
        groups.reserveCapacity(appGroups.count + noApp.count + loners.count)
        func addNoApp(_ pids: [pid_t]) {
            let leader = pids.min()!
            let p = processes[index[leader]!]
            groups.append(
                ProcessGroup(
                    section: Self.isMacOSPath(p.path) ? .macOS : .background, name: p.name, app: nil, leader: leader,
                    members: Self.ordered(pids, leader: leader), coalitionID: p.coalitionID))
        }
        for pids in noApp.values { addNoApp(pids) }
        for pid in loners { addNoApp([pid]) }

        groups.sort { ($0.section.order, $0.leader) < ($1.section.order, $1.leader) }
        self.groups = groups
        self.reasons = reasons
    }

    /// The groups of one section.
    public func groups(in section: GroupSection) -> [ProcessGroup] {
        groups.filter { $0.section == section }
    }

    /// True for executables in the places only macOS installs to: the sealed system volume (`/System`, which
    /// also holds the cryptexes), `/usr` except `/usr/local`, `/bin`, `/sbin` and `/Library/Apple`. A process
    /// with no path (`kernel_task`) counts as macOS too.
    public static func isMacOSPath(_ path: String?) -> Bool {
        guard let path else { return true }
        if path.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    private static func bundleApp(of path: String, in bundles: [(prefix: String, pid: pid_t)]) -> pid_t? {
        for b in bundles where path.hasPrefix(b.prefix) { return b.pid }
        return nil
    }

    private static func ordered(_ pids: [pid_t], leader: pid_t) -> [pid_t] {
        if pids.count == 1 { return pids }
        var rest = pids.filter { $0 != leader }
        rest.sort()
        rest.insert(leader, at: 0)
        return rest
    }
}
