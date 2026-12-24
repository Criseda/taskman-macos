// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Cumulative counters of one process. Rates come from the difference of two samples.
public struct ProcessUsage: Sendable, Equatable {
    /// User plus system CPU time, in nanoseconds.
    public var cpuTimeNanos: UInt64
    /// Physical footprint in bytes: the number Activity Monitor shows as Memory.
    public var footprintBytes: UInt64
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
    /// Nil when the thread count was not read.
    public var threadCount: Int32?
    /// When the process started, in Mach ticks. Tells a reused pid from the process that had it before.
    public var startTime: UInt64
}

/// What a pass reads of each process only while a column shows it (SPEC 4.2).
public struct ProcessDetails: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// An extra call per process.
    public static let threadCounts = ProcessDetails(rawValue: 1 << 0)
    public static let state = ProcessDetails(rawValue: 1 << 1)
    public static let commandLine = ProcessDetails(rawValue: 1 << 2)
    public static let translation = ProcessDetails(rawValue: 1 << 3)
    public static let sleepPrevention = ProcessDetails(rawValue: 1 << 4)
    public static let gpu = ProcessDetails(rawValue: 1 << 5)
    public static let network = ProcessDetails(rawValue: 1 << 6)
}

/// A process's or a group's use of something that is read only while a column shows it.
public enum OptionalLoad: Sendable, Equatable {
    /// It was not read, or there is no interval yet: blank.
    case notRead
    /// macOS does not give it: "—".
    case unavailable
    case value(Double)

    public var value: Double? { if case .value(let value) = self { value } else { nil } }

    /// Of a group: what is known of its members. "—" only if macOS gives it for none of them.
    static func + (a: OptionalLoad, b: OptionalLoad) -> OptionalLoad {
        switch (a, b) {
        case (.value(let a), .value(let b)): .value(a + b)
        case (.value, _): a
        case (_, .value): b
        case (.unavailable, _), (_, .unavailable): .unavailable
        case (.notRead, .notRead): .notRead
        }
    }

    /// The sort key, as for the other numbers: missing ones are below every real one.
    var number: Double { self == .unavailable ? -1 : value ?? 0 }
}

/// Whether a process runs (the Status column).
public enum ProcessState: Sendable, Equatable {
    case running
    /// Stopped by a signal, as by Ctrl+Z in a terminal.
    case suspended
    /// An app that has not taken a click or a key for some seconds, as macOS sees it.
    case notResponding
}

/// One process at one instant.
public struct ProcessSample: Sendable {
    public var pid: pid_t
    public var ppid: pid_t
    public var uid: uid_t
    public var name: String
    /// Executable path; nil when macOS does not report one.
    public var path: String?
    /// The process's resource coalition, used to group it and to total its app's usage.
    public var coalitionID: UInt64?
    /// The app pid macOS holds responsible for this process. Only known for the current user's processes.
    public var responsiblePID: pid_t?
    /// Nil for processes of other users: macOS refuses per-process numbers without the admin helper (v1.1),
    /// and the UI shows "—" for them.
    public var usage: ProcessUsage?
    /// CPU % and disk rates since the previous snapshot. Nil when `usage` is nil, and on the first snapshot
    /// that has this process.
    public var rates: UsageRates? = nil
    // The rest is nil when it was not asked for (`ProcessDetails`).
    public var state: ProcessState? = nil
    /// The program and its arguments, of the current user's processes only. They can hold passwords: never save them.
    public var commandLine: String? = nil
    /// Whether it is an Intel program, which Rosetta translates.
    public var isTranslated: Bool? = nil
    /// Whether it keeps the Mac or its display awake.
    public var preventsSleep: Bool? = nil
    /// Counters of which only the difference between two snapshots means anything. The loads below come from them.
    var gpuNanos: UInt64? = nil
    var networkBytes: UInt64? = nil
    /// Percent of the GPU's time since the previous snapshot. Known for processes of every user.
    public var gpu: OptionalLoad = .notRead
    /// Bytes sent and received per second. Known for the current user's processes only.
    public var network: OptionalLoad = .notRead
}

/// Cumulative counters of a resource coalition: an app with all its helpers, including any owned by
/// other users, or one launchd job. CPU and disk include tasks that have already exited.
public struct CoalitionUsage: Sendable, Equatable {
    public var cpuTimeNanos: UInt64
    public var footprintBytes: UInt64
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
}
