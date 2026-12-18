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
}

/// Cumulative counters of a resource coalition: an app with all its helpers, including any owned by
/// other users, or one launchd job. CPU and disk include tasks that have already exited.
public struct CoalitionUsage: Sendable, Equatable {
    public var cpuTimeNanos: UInt64
    public var footprintBytes: UInt64
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
}
