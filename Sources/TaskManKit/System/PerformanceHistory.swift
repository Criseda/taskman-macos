// SPDX-License-Identifier: GPL-3.0-only

/// What the Performance page's graphs draw for one snapshot (SPEC 4.3).
public struct PerformancePoint: Sendable, Equatable {
    /// `Snapshot.timeNanos`.
    public var timeNanos: UInt64
    /// The time its rates cover: `Snapshot.intervalNanos`.
    public var intervalNanos: UInt64
    /// False when sampling had stopped before this point: the graph leaves a gap rather than draw a line through time
    /// that nothing measured.
    public var continues: Bool
    /// 0–100. Nil if it could not be read.
    public var cpuPercent: Double?
    public var memoryPercent: Double?
    public var gpuPercent: Double?
    /// Of the Mac's memory, which the GPU shares.
    public var gpuMemoryPercent: Double?
    /// Each core's, in `SystemSample.cores`' order.
    public var corePercents: [Double]
    /// By the keys of `SystemSample.disks` and `interfaces`.
    public var disks: [UInt64: DiskRates]
    public var interfaces: [String: NetworkRates]
}

/// The graphs' last 60 seconds, in a buffer of fixed size.
public struct PerformanceHistory: Sendable {
    public static let spanNanos: UInt64 = 60_000_000_000
    /// The parts a dashed line is drawn in, so its dashes keep their places along the line as it moves on.
    static let dashPartNanos: UInt64 = 15_000_000_000
    /// 60 s at the fastest update speed (High, 0.5 s), the dash part that is leaving the graph, and a few points more
    /// for page changes, which take a sample of their own.
    static let capacity = 155
    /// Beyond the update interval, shorter breaks are drawn through: opening another page restarts the sampler, which
    /// takes about 0.2 s.
    static let longestBreakNanos: UInt64 = 1_000_000_000

    public private(set) var points = RingBuffer<PerformancePoint>(capacity: Self.capacity)

    public init() {}

    /// Snapshots without rates are left out: they are a stream's baseline.
    /// - updateInterval: the time between samples at the current update speed. A restarted sampler's first rates cover
    ///   only 0.15 s, so `Snapshot.intervalNanos` alone would make a break of every page change at Low.
    public mutating func append(_ snapshot: Snapshot, updateInterval: Duration) {
        guard let rates = snapshot.systemRates, let interval = snapshot.intervalNanos else { return }
        let time = snapshot.timeNanos
        var continues = false
        if let last = points.last {
            guard time > last.timeNanos else { return }
            continues = time - last.timeNanos <= max(interval, Self.nanos(updateInterval)) + Self.longestBreakNanos
        }
        let memory = snapshot.system.memory
        let gpu = snapshot.system.gpu
        points.append(
            PerformancePoint(
                timeNanos: time, intervalNanos: interval, continues: continues, cpuPercent: rates.totalCPUPercent,
                memoryPercent: memory?.usedPercent, gpuPercent: gpu?.percent,
                gpuMemoryPercent: gpu?.memoryBytes.flatMap { used in
                    memory.map { Double(used) / Double($0.totalBytes) * 100 }
                },
                corePercents: rates.corePercents, disks: rates.disks, interfaces: rates.interfaces))
    }

    public static func dashPart(_ timeNanos: UInt64) -> UInt64 { timeNanos / dashPartNanos }

    /// The points of the last 60 s, in unbroken runs. They start at the point before the first dash part on the graph, so
    /// lines reach its left edge.
    public func runs() -> [[PerformancePoint]] {
        guard let newest = points.last?.timeNanos else { return [] }
        let start = Self.dashPart(newest > Self.spanNanos ? newest - Self.spanNanos : 0) * Self.dashPartNanos
        var runs: [[PerformancePoint]] = []
        for point in points[(points.lastIndex { $0.timeNanos <= start } ?? 0)...] {
            if point.continues, !runs.isEmpty { runs[runs.count - 1].append(point) } else { runs.append([point]) }
        }
        return runs
    }

    /// The points on the graph, with the one whose line still reaches into it.
    public var visible: RingBuffer<PerformancePoint>.SubSequence {
        guard let newest = points.last?.timeNanos, newest > Self.spanNanos else { return points[...] }
        return points[(points.lastIndex { $0.timeNanos <= newest - Self.spanNanos } ?? 0)...]
    }

    private static func nanos(_ duration: Duration) -> UInt64 { UInt64(max(0, duration / .nanoseconds(1))) }

    /// The top of a throughput graph: the first of 1, 2, 5, 10, … that `peak` fits under. At least 100 KB/s, so an idle
    /// disk or network does not look busy.
    public static func scale(peak: Double) -> Double {
        var decade = 100_000.0
        while true {
            for step in [1.0, 2, 5] where peak <= decade * step { return decade * step }
            decade *= 10
            if !decade.isFinite { return peak }
        }
    }
}
