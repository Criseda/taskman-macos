// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

@Suite("ProcessSampler")
struct ProcessSamplerTests {
    let samples = ProcessSampler().sample()

    @Test("reads full numbers for this test process")
    func ownProcess() throws {
        let me = try #require(samples.first { $0.pid == getpid() })
        #expect(me.uid == getuid())
        let usage = try #require(me.usage)
        #expect(usage.footprintBytes > 1_000_000)
        #expect(usage.cpuTimeNanos > 0)
        #expect((usage.threadCount ?? 0) >= 1)
        #expect(me.coalitionID != nil)
        #expect(me.responsiblePID != nil)
        #expect(me.path?.hasPrefix("/") == true)
    }

    @Test("gives other users' processes identity but no numbers (shown as \"—\")")
    func otherUsersHaveNoUsage() throws {
        let launchd = try #require(samples.first { $0.pid == 1 })
        #expect(launchd.uid == 0)
        #expect(launchd.name == "launchd")
        #expect(launchd.usage == nil)
        #expect(launchd.responsiblePID == nil)
        #expect(launchd.coalitionID != nil)

        let others = samples.filter { $0.uid != getuid() }
        #expect(!others.isEmpty)
        #expect(others.allSatisfy { $0.usage == nil })
    }

    @Test("reads numbers for nearly all of the current user's processes")
    func ownCoverage() {
        // A process can exit between listing and reading; allow a few misses.
        let own = samples.filter { $0.uid == getuid() }
        let read = own.filter { $0.usage != nil }
        #expect(own.count > 10)
        #expect(Double(read.count) >= Double(own.count) * 0.95, "\(read.count) of \(own.count)")
    }

    @Test("every process has a resource coalition")
    func coalitionCoverage() {
        let without = samples.filter { $0.coalitionID == nil }
        #expect(Double(without.count) <= Double(samples.count) * 0.01, "\(without.map(\.name))")
    }

    @Test("CPU time is converted to nanoseconds, not left in Mach ticks")
    func cpuTimeUnits() throws {
        // Burn about 50 ms of CPU, then check the counter moved by a plausible number of nanoseconds.
        let sampler = ProcessSampler()
        let before = try #require(sampler.sample().first { $0.pid == getpid() }?.usage).cpuTimeNanos
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var spins: UInt64 = 0
        while clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 50_000_000 { spins &+= 1 }
        let after = try #require(sampler.sample().first { $0.pid == getpid() }?.usage).cpuTimeNanos
        let delta = after - before
        #expect(delta >= 45_000_000, "delta \(delta) ns after \(spins) spins")
        #expect(delta < 5_000_000_000)
    }

    @Test("thread counts are read only when asked for")
    func threadCountsOnRequest() throws {
        let sampler = ProcessSampler()
        let without = try #require(sampler.sample(threadCounts: false).first { $0.pid == getpid() }?.usage)
        #expect(without.threadCount == nil)
        let with = try #require(sampler.sample(threadCounts: true).first { $0.pid == getpid() }?.usage)
        #expect((with.threadCount ?? 0) >= 1)
    }

    @Test("a process that calls exec gets its new name and path within one recheck period")
    func execRefreshesIdentity() async throws {
        let sampler = ProcessSampler()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = ["-c", "/bin/sleep 0.4; exec /bin/sleep 5"]
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier

        try await Task.sleep(for: .milliseconds(100))
        let before = try #require(sampler.sample().first { $0.pid == pid })
        #expect(before.name == "bash")
        try await Task.sleep(for: .milliseconds(700))
        // The cache is re-read a tenth at a time, so the new identity shows within `recheckPeriod` passes.
        var after = try #require(sampler.sample().first { $0.pid == pid })
        for _ in 1..<ProcessSampler.recheckPeriod where after.name != "sleep" {
            after = try #require(sampler.sample().first { $0.pid == pid })
        }
        #expect(after.name == "sleep")
        #expect(after.path == "/bin/sleep")
    }
}
