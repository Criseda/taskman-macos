// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Testing

@testable import TaskManKit

@Suite("Snapshot")
struct SnapshotTests {
    static let me = getuid()

    static func process(
        _ pid: pid_t, uid: uid_t = me, coalition: UInt64? = 7, cpu: UInt64 = 0, read: UInt64 = 0,
        written: UInt64 = 0, start: UInt64 = 1, readable: Bool = true
    ) -> ProcessSample {
        ProcessSample(
            pid: pid, ppid: 1, uid: uid, name: "p\(pid)", path: nil, coalitionID: coalition, responsiblePID: nil,
            usage: readable
                ? ProcessUsage(
                    cpuTimeNanos: cpu, footprintBytes: 1 << 20, diskBytesRead: read, diskBytesWritten: written,
                    threadCount: 1, startTime: start)
                : nil)
    }

    static func usage(cpu: UInt64, read: UInt64 = 0) -> CoalitionUsage {
        CoalitionUsage(cpuTimeNanos: cpu, footprintBytes: 1 << 20, diskBytesRead: read, diskBytesWritten: 0)
    }

    @Test("the first snapshot has no rates")
    func firstHasNoRates() {
        let s = Snapshot(
            timeNanos: 1_000, processes: [Self.process(10)], coalitionUsage: [7: Self.usage(cpu: 0)], previous: nil)
        #expect(s.intervalNanos == nil)
        #expect(s.processes[0].rates == nil)
        #expect(s.coalitions[7]?.rates == nil)
    }

    @Test("CPU % and disk rates come from the difference over the measured interval")
    func rates() throws {
        let a = Snapshot(
            timeNanos: 10_000_000_000, processes: [Self.process(10, cpu: 1_000_000_000, read: 0, written: 500)],
            coalitionUsage: [7: Self.usage(cpu: 2_000_000_000)], previous: nil)
        // 2 s later: 1.5 s more CPU (75 %), 4 MB read (2 MB/s), 1,000 bytes written (500 B/s).
        let b = Snapshot(
            timeNanos: 12_000_000_000,
            processes: [Self.process(10, cpu: 2_500_000_000, read: 4_000_000, written: 1_500)],
            coalitionUsage: [7: Self.usage(cpu: 6_000_000_000, read: 8_000_000)], previous: a)
        #expect(b.intervalNanos == 2_000_000_000)
        let r = try #require(b.processes[0].rates)
        #expect(abs(r.cpuPercent - 75) < 1e-9)
        #expect(abs(r.diskReadBytesPerSecond - 2_000_000) < 1e-6)
        #expect(abs(r.diskWriteBytesPerSecond - 500) < 1e-9)
        let c = try #require(b.coalitions[7]?.rates)
        #expect(abs(c.cpuPercent - 200) < 1e-9, "two busy cores")
        #expect(abs(c.diskReadBytesPerSecond - 4_000_000) < 1e-6)
    }

    @Test("a reused pid gets no rates until its second snapshot")
    func reusedPid() {
        let a = Snapshot(
            timeNanos: 0, processes: [Self.process(10, cpu: 9_000_000_000, start: 1)], coalitionUsage: [:],
            previous: nil)
        let b = Snapshot(
            timeNanos: 1_000_000_000, processes: [Self.process(10, cpu: 100, start: 2)], coalitionUsage: [:],
            previous: a)
        #expect(b.processes[0].rates == nil)
        let c = Snapshot(
            timeNanos: 2_000_000_000, processes: [Self.process(10, cpu: 500_000_100, start: 2)],
            coalitionUsage: [:], previous: b)
        #expect(c.processes[0].rates?.cpuPercent == 50)
    }

    @Test("a counter that goes backwards gives no rates instead of a huge number")
    func counterBackwards() {
        let a = Snapshot(
            timeNanos: 0, processes: [Self.process(10, cpu: 0, read: 900)],
            coalitionUsage: [7: Self.usage(cpu: 500)], previous: nil)
        let b = Snapshot(
            timeNanos: 1_000_000_000, processes: [Self.process(10, cpu: 10, read: 100)],
            coalitionUsage: [7: Self.usage(cpu: 100)], previous: a)
        #expect(b.processes[0].rates == nil)
        #expect(b.coalitions[7]?.rates == nil)
    }

    @Test("other users' processes never get rates (shown as \"—\")")
    func otherUsersNoRates() {
        let root = Self.process(1, uid: 0, readable: false)
        let a = Snapshot(timeNanos: 0, processes: [root], coalitionUsage: [:], previous: nil)
        let b = Snapshot(timeNanos: 1_000_000_000, processes: [root], coalitionUsage: [:], previous: a)
        #expect(b.processes[0].usage == nil)
        #expect(b.processes[0].rates == nil)
    }

    @Test("coalition totals stand in for another user's process only while it is alone in its coalition")
    func singleProcessRule() {
        let daemon = Self.process(50, uid: 0, coalition: 9, readable: false)
        let helper = Self.process(51, uid: 0, coalition: 9, readable: false)
        let alone = Snapshot(
            timeNanos: 0, processes: [daemon], coalitionUsage: [9: Self.usage(cpu: 1)], previous: nil)
        #expect(alone.coalitions[9]?.processCount == 1)
        #expect(alone.singleProcessCoalitionTotals(of: daemon) != nil)

        // Next tick the daemon has a helper in its coalition: its row must go back to "—".
        let shared = Snapshot(
            timeNanos: 1_000_000_000, processes: [daemon, helper], coalitionUsage: [9: Self.usage(cpu: 2)],
            previous: alone)
        #expect(shared.coalitions[9]?.processCount == 2)
        #expect(shared.singleProcessCoalitionTotals(of: daemon) == nil)

        // No coalition data (layout check failed): "—".
        let none = Snapshot(timeNanos: 0, processes: [daemon], coalitionUsage: [:], previous: nil)
        #expect(none.singleProcessCoalitionTotals(of: daemon) == nil)
    }
}
