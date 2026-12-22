// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

@Suite("Performance page")
struct PerformanceTests {
    // MARK: History

    @Test("a ring buffer keeps its newest elements, oldest first, and never grows")
    func ringBuffer() {
        var ring = RingBuffer<Int>(capacity: 3)
        #expect(ring.isEmpty && ring.last == nil)
        for i in 1...3 { ring.append(i) }
        #expect(Array(ring) == [1, 2, 3])
        for i in 4...8 { ring.append(i) }
        #expect(Array(ring) == [6, 7, 8])
        #expect(ring.count == 3 && ring.first == 6 && ring.last == 8)
    }

    private static let second: UInt64 = 1_000_000_000

    /// A snapshot at `time` whose rates cover the `interval` before it.
    private func snapshot(_ time: Double, interval: Double) -> Snapshot {
        func nanos(_ s: Double) -> UInt64 { UInt64((s + 1_000) * 1e9) }
        let first = Snapshot(timeNanos: nanos(time - interval), processes: [], coalitionUsage: [:], previous: nil)
        return Snapshot(timeNanos: nanos(time), processes: [], coalitionUsage: [:], previous: first)
    }

    private func seconds(_ runs: [[PerformancePoint]]) -> [[Double]] {
        runs.map { $0.map { (Double($0.timeNanos) / 1e8 - 10_000).rounded() / 10 } }
    }

    @Test("the buffer holds 60 s at the fastest speed, and no more than its capacity")
    func capacity() {
        var history = PerformanceHistory()
        for i in 0..<1_000 { history.append(snapshot(Double(i) / 2, interval: 0.5), updateInterval: .seconds(1)) }
        #expect(history.points.count == PerformanceHistory.capacity)
        let covered = history.points.last!.timeNanos - history.points.first!.timeNanos
        #expect(covered >= PerformanceHistory.spanNanos)
    }

    @Test("a baseline snapshot, and one drawn already, add no point")
    func skipped() {
        var history = PerformanceHistory()
        history.append(
            Snapshot(timeNanos: Self.second, processes: [], coalitionUsage: [:], previous: nil),
            updateInterval: .seconds(1))
        #expect(history.points.isEmpty)
        let one = snapshot(1, interval: 1)
        history.append(one, updateInterval: .seconds(1))
        history.append(one, updateInterval: .seconds(1))
        #expect(history.points.count == 1)
    }

    @Test("runs start before the first dash part in the graph, and reach one point past the end")
    func edges() {
        var history = PerformanceHistory()
        for i in 0...100 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        let end = UInt64(1_099.5 * 1e9)
        let runs = seconds(history.runs(from: end, to: end))
        #expect(runs.count == 1)
        #expect(runs.first?.first == 35 && runs.first?.last == 100, "1,035 s is a multiple of 15")
    }

