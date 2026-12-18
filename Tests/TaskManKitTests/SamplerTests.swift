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
    @Test("A2: CPU % matches top within ±2 points", .tags(.liveSystem))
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

    /// pid → bytes from lines like "sleep [25552]: 64-bit    Footprint: 1065200 B (16384 bytes per page)".
    static func parseFootprint(_ text: String) -> [pid_t: UInt64] {
        var out: [pid_t: UInt64] = [:]
        for line in text.split(separator: "\n") {
            guard let open = line.firstIndex(of: "["), let close = line[open...].firstIndex(of: "]"),
                let pid = pid_t(line[line.index(after: open)..<close]),
                let range = line.range(of: "Footprint: ")
            else { continue }
            let number = line[range.upperBound...].prefix { $0.isNumber }
            if let bytes = UInt64(number) { out[pid] = bytes }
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
                phys_footprint: 1065200 B
            Safari [812]: 64-bit    Footprint: 402653184 B (16384 bytes per page)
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
