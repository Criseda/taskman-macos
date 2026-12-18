// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Owns all sampling (processes, coalitions, the system), off the main thread. Produces one immutable `Snapshot` per tick, only while
/// someone is iterating `snapshots()`: when the window closes and the UI stops iterating, nothing runs.
public actor Sampler {
    public let interval: Duration
    private let processSampler = ProcessSampler()
    private let coalitionReader = CoalitionReader()
    private let systemSampler = SystemSampler()
    private var previous: Snapshot?
    private var loop: Task<Void, Never>?
    /// Counts started streams, so a replaced stream's cleanup leaves the new one's state alone.
    private var generation = 0
    /// True while the tick loop runs. For tests.
    private(set) var isSampling = false

    public init(interval: Duration = .seconds(1)) {
        self.interval = interval
    }

    /// Whether coalition totals passed the startup layout check. When false, `Snapshot.coalitions` is empty.
    public var coalitionTotalsAvailable: Bool { coalitionReader.isAvailable }

    /// Takes one pass now. Rates are relative to the previous snapshot this sampler made.
    public func snapshot() -> Snapshot {
        let time = MachTime.nanos(fromTicks: mach_continuous_time())
        let samples = processSampler.sample()
        var usage: [UInt64: CoalitionUsage] = [:]
        if coalitionReader.isAvailable {
            var tried = Set<UInt64>()
            for s in samples {
                guard let id = s.coalitionID, tried.insert(id).inserted else { continue }
                usage[id] = coalitionReader.usage(of: id)
            }
        }
        let snapshot = Snapshot(
            timeNanos: time, processes: samples, coalitionUsage: usage, system: systemSampler.sample(),
            previous: previous)
        previous = snapshot
        return snapshot
    }

    /// One snapshot right away, then one every `interval`. Sampling stops as soon as the consumer stops:
    /// its task is cancelled, or it leaves the `for await` loop and drops the stream.
    /// One stream at a time: calling this again ends the previous stream.
    public func snapshots() -> AsyncStream<Snapshot> {
        loop?.cancel()
        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        generation += 1
        let task = Task { [generation] in await run(continuation, generation: generation) }
        loop = task
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// After a gap (window closed, Mac asleep): rates across it would average the gap, since CPU counters stop
    /// during sleep but the clock does not, and pids freed in it may have been reused. The next snapshot has
    /// no rates and re-reads every process.
    private func startFresh() {
        previous = nil
        processSampler.forgetProcesses()
    }

    private func run(_ continuation: AsyncStream<Snapshot>.Continuation, generation: Int) async {
        startFresh()
        isSampling = true
        defer {
            continuation.finish()
            if self.generation == generation {
                isSampling = false
                previous = nil
            }
        }
        let clock = ContinuousClock()
        var next = clock.now
        while !Task.isCancelled {
            // Woke more than a tick late: the Mac slept, or the process was stalled.
            if clock.now - next > interval { startFresh() }
            continuation.yield(snapshot())
            next += interval
            // After sleep or a long stall, skip the missed ticks instead of running them back to back.
            if next < clock.now { next = clock.now + interval }
            do {
                // The tolerance lets macOS coalesce the wake-up with others; rates use the measured interval.
                try await Task.sleep(until: next, tolerance: interval / 10, clock: clock)
            } catch {
                return
            }
        }
    }
}
