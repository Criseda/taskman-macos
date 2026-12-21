// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import TaskManKit

@Suite("Sampler")
struct SamplerTests {
    @Test("ticks at its interval, every snapshot has rates, and stops when the consumer leaves")
    func tickLoop() async throws {
        let sampler = Sampler(interval: .milliseconds(200))
        var got: [Snapshot] = []
        for await s in await sampler.snapshots() {
            got.append(s)
            if got.count == 3 { break }
        }
        // CPU and disk come with the first snapshot, for processes and for groups: they never appear after memory.
        let first = try #require(got[0].processes.first { $0.pid == getpid() })
        #expect(got[0].intervalNanos != nil)
        #expect(got[0].systemRates != nil)
        #expect(first.rates != nil)
        if let id = first.coalitionID, await sampler.coalitionTotalsAvailable {
            #expect(got[0].coalitions[id]?.rates != nil)
        }
        let interval = try #require(got[2].intervalNanos)
        #expect(interval > 0 && interval < 1_000_000_000, "\(interval) ns")
        // Ticks keep to a fixed timeline from the first one, so after a late tick the next interval is shorter
        // (seen on a CI runner, 2026-12-18): bound the span of two ticks instead. A sleep never ends early.
        let span = got[2].timeNanos - got[0].timeNanos
        #expect(span >= 390_000_000 && span < 2_000_000_000, "\(span) ns")
        let me = try #require(got[2].processes.first { $0.pid == getpid() })
        #expect(me.rates != nil)
        #expect(got[2].processes.count > 100)

        try await expectStops(sampler)
    }

    @Test("stops when the consumer's task is cancelled")
    func stopsOnCancel() async throws {
        let sampler = Sampler(interval: .milliseconds(100))
        let count = Mutex(0)
        let consumer = Task {
            for await _ in await sampler.snapshots() { count.withLock { $0 += 1 } }
        }
        // Waits for the snapshots, not for a set time: a slow CI runner took over 600 ms for two (2026-12-21).
        let deadline = ContinuousClock.now + .seconds(10)
        while count.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(count.withLock { $0 } >= 2)
        consumer.cancel()
        await consumer.value
        try await expectStops(sampler)
    }

    @Test("a new stream's first rates leave out the time the window was closed")
    func freshAfterGap() async throws {
        // 500 ms, not shorter: a tick that wakes more than one interval late starts fresh by design, and a shared CI
        // runner can stall for 100 ms (seen 2026-12-18), which made the second snapshot rate-less.
        let sampler = Sampler(interval: .milliseconds(500))
        var first: [Snapshot] = []
        for await s in await sampler.snapshots() {
            first.append(s)
            if first.count == 2 { break }
        }
        #expect(first[1].intervalNanos != nil)
        try await expectStops(sampler)
        try await Task.sleep(for: .seconds(2))  // the gap

        var reopened: Snapshot?
        for await s in await sampler.snapshots() {
            reopened = s
            break
        }
        let s = try #require(reopened)
        let interval = try #require(s.intervalNanos)
        #expect(interval >= 150_000_000 && interval < 2_000_000_000, "\(interval) ns")
        #expect(s.processes.contains { $0.rates != nil })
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
        await sampler.setNeeds(SamplingNeeds(processes: true, threadCounts: false, coalitions: .none))
        let none = await sampler.snapshot()
        #expect(!none.processes.isEmpty)
        #expect(none.coalitions.isEmpty)
        let mine = try #require(none.processes.first { $0.pid == getpid() }?.coalitionID)
        await sampler.setNeeds(SamplingNeeds(processes: true, threadCounts: false, coalitions: .only([mine])))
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

    private func expectStops(_ sampler: Sampler) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while await sampler.isSampling, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await !sampler.isSampling, "the tick loop kept running after the consumer left")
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

    @Test("a new interval applies to the sampler's next ticks")
    func setInterval() async throws {
        let sampler = Sampler(interval: .seconds(1))
        await sampler.setInterval(.milliseconds(100))
        #expect(await sampler.interval == .milliseconds(100))
        var times: [UInt64] = []
        for await snapshot in await sampler.snapshots() {
            times.append(snapshot.timeNanos)
            if times.count == 3 { break }
        }
        // Two ticks at 100 ms, far below the 1 s it was made with.
        #expect(times[2] - times[0] < 600_000_000)
    }
}
