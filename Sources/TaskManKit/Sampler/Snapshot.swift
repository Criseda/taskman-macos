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
    /// The same, or when its Network figures were read if they came later (`withNetwork`). Tells two snapshots apart.
    public private(set) var completedNanos: UInt64
    /// Time since the previous snapshot; nil for the first one.
    public let intervalNanos: UInt64?
    /// Every process. `rates` is filled in for the current user's processes seen in the previous snapshot.
    public private(set) var processes: [ProcessSample]
    /// Totals by coalition ID. Empty when `CoalitionReader`'s layout check failed.
    public let coalitions: [UInt64: CoalitionTotals]
    /// CPU cores, memory, disks and network.
    public let system: SystemSample
    /// Nil for the first snapshot.
    public let systemRates: SystemRates?
    /// Percent of the GPU's time that all processes used together; nil when it was not read.
    public let gpuPercent: Double?

    /// Builds a snapshot, computing rates against `previous`.
    init(
        timeNanos: UInt64, processes: [ProcessSample], coalitionUsage: [UInt64: CoalitionUsage],
        system: SystemSample = SystemSample(), previous: Snapshot?
    ) {
        self.timeNanos = timeNanos
        self.completedNanos = timeNanos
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
            Self.addGPU(to: &processes, previous: previous.processes, intervalNanos: interval)
        }
        self.processes = processes
        let gpu = processes.lazy.compactMap(\.gpu.value)
        self.gpuPercent = gpu.isEmpty ? nil : min(100, gpu.reduce(0, +))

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

    /// This snapshot with the Network figures of a later one, where it has none itself: while Paused, everything else
    /// keeps still when they arrive.
    public func withNetwork(of later: Snapshot) -> Snapshot {
        var known: [pid_t: ProcessSample] = [:]
        for p in later.processes where p.network != .notRead { known[p.pid] = p }
        guard !known.isEmpty else { return self }
        var filled = self
        for i in processes.indices where processes[i].network == .notRead {
            // A different start time means a reused pid.
            guard let p = known[processes[i].pid], p.usage?.startTime == processes[i].usage?.startTime else { continue }
            filled.processes[i].network = p.network
        }
        filled.completedNanos = later.timeNanos
        return filled
    }

    /// The coalition totals that may stand in for one process owned by another user (SPEC §4.1):
    /// only while its coalition holds exactly that one process in this snapshot. Nil otherwise.
    public func singleProcessCoalitionTotals(of process: ProcessSample) -> CoalitionTotals? {
        guard let id = process.coalitionID, let totals = coalitions[id], totals.processCount == 1 else { return nil }
        return totals
    }

    /// GPU use, for the processes both snapshots read it of.
    private static func addGPU(
        to processes: inout [ProcessSample], previous: [ProcessSample], intervalNanos: UInt64
    ) {
        guard processes.contains(where: { $0.gpuNanos != nil }) else { return }
        var before: [pid_t: ProcessSample] = [:]
        before.reserveCapacity(previous.count)
        for p in previous where p.gpuNanos != nil { before[p.pid] = p }
        for i in processes.indices {
            let now = processes[i]
            guard let then = before[now.pid], then.usage?.startTime == now.usage?.startTime else { continue }
            // Lower than before: another process, given the same pid.
            if let a = then.gpuNanos, let b = now.gpuNanos, b >= a {
                // A long piece of work is counted when it ends, and may have begun before this interval.
                processes[i].gpu = .value(min(100, Double(b - a) / Double(intervalNanos) * 100))
            }
        }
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
