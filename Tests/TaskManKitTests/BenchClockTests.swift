// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

/// P6 starts at `BenchClock.processStart()` and P7 subtracts times taken in two processes, so the clock must be
/// right across processes and across sleep (AGENTS.md "Benchmarks").
@Suite("Bench clock")
struct BenchClockTests {
    @Test("process start agrees with the kernel's wall-clock start time")
    func processStartMatchesKernel() throws {
        let start = try #require(BenchClock.processStart())
        let age = Double(BenchClock.now() - start) / 1e9

        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        try #require(sysctl(&mib, 4, &info, &size, nil, 0) == 0)
        let started = info.kp_proc.p_un.__p_starttime
        let wallAge = Date().timeIntervalSince1970 - (Double(started.tv_sec) + Double(started.tv_usec) / 1e6)

        // Both say how long ago this process started; the kernel stores them a few microseconds apart.
        #expect(abs(age - wallAge) < 0.05, "BenchClock: \(age) s, kernel: \(wallAge) s")
    }

    @Test("now is mach_continuous_time, the clock other processes' signposts use")
    func nowIsContinuousTime() {
        let before = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let now = BenchClock.now()
        let after = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        #expect(before <= now + 1_000 && now <= after + 1_000)
    }
}
