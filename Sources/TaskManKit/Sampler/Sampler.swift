// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Owns all sampling (processes, coalitions, the system), off the main thread. Produces one immutable `Snapshot` per tick, only while
/// someone is iterating `snapshots()`: when the window closes and the UI stops iterating, nothing runs.
public actor Sampler {
    /// Time between snapshots: View → Update Speed (SPEC 4.0). A change applies from the next tick.
    public private(set) var interval: Duration
    /// What the visible UI shows; the sampler reads nothing else.
    public private(set) var needs: SamplingNeeds
    /// The apps with a Dock icon, for "Not responding".
    private var apps = Set<pid_t>()
    /// Whether the last pass read processes. After a pass without them, the next one starts their cache afresh.
    private var processesRead = false
    private let clock: any SamplerClock
    private let processSampler = ProcessSampler()
    private let coalitionReader = CoalitionReader()
    private let systemSampler = SystemSampler()
    private var previous: Snapshot?
    /// The current stream's tick loop. Readable for tests, which wait for its end.
    private(set) var loop: Task<Void, Never>?
    /// Counts started streams, so a replaced stream's cleanup leaves the new one's state alone.
    private var generation = 0
    /// The current stream, for `refresh`.
    private var stream: AsyncStream<Snapshot>.Continuation?
    /// When the loop takes its next snapshot; nil while a first one is on its way. `refresh` moves it.
    private var nextTick: Duration?
    private var refreshing = false
    /// True while the tick loop runs. For tests.
    private(set) var isSampling = false

    /// - needs: what the first passes read, so a caller need not wait for `setNeeds` before the first snapshot.
    public init(interval: Duration = .seconds(1), needs: SamplingNeeds = .everything) {
        self.init(interval: interval, needs: needs, clock: MachClock())
    }

    /// For tests, which pass a clock of their own.
    init(interval: Duration = .seconds(1), needs: SamplingNeeds = .everything, clock: any SamplerClock) {
        self.interval = interval
        self.needs = needs
        self.clock = clock
        processSampler.whenNetworkKnown = { [weak self] in Task { await self?.networkIsKnown() } }
    }

    /// Whether coalition totals passed the startup layout check. When false, `Snapshot.coalitions` is empty.
    public var coalitionTotalsAvailable: Bool { coalitionReader.isAvailable }

    /// The time from a stream's baseline pass, which is not shown, to its first snapshot. Long enough for a CPU
    /// figure worth showing, short enough not to be noticed.
    static let warmUp = Duration.milliseconds(150)

    /// Sets the time between snapshots, from the next tick on.
    public func setInterval(_ interval: Duration) {
        self.interval = interval
    }

    /// Sets what the next passes read. The UI calls this when the visible tab or its columns change.
    public func setNeeds(_ needs: SamplingNeeds) {
        self.needs = needs
    }

    /// What only some columns show, of one process, read now and also while no snapshots are taken: the inspector's.
    public func inspect(_ process: ProcessSample) -> ProcessSample? {
        processSampler.inspect(process, isApp: apps.contains(process.pid))
    }

    /// Sets the apps with a Dock icon, which the sampler cannot tell from other processes.
    public func setApps(_ apps: Set<pid_t>) {
        self.apps = apps
    }

    /// Takes one pass now. Rates are relative to the previous snapshot this sampler made.
    public func snapshot() -> Snapshot {
        let time = clock.nowNanos
        var samples: [ProcessSample] = []
        if needs.processes {
            // Pids freed while processes were not read may have been reused.
            if !processesRead { processSampler.forgetProcesses() }
            samples = processSampler.sample(details: needs.details, apps: apps)
        }
        if !needs.processes { processSampler.stopReadingNetwork() }
        processesRead = needs.processes
        var usage: [UInt64: CoalitionUsage] = [:]
        if coalitionReader.isAvailable && needs.processes {
            var tried = Set<UInt64>()
            for s in samples {
                guard let id = s.coalitionID, needs.coalitions.contains(id), tried.insert(id).inserted else { continue }
                usage[id] = coalitionReader.usage(of: id)
            }
        }
        let snapshot = Snapshot(
            timeNanos: time, processes: samples, coalitionUsage: usage,
            system: systemSampler.sample(devices: needs.devices),
            previous: previous)
        previous = snapshot
        return snapshot
    }

    /// A first snapshot after `warmUp`, then one every `interval`. Every snapshot has rates, so CPU and disk
    /// numbers appear together with memory. Sampling stops as soon as the consumer stops:
    /// its task is cancelled, or it leaves the `for await` loop and drops the stream.
    /// One stream at a time: calling this again ends the previous stream.
    public func snapshots() -> AsyncStream<Snapshot> {
        loop?.cancel()
        let (stream, continuation) = AsyncStream.makeStream(of: Snapshot.self, bufferingPolicy: .bufferingNewest(1))
        generation += 1
        self.stream = continuation
        nextTick = nil
        let task = Task { [generation] in await run(continuation, generation: generation) }
        loop = task
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Takes a snapshot now, for the running stream (View → Refresh Now); the next one follows an interval later. Rates
    /// over less than `warmUp` are not worth showing, so it waits until that long after the last snapshot. Does nothing
    /// when a snapshot is due sooner anyway.
    public func refresh() async {
        guard !refreshing, let stream, let tick = nextTick, let last = previous?.timeNanos else { return }
        let earliest = .nanoseconds(Int64(last)) + Self.warmUp
        guard max(clock.now, earliest) < tick else { return }
        if clock.now < earliest {
            refreshing = true
            defer { refreshing = false }
            try? await clock.sleep(until: earliest, tolerance: nil)
            // Another snapshot or stream came first, or the Mac slept.
            guard previous?.timeNanos == last, clock.now < tick else { return }
        }
        stream.yield(snapshot())
        // Never sooner than the loop wakes: it still sleeps the old interval out after a change from Low to a faster one.
        nextTick = max(tick, clock.now + interval)
    }

    /// `nettop` needs a second for its first rates, so a stream's first snapshot has none. At High and Normal the next
    /// one is soon enough; at Low the Network column would stay blank for 4 s.
    func networkIsKnown() async {
        if interval > .seconds(1) { await refresh() }
    }

    /// After a gap (window closed, Mac asleep): rates across it would average the gap, since CPU counters stop
    /// during sleep but the clock does not, and pids freed in it may have been reused. So every process is read
    /// again, as the baseline for the next snapshot's rates, `warmUp` later.
    private func startFresh() async throws {
        var asleep = Duration.zero
        repeat {
            previous = nil
            processSampler.forgetProcesses()
            let start = (now: clock.now, awake: clock.awake)
            _ = snapshot()
            try await clock.sleep(until: clock.now + Self.warmUp, tolerance: nil)
            // A new stream may have started, and taken its own baseline, while this one slept.
            try Task.checkCancellation()
            // `awake` stops while the Mac sleeps: if it slept just now, the baseline is from before.
            asleep = (clock.now - start.now) - (clock.awake - start.awake)
        } while asleep > Self.warmUp
    }

    private func run(_ continuation: AsyncStream<Snapshot>.Continuation, generation: Int) async {
        isSampling = true
        defer {
            continuation.finish()
            if self.generation == generation {
                isSampling = false
                stream = nil
                nextTick = nil
                previous = nil
                processSampler.stopReadingNetwork()
            }
        }
        do {
            try await startFresh()
            var next = clock.now
            while true {
                // Woke more than a tick late: the Mac slept, or the process was stalled.
                if clock.now - next > interval {
                    nextTick = nil
                    try await startFresh()
                }
                continuation.yield(snapshot())
                next += interval
                // After sleep or a long stall, skip the missed ticks instead of running them back to back.
                if next < clock.now { next = clock.now + interval }
                nextTick = next
                repeat {
                    next = nextTick ?? next
                    // The tolerance lets macOS coalesce the wake-up with others; rates use the measured interval.
                    try await clock.sleep(until: next, tolerance: interval / 10)
                    try Task.checkCancellation()
                    // `refresh` took a snapshot meanwhile, and moved the next one.
                } while clock.now < nextTick ?? next
                next = nextTick ?? next
            }
        } catch {
            return  // cancelled
        }
    }
}

/// What a pass reads, set from what the visible UI shows (`Sampler.setNeeds`). Each call it saves is time the
/// sampler does not spend, which budget P3 counts.
public struct SamplingNeeds: Sendable, Equatable {
    /// Which coalitions' totals to read.
    public enum Coalitions: Sendable, Equatable {
        case none
        case all
        /// Only these coalitions' totals.
        case only(Set<UInt64>)

        func contains(_ id: UInt64) -> Bool {
            switch self {
            case .none: false
            case .all: true
            case .only(let ids): ids.contains(id)
            }
        }
    }

    /// The process list. Without it the snapshot has no processes and no coalition totals: their process counts
    /// come from the list. The system numbers are always read.
    public var processes: Bool
    /// What only some columns show: read only while one of them is shown.
    public var details: ProcessDetails
    public var coalitions: Coalitions
    /// What only the Performance page shows: how fast the cores run (about 1 ms a pass) and the space on the disks.
    public var devices: Bool

    public init(processes: Bool, details: ProcessDetails = [], coalitions: Coalitions, devices: Bool = false) {
        self.processes = processes
        self.details = details
        self.coalitions = coalitions
        self.devices = devices
    }

    /// Every process number: the default, and what budget P5 measures.
    public static let everything = SamplingNeeds(processes: true, details: .threadCounts, coalitions: .all)
    /// What any page shows, for a sample that all of them keep (Refresh Now while Paused).
    /// - details: those of every page's shown columns.
    public static func allPages(details: ProcessDetails) -> SamplingNeeds {
        SamplingNeeds(processes: true, details: details, coalitions: .all, devices: true)
    }
    /// Only the system numbers.
    public static let systemOnly = SamplingNeeds(processes: false, coalitions: .none)
    /// For the Performance page.
    public static let performance = SamplingNeeds(processes: false, coalitions: .none, devices: true)
}
