// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

/// The Performance tab's numbers (SPEC 4.3) and accuracy budgets A3–A5 (SPEC §6), checked against `top`,
/// `sysctl`, `vm_stat` and `netstat`. GitHub's runners are virtual machines without P/E clusters or physical
/// disks, and too noisy for `top`, so those checks run on real Macs only.
@Suite("System", .serialized)
struct SystemTests {
    // MARK: CPU

    @Test("A4: P and E core counts match hw.perflevel*", .tags(.liveSystem), .disabled(if: onCI, "no P/E clusters"))
    func a4CoreCounts() throws {
        let kinds = try #require(CPU.coreKinds(), "cores could not be labelled")
        let performance = Int(try run("/usr/sbin/sysctl", ["-n", "hw.perflevel0.logicalcpu"]).trimmed)
        let efficiency = Int(try run("/usr/sbin/sysctl", ["-n", "hw.perflevel1.logicalcpu"]).trimmed)
        #expect(kinds.count(where: { $0 == .performance }) == performance)
        #expect(kinds.count(where: { $0 == .efficiency }) == efficiency)
        #expect(SystemSampler().sample().cores.count == kinds.count)
    }

    /// user + sys from each "CPU usage: 14.46% user, 6.31% sys, 79.21% idle" line.
    static func parseTopTotal(_ text: String) -> [Double] {
        text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("CPU usage:") else { return nil }
            let numbers = line.split(whereSeparator: { " %,:".contains($0) }).compactMap { Double($0) }
            return numbers.count == 3 ? numbers[0] + numbers[1] : nil
        }
    }

    @Test("parsing top's CPU usage line")
    func parsing() {
        #expect(Self.parseTopTotal("Load Avg: 1\nCPU usage: 14.46% user, 6.31% sys, 79.21% idle \n") == [20.77])
    }

    // MARK: Memory

    @Test("A5: total memory is exactly hw.memsize", .tags(.liveSystem))
    func a5TotalMemory() throws {
        let memory = try #require(SystemSampler().sample().memory)
        #expect(memory.totalBytes == UInt64(try run("/usr/sbin/sysctl", ["-n", "hw.memsize"]).trimmed))
    }

    /// `vm_stat` prints the same kernel counters, so this checks the page size and which counter feeds each
    /// part. The counters move between the two reads, hence the tolerance; Activity Monitor itself is compared
    /// by eye (docs/checks.md).
    @Test("memory breakdown agrees with vm_stat; pressure with sysctl", .tags(.liveSystem))
    func memoryBreakdown() throws {
        let memory = try #require(SystemSampler().sample().memory)
        let output = try run("/usr/bin/vm_stat", [])
        let pages = Self.parseVMStat(output)
        let pageSize = try #require(pages["page size"])
        func bytes(_ key: String) throws -> UInt64 { try #require(pages[key], "vm_stat has no \"\(key)\"") * pageSize }

        let expected: [(String, UInt64, UInt64)] = [
            ("used", memory.usedBytes, try memory.totalBytes - bytes("Pages free") - bytes("File-backed pages")),
            ("app", memory.appBytes, try bytes("Anonymous pages") - bytes("Pages purgeable")),
            ("wired", memory.wiredBytes, try bytes("Pages wired down")),
            ("compressed", memory.compressedBytes, try bytes("Pages occupied by compressor")),
            ("cached", memory.cachedBytes, try bytes("File-backed pages") + bytes("Pages purgeable")),
        ]
        let tolerance = Double(memory.totalBytes) * 0.02
        for (name, ours, theirs) in expected {
            #expect(abs(Double(ours) - Double(theirs)) <= tolerance, "\(name): TaskMan \(ours), vm_stat \(theirs)")
        }
        #expect(memory.usedBytes >= memory.appBytes + memory.wiredBytes + memory.compressedBytes)

        let level = Int(try run("/usr/sbin/sysctl", ["-n", "kern.memorystatus_vm_pressure_level"]).trimmed)
        #expect(memory.pressure == level.flatMap(MemoryPressure.init(level:)))
    }

    /// "Pages wired down:   109082." → ["Pages wired down": 109082], plus "page size" from the header.
    static func parseVMStat(_ text: String) -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for line in text.split(separator: "\n") {
            if let range = line.range(of: "page size of ") {
                result["page size"] = UInt64(line[range.upperBound...].prefix { $0.isNumber })
            } else if let colon = line.lastIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                result[key] = UInt64(
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces.union(["."])))
            }
        }
        return result
    }

    @Test("parsing vm_stat")
    func vmStatParsing() {
        let text = """
            Mach Virtual Memory Statistics: (page size of 16384 bytes)
            Pages wired down:                             109082.
            "Translation faults":                      229981326.
            """
        #expect(
            Self.parseVMStat(text) == ["page size": 16384, "Pages wired down": 109082, "Translation faults": 229981326])
    }

    // MARK: Disk and network

    /// Writes bypassing the page cache must reach the disk counters.
    @Test("disk writes appear in the disk totals", .tags(.liveSystem), .disabled(if: onCI, "virtual disks"))
    func diskWrites() throws {
        let size = 32 << 20
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("taskman-disk-\(getpid())")
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = DiskReader()
        let before = reader.read()
        #expect(!before.isEmpty)

        let fd = open(url.path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
        try #require(fd >= 0)
        _ = fcntl(fd, F_NOCACHE, 1)
        let chunk = [UInt8](repeating: 0xA5, count: 1 << 20)
        for _ in 0..<(size >> 20) {
            #expect(chunk.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == chunk.count)
        }
        _ = fcntl(fd, F_FULLFSYNC)
        close(fd)

        let after = reader.read()
        let written = after.reduce(0) { sum, entry in
            sum + entry.value.bytesWritten - (before[entry.key]?.bytesWritten ?? entry.value.bytesWritten)
        }
        #expect(written >= UInt64(size), "disk counters grew by \(written) bytes for a \(size)-byte write")
    }

    @Test("network counters: physical interfaces only, and the same numbers as netstat", .tags(.liveSystem))
    func networkInterfaces() throws {
        let physical = NetworkReader().read()
        #expect(!physical.keys.contains { $0 == "lo0" || $0.hasPrefix("utun") || $0.hasPrefix("bridge") })
        #expect(Set(physical.keys) == NetworkReader.driverBackedNames().intersection(physical.keys))

        // Loopback is read, just not counted: sending to it moves its counter.
        let lo0 = if_nametoindex("lo0")
        let lo0Before = try #require(NetworkReader.data(index: lo0)?.counters)
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(9).bigEndian  // discard
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let datagram = [UInt8](repeating: 0, count: 1000)
        for _ in 0..<100 {
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(socket, datagram, datagram.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        let lo0After = try #require(NetworkReader.data(index: lo0)?.counters)
        #expect(lo0After.bytesSent - lo0Before.bytesSent >= 100_000)

        // en0's counters match netstat's, read right after; traffic in between moves them a little.
        guard let ours = physical["en0"] else { return }
        let fields = try run("/usr/sbin/netstat", ["-I", "en0", "-b", "-n"]).split(separator: "\n")
            .first { $0.contains("<Link#") }.map { $0.split(separator: " ") }
        let theirs = try #require(fields, "netstat lists no link row for en0")
        try #require(theirs.count >= 10)
        let received = try #require(UInt64(theirs[6]))
        let sent = try #require(UInt64(theirs[9]))
        #expect(abs(Double(received) - Double(ours.bytesReceived)) <= 1e6 + Double(received) * 0.01)
        #expect(abs(Double(sent) - Double(ours.bytesSent)) <= 1e6 + Double(sent) * 0.01)
    }

    // MARK: Rates

    @Test("rates: ticks wrap, cores weigh equally, devices count while present in both")
    func rates() {
        let then = SystemSample(
            cores: [
                CoreTicks(user: .max - 9, system: 0, idle: 0, nice: 0), CoreTicks(user: 0, system: 0, idle: 0, nice: 0),
            ],
            disks: [
                1: DiskCounters(bytesRead: 100, bytesWritten: 100), 2: DiskCounters(bytesRead: 0, bytesWritten: 0),
            ],
            interfaces: ["en0": NetworkCounters(bytesReceived: 1000, bytesSent: 500)])
        let now = SystemSample(
            cores: [
                CoreTicks(user: 10, system: 0, idle: 20, nice: 0),  // 20 busy ticks across the wrap, 20 idle
                CoreTicks(user: 0, system: 5, idle: 35, nice: 0),
            ],
            disks: [
                1: DiskCounters(bytesRead: 300, bytesWritten: 50),  // write counter went backwards: a reset
                3: DiskCounters(bytesRead: 1 << 30, bytesWritten: 1 << 30),  // just attached: no spike
            ],
            interfaces: ["en0": NetworkCounters(bytesReceived: 3000, bytesSent: 1500)])
        let r = SystemRates(now: now, then: then, intervalNanos: 2_000_000_000)
        #expect(r.corePercents == [50, 12.5])
        #expect(r.totalCPUPercent == 25.0 / 80 * 100)
        #expect(r.diskReadBytesPerSecond == 100)
        #expect(r.diskWriteBytesPerSecond == 0)
        #expect(r.networkReceivedBytesPerSecond == 1000)
        #expect(r.networkSentBytesPerSecond == 500)

        let fewer = SystemRates(now: SystemSample(cores: [now.cores[0]]), then: then, intervalNanos: 1_000_000_000)
        #expect(fewer.corePercents.isEmpty && fewer.totalCPUPercent == nil)
    }

    @Test("the sampler's snapshots carry the system sample and, from the second one, its rates")
    func snapshotCarriesSystem() async {
        let sampler = Sampler()
        let first = await sampler.snapshot()
        #expect(first.systemRates == nil)
        #expect(!first.system.cores.isEmpty && first.system.memory != nil)
        let second = await sampler.snapshot()
        #expect(second.systemRates?.corePercents.count == second.system.cores.count)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
