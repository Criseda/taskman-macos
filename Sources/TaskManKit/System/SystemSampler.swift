// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// System-wide counters at one tick (SPEC 4.3). Cumulative values; `Snapshot` turns them into rates.
public struct SystemSample: Sendable, Equatable {
    /// Each core's ticks, indexed by logical CPU. Empty if they cannot be read.
    public var cores: [CoreTicks]
    /// Each core's kind, in the same order; nil if the kinds cannot be read reliably (then cores are unlabelled).
    public var coreKinds: [CoreKind]?
    /// The processor's name, core types and caches.
    public var cpu: CPUInfo?
    /// Only while they are asked for (`SamplingNeeds.devices`).
    public var speedTimes: SpeedTimes
    /// In MHz, slowest first: what `speedTimes` counts.
    public var speeds: [CoreKind: [Double]]
    /// Nil if it cannot be read.
    public var memory: MemorySample?
    /// Nil on a Mac that does not report it.
    public var gpu: GPUSample?
    /// Physical disks, by I/O Registry entry ID.
    public var disks: [UInt64: DiskCounters]
    /// What each of them is; only those that hold a disk.
    public var diskInfo: [UInt64: DiskInfo]
    /// Physical network interfaces, by BSD name.
    public var interfaces: [String: NetworkCounters]
    /// The physical interfaces' addresses, by BSD name; only those that have one.
    public var addresses: [String: InterfaceAddresses]
    /// Nil if they cannot be read.
    public var counts: SystemCounts?
    /// In seconds since 1970. Nil if it cannot be read.
    public var bootTime: Int?

    public init(
        cores: [CoreTicks] = [], coreKinds: [CoreKind]? = nil, memory: MemorySample? = nil,
        disks: [UInt64: DiskCounters] = [:], interfaces: [String: NetworkCounters] = [:],
        addresses: [String: InterfaceAddresses] = [:], counts: SystemCounts? = nil, bootTime: Int? = nil,
        cpu: CPUInfo? = nil, speedTimes: SpeedTimes = [:], speeds: [CoreKind: [Double]] = [:],
        diskInfo: [UInt64: DiskInfo] = [:], gpu: GPUSample? = nil
    ) {
        self.cores = cores
        self.coreKinds = coreKinds
        self.memory = memory
        self.disks = disks
        self.interfaces = interfaces
        self.addresses = addresses
        self.counts = counts
        self.bootTime = bootTime
        self.cpu = cpu
        self.speedTimes = speedTimes
        self.speeds = speeds
        self.diskInfo = diskInfo
        self.gpu = gpu
    }
}

/// One disk's rates.
public struct DiskRates: Sendable, Equatable {
    public var readBytesPerSecond: Double
    public var writeBytesPerSecond: Double
    /// How long one operation took on average. Nil if there was none.
    public var responseMilliseconds: Double?
}

/// One network interface's rates.
public struct NetworkRates: Sendable, Equatable {
    public var receivedBytesPerSecond: Double
    public var sentBytesPerSecond: Double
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
    /// By `SystemSample.disks`' and `interfaces`' keys: those present in both snapshots.
    public var disks: [UInt64: DiskRates] = [:]
    public var interfaces: [String: NetworkRates] = [:]
    /// Each core type's average speed in MHz while it was not idle.
    public var megahertz: [CoreKind: Double] = [:]
    /// The GPU's average speed in MHz while it was at work.
    public var gpuMegahertz: Double?
}

/// Reads the system-wide counters. Not thread-safe: `Sampler` owns it.
final class SystemSampler {
    private let host: host_t
    private var cpu: CPUInfo
    private let coreKinds: [CoreKind]?
    /// Nil until the clock speeds are first asked for; then nil inside if they cannot be read.
    private var clock: ClockReader??
    private let totalMemory = Memory.totalBytes()
    private let pageSize: UInt64?
    /// The disks `diskInfo` was read for.
    private var diskIDs: Set<UInt64> = []
    private let disks = DiskReader()
    private let network = NetworkReader()
    private let gpu = GPUReader()
    /// Addresses rarely change, and listing them costs far more than the counters: read again every 5 s.
    private var addresses: [String: InterfaceAddresses] = [:]
    private var addressesRead: UInt64?
    private let diskInfoReader = DiskInfoReader()
    private var diskInfo: [UInt64: DiskInfo] = [:]
    private var diskInfoRead: UInt64?

