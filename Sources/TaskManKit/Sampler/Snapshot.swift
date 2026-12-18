// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Per-second rates between two snapshots.
public struct UsageRates: Sendable, Equatable {
    /// 100 % is one fully busy CPU core, as in `top` and Activity Monitor.
    public var cpuPercent: Double
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
}

/// A resource coalition's totals at one tick.
public struct CoalitionTotals: Sendable, Equatable {
    public var usage: CoalitionUsage
    /// Nil on the coalition's first snapshot.
    public var rates: UsageRates?
    /// Live processes in the coalition in this snapshot, of every user.
    public var processCount: Int
}

/// Everything the sampler read in one pass. Immutable once made; the UI swaps in one per tick.
public struct Snapshot: Sendable {
    /// When the pass started, in nanoseconds of `mach_continuous_time`, the clock signposts use.
    public let timeNanos: UInt64
    /// Time since the previous snapshot; nil for the first one.
    public let intervalNanos: UInt64?
    /// Every process. `rates` is filled in for the current user's processes seen in the previous snapshot.
    public let processes: [ProcessSample]
    /// Totals by coalition ID. Empty when `CoalitionReader`'s layout check failed.
    public let coalitions: [UInt64: CoalitionTotals]
    /// CPU cores, memory, disks and network.
    public let system: SystemSample
    /// Nil for the first snapshot.
    public let systemRates: SystemRates?

    /// Builds a snapshot, computing rates against `previous`.
    init(
        timeNanos: UInt64, processes: [ProcessSample], coalitionUsage: [UInt64: CoalitionUsage],
        system: SystemSample = SystemSample(), previous: Snapshot?
    ) {
        self.timeNanos = timeNanos
        let interval = previous.flatMap { timeNanos > $0.timeNanos ? timeNanos - $0.timeNanos : nil }
        self.intervalNanos = interval
        self.system = system
        self.systemRates = interval.flatMap { interval in
            previous.map { SystemRates(now: system, then: $0.system, intervalNanos: interval) }
        }

        var processes = processes
        if let interval, let previous {
            var before: [pid_t: ProcessUsage] = [:]
            before.reserveCapacity(previous.processes.count)
            for p in previous.processes { if let u = p.usage { before[p.pid] = u } }
            for i in processes.indices {
                guard let now = processes[i].usage, let then = before[processes[i].pid],
                    then.startTime == now.startTime  // same pid, same process: not reused
                else { continue }
                processes[i].rates = Self.rates(
                    cpu: (now.cpuTimeNanos, then.cpuTimeNanos), read: (now.diskBytesRead, then.diskBytesRead),
                    written: (now.diskBytesWritten, then.diskBytesWritten), intervalNanos: interval)
            }
        }
        self.processes = processes

        var counts: [UInt64: Int] = [:]
        for p in processes { if let id = p.coalitionID { counts[id, default: 0] += 1 } }
        var coalitions: [UInt64: CoalitionTotals] = [:]
        coalitions.reserveCapacity(coalitionUsage.count)
        for (id, now) in coalitionUsage {
            var rates: UsageRates?
            if let interval, let then = previous?.coalitions[id]?.usage {
                rates = Self.rates(
                    cpu: (now.cpuTimeNanos, then.cpuTimeNanos), read: (now.diskBytesRead, then.diskBytesRead),
                    written: (now.diskBytesWritten, then.diskBytesWritten), intervalNanos: interval)
            }
            coalitions[id] = CoalitionTotals(usage: now, rates: rates, processCount: counts[id] ?? 0)
        }
        self.coalitions = coalitions
    }

    /// The coalition totals that may stand in for one process owned by another user (SPEC §4.1):
    /// only while its coalition holds exactly that one process in this snapshot. Nil otherwise.
    public func singleProcessCoalitionTotals(of process: ProcessSample) -> CoalitionTotals? {
        guard let id = process.coalitionID, let totals = coalitions[id], totals.processCount == 1 else { return nil }
        return totals
    }

    /// Nil if a counter went backwards, which only happens if the reading is not of the same thing.
    private static func rates(
        cpu: (UInt64, UInt64), read: (UInt64, UInt64), written: (UInt64, UInt64), intervalNanos: UInt64
    ) -> UsageRates? {
        guard cpu.0 >= cpu.1, read.0 >= read.1, written.0 >= written.1 else { return nil }
        let seconds = Double(intervalNanos) / 1e9
        return UsageRates(
            cpuPercent: Double(cpu.0 - cpu.1) / Double(intervalNanos) * 100,
            diskReadBytesPerSecond: Double(read.0 - read.1) / seconds,
            diskWriteBytesPerSecond: Double(written.0 - written.1) / seconds)
    }
}
