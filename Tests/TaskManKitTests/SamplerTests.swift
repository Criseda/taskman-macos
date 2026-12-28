// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

@Suite("Sampler")
struct SamplerTests {
    @Test(
        "ticks at its interval, every snapshot has rates, and stops when the consumer leaves", .timeLimit(.minutes(1)))
    func tickLoop() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        let got = try await take(3, from: sampler, clock)
        // CPU and disk come with the first snapshot, for processes and for groups: they never appear after memory.
        let first = try #require(got[0].processes.first { $0.pid == getpid() })
        #expect(got[0].systemRates != nil)
        #expect(first.rates != nil)
        if let id = first.coalitionID, await sampler.coalitionTotalsAvailable {
            #expect(got[0].coalitions[id]?.rates != nil)
        }
        #expect(got.map(\.intervalNanos) == [Self.warmUp, 1_000_000_000, 1_000_000_000])
        let me = try #require(got[2].processes.first { $0.pid == getpid() })
        #expect(me.rates != nil)
        #expect(got[2].processes.count > 100)
        await expectStops(sampler)
    }

    @Test("stops when the consumer's task is cancelled", .timeLimit(.minutes(1)))
    func stopsOnCancel() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        let (seen, sawSnapshot) = AsyncStream.makeStream(of: Void.self)
        let consumer = Task {
            for await _ in await sampler.snapshots() { sawSnapshot.yield() }
        }
        var snapshots = seen.makeAsyncIterator()
        for _ in 0..<2 {
            try await clock.wakeNext()
            await snapshots.next()
        }
        consumer.cancel()
        await consumer.value
        await expectStops(sampler)
    }

    @Test("a new stream's first rates leave out the time the window was closed", .timeLimit(.minutes(1)))
    func freshAfterGap() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        #expect(try await take(2, from: sampler, clock).last?.intervalNanos == 1_000_000_000)
        await expectStops(sampler)
        clock.advance(by: .seconds(3600))  // the gap

        let reopened = try await take(1, from: sampler, clock)
        #expect(reopened[0].intervalNanos == Self.warmUp)
        #expect(reopened[0].processes.contains { $0.rates != nil })
    }

    @Test(
        "a tick less than one interval late keeps its rates, and the next one is back on time", .timeLimit(.minutes(1)),
        arguments: [Duration.milliseconds(600), .milliseconds(999)])
    func lateTick(late: Duration) async throws {
        let clock = ManualClock()
        var snapshots = await Sampler(interval: .seconds(1), clock: clock).snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()
        #expect(try await clock.wakeNext(late: late) == .seconds(1))
        let tick = await snapshots.next()
        #expect(tick?.intervalNanos.map { .nanoseconds(Int64($0)) } == .seconds(1) + late)
        #expect(tick?.processes.contains { $0.rates != nil } == true)
        // Ticks keep to the timeline of the first one, so a late tick does not delay those after it.
        #expect(try await clock.wakeNext() == .seconds(1) - late)
        _ = await snapshots.next()
        #expect(try await clock.untilSleeping() == .seconds(1))
    }

    @Test(
        "woken more than one interval late: rates start afresh and missed ticks are skipped", .timeLimit(.minutes(1)),
        arguments: [(Duration.milliseconds(1001), false), (.seconds(3600), false), (.seconds(3600), true)])
    func freshAfterLateTick(late: Duration, macAsleep: Bool) async throws {
        let clock = ManualClock()
        var snapshots = await Sampler(interval: .seconds(1), clock: clock).snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()

        clock.advance(by: try await clock.untilSleeping() + late, macAsleep: macAsleep)
        // No snapshot yet, but a new baseline, whose rates are due after the warm-up.
        #expect(try await clock.wakeNext() == Sampler.warmUp)
        let fresh = await snapshots.next()
        #expect(fresh?.intervalNanos == Self.warmUp)
        #expect(fresh?.processes.contains { $0.rates != nil } == true)
        // One tick an interval later, not one for each that was missed.
        #expect(try await clock.wakeNext() == .seconds(1))
        #expect(await snapshots.next()?.intervalNanos == 1_000_000_000)
    }

    @Test("the Mac sleeps during the warm-up: the baseline from before is not used", .timeLimit(.minutes(1)))
    func sleepDuringWarmUp() async throws {
        let clock = ManualClock()
        var snapshots = await Sampler(interval: .seconds(1), clock: clock).snapshots().makeAsyncIterator()
        _ = try await clock.untilSleeping()
        clock.advance(by: .seconds(3600), macAsleep: true)
        #expect(try await clock.wakeNext() == Sampler.warmUp)
        #expect(await snapshots.next()?.intervalNanos == Self.warmUp)
    }

    @Test("Refresh Now: a snapshot at once, and the next one an interval later", .timeLimit(.minutes(1)))
    func refresh() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        var snapshots = await sampler.snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()
        _ = try await clock.untilSleeping()
        clock.advance(by: .milliseconds(400))
        await sampler.refresh()
        let refreshed = await snapshots.next()
        #expect(refreshed?.intervalNanos == 400_000_000)
        #expect(refreshed?.processes.contains { $0.rates != nil } == true)
        // The loop wakes when the tick was due, and finds that it moved.
        #expect(try await clock.wakeNext() == .milliseconds(600))
        #expect(try await clock.wakeNext() == .milliseconds(400))
        #expect(await snapshots.next()?.intervalNanos == 1_000_000_000)
        #expect(try await clock.untilSleeping() == .seconds(1))
    }

    @Test(
        "Refresh Now after a change to a faster speed: the loop's next tick is still on time", .timeLimit(.minutes(1)))
    func refreshAfterFasterSpeed() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(4), clock: clock)
        var snapshots = await sampler.snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()
        _ = try await clock.untilSleeping()
        await sampler.setInterval(.milliseconds(500))
        clock.advance(by: .milliseconds(500))
        await sampler.refresh()
        #expect(await snapshots.next()?.intervalNanos == 500_000_000)
        #expect(try await clock.wakeNext() == .milliseconds(3500))
        // Not a new baseline, as after a stall.
        #expect(await snapshots.next()?.intervalNanos == 3_500_000_000)
        #expect(try await clock.untilSleeping() == .milliseconds(500))
    }

    @Test("Refresh Now right after a snapshot waits until its rates mean something", .timeLimit(.minutes(1)))
    func refreshTooSoon() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        var snapshots = await sampler.snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()
        _ = try await clock.untilSleeping()
        clock.advance(by: .milliseconds(50))
        let refresh = Task { await sampler.refresh() }
        while try await clock.untilSleeping() != .milliseconds(100) { await Task.yield() }
        await sampler.refresh()  // a second press meanwhile adds nothing
        try await clock.wakeNext()
        await refresh.value
        #expect(await snapshots.next()?.intervalNanos == Self.warmUp)
    }

    @Test(
        "Refresh Now does nothing while the first snapshot is on its way, or when nothing samples",
        .timeLimit(.minutes(1)))
    func refreshNotNeeded() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        await sampler.refresh()
        #expect(await !sampler.isSampling)
        var snapshots = await sampler.snapshots().makeAsyncIterator()
        _ = try await clock.untilSleeping()
        clock.advance(by: .milliseconds(100))
        await sampler.refresh()  // the baseline is taken: the first snapshot comes in 50 ms
        #expect(try await clock.wakeNext() == .milliseconds(50))
        #expect(await snapshots.next()?.intervalNanos == Self.warmUp)
    }

    @Test("nettop's first rates are shown at once at Low, and with the next tick otherwise", .timeLimit(.minutes(1)))
    func networkIsKnown() async throws {
        for (interval, showsAtOnce) in [(Duration.seconds(4), true), (.seconds(1), false)] {
            let clock = ManualClock()
            let sampler = Sampler(interval: interval, clock: clock)
            var snapshots = await sampler.snapshots().makeAsyncIterator()
            try await clock.wakeNext()
            _ = await snapshots.next()
            _ = try await clock.untilSleeping()
            clock.advance(by: .milliseconds(900))
            await sampler.networkIsKnown()
            if !showsAtOnce { try await clock.wakeNext() }
            #expect(await snapshots.next()?.intervalNanos == (showsAtOnce ? 900_000_000 : 1_000_000_000))
        }
    }

    @Test("the real clock: the one signposts use, and a sleep never ends early")
    func machClock() async throws {
        let clock = MachClock()
        let before = BenchClock.now()
        let now = clock.nowNanos
        #expect(before <= now && now <= BenchClock.now())
        let (deadline, awake) = (clock.now + .milliseconds(20), clock.awake)
        try await clock.sleep(until: deadline, tolerance: .milliseconds(2))
        #expect(clock.now >= deadline)
        #expect(clock.awake > awake)
        try await clock.sleep(until: deadline, tolerance: nil)  // already past: returns
    }

    @Test("launchd shares its coalition with kernel_task, so its row never shows the coalition's totals")
    func launchdNotAlone() async throws {
        let snapshot = await Sampler().snapshot()
        let kernel = try #require(snapshot.processes.first { $0.pid == 0 }, "kernel_task is listed")
        #expect(kernel.name == "kernel_task")
        let launchd = try #require(snapshot.processes.first { $0.pid == 1 })
        #expect(kernel.coalitionID == launchd.coalitionID)
        if let id = launchd.coalitionID, let totals = snapshot.coalitions[id] {
            #expect(totals.processCount >= 2)
        }
        #expect(snapshot.singleProcessCoalitionTotals(of: launchd) == nil)
    }

    @Test("system only: no processes and no coalition totals, but the system numbers")
    func systemOnlyNeeds() async {
        let sampler = Sampler()
        await sampler.setNeeds(.systemOnly)
        let snapshot = await sampler.snapshot()
        #expect(snapshot.processes.isEmpty)
        #expect(snapshot.coalitions.isEmpty)
        #expect(!snapshot.system.cores.isEmpty)
    }

    @Test("coalition totals are read only for the coalitions asked for")
    func coalitionNeeds() async throws {
        let sampler = Sampler()
        try #require(await sampler.coalitionTotalsAvailable)
        await sampler.setNeeds(SamplingNeeds(processes: true, coalitions: .none))
        let none = await sampler.snapshot()
        #expect(!none.processes.isEmpty)
        #expect(none.coalitions.isEmpty)
        let mine = try #require(none.processes.first { $0.pid == getpid() }?.coalitionID)
        await sampler.setNeeds(SamplingNeeds(processes: true, coalitions: .only([mine])))
        let only = await sampler.snapshot()
        #expect(Set(only.coalitions.keys) == [mine])
        #expect((only.coalitions[mine]?.processCount ?? 0) >= 1)
    }

    @Test("after passes without processes, the next one reads them afresh: no rates across the gap")
    func processesResumeFresh() async throws {
        let sampler = Sampler()
        _ = await sampler.snapshot()
        await sampler.setNeeds(.systemOnly)
        _ = await sampler.snapshot()
        await sampler.setNeeds(.everything)
        let resumed = await sampler.snapshot()
        #expect(!resumed.processes.isEmpty)
        #expect(resumed.processes.allSatisfy { $0.rates == nil })
        let next = await sampler.snapshot()
        #expect(next.processes.contains { $0.rates != nil })
    }

    private static let warmUp: UInt64 = 150_000_000

    /// The first `count` snapshots of a new stream, each taken exactly on time; then the consumer leaves.
    private func take(_ count: Int, from sampler: Sampler, _ clock: ManualClock) async throws -> [Snapshot] {
        let stream = await sampler.snapshots()
        var got: [Snapshot] = []
        try await clock.wakeNext()
        for await snapshot in stream {
            got.append(snapshot)
            if got.count == count { break }
            try await clock.wakeNext()
        }
        try Task.checkCancellation()  // which ends the stream early
        return got
    }

    /// Waits for the tick loop to end. If it keeps running, the test fails at its time limit, which cancels the test;
    /// the loop is ended then, so that the test can finish.
    private func expectStops(_ sampler: Sampler) async {
        let loop = await sampler.loop
        await withTaskCancellationHandler {
            await loop?.value
        } onCancel: {
            loop?.cancel()
        }
        #expect(await !sampler.isSampling)
    }

    /// A1 (SPEC §6): memory of the current user's processes is within 1 % of the footprint Activity Monitor shows.
    /// `footprint` reports the same counter, `phys_footprint`, in bytes.
    @Test("A1: memory matches footprint within 1 %", .tags(.liveSystem))
    func a1Memory() async throws {
        let sampler = Sampler()
        func memory() async -> [pid_t: UInt64] {
            let s = await sampler.snapshot()
            return Dictionary(
                s.processes.compactMap { p in p.usage.map { (p.pid, $0.footprintBytes) } }, uniquingKeysWith: max)
        }
        let before = await memory()
        // The test runner itself changes while other tests run; take other processes of 20 MB or more.
        let candidates = before.filter { $0.key != getpid() && $0.value >= 20 << 20 }.keys.sorted().prefix(8)
        try #require(candidates.count >= 3, "only \(candidates.count) processes of the current user over 20 MB")

        let output = try run("/usr/bin/footprint", ["-f", "bytes", "--noCategories"] + candidates.map(String.init))
        let after = await memory()
        let measured = Self.parseFootprint(output)
        var compared = 0
        for pid in candidates {
            guard let fp = measured[pid], let a = before[pid], let b = after[pid] else { continue }
            compared += 1
            let low = Double(min(a, b)) * 0.99, high = Double(max(a, b)) * 1.01
            #expect(Double(fp) >= low && Double(fp) <= high, "pid \(pid): footprint \(fp), TaskMan \(a)…\(b)")
        }
        #expect(compared >= 3, "footprint reported only \(compared) of \(candidates.count) processes")
    }

    /// pid → the kernel's `phys_footprint` from `footprint -f bytes --noCategories` output: a process header
    /// ("sleep [25552]: 64-bit    Footprint: …"), then "    phys_footprint: 1065200 B".
    /// The header's own "Footprint" is the tool's sum over memory regions and can differ (by 1.25 MiB on a CI
    /// runner); Activity Monitor shows `phys_footprint`.
    static func parseFootprint(_ text: String) -> [pid_t: UInt64] {
        var out: [pid_t: UInt64] = [:]
        var current: pid_t?
        for line in text.split(separator: "\n") {
            if let open = line.firstIndex(of: "["), let close = line[open...].firstIndex(of: "]"),
                let pid = pid_t(line[line.index(after: open)..<close])
            {
                current = pid
            } else if let pid = current, let range = line.range(of: "phys_footprint: ") {
                let number = line[range.upperBound...].prefix { $0.isNumber }
                if let bytes = UInt64(number) { out[pid] = bytes }
                current = nil
            }
        }
        return out
    }

    /// pid → %CPU from the last sample of `top -l n -stats pid,cpu`.
    static func parseTopCPU(_ text: String) -> [pid_t: Double] {
        let lines = text.split(separator: "\n")
        guard let header = lines.lastIndex(where: { $0.hasPrefix("PID") }) else { return [:] }
        var out: [pid_t: Double] = [:]
        for line in lines[(header + 1)...] {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count == 2, let pid = pid_t(f[0]), let cpu = Double(f[1]) else { continue }
            out[pid] = cpu
        }
        return out
    }

    @Test("parses footprint and top output")
    func parsing() {
        let fp = Self.parseFootprint(
            """
            ======================================================================
            sleep [25552]: 64-bit    Footprint: 1065200 B (16384 bytes per page)
            ======================================================================

            Auxiliary data:
                phys_footprint: 1065200 B
                phys_footprint_peak: 1065200 B
            ======================================================================
            Safari [812]: 64-bit    Footprint: 400000000 B (16384 bytes per page)
            ======================================================================

            Auxiliary data:
                phys_footprint: 402653184 B
                phys_footprint_peak: 500000000 B
            Summary Footprint: 401065200 B
            """)
        #expect(fp == [25552: 1_065_200, 812: 402_653_184])
        let top = Self.parseTopCPU(
            """
            PID    %CPU
            7      0.0
            Processes: 900 total
            PID    %CPU
            7      99.8
            12     0.0
            """)
        #expect(top == [7: 99.8, 12: 0])
    }
}

@Suite("Update speed")
struct UpdateSpeedTests {
    @Test("View → Update Speed: High 0.5 s, Normal 1 s, Low 4 s, Paused stops the sampler")
    func intervals() {
        #expect(UpdateSpeed.allCases.map(\.interval) == [.milliseconds(500), .seconds(1), .seconds(4), nil])
        #expect(UpdateSpeed.allCases.map(\.title) == ["High", "Normal", "Low", "Paused"])
    }

    @Test("a new interval applies to the sampler's next ticks", .timeLimit(.minutes(1)))
    func setInterval() async throws {
        let clock = ManualClock()
        let sampler = Sampler(interval: .seconds(1), clock: clock)
        var snapshots = await sampler.snapshots().makeAsyncIterator()
        try await clock.wakeNext()
        _ = await snapshots.next()
        // Changed while the sampler waits for a tick: that one still comes at its old time.
        _ = try await clock.untilSleeping()
        await sampler.setInterval(.milliseconds(500))
        #expect(try await clock.wakeNext() == .seconds(1))
        _ = await snapshots.next()
        #expect(try await clock.wakeNext() == .milliseconds(500))
        #expect(await snapshots.next()?.intervalNanos == 500_000_000)
    }
}
