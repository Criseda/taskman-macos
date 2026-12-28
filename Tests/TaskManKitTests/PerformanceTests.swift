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

    @Test("runs start before the first dash part on the graph")
    func edges() {
        var history = PerformanceHistory()
        #expect(history.runs().isEmpty)
        for i in 0...100 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        let runs = seconds(history.runs())
        #expect(runs.count == 1)
        #expect(runs.first?.first == 35 && runs.first?.last == 100, "1,035 s is a multiple of 15")
    }

    @Test("time without sampling is a gap; a page change is not")
    func gaps() {
        var history = PerformanceHistory()
        for i in 0...3 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        // the sampler restarted for another page
        history.append(snapshot(3.4, interval: 0.15), updateInterval: .seconds(1))
        #expect(seconds(history.runs()) == [[0, 1, 2, 3, 3.4]])
        history.append(snapshot(20, interval: 0.15), updateInterval: .seconds(1))  // the window was closed
        history.append(snapshot(21, interval: 1), updateInterval: .seconds(1))
        #expect(seconds(history.runs()) == [[0, 1, 2, 3, 3.4], [20, 21]])
        history.append(snapshot(78, interval: 1), updateInterval: .seconds(1))
        #expect(seconds(history.runs()) == [[3.4], [20, 21], [78]])
    }

    @Test("at Low, a page change just before the next sample is no gap; a closed window is")
    func gapsAtLow() {
        var history = PerformanceHistory()
        for (time, interval) in [(0.0, 4.0), (4, 4), (7.9, 0.15), (11.9, 4), (30, 0.15)] {
            history.append(snapshot(time, interval: interval), updateInterval: .seconds(4))
        }
        #expect(history.points.map(\.continues) == [false, true, true, true, false])
    }

    @Test("the scale covers every point on the graph, and no older ones")
    func visible() {
        var history = PerformanceHistory()
        for i in 0...100 { history.append(snapshot(Double(i), interval: 1), updateInterval: .seconds(1)) }
        #expect(seconds([Array(history.visible)])[0].first == 40)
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
            totalBytes: 16 * gb, usedBytes: 9 * gb, appBytes: 4 * gb, wiredBytes: 2 * gb, compressedBytes: 2 * gb,
            cachedBytes: 3 * gb, pressure: .normal, swapUsedBytes: 0)
        let system = SystemSample(memory: memory, counts: SystemCounts(processes: 5, threads: 70), bootTime: 100)
        let s = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], system: system, previous: nil)
        #expect(PerformanceFigures.summary(.memory, s) == ["9 GB of 16 GB", "56%"])
        #expect(PerformanceFigures.summary(.cpu, s) == ["—"])
        let cpu = PerformanceFigures.figures(.cpu, s, now: 160)
        #expect(cpu.map(\.value) == ["—", "5", "70", "0:00:01:00"])
        #expect(
            PerformanceFigures.figures(.memory, s, now: 0).map(\.value)
                == ["9.00 GB", "4.00 GB", "2.00 GB", "2.00 GB", "3.00 GB", "0 KB"])
        let nothing = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], previous: nil)
        for resource in [PerformanceResource.cpu, .memory, .disk(1), .network("en0")] {
            #expect(PerformanceFigures.figures(resource, nothing, now: 0).allSatisfy { $0.value == "—" })
        }
    }

    private let ssd = DiskInfo(
        number: 0, model: "APPLE SSD AP0512Z", isSolidState: true, connection: "Apple Fabric", isExternal: false,
        capacityBytes: 500_277_792_768, volumes: ["Macintosh HD"], availableBytes: 115_000_000_000)
    private let stick = DiskInfo(
        number: 4, model: "Ultra", isSolidState: nil, connection: "USB", isExternal: true,
        capacityBytes: 2_000_398_934_016, volumes: ["PHOTOS", "BOOT"], availableBytes: nil)

    @Test("each disk and connected network is listed, in a fixed order")
    func resources() {
        var system = SystemSample(
            interfaces: [
                "en10": NetworkCounters(bytesReceived: 0, bytesSent: 0, linkSpeed: 1_000_000_000),
                "en4": NetworkCounters(bytesReceived: 0, bytesSent: 0),  // no cable
                "en0": NetworkCounters(bytesReceived: 0, bytesSent: 0),
            ], addresses: ["en0": InterfaceAddresses(ipv4: ["192.0.2.1"])], diskInfo: [7: stick, 9: ssd])
        #expect(
            PerformanceResource.all(in: system) == [
                .cpu, .memory, .disk(9), .disk(7), .network("en0"), .network("en10"),
            ])
        system.diskInfo[7] = nil
        #expect(!PerformanceResource.all(in: system).contains(.disk(7)))
        #expect(PerformanceResource.all(in: nil) == [.cpu, .memory])
    }

    @Test("a disk's name, type, size and rates")
    func disk() {
        func sample(_ bytes: UInt64, _ operations: UInt64) -> SystemSample {
            SystemSample(
                disks: [
                    7: DiskCounters(
                        bytesRead: bytes, bytesWritten: 0, operations: operations, operationNanos: operations * 250_000)
                ], diskInfo: [7: stick, 9: ssd])
        }
        let first = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], system: sample(0, 0), previous: nil)
        let s = Snapshot(
            timeNanos: 1 + 2 * Self.second, processes: [], coalitionUsage: [:], system: sample(4_000_000, 100),
            previous: first)
        #expect(s.systemRates?.disks[7]?.readBytesPerSecond == 2_000_000)
        #expect(PerformanceFigures.title(.disk(9), s) == "Disk 0 (Macintosh HD)")
        #expect(PerformanceFigures.title(.disk(9), s, inList: true) == "Disk 0")
        #expect(PerformanceFigures.summary(.disk(7), s)[0] == "PHOTOS · USB drive")
        #expect(
            PerformanceFigures.scaleRate(200_000) == "200 KB/s" && PerformanceFigures.scaleRate(4.5e9) == "4.5 GB/s")
        #expect(PerformanceFigures.hardware(.disk(9), s) == "APPLE SSD AP0512Z")
        let figures = Dictionary(
            uniqueKeysWithValues: PerformanceFigures.figures(.disk(7), s, now: 0).map { ($0.label, $0.value) })
        #expect(figures["Average response time"] == "0.25 ms")
        #expect(figures["Type"] == "USB drive" && figures["Capacity"] == "2 TB" && figures["Available"] == "—")
        #expect(figures["Volumes"] == "PHOTOS, BOOT")
        #expect(PerformanceFigures.diskSize(ssd.capacityBytes) == "500 GB")
    }

    @Test("disk types")
    func diskTypes() {
        func type(_ solid: Bool?, _ connection: String, external: Bool) -> String {
            var disk = ssd
            (disk.isSolidState, disk.connection, disk.isExternal) = (solid, connection, external)
            return disk.type
        }
        #expect(type(true, "Apple Fabric", external: false) == "SSD")
        #expect(type(false, "SATA", external: false) == "Hard drive")
        #expect(type(false, "USB", external: true) == "Hard drive (USB)")
        #expect(type(true, "PCI-Express", external: true) == "SSD (external)")
        #expect(type(nil, "Secure Digital", external: false) == "SD card")
    }

    @Test(
        "link speeds", arguments: [(1_536_000_000, "1.5 Gbps"), (1_000_000_000, "1 Gbps"), (866_700_000, "867 Mbps")])
    func linkSpeed(bits: UInt64, text: String) { #expect(PerformanceFigures.linkSpeed(bits) == text) }

    @Test("the core table, and Copy's text")
    func cores() throws {
        let levels = [
            CoreLevel(
                kind: .performance, cores: 5, l1InstructionBytes: 196_608, l1DataBytes: 131_072, l2Bytes: 16_777_216,
                coresPerL2: 5, maxMegahertz: 4_056),
            CoreLevel(kind: .efficiency, cores: 6, l2Bytes: 4_194_304, coresPerL2: 6),
        ]
        func sample(_ fast: [UInt64]) -> SystemSample {
            SystemSample(
                cpu: CPUInfo(name: "Apple M3 Pro", levels: levels),
                speedTimes: [.performance: fast, .efficiency: [5, 5]],
                speeds: [.performance: [1_000, 4_000], .efficiency: [700, 2_700]])
        }
        let first = Snapshot(timeNanos: 1, processes: [], coalitionUsage: [:], system: sample([0, 0]), previous: nil)
        let s = Snapshot(
            timeNanos: 1 + Self.second, processes: [], coalitionUsage: [:], system: sample([10, 30]), previous: first)
        let table = try #require(PerformanceFigures.cores(s))
        #expect(table.types == ["Performance", "Efficiency"])
        let rows = Dictionary(uniqueKeysWithValues: table.rows.map { ($0.label, $0.values) })
        #expect(rows["Maximum speed"] == ["4.06 GHz", "—"])
        #expect(rows["L1 cache"] == ["1.6 MB", "—"])
        #expect(rows["L2 cache"] == ["16 MB", "4 MB"])
        let twoClusters = CoreLevel(kind: .performance, cores: 8, l2Bytes: 12_582_912, coresPerL2: 4)
        #expect(twoClusters.l2TotalBytes == 25_165_824, "M1 Max")
        let figures = PerformanceFigures.figures(.cpu, s, now: 0)
        #expect(
            figures.map(\.label)
                == ["Utilisation", "P-core speed", "E-core speed", "Processes", "Threads", "Up time"])
        #expect(figures[1].value == "3.25 GHz" && figures[2].value == "Idle")
        let text = PerformanceFigures.text(.cpu, s, now: 0)
        #expect(text.hasPrefix("CPU\nApple M3 Pro\n\nUtilisation\t"))
        #expect(text.contains("\nP-core speed\t3.25 GHz\n") && text.contains("\nL2 cache\t16 MB\t4 MB"))
    }

    @Test("the GPU: listed last if macOS reports it, with its share of drawing, speed and memory")
    func gpu() throws {
        let gb: UInt64 = 1_073_741_824
        let memory = MemorySample(
            totalBytes: 16 * gb, usedBytes: 6 * gb, appBytes: 4 * gb, wiredBytes: 2 * gb, compressedBytes: 0,
            cachedBytes: 0,
            pressure: .normal, swapUsedBytes: 0)
        func sample(_ times: [UInt64]?) -> SystemSample {
            SystemSample(
                memory: memory,
                gpu: GPUSample(
                    name: "Apple M3 Pro", cores: 14, percent: 95, graphicsPercent: 50, memoryBytes: gb,
                    speedTimes: times, speeds: [400, 1_200]))
        }
        func snapshot(_ then: [UInt64]?, _ now: [UInt64]?) -> Snapshot {
            let first = Snapshot(
                timeNanos: 1, processes: [], coalitionUsage: [:], system: sample(then), previous: nil)
            return Snapshot(
                timeNanos: 1 + Self.second, processes: [], coalitionUsage: [:], system: sample(now), previous: first)
        }
        let s = snapshot([0, 0], [10, 30])
        #expect(PerformanceResource.all(in: s.system) == [.cpu, .memory, .gpu])
        #expect(PerformanceFigures.summary(.gpu, s) == ["95%"])
        #expect(
            PerformanceFigures.text(.gpu, s, now: 0) == """
                GPU
                Apple M3 Pro

                Utilisation\t95%
                Graphics\t50%
                Speed\t1.00 GHz
                Memory in use\t1.00 GB

                Cores\t14
                Maximum speed\t1.20 GHz
                Shared memory\t16 GB
                """)
        #expect(PerformanceFigures.figures(.gpu, snapshot([5, 5], [5, 5]), now: 0)[2].value == "Idle")
        #expect(
            PerformanceFigures.figures(.gpu, snapshot(nil, nil), now: 0).map(\.label)
                == ["Utilisation", "Graphics", "Memory in use"], "a speed that cannot be read is left out")
        var history = PerformanceHistory()
        history.append(s, updateInterval: .seconds(1))
        let point = try #require(history.points.last)
        #expect(point.gpuPercent == 95 && point.gpuMemoryPercent == 6.25)
    }

    @Test("the GPU's statistics: none without a total, and drawing never above it")
    func gpuStatistics() {
        #expect(GPUReader.sample(["Renderer Utilization %": 3]) == nil)
        #expect(GPUReader.sample(["Device Utilization %": 40]) == GPUSample(percent: 40))
        #expect(
            GPUReader.sample([
                "Device Utilization %": 40, "Renderer Utilization %": 41, "In use system memory": 700,
            ]) == GPUSample(percent: 40, graphicsPercent: 40, memoryBytes: 700))
    }

    @Test("the GPU's spare speed states are left out; one with time in it gives no speeds")
    func gpuStates() {
        #expect(GPUClockReader.times([4, 5, 0, 0], speeds: 2) == [4, 5])
        #expect(GPUClockReader.times([4, 5, 1, 0], speeds: 2) == nil)
        #expect(GPUClockReader.times([4], speeds: 2) == nil)
        #expect(GPUClockReader.times([], speeds: 0) == nil)
    }

    // MARK: The live system

    @Test("the GPU's speeds match the states macOS counts", .tags(.liveSystem))
    func liveGPU() throws {
        // Virtual machines, as CI's, have neither.
        guard let gpu = GPUReader()?.read(speed: true), !gpu.speeds.isEmpty else { return }
        #expect(gpu.speedTimes?.count == gpu.speeds.count)
        #expect(try #require(gpu.speeds.max()) > 500)
        #expect(try #require(gpu.cores) > 0 && gpu.name?.isEmpty == false)
        #expect(try #require(gpu.memoryBytes) > 0)
    }

    @Test("the startup disk's size and volume equal diskutil's", .tags(.liveSystem))
    func startupDisk() throws {
        let disks = SystemSampler().sample().diskInfo.values
        let startup = try #require(disks.first { $0.volumes.contains(where: { _ in true }) && !$0.isExternal })
        let plist = try run("/usr/sbin/diskutil", ["info", "-plist", "disk\(startup.number)"])
        let info = try #require(
            PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: Any])
        #expect((info["TotalSize"] as? NSNumber)?.uint64Value == startup.capacityBytes)
        #expect((info["SolidState"] as? Bool) == startup.isSolidState)
        let root = try run("/usr/sbin/diskutil", ["info", "-plist", "/"])
        let volume = try #require(
            PropertyListSerialization.propertyList(from: Data(root.utf8), format: nil) as? [String: Any])
        #expect(startup.volumes.contains(try #require(volume["VolumeName"] as? String)))
        let free = try #require((volume["APFSContainerFree"] as? NSNumber)?.doubleValue)
        #expect(abs(Double(try #require(startup.availableBytes)) - free) < 5e9)
    }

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
