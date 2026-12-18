// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// System-wide counters at one tick (SPEC 4.3). Cumulative values; `Snapshot` turns them into rates.
public struct SystemSample: Sendable, Equatable {
    /// Each core's ticks, indexed by logical CPU. Empty if they cannot be read.
    public var cores: [CoreTicks]
    /// Each core's kind, in the same order; nil if the kinds cannot be read reliably (then cores are unlabelled).
    public var coreKinds: [CoreKind]?
    /// Nil if it cannot be read.
    public var memory: MemorySample?
    /// Physical disks, by I/O Registry entry ID.
    public var disks: [UInt64: DiskCounters]
    /// Physical network interfaces, by BSD name.
    public var interfaces: [String: NetworkCounters]

    public init(
        cores: [CoreTicks] = [], coreKinds: [CoreKind]? = nil, memory: MemorySample? = nil,
        disks: [UInt64: DiskCounters] = [:], interfaces: [String: NetworkCounters] = [:]
    ) {
        self.cores = cores
        self.coreKinds = coreKinds
        self.memory = memory
        self.disks = disks
        self.interfaces = interfaces
    }
}

/// System-wide rates between two snapshots.
public struct SystemRates: Sendable, Equatable {
    /// Each core's busy share, 0–100, in `SystemSample.cores` order. Empty if the core list changed.
    public var corePercents: [Double]
    /// All cores together, 0–100, as `top`'s "CPU usage" line (user + system) counts it (A3). Nil if the core
    /// list changed.
    public var totalCPUPercent: Double?
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    public var networkReceivedBytesPerSecond: Double
    public var networkSentBytesPerSecond: Double
}

/// Reads the system-wide counters. Not thread-safe: `Sampler` owns it.
final class SystemSampler {
    private let host: host_t
    private let coreKinds = CPU.coreKinds()
    private let totalMemory = Memory.totalBytes()
    private let pageSize: UInt64?
    private let disks = DiskReader()
    private let network = NetworkReader()

    init() {
        host = mach_host_self()
        pageSize = Memory.pageSize(host: host)
    }

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func sample() -> SystemSample {
        let memory = totalMemory.flatMap { total in
            pageSize.flatMap { Memory.sample(host: host, totalBytes: total, pageSize: $0) }
        }
        return SystemSample(
            cores: CPU.ticks(host: host) ?? [], coreKinds: coreKinds, memory: memory, disks: disks.read(),
            interfaces: network.read())
    }
}

extension SystemRates {
    /// Rates from `then` to `now`. Disks and interfaces count only while present in both, so one being attached
    /// or removed shows no spike; a counter that went backwards (a device reset) counts as zero.
    init(now: SystemSample, then: SystemSample, intervalNanos: UInt64) {
        let seconds = Double(intervalNanos) / 1e9
        if now.cores.count == then.cores.count, !now.cores.isEmpty {
            var busyAll = 0.0
            var totalAll = 0.0
            corePercents = zip(now.cores, then.cores).map { n, t in
                let busy = Double((n.user &- t.user) &+ (n.system &- t.system) &+ (n.nice &- t.nice))
                let total = busy + Double(n.idle &- t.idle)
                busyAll += busy
                totalAll += total
                return total > 0 ? busy / total * 100 : 0
            }
            totalCPUPercent = totalAll > 0 ? busyAll / totalAll * 100 : 0
        } else {
            corePercents = []
            totalCPUPercent = nil
        }

        func delta(_ a: UInt64, _ b: UInt64) -> Double { a >= b ? Double(a - b) : 0 }
        var read = 0.0
        var written = 0.0
        for (id, n) in now.disks {
            guard let t = then.disks[id] else { continue }
            read += delta(n.bytesRead, t.bytesRead)
            written += delta(n.bytesWritten, t.bytesWritten)
        }
        var received = 0.0
        var sent = 0.0
        for (name, n) in now.interfaces {
            guard let t = then.interfaces[name] else { continue }
            received += delta(n.bytesReceived, t.bytesReceived)
            sent += delta(n.bytesSent, t.bytesSent)
        }
        diskReadBytesPerSecond = read / seconds
        diskWriteBytesPerSecond = written / seconds
        networkReceivedBytesPerSecond = received / seconds
        networkSentBytesPerSecond = sent / seconds
    }
}
