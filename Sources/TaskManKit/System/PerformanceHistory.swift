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
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    public var networkReceivedBytesPerSecond: Double
    public var networkSentBytesPerSecond: Double
}

/// The graphs' last 60 seconds, in a buffer of fixed size.
public struct PerformanceHistory: Sendable {
    public static let spanNanos: UInt64 = 60_000_000_000
    /// The parts a dashed line is drawn in, so its dashes stay where they are while the graph moves.
    static let dashPartNanos: UInt64 = 15_000_000_000
    /// 60 s at the fastest update speed (High, 0.5 s), the part that is leaving the graph, and the points just outside
    /// both edges.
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
        points.append(
            PerformancePoint(
                timeNanos: time, intervalNanos: interval, continues: continues, cpuPercent: rates.totalCPUPercent,
                memoryPercent: snapshot.system.memory?.usedPercent,
                diskReadBytesPerSecond: rates.diskReadBytesPerSecond,
                diskWriteBytesPerSecond: rates.diskWriteBytesPerSecond,
                networkReceivedBytesPerSecond: rates.networkReceivedBytesPerSecond,
                networkSentBytesPerSecond: rates.networkSentBytesPerSecond))
    }

    public static func dashPart(_ timeNanos: UInt64) -> UInt64 { timeNanos / dashPartNanos }

    /// The points of the 60 s before `edge`, and those up to `end`, in unbroken runs. They start at the point before
    /// the first dash part in the graph and end with the first one at or after `end`, so lines reach both edges.
    public func runs(from edge: UInt64, to end: UInt64) -> [[PerformancePoint]] {
        let start = Self.dashPart(edge > Self.spanNanos ? edge - Self.spanNanos : 0) * Self.dashPartNanos
        let first = points.lastIndex { $0.timeNanos <= start } ?? 0
        var runs: [[PerformancePoint]] = []
        for point in points[first...] {
            if point.continues, !runs.isEmpty {
                runs[runs.count - 1].append(point)
            } else if point.timeNanos <= end {
                runs.append([point])
            }
            if point.timeNanos >= end { break }
        }
        return runs
    }

    /// How far behind the clock a moving graph runs, so its newest point is known before it scrolls in: the time until
    /// the next sample, and 0.1 s for the pass itself and a late timer. After a change to a faster speed the sampler
    /// still finishes its current wait, so the graph keeps the old distance until samples come faster.
    public func delayNanos(updateInterval: Duration) -> UInt64 {
        let interval = Self.nanos(updateInterval)
        let late: UInt64 = 100_000_000
        let last = min(points.last?.intervalNanos ?? 0, Self.nanos(UpdateSpeed.low.interval!))
        return (last > interval + late ? last : interval) + late
    }

    /// The points on a graph that runs `delay` behind the clock, with the one whose line still reaches into it.
    public func visible(delayNanos delay: UInt64) -> RingBuffer<PerformancePoint>.SubSequence {
        guard let newest = points.last?.timeNanos, newest > Self.spanNanos + delay else { return points[...] }
        return points[(points.lastIndex { $0.timeNanos <= newest - Self.spanNanos - delay } ?? 0)...]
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
