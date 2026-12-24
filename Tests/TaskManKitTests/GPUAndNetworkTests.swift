// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Metal
import Testing

@testable import TaskManKit

/// One at a time: the live Network tests count all of this process's bytes.
@Suite("GPU and Network columns", .serialized)
struct GPUAndNetworkTests {
    // MARK: GPU

    @Test("GPU time gained by one client, whose queues come and go without a name")
    func gain() {
        #expect(GPUTime.gain(from: [], to: [5, 7]) == 12)
        #expect(GPUTime.gain(from: [36, 66], to: [36, 83]) == 17)
        #expect(GPUTime.gain(from: [36, 66], to: [83]) == 17, "the first queue ended")
        #expect(GPUTime.gain(from: [36, 66], to: [40, 5, 66]) == 9, "a new one")
        #expect(GPUTime.gain(from: [36, 66], to: []) == 0)
        #expect(GPUTime.gain(from: [50], to: [3]) == 3, "another queue in its place")
    }

    @Test("a pass that was cut short forgets no client, and counts nothing twice")
    func cutShort() {
        let reader = GPUTime(accelerators: [])
        #expect(reader.update(with: nil, alive: [1, 2]) == nil, "nothing read yet")
        #expect(
            reader.update(with: [7: .init(pid: 1, queues: [100]), 8: .init(pid: 2, queues: [50])], alive: [1, 2])
                == [1: 100, 2: 50])
        #expect(reader.update(with: nil, alive: [1, 2]) == [1: 100, 2: 50])
        #expect(
            reader.update(with: [7: .init(pid: 1, queues: [130]), 8: .init(pid: 2, queues: [50])], alive: [1, 2])
                == [1: 130, 2: 50])
        #expect(reader.update(with: [7: .init(pid: 1, queues: [130])], alive: [1]) == [1: 130])
    }

    @Test("a GPU that reports nobody's use gives no values, not zeros")
    func notReported() {
        let reader = GPUTime(accelerators: [])
        #expect(reader.update(with: [7: .init(pid: 1, queues: nil)], alive: [1]) == nil)
        #expect(reader.update(with: [7: .init(pid: 1, queues: [])], alive: [1]) == [1: 0], "reported, and not used yet")
    }

    @Test("a GPU client is idle while its process has not run since three readings that found nothing new")
    func idle() {
        #expect(GPUTime.Client(pid: 1, queues: [5], cpuNanos: 100, quietReadings: 3).isIdle(cpuNanos: 100))
        #expect(!GPUTime.Client(pid: 1, queues: [5], cpuNanos: 100, quietReadings: 3).isIdle(cpuNanos: 101), "it ran")
        #expect(
            !GPUTime.Client(pid: 1, queues: [5], cpuNanos: 100, quietReadings: 2).isIdle(cpuNanos: 100),
            "the GPU may still be at its work")
        #expect(!GPUTime.Client(pid: 1, queues: [5], quietReadings: 3).isIdle(cpuNanos: nil), "another user's")
    }

    @Test("the pid in a GPU client's creator")
    func creator() {
        #expect(GPUTime.pid(fromCreator: "pid 423, WindowServer") == 423)
        #expect(GPUTime.pid(fromCreator: "pid 9, a, pid 10") == 9)
        #expect(GPUTime.pid(fromCreator: "WindowServer") == nil)
        #expect(GPUTime.pid(fromCreator: "pid , x") == nil)
    }

    /// Virtual machines, such as CI's, have a GPU that does not report its use.
    static let hasGPU = MTLCreateSystemDefaultDevice()?.name.hasPrefix("Apple M") == true

    @Test("this process's own GPU work is counted", .tags(.liveSystem), .enabled(if: hasGPU))
    func liveGPU() throws {
        let sampler = ProcessSampler()
        func mine() throws -> UInt64 {
            try #require(sampler.sample(details: .gpu).first { $0.pid == getpid() }?.gpuNanos)
        }
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let buffer = try #require(device.makeBuffer(length: 64 << 20, options: .storageModePrivate))
        let before = try mine()
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            for _ in 0..<5 {
                let commands = try #require(queue.makeCommandBuffer())
                let fill = try #require(commands.makeBlitCommandEncoder())
                for value in 0..<20 { fill.fill(buffer: buffer, range: 0..<buffer.length, value: UInt8(value)) }
                fill.endEncoding()
                commands.commit()
                commands.waitUntilCompleted()
            }
        }
        let used = Duration.nanoseconds(Int64(try mine() - before))
        #expect(used > .zero)
        #expect(used <= elapsed, "\(used) of GPU time in \(elapsed)")
    }

    // MARK: Network

    @Test("a connection's first counts name no process: they wait for its description")
    func lateProcess() throws {
        func facts(pid: Int, received: Int? = nil, sent: Int? = nil) -> CFDictionary {
            var facts: [String: Any] = ["processID": pid, "interface": 1]
            facts["rxBytes"] = received
            facts["txBytes"] = sent
            return facts as CFDictionary
        }
        let new = ConnectionBytes.Connection()
        #expect(new.take(facts(pid: 0, received: 100, sent: 20), hasStarted: true) == nil)
        #expect(new.take(facts(pid: 0, received: 300, sent: 20), hasStarted: true) == nil)
        let first = try #require(new.take(facts(pid: 7), hasStarted: true))
        #expect(first == (7, 320))
        let next = try #require(new.take(facts(pid: 7, received: 300, sent: 30), hasStarted: true))
        #expect(next == (7, 10))
        let old = ConnectionBytes.Connection()
        let start = try #require(old.take(facts(pid: 7, received: 5_000, sent: 5_000), hasStarted: false))
        #expect(start == (7, 0), "from before counting began")
        let end = try #require(old.take(facts(pid: 7, received: 5_001, sent: 5_000), hasStarted: true))
        #expect(end == (7, 1))
    }

    @Test("a connection's bytes wait until its network is known, and count only over one")
    func lateNetwork() throws {
        func facts(_ bytes: Int, _ more: [String: Int] = [:]) -> CFDictionary {
            ["processID": 7, "interface": 0, "rxBytes": bytes, "txBytes": 0].merging(more) { $1 } as CFDictionary
        }
        let late = ConnectionBytes.Connection()
        #expect(late.take(facts(9), hasStarted: true) == nil, "within this Mac, if it closes now")
        #expect(try #require(late.take(facts(20, ["interface": 5]), hasStarted: true)) == (7, 20), "a VPN's, say")
        #expect(try #require(late.take(facts(21), hasStarted: true)) == (7, 1), "closed, it has none any more")
        let short = ConnectionBytes.Connection()
        #expect(try #require(short.take(facts(9, ["rxWiFiBytes": 9]), hasStarted: true)) == (7, 9))
        let local = ConnectionBytes.Connection()
        #expect(local.take(facts(9, ["interface": 1, "ifLoopback": 1]), hasStarted: true) == nil)
        #expect(local.take(facts(12), hasStarted: true) == nil)
        let all = ConnectionBytes.Connection(countsLocal: true)
        #expect(try #require(all.take(facts(9), hasStarted: true)) == (7, 9))
    }

    /// Sends `count` bytes to this process over a new connection on this Mac, and closes it.
    static func transfer(_ count: Int, to address: sockaddr_in, listener: Int32) throws {
        var address = address
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(connected == 0)
        let server = accept(listener, nil, nil)
        defer { close(server) }
        // Small enough for the socket's buffer, so one thread can do both ends.
        let sent = [UInt8](repeating: 1, count: count)
        try #require(send(client, sent, count, 0) == count)
        var received = [UInt8](repeating: 0, count: count)
        try #require(recv(server, &received, count, MSG_WAITALL) == count)
    }

    static func listen() throws -> (socket: Int32, address: sockaddr_in) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && Darwin.listen(listener, 16) == 0
                    && getsockname(listener, $0, &size) == 0
            }
        }
        try #require(ready)
        return (listener, address)
    }

    @Test(
        "every byte is counted, also of connections that open and close between two passes; those within this Mac are left out",
        .tags(.liveSystem), .enabled(if: PrivateAPI.NetworkStatistics.isAllowed))
    func liveNetwork() async throws {
        let all = try #require(ConnectionBytes(countsLocal: true))
        let remote = try #require(ConnectionBytes())
        let me: Set = [getpid()]
        func read(_ bytes: ConnectionBytes) -> UInt64 {
            bytes.ask()
            return bytes.read(alive: me)[getpid()] ?? 0
        }
        let (listener, address) = try Self.listen()
        defer { close(listener) }
        try Self.transfer(1_000, to: address, listener: listener)
        // The first answer says where counting starts.
        let before = (read(all), read(remote))
        for _ in 0..<20 { try Self.transfer(10_000, to: address, listener: listener) }
        // The last counts of a closed connection come by themselves.
        var counted: UInt64 = 0
        for _ in 0..<50 where counted < 400_000 {
            try await Task.sleep(for: .milliseconds(20))
            counted = read(all) - before.0
        }
        #expect(counted == 400_000, "20 times 10,000 bytes, sent and received")
        #expect(read(remote) == before.1)
        #expect(all.read(alive: []).isEmpty, "a process that has exited is forgotten")
    }

    @Test(
        "the first bytes of a connection that was open and silent when counting began are counted", .tags(.liveSystem),
        .enabled(if: PrivateAPI.NetworkStatistics.isAllowed))
    func silentAtFirst() async throws {
        var address = try Self.listen()
        defer { close(address.socket) }
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        let connected = withUnsafePointer(to: &address.address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(connected == 0)
        let bytes = try #require(ConnectionBytes(countsLocal: true))
        func read() -> UInt64 {
            bytes.ask()
            return bytes.read(alive: [getpid()])[getpid()] ?? 0
        }
        let count = 3_000_000
        let before = read()
        fcntl(client, F_SETFL, O_NONBLOCK)
        let server = accept(address.socket, nil, nil)
        defer { close(server) }
        fcntl(server, F_SETFL, O_NONBLOCK)
        var (sent, received) = (0, 0)
        var buffer = [UInt8](repeating: 1, count: 65_536)
        while received < count {
            if sent < count { sent += max(0, send(client, buffer, min(buffer.count, count - sent), 0)) }
            received += max(0, recv(server, &buffer, buffer.count, 0))
        }
        var counted: UInt64 = 0
        for _ in 0..<50 where counted < 2 * UInt64(count) {
            try await Task.sleep(for: .milliseconds(20))
            counted = read() - before
        }
        #expect(counted == 2 * UInt64(count), "sent and received")
    }

    // MARK: Snapshots

    static func snapshots(_ changes: [(pid: pid_t, gpu: UInt64?, network: UInt64?, start: UInt64)]) -> Snapshot {
        func samples(_ isSecond: Bool) -> [ProcessSample] {
            changes.map { change in
                var p = SnapshotTests.process(change.pid, start: isSecond ? change.start : 1)
                p.gpuNanos = change.gpu.map { isSecond ? 1_000 + $0 : 1_000 }
                p.networkBytes = change.network.map { isSecond ? 500 + $0 : 500 }
                return p
            }
        }
        let first = Snapshot(timeNanos: 1_000_000_000, processes: samples(false), coalitionUsage: [:], previous: nil)
        #expect(first.processes.allSatisfy { $0.gpu == .notRead && $0.network == .notRead } && first.gpuPercent == nil)
        return Snapshot(timeNanos: 3_000_000_000, processes: samples(true), coalitionUsage: [:], previous: first)
    }

    @Test("GPU % and network rates come from the difference over the measured interval")
    func rates() {
        let s = Self.snapshots([
            (10, 500_000_000, 3_000_000, 1), (11, 9_000_000_000, 0, 1), (12, nil, nil, 1), (13, 1_000, 1_000, 2),
        ])
        #expect(s.processes[0].gpu == .value(25) && s.processes[0].network == .value(1_500_000))
        #expect(s.processes[1].gpu == .value(100), "work that began before the interval")
        #expect(s.processes[2].gpu == .notRead && s.processes[2].network == .notRead)
        #expect(s.processes[3].gpu == .notRead && s.processes[3].network == .notRead, "a reused pid")
        #expect(s.gpuPercent == 100)
        #expect(Self.snapshots([(10, nil, 5, 1)]).gpuPercent == nil)
    }

    @Test("a group adds up what is known of its members")
    func groups() throws {
        #expect(OptionalLoad.value(1) + .unavailable == .value(1))
        #expect(OptionalLoad.notRead + .unavailable == .unavailable)
        var processes = GroupListTests.pairs.map(\.1)
        for i in processes.indices {
            let isOwn = processes[i].uid == GroupListTests.me
            processes[i].gpu = .value(processes[i].pid == 501 ? 30 : 2)
            processes[i].network = isOwn ? .value(125_000) : .unavailable
        }
        let snapshot = Snapshot(timeNanos: 1, processes: processes, coalitionUsage: [:], previous: nil)
        let values = GroupListTests.listing(snapshot).groupValues
        // Ghostty: itself, zsh and root's login.
        let terminal = try #require(values[300])
        #expect(terminal.gpu == .value(6) && terminal.network == .value(250_000))
        let root = try #require(values[501])
        #expect(root.gpu == .value(30) && root.network == .unavailable)

        var format = GroupFormat(cores: 10, totalMemoryBytes: nil, totalDiskBytesPerSecond: nil)
        #expect(format.text(.gpu, of: terminal) == "6.0%" && format.text(.network, of: terminal) == "2.0 Mbps")
        #expect(format.text(.gpu, of: root) == "30.0%" && format.text(.network, of: root) == "—")
        #expect(format.share(.gpu, of: root) == 0.3 && format.share(.network, of: root) == nil)
        #expect(format.share(.network, of: terminal) == 0.2, "of 10 Mbps, on a quiet network")
        format.totalNetworkBytesPerSecond = 2_500_000
        #expect(format.share(.network, of: terminal) == 0.1)
        let byGPU = GroupListTests.listing(snapshot, sort: GroupSort(column: .gpu, ascending: false))
        #expect(byGPU.rows.last { $0.id == .group(501) } != nil)
        let system = byGPU.rows.drop { $0.id != .section(.macOS) }.dropFirst().first
        #expect(system?.id == .group(501))
    }

    @Test("headers and the Details page's cells")
    func text() {
        let rates = SystemRates(
            now: SystemSample(interfaces: ["en0": NetworkCounters(bytesReceived: 1_000_000, bytesSent: 250_000)]),
            then: SystemSample(interfaces: ["en0": NetworkCounters(bytesReceived: 0, bytesSent: 0)]),
            intervalNanos: 1_000_000_000)
        #expect(GroupFormat.headerTotal(.network, system: SystemSample(), rates: rates) == "10.0 Mbps")
        #expect(GroupFormat.headerTotal(.gpu, system: SystemSample(), rates: rates, gpuPercent: 56.4) == "56%")
        #expect(GroupFormat.headerTotal(.gpu, system: SystemSample(), rates: rates) == nil)
        var root = SnapshotTests.process(400, uid: 88, readable: false)
        func cell(_ column: ProcessColumn) -> String {
            ProcessFormat.text(column, of: root, userName: { _ in "" }, cores: 1)
        }
        #expect(cell(.gpu) == "" && cell(.network) == "—")
        root.gpu = .value(54.26)
        #expect(cell(.gpu) == "54.3", "WindowServer's is known too")
        root.gpu = .unavailable
        #expect(cell(.gpu) == "—")
        #expect(ProcessListing.number(.network)!(root) == 0)
        #expect(ProcessListing.number(.gpu)!(root) == -1)
    }
}
