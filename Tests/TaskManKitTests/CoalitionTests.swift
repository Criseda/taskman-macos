// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

/// Grouping step 2 and the Apps tab's group totals rely on coalitions (SPEC.md §4.1). These tests show
/// the totals can be read without root, and that they match `top`'s MEM column, which is the same
/// counter (physical footprint) Activity Monitor shows as Memory. The by-eye check against Activity
/// Monitor itself is scripted in docs/checks.md.
@Suite("Coalitions", .serialized)
struct CoalitionTests {
    @Test("layout check passes, so coalition totals are turned on")
    func readerAvailable() {
        #expect(CoalitionReader().isAvailable)
    }

    @Test(
        "a root daemon's coalition can be read while its per-process numbers cannot, without root", .tags(.liveSystem))
    func readableWithoutRoot() throws {
        try #require(geteuid() != 0, "must run as a normal user to prove no privilege is needed")

        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(1, RUSAGE_INFO_V6, $0) }
        }
        #expect(r != 0 && errno == EPERM, "per-process read of launchd should be refused")

        let id = try #require(PrivateAPI.resourceCoalitionID(of: 1))
        let usage = try #require(CoalitionReader().usage(of: id))
        #expect(usage.cpuTimeNanos > 0)
        #expect(usage.footprintBytes > 1_000_000)
    }

    @Test("coalition memory of root daemons alone in their coalition matches top's MEM", .tags(.liveSystem))
    func matchesTop() throws {
        try #require(geteuid() != 0)
        let samples = ProcessSampler().sample()
        let members = Dictionary(grouping: samples.compactMap { s in s.coalitionID.map { ($0, s) } }, by: \.0)
        let reader = CoalitionReader()

        // Daemons of other users that are the only live process in their coalition, so the coalition
        // total is that one process. Skip tiny ones, where top's rounding dominates.
        let candidates =
            samples
            .filter { $0.uid != getuid() }
            .compactMap { s -> (ProcessSample, UInt64)? in
                guard let id = s.coalitionID, members[id]?.count == 1,
                    let u = reader.usage(of: id), u.footprintBytes >= 8 << 20
                else { return nil }
                return (s, id)
            }
            .prefix(10)
        try #require(candidates.count >= 3, "found only \(candidates.count) single-process root coalitions")

        let before = candidates.map { reader.usage(of: $0.1)?.footprintBytes ?? 0 }
        let top = try topMemory()
        let after = candidates.map { reader.usage(of: $0.1)?.footprintBytes ?? 0 }

        for (i, (s, _)) in candidates.enumerated() {
            let topBytes = try #require(top[s.pid], "top did not list \(s.name) (\(s.pid))")
            // top prints whole units (e.g. "87M"), and memory moves between reads: allow 1 MiB + 3 %.
            let low = min(before[i], after[i]), high = max(before[i], after[i])
            let slack = (1 << 20) + high * 3 / 100
            #expect(
                topBytes + slack >= low && topBytes <= high + slack,
                "\(s.name) (\(s.pid)): coalition \(low)–\(high) B, top \(topBytes) B")
        }
    }

    /// pid → MEM from one `top` sample. `top` is setuid root, so it sees every process.
    private func topMemory() throws -> [pid_t: UInt64] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        process.arguments = ["-l", "1", "-stats", "pid,mem"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        try process.waitForExit()
        var out: [pid_t: UInt64] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count == 2, let pid = pid_t(f[0]), let bytes = Self.parseTopSize(f[1]) else { continue }
            out[pid] = bytes
        }
        return out
    }

    /// Parses sizes like "14M", "655M+", "2048K", "1.2G" (binary units; trailing +/- is top's trend mark).
    static func parseTopSize(_ s: Substring) -> UInt64? {
        let trimmed = s.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        guard let unit = trimmed.last, let value = Double(trimmed.dropLast()) else { return nil }
        let scale: Double =
            switch unit {
            case "B": 1
            case "K": 1024
            case "M": 1024 * 1024
            case "G": 1024 * 1024 * 1024
            default: 0
            }
        return scale > 0 ? UInt64(value * scale) : nil
    }

    @Test("top size parsing")
    func parsing() {
        #expect(Self.parseTopSize("14M") == 14 << 20)
        #expect(Self.parseTopSize("655M+") == 655 << 20)
        #expect(Self.parseTopSize("2048K-") == 2 << 20)
        #expect(Self.parseTopSize("1.5G") == 3 << 29)
        #expect(Self.parseTopSize("n/a") == nil)
    }

    @Test("a garbage footprint word turns coalition totals off instead of crashing")
    func layoutCheckCannotOverflow() {
        let gib: UInt64 = 1 << 30
        for garbage in [UInt64.max, UInt64.max - 1, 1 << 63] {
            #expect(
                !CoalitionReader.footprintFits(
                    garbage, memberFootprint: gib, allMembersReadable: true, memsize: 18 * gib))
            #expect(
                !CoalitionReader.footprintFits(
                    garbage, memberFootprint: gib, allMembersReadable: false, memsize: 18 * gib))
        }
        #expect(CoalitionReader.footprintFits(gib, memberFootprint: gib, allMembersReadable: true, memsize: 18 * gib))
        #expect(
            CoalitionReader.footprintFits(2 * gib, memberFootprint: gib, allMembersReadable: false, memsize: 18 * gib))
        #expect(
            !CoalitionReader.footprintFits(2 * gib, memberFootprint: gib, allMembersReadable: true, memsize: 18 * gib))
        #expect(CoalitionReader.footprintFits(0, memberFootprint: 0, allMembersReadable: true, memsize: 18 * gib))
    }

    @Test("converting a garbage CPU word saturates instead of crashing")
    func machTimeSaturates() {
        #expect(MachTime.nanos(fromTicks: .max) == .max)
        #expect(MachTime.nanos(fromTicks: 0) == 0)
    }
}
