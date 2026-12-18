// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

/// The checks that put the CPU under load and compare with `top`. They share one serialized suite: run in
/// parallel, one test's load skews the other's comparison (seen: top gave a single-threaded `yes` 102 %).
@Suite("Accuracy under CPU load", .serialized)
struct LoadTests {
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
        let top = SamplerTests.parseTopCPU(output)

        for child in [busy, idle] {
            let pid = child.processIdentifier
            let ours = try #require(snapshot.processes.first { $0.pid == pid }?.rates?.cpuPercent)
            let theirs = try #require(top[pid], "top did not list pid \(pid)")
            #expect(abs(ours - theirs) <= 2, "pid \(pid): TaskMan \(ours) %, top \(theirs) %")
        }
        // The busy child really is busy, so the check above is not two zeros.
        #expect((top[busy.processIdentifier] ?? 0) > 50)
    }

    /// `logical-cpu-id` must be the index `host_processor_info` uses, or every label is on the wrong core.
    /// Background-QoS work runs only on E cores on Apple Silicon, so loading the machine at that QoS must make
    /// the cores labelled E busy and leave the ones labelled P alone.
    @Test("cores labelled E are the ones background work runs on", .tags(.liveSystem), .disabled(if: onCI))
    func labelsMatchIndices() throws {
        let kinds = try #require(CPU.coreKinds())
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let deadline = ContinuousClock.now + .seconds(2)
        let group = DispatchGroup()
        for _ in 0..<kinds.count {
            DispatchQueue.global(qos: .background).async(group: group) { while ContinuousClock.now < deadline {} }
        }
        usleep(300_000)
        let before = try #require(CPU.ticks(host: host))
        sleep(1)
        let after = try #require(CPU.ticks(host: host))
        group.wait()

        let rates = SystemRates(
            now: SystemSample(cores: after), then: SystemSample(cores: before), intervalNanos: 1_000_000_000)
        func mean(_ kind: CoreKind) -> Double {
            let loads = zip(kinds, rates.corePercents).filter { $0.0 == kind }.map(\.1)
            return loads.reduce(0, +) / Double(loads.count)
        }
        let e = mean(.efficiency)
        let p = mean(.performance)
        #expect(e > 70 && e - p > 30, "E cores \(e) %, P cores \(p) %; per core: \(rates.corePercents)")
    }

    /// Steady load from `yes` children keeps the total still while both tools measure it.
    @Test("A3: total CPU % matches top within ±2 points", .tags(.liveSystem), .disabled(if: onCI, "too noisy"))
    func a3TotalCPU() async throws {
        let children = max(1, (CPU.logicalCPUCount() ?? 2) / 2)
        let busy = try (0..<children).map { _ in try spawn("/usr/bin/yes", []) }
        defer { busy.forEach { $0.terminate() } }
        try await Task.sleep(for: .milliseconds(300))

        // top's third sample covers about the third second of its run (its second under-reports, see A2);
        // ours covers from the second second to the end.
        let top = Task.detached { try run("/usr/bin/top", ["-l", "3", "-s", "1", "-n", "0"]) }
        try await Task.sleep(for: .seconds(1))
        let sampler = SystemSampler()
        let start = sampler.sample()
        let startTime = BenchClock.now()
        let output = try await top.value
        let rates = SystemRates(now: sampler.sample(), then: start, intervalNanos: BenchClock.now() - startTime)

        let theirs = try #require(SystemTests.parseTopTotal(output).last)
        let ours = try #require(rates.totalCPUPercent)
        #expect(abs(ours - theirs) <= 2, "TaskMan \(ours) %, top \(theirs) %")
        #expect(theirs > 20, "the load is visible, so the check is not of two idle machines")
    }
}
