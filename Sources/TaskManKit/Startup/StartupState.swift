// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// The jobs launchd has loaded, by label, with the pid of each that is running. Nil where they cannot be read.
///
/// The app reads them (`LaunchdJobs`), as `TaskManKit` does not import ServiceManagement.
public struct LoadedJobs: Sendable {
    public var user: [String: pid_t?]?
    public var system: [String: pid_t?]?

    public init(user: [String: pid_t?]?, system: [String: pid_t?]?) {
        self.user = user
        self.system = system
    }

    func jobs(of scope: StartupItem.Scope) -> [String: pid_t?]? { scope == .system ? system : user }
}

/// What has been turned on or off with `launchctl`, by label: true is off. launchd keeps it in two files that anyone may
/// read; a missing one means nothing was ever changed.
public struct DisabledRecord: Sendable, Equatable {
    public var user: [String: Bool]
    public var system: [String: Bool]

    public init(user: [String: Bool], system: [String: Bool]) {
        self.user = user
        self.system = system
    }

    /// Reads the files. Not for the main thread.
    public static func current() -> DisabledRecord {
        func read(_ name: String) -> [String: Bool] {
            guard let data = FileManager.default.contents(atPath: "/var/db/com.apple.xpc.launchd/\(name).plist"),
                let contents = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return [:] }
            return contents.compactMapValues { $0 as? Bool }
        }
        return DisabledRecord(user: read("disabled.\(getuid())"), system: read("disabled"))
    }

    func isOff(_ item: StartupItem) -> Bool {
        (item.scope == .system ? system : user)[item.label] ?? item.isOffByDefault
    }
}

extension StartupItem {
    /// The items with their state, whether they run and what they have used. Not for the main thread.
    public static func withState(
        _ items: [StartupItem], record: DisabledRecord, jobs: LoadedJobs, usage: (pid_t) -> Usage?
    ) -> [StartupItem] {
        items.map { item in
            // Without its plist its label is a guess.
            guard item.program != nil else { return item }
            var item = item
            guard item.isForUserSession else {
                item.state = .otherSession
                return item
            }
            let loaded = jobs.jobs(of: item.scope)
            let job = loaded?[item.label]
            if record.isOff(item) {
                item.state = .off
            } else if loaded != nil {
                item.state = job == nil ? .notLoaded : .on
            }
            if let pid = job ?? nil {
                item.isRunning = true
                item.usage = usage(pid)
            }
            return item
        }
    }
}

extension CoalitionReader {
    /// What the launchd job running as `pid` has used: each job has a coalition of its own, readable for root's too.
    public func startupUsage(of pid: pid_t) -> StartupItem.Usage? {
        PrivateAPI.resourceCoalitionID(of: pid).flatMap(usage(of:)).map {
            StartupItem.Usage(cpuTimeNanos: $0.cpuTimeNanos, diskBytes: $0.diskBytesRead &+ $0.diskBytesWritten)
        }
    }
}