    @Test("time without sampling is a gap; a page change is not")
    func gaps() {
        var history = PerformanceHistory()
        for i in 0...3 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        // the sampler restarted for another page
        history.append(snapshot(3.4, interval: 0.15), updateInterval: .seconds(1))
        history.append(snapshot(20, interval: 0.15), updateInterval: .seconds(1))  // the window was closed
        history.append(snapshot(21, interval: 1), updateInterval: .seconds(1))
        #expect(
            seconds(history.runs(from: 1_020 * Self.second, to: 1_021 * Self.second)) == [
                [0, 1, 2, 3, 3.4], [20, 21],
            ])
        #expect(
            seconds(history.runs(from: 1_010 * Self.second, to: 1_010 * Self.second)) == [[0, 1, 2, 3, 3.4]],
            "a run past the edge")
        #expect(seconds(history.runs(from: 1_078 * Self.second, to: 1_078 * Self.second)) == [[3.4], [20, 21]])
    }

    @Test("at Low, a page change just before the next sample is no gap; a closed window is")
    func gapsAtLow() {
        var history = PerformanceHistory()
        for (time, interval) in [(0.0, 4.0), (4, 4), (7.9, 0.15), (11.9, 4), (30, 0.15)] {
            history.append(snapshot(time, interval: interval), updateInterval: .seconds(4))
        }
        #expect(history.points.map(\.continues) == [false, true, true, true, false])
    }

    @Test("a graph keeps its distance after a change to a faster speed, until samples come faster")
    func delay() {
        var history = PerformanceHistory()
        func milliseconds(_ update: Duration) -> UInt64 { history.delayNanos(updateInterval: update) / 1_000_000 }
        #expect(milliseconds(.seconds(1)) == 1_100)
        history.append(snapshot(0, interval: 4), updateInterval: .seconds(4))
        #expect(milliseconds(.milliseconds(500)) == 4_100)
        history.append(snapshot(0.53, interval: 0.53), updateInterval: .milliseconds(500))
        #expect(milliseconds(.milliseconds(500)) == 600, "a timer 30 ms late does not move the graph")
        history.append(snapshot(9_000, interval: 800), updateInterval: .seconds(1))
        #expect(milliseconds(.seconds(1)) == 4_100, "the Mac slept")
    }

    @Test("the scale covers every point still on the delayed graph, and no older ones")
    func visible() {
        var history = PerformanceHistory()
        for i in 0...100 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        func oldest(_ delay: UInt64) -> [Double] { seconds([[history.visible(delayNanos: delay).first!]])[0] }
        #expect(oldest(0) == [40])
        #expect(oldest(1_100_000_000) == [38])
        #expect(oldest(2_000 * Self.second) == [0])
    }

    @Test(
        "throughput scales", arguments: [(0.0, 1e5), (1e5, 1e5), (1.2e5, 2e5), (4.4e6, 5e6), (5.1e6, 1e7), (3e9, 5e9)])
    func scale(peak: Double, top: Double) {
        #expect(abs(PerformanceHistory.scale(peak: peak) - top) < 1)
    }

    // MARK: Figures

    @Test("up time in days, hours, minutes and seconds")
    func uptime() {
        #expect(PerformanceFigures.uptime(seconds: 3 * 86_400 + 7 * 3_600 + 42 * 60 + 9) == "3:07:42:09")
        #expect(PerformanceFigures.uptime(seconds: 59) == "0:00:00:59")
        #expect(PerformanceFigures.uptime(seconds: -5) == "0:00:00:00")
    }

    @Test("figures and summaries; a number that cannot be read is a dash")
    func figures() {
        let gb: UInt64 = 1_073_741_824
        let memory = MemorySample(
            totalBytes: 16 * gb, appBytes: 4 * gb, wiredBytes: 2 * gb, compressedBytes: 2 * gb, cachedBytes: 3 * gb,
            pressure: .normal, swapUsedBytes: 0)
        let system = SystemSample(memory: memory, counts: SystemCounts(processes: 5, threads: 70), bootTime: 100)
        let s = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], system: system, previous: nil)
        #expect(PerformanceFigures.summary(.memory, s) == "8 GB of 16 GB (50%)")
        #expect(PerformanceFigures.summary(.cpu, s) == "—")
        let cpu = PerformanceFigures.figures(.cpu, s, now: 160)
        #expect(cpu.map(\.value) == ["—", "5", "70", "0:00:01:00"])
        #expect(
            PerformanceFigures.figures(.memory, s, now: 0).map(\.value)
                == ["8.00 GB", "4.00 GB", "2.00 GB", "2.00 GB", "3.00 GB", "0 KB"])
        let nothing = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], previous: nil)
        for resource in PerformanceResource.allCases {
            #expect(PerformanceFigures.figures(resource, nothing, now: 0).allSatisfy { $0.value == "—" })
        }
    }

    // MARK: The live system

    @Test("up time and swap equal sysctl's", .tags(.liveSystem))
    func bootAndSwap() throws {
        let sample = SystemSampler().sample()
        // "{ sec = 1766000000, usec = 0 } Thu …"
        let boot = try run("/usr/sbin/sysctl", ["-n", "kern.boottime"]).split(whereSeparator: { " ,=".contains($0) })
        #expect(sample.bootTime == Int(boot[2]))
        // "total = 2048.00M  used = 1024.00M  free = …"
        let swap = try run("/usr/sbin/sysctl", ["-n", "vm.swapusage"]).split(separator: " ").map(String.init)
        let used = try #require(Double(swap[5].dropLast()))
        #expect(abs(Double(try #require(sample.memory?.swapUsedBytes)) / 1_048_576 - used) < 16)
    }

    @Test("process and thread counts agree with top's", .tags(.liveSystem))
    func counts() throws {
        let counts = try #require(SystemSampler().sample().counts)
        // "Processes: 612 total, 3 running, 609 sleeping, 3210 threads"
        let line = try #require(run("/usr/bin/top", ["-l", "1", "-n", "0"]).split(separator: "\n").first)
        let numbers = line.split(whereSeparator: { " ,".contains($0) }).compactMap { Int($0) }
        let processes = try #require(numbers.first)
        let threads = try #require(numbers.last)
        #expect(abs(counts.processes - processes) <= 15, "TaskMan \(counts.processes), top \(processes)")
        #expect(abs(counts.threads - threads) <= max(150, threads / 10), "TaskMan \(counts.threads), top \(threads)")
    }

    @Test("addresses equal ifconfig's, for physical interfaces only", .tags(.liveSystem))
    func addresses() throws {
        let sample = SystemSampler().sample()
        #expect(sample.addresses["lo0"] == nil)
        for (name, ours) in sample.addresses {
            let words = try run("/sbin/ifconfig", [name]).split(separator: "\n").map {
                $0.split(whereSeparator: \.isWhitespace)
            }
            func theirs(_ family: String) -> [String] {
                words.filter { $0.first == Substring(family) }.map { String($0[1].prefix { $0 != "%" }) }
            }
            #expect(ours.ipv4 == theirs("inet"))
            #expect(Set(ours.ipv6) == Set(theirs("inet6")))
        }
        #expect(InterfaceAddresses.read()["lo0"]?.ipv4.contains("127.0.0.1") == true)
    }
}