    init() {
        host = mach_host_self()
        cpu = CPU.info()
        coreKinds = CPU.coreKinds(levels: cpu.levels)
        pageSize = Memory.pageSize(host: host)
    }

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func sample(devices: Bool = false) -> SystemSample {
        let memory = totalMemory.flatMap { total in
            pageSize.flatMap { Memory.sample(host: host, totalBytes: total, pageSize: $0) }
        }
        let interfaces = network.read()
        let now = BenchClock.now()
        if addressesRead.map({ now - $0 >= 5_000_000_000 }) ?? true {
            addresses = InterfaceAddresses.read()
            addressesRead = now
        }
        let counters = disks.read()
        // While the page is shown, again every 2 s: for free space, and for volumes, which mount after their disk appears.
        if Set(counters.keys) != diskIDs || devices && diskInfoRead.map({ now - $0 >= 2_000_000_000 }) ?? true {
            diskInfo = diskInfoReader.read(counters.keys)
            diskIDs = Set(counters.keys)
            diskInfoRead = now
        }
        var speedTimes: SpeedTimes = [:]
        if devices { speedTimes = readSpeedTimes() }
        return SystemSample(
            cores: CPU.ticks(host: host) ?? [], coreKinds: coreKinds, memory: memory, disks: counters,
            interfaces: interfaces, addresses: addresses.filter { interfaces[$0.key] != nil },
            counts: SystemCounts.read(host: host), bootTime: SystemCounts.bootTime(),
            cpu: cpu, speedTimes: speedTimes, speeds: (clock ?? nil)?.speeds ?? [:], diskInfo: diskInfo,
            gpu: gpu?.read(speed: devices))
    }

    private func readSpeedTimes() -> SpeedTimes {
        if clock == nil {
            let reader = ClockReader(kinds: cpu.levels.map(\.kind))
            clock = .some(reader)
            // Only of types whose speeds add up: the same check as for the speeds themselves.
            let known = reader?.read() ?? [:]
            for i in cpu.levels.indices where known[cpu.levels[i].kind] != nil {
                cpu.levels[i].maxMegahertz = reader?.speeds[cpu.levels[i].kind]?.max()
            }
            return known
        }
        return (clock ?? nil)?.read() ?? [:]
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
        disks = [:]
        for (id, n) in now.disks {
            guard let t = then.disks[id] else { continue }
            let (r, w) = (delta(n.bytesRead, t.bytesRead), delta(n.bytesWritten, t.bytesWritten))
            read += r
            written += w
            let operations = delta(n.operations, t.operations)
            disks[id] = DiskRates(
                readBytesPerSecond: r / seconds, writeBytesPerSecond: w / seconds,
                responseMilliseconds: operations > 0
                    ? delta(n.operationNanos, t.operationNanos) / operations / 1e6 : nil)
        }
        var received = 0.0
        var sent = 0.0
        interfaces = [:]
        for (name, n) in now.interfaces {
            guard let t = then.interfaces[name] else { continue }
            let (r, s) = (delta(n.bytesReceived, t.bytesReceived), delta(n.bytesSent, t.bytesSent))
            received += r
            sent += s
            interfaces[name] = NetworkRates(receivedBytesPerSecond: r / seconds, sentBytesPerSecond: s / seconds)
        }
        megahertz = ClockReader.averages(now: now.speedTimes, then: then.speedTimes, speeds: now.speeds)
        gpuMegahertz = ClockReader.average(
            now: now.gpu?.speedTimes, then: then.gpu?.speedTimes, speeds: now.gpu?.speeds)
        diskReadBytesPerSecond = read / seconds
        diskWriteBytesPerSecond = written / seconds
        networkReceivedBytesPerSecond = received / seconds
        networkSentBytesPerSecond = sent / seconds
    }
}
