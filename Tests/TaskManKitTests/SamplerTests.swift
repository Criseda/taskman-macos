// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

@Suite("Sampler")
struct SamplerTests {
    @Test("ticks at its interval, fills in rates from the second snapshot, and stops when the consumer leaves")
    func tickLoop() async throws {
        let sampler = Sampler(interval: .milliseconds(200))
        var got: [Snapshot] = []
        for await s in await sampler.snapshots() {
            got.append(s)
            if got.count == 3 { break }
        }
        #expect(got[0].intervalNanos == nil)
        let interval = try #require(got[2].intervalNanos)
        #expect(interval >= 150_000_000 && interval < 1_000_000_000, "\(interval) ns")
        let me = try #require(got[2].processes.first { $0.pid == getpid() })
        #expect(me.rates != nil)
        #expect(got[2].processes.count > 100)

        try await expectStops(sampler)
    }

    @Test("stops when the consumer's task is cancelled")
    func stopsOnCancel() async throws {
        let sampler = Sampler(interval: .milliseconds(100))
        let consumer = Task {
            var n = 0
            for await _ in await sampler.snapshots() { n += 1 }
            return n
        }
        try await Task.sleep(for: .milliseconds(350))
        consumer.cancel()
        #expect(await consumer.value >= 2)
        try await expectStops(sampler)
    }

    @Test("a new stream starts without rates, instead of averaging the time the window was closed")
    func freshAfterGap() async throws {
        let sampler = Sampler(interval: .milliseconds(100))
        var first: [Snapshot] = []
        for await s in await sampler.snapshots() {
            first.append(s)
            if first.count == 2 { break }
        }
        #expect(first[1].intervalNanos != nil)
        try await expectStops(sampler)
        try await Task.sleep(for: .milliseconds(300))  // the gap

        var reopened: Snapshot?
        for await s in await sampler.snapshots() {
            reopened = s
            break
        }
        let s = try #require(reopened)
        #expect(s.intervalNanos == nil)
        #expect(s.processes.allSatisfy { $0.rates == nil })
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

    /// A2 (SPEC §6): CPU % of the current user's processes is within ±2 points of `top` over the same interval.
    /// Uses two children with steady load, one busy (`yes`) and one idle (`sleep`), so the result does not
    /// depend on the two intervals lining up to the millisecond.
    /// Skipped on GitHub Actions: on a shared runner the busy child does not get a steady core, so our interval
    /// and top's see different loads (93 % vs 98 % on 2026-12-18). Accuracy budgets are measured on the reference
    /// machine (AGENTS.md, "Benchmarks").
    @Test(
        "A2: CPU % matches top within ±2 points", .tags(.liveSystem),
        .disabled(if: ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil, "needs a steady machine"))
    func a2CPU() async throws {
        let busy = try spawn("/usr/bin/yes", [])
        let idle = try spawn("/bin/sleep", ["60"])
        defer {
            busy.terminate()
            idle.terminate()
        }
        try await Task.sleep(for: .milliseconds(300))

        let sampler = Sampler()
        _ = await sampler.snapshot()
        // Use top's third sample: its second under-reports a steady 100 % load as 81–89 %, while `ps` and
        // the third sample agree on 100 % (2026-12-18, macOS 27.3). Ours covers top's whole run.
        let output = try run("/usr/bin/top", ["-l", "3", "-s", "1", "-stats", "pid,cpu"])
        let snapshot = await sampler.snapshot()
        let top = Self.parseTopCPU(output)

        for child in [busy, idle] {
            let pid = child.processIdentifier
            let ours = try #require(snapshot.processes.first { $0.pid == pid }?.rates?.cpuPercent)
            let theirs = try #require(top[pid], "top did not list pid \(pid)")
            #expect(abs(ours - theirs) <= 2, "pid \(pid): TaskMan \(ours) %, top \(theirs) %")
        }
        // The busy child really is busy, so the check above is not two zeros.
        #expect((top[busy.processIdentifier] ?? 0) > 50)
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

private func spawn(_ path: String, _ arguments: [String]) throws -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    return p
}

private func run(_ path: String, _ arguments: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}
