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

    @Test("one answer of nettop's: names with commas and full stops, and lines that are none")
    func answer() {
        var answer = NetworkUse.Answer()
        #expect(answer.isEmpty)
        answer.take(Array(",bytes_in,bytes_out,\r\ncom.apple.WebKi.33548,100,2".utf8))
        answer.take(Array("0,\r\nA, B.app.12,5,0,\r\nno pid,5,5,\r\nx.7,-1,5,\r\n".utf8))
        answer.take(Array("x.8,99999999999999999999,5,\r\nx.9,5".utf8))
        #expect(!answer.endsLine)
        var part = answer.finish()
        #expect(part.bytes == [33548: 120, 12: 5] && !part.isRest)
        #expect(answer.isEmpty && !answer.endsLine)
        answer.take(Array("x.8,1,2,\r\n".utf8))
        #expect(answer.endsLine)
        part = answer.finish()
        #expect(part.bytes == [8: 3] && part.isRest, "no titles: more of the answer before")
        answer.take(Array("x.8,1,2,\r\n,bytes_in,bytes_out,\r\nx.9,5,5,\r\n,bytes_in,bytes_out,\r\nx.9,6,6,\r\n".utf8))
        part = answer.finish()
        #expect(part.bytes == [9: 12] && !part.isRest, "two answers read together: the newer one, not their sum")
    }

    @Test("an answer in two parts counts nothing from before, whichever answer it is")
    func splitAnswer() {
        let second: UInt64 = 1_000_000_000
        var rates = NetworkUse.Rates()
        rates.take([1: 5_000], at: 10 * second)
        rates.takeRest([2: 250_000_000])
        #expect(!rates.areKnown, "the first answer has the bytes from before it")
        rates.take([1: 5_100], at: 11 * second)
        #expect(rates.areKnown)
        #expect(rates.read() == [1: 100])
        rates.takeRest([2: 250_000_300])
        #expect(rates.read() == [1: 100], "the rest counts for the next reading")
        rates.take([2: 250_000_400], at: 12 * second)
        #expect(rates.read() == [2: 400])
        rates.takeRest([1: 5_150])
        rates.take([1: 5_150, 2: 250_000_400], at: 13 * second)
        #expect(rates.read() == [1: 50])
    }

    @Test("network rates are over the time between nettop's answers, whenever they are read")
    func networkRates() {
        let second: UInt64 = 1_000_000_000
        var rates = NetworkUse.Rates()
        #expect(rates.read() == nil)
        rates.take([1: 5_000, 2: 700], at: 10 * second)
        #expect(rates.read() == nil, "from before the first answer")
        rates.take([1: 6_000, 2: 700, 3: 40], at: 11 * second)
        #expect(rates.read() == [1: 1_000, 3: 40])
        #expect(rates.read() == [1: 1_000, 3: 40], "no newer answer: neither zero nor blank")
        rates.take([1: 6_000, 2: 1_700], at: 12 * second)
        rates.take([1: 10_000, 2: 1_700], at: 14 * second)
        let two = rates.read()
        #expect(two?[2] == 1_000.0 / 3 && two?[1] == 4_000.0 / 3, "two answers at once")
        rates.restart()
        rates.take([1: 900], at: 15 * second)
        #expect(rates.read() == two, "another nettop counts from its own start")
        rates.take([1: 950], at: 16 * second)
        #expect(rates.read() == [1: 50])
        rates.take([1: 10], at: 17 * second)
        #expect(rates.read() == [:], "another process, given the same pid")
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

    /// The bytes per second of this process, once `isEnough` or after about 6 s.
    static func rate(_ use: NetworkUse, until isEnough: (Double) -> Bool) async throws -> Double {
        var last = 0.0
        for _ in 0..<60 {
            if case .rates(let rates) = use.read() {
                last = rates[getpid()] ?? 0
                if isEnough(last) { return last }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return last
    }

    @Test(
        "nettop counts connections of any length, leaves out those within this Mac, and ends when nobody reads it",
        .tags(.liveSystem), .timeLimit(.minutes(1)))
    func liveNetwork() async throws {
        let all = NetworkUse(countsLocal: true)
        var remote: NetworkUse? = NetworkUse()
        #expect(all.read() == .notYet)
        let (listener, address) = try Self.listen()
        defer { close(listener) }
        for _ in 0..<60 where all.read() == .notYet || remote?.read() == .notYet {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(try await Self.rate(all) { $0 == 0 } == 0)
        for _ in 0..<20 { try Self.transfer(10_000, to: address, listener: listener) }
        // Sent and received, over about a second: they can fall into two answers.
        #expect(try await Self.rate(all) { $0 > 0 } > 1_000)
        guard case .rates(let rates) = remote?.read() else {
            Issue.record("no rates")
            return
        }
        #expect(rates[getpid()] ?? 0 == 0)
        let child = try #require(remote?.child)
        #expect(kill(child, 0) == 0)
        remote = nil
        for _ in 0..<50 where kill(child, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(child, 0) != 0)
    }

    /// A script in place of `nettop`, and its folder, which the test removes.
    static func script(_ text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "taskman-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "nettop")
        try Data("#!/bin/sh\n\(text)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    @Test("a nettop that pauses in the middle of its answers causes no false rates", .timeLimit(.minutes(1)))
    func pausingNettop() async throws {
        let program = try Self.script(
            """
            n=0
            while [ $n -lt 8 ]; do
              printf ',bytes_in,bytes_out,\\na.11,%d,0,\\n' $((250000000 + n * 100))
              /bin/sleep 0.2
              printf 'b.12,%d,0,\\n' $((250000000 + n * 100))
              /bin/sleep 0.2
              n=$((n + 1))
            done
            """)
        defer { try? FileManager.default.removeItem(at: program.deletingLastPathComponent()) }
        let use = NetworkUse(program: program.path)
        var seen = Set<pid_t>()
        var highest = 0.0
        while seen != [11, 12] {
            if case .rates(let rates) = use.read() {
                for (pid, rate) in rates where rate > 0 { seen.insert(pid) }
                highest = max(highest, rates.values.max() ?? 0)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(highest < 100_000, "250 MB from before it started")
    }

    @Test("a nettop that never answers is given up after some attempts, and says so once", .timeLimit(.minutes(1)))
    func brokenNettop() async throws {
        let (known, tell) = AsyncStream.makeStream(of: Void.self)
        let program = try Self.script("echo x >> \"${0%/*}/starts\"")
        let folder = program.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let use = NetworkUse(program: program.path) { tell.yield() }
        #expect(use.read() == .notYet)
        for await _ in known { break }
        #expect(use.read() == .unavailable)
        #expect(try String(contentsOf: folder.appending(path: "starts"), encoding: .utf8) == "x\nx\nx\n")
    }

    @Test(
        "nettop ended before it has answered twice is started again", .tags(.liveSystem), .timeLimit(.minutes(1)))
    func endedNettop() async throws {
        let (known, tell) = AsyncStream.makeStream(of: Void.self)
        let use = NetworkUse { tell.yield() }
        while use.child == nil { try await Task.sleep(for: .milliseconds(5)) }
        let first = try #require(use.child)
        #expect(kill(first, SIGKILL) == 0)
        for await _ in known { break }
        guard case .rates = use.read() else {
            Issue.record("no rates")
            return
        }
        #expect(use.child != first)
    }

    // MARK: Snapshots

    @Test("Network figures that come later are added to a snapshot, and nothing else in it changes")
    func withNetwork() {
        func snapshot(_ time: UInt64, _ networks: [(pid: pid_t, start: UInt64, network: OptionalLoad)]) -> Snapshot {
            let processes = networks.map { pid, start, network in
                var p = SnapshotTests.process(pid, start: start)
                p.gpu = .value(Double(time))
                p.network = network
                return p
            }
            return Snapshot(timeNanos: time, processes: processes, coalitionUsage: [:], previous: nil)
        }
        let held = snapshot(1, [(10, 1, .notRead), (11, 1, .notRead), (12, 1, .notRead)])
        #expect(held.completedNanos == 1)
        let filled = held.withNetwork(of: snapshot(5, [(10, 1, .value(7)), (11, 2, .value(8)), (13, 1, .value(9))]))
        #expect(filled.processes.map(\.network) == [.value(7), .notRead, .notRead], "11 is another process now")
        #expect(filled.processes.allSatisfy { $0.gpu == .value(1) })
        #expect(filled.timeNanos == 1 && filled.completedNanos == 5)
        #expect(held.withNetwork(of: snapshot(5, [(10, 1, .notRead)])).completedNanos == 1)
    }

    static func snapshots(_ changes: [(pid: pid_t, gpu: UInt64?, start: UInt64)]) -> Snapshot {
        func samples(_ isSecond: Bool) -> [ProcessSample] {
            changes.map { change in
                var p = SnapshotTests.process(change.pid, start: isSecond ? change.start : 1)
                p.gpuNanos = change.gpu.map { isSecond ? 1_000 + $0 : 1_000 }
                return p
            }
        }
        let first = Snapshot(timeNanos: 1_000_000_000, processes: samples(false), coalitionUsage: [:], previous: nil)
        #expect(first.processes.allSatisfy { $0.gpu == .notRead } && first.gpuPercent == nil)
        return Snapshot(timeNanos: 3_000_000_000, processes: samples(true), coalitionUsage: [:], previous: first)
    }

    @Test("GPU % comes from the difference over the measured interval")
    func rates() {
        let s = Self.snapshots([
            (10, 500_000_000, 1), (11, 9_000_000_000, 1), (12, nil, 1), (13, 1_000, 2),
        ])
        #expect(s.processes[0].gpu == .value(25))
        #expect(s.processes[1].gpu == .value(100), "work that began before the interval")
        #expect(s.processes[2].gpu == .notRead)
        #expect(s.processes[3].gpu == .notRead, "a reused pid")
        #expect(s.gpuPercent == 100)
        #expect(Self.snapshots([(10, nil, 1)]).gpuPercent == nil)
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
        #expect(cell(.gpu) == "" && cell(.network) == "" && cell(.cpu) == "—")
        root.network = .value(125_000)
        #expect(cell(.network) == "1.0 Mbps", "every user's is known")
        root.network = .unavailable
        #expect(cell(.network) == "—")
        root.gpu = .value(54.26)
        #expect(cell(.gpu) == "54.3", "WindowServer's is known too")
        root.gpu = .unavailable
        #expect(cell(.gpu) == "—")
        #expect(ProcessListing.number(.network)!(root) == -1)
        #expect(ProcessListing.number(.gpu)!(root) == -1)
    }
}
