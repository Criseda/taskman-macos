// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Synchronization

/// The Network columns (SPEC 4.9): how fast each process sends and receives, from Apple's `nettop`.
///
/// macOS shows the connections of its own networking code, which Safari and most of Apple's apps use, only to programs with
/// an entitlement that Apple keeps for itself. `nettop` has it, and tells of every user's processes. Its totals include
/// connections that have closed. It runs from `init` until `stop`, and answers once a second at most: the rates are over the
/// time between its answers, not between two passes.
final class NetworkUse: Sendable {
    /// The rates so far. One answer has the bytes of every process since `nettop` started.
    struct Rates {
        private var bytes: [pid_t: UInt64] = [:]
        private var time: UInt64?
        /// Since the last `read`.
        private var gained: [pid_t: UInt64] = [:]
        private var nanos: UInt64 = 0
        private var rates: [pid_t: Double]?

        mutating func take(_ answer: [pid_t: UInt64], at now: UInt64) {
            // The first answer has what connections carried before it.
            if let time, now > time {
                nanos += now - time
                for (pid, new) in answer {
                    let old = bytes[pid] ?? 0
                    if new > old { gained[pid, default: 0] += new - old }
                }
            }
            bytes = answer
            time = now
        }

        /// Another `nettop` starts, whose totals begin again.
        mutating func restart() { time = nil }

        /// Bytes per second since the last call; the same as then without a newer answer. Nil until there are two answers.
        mutating func read() -> [pid_t: Double]? {
            if nanos > 0 {
                let seconds = Double(nanos) / 1e9
                rates = gained.mapValues { Double($0) / seconds }
                gained.removeAll(keepingCapacity: true)
                nanos = 0
            }
            return rates
        }
    }

    enum Reading: Equatable {
        /// `nettop` has not answered twice yet.
        case notYet
        /// Bytes per second by pid; processes without connections are left out.
        case rates([pid_t: Double])
        /// `nettop` cannot be used.
        case unavailable
    }

    private struct State {
        var rates = Rates()
        /// Nil while none runs. Set and reaped under the lock, so that `stop` never signals another process's pid.
        var child: pid_t?
        var isStopped = false
        var hasFailed = false
    }
    private final class Shared: Sendable { let state = Mutex(State()) }
    private let shared = Shared()

    /// If TaskMan crashes, `nettop` goes on until it has given this many answers, about a minute. Then another one starts.
    private static let answers = 60
    /// How long a running `nettop` may take for an answer.
    private static let patience: Int32 = 5_000
    /// The one that runs, for `atexit`.
    private static let current = Mutex<Shared?>(nil)
    private static let stopsAtExit: Void = {
        atexit { NetworkUse.current.withLock { $0 }.map(NetworkUse.stop) }
    }()

    /// - countsLocal: also connections between programs on this Mac, which never reach the network.
    init(countsLocal: Bool = false) {
        _ = Self.stopsAtExit
        let shared = shared
        Self.current.withLock { $0 = shared }
        let thread = Thread { Self.run(shared, countsLocal: countsLocal) }
        thread.name = "nettop"
        thread.qualityOfService = .utility
        thread.stackSize = 128 << 10
        thread.start()
    }

    deinit { Self.stop(shared) }

    func read() -> Reading {
        shared.state.withLock {
            if $0.hasFailed { return .unavailable }
            return $0.rates.read().map(Reading.rates) ?? .notYet
        }
    }

    /// The pid of `nettop`, for tests.
    var child: pid_t? { shared.state.withLock { $0.child } }

    private static func stop(_ shared: Shared) {
        shared.state.withLock {
            $0.isStopped = true
            if let child = $0.child { kill(child, SIGKILL) }
        }
    }

    // MARK: Running nettop

    private static func run(_ shared: Shared, countsLocal: Bool) {
        while true {
            let hasTunnel = hasTunnel()
            let output = shared.state.withLock { state -> Int32? in
                guard !state.isStopped, let started = start(countsLocal: countsLocal, hasTunnel: hasTunnel) else {
                    return nil
                }
                state.child = started.pid
                state.rates.restart()
                return started.output
            }
            let isUsable = output.map { follow($0, shared, hasTunnel: hasTunnel) } ?? false
            let ends = shared.state.withLock { state in
                if let child = state.child {
                    kill(child, SIGKILL)
                    waitpid(child, nil, 0)
                    state.child = nil
                }
                // One that ended early may have been ended by the user; without two answers there is no point in another.
                if !isUsable, !state.isStopped { state.hasFailed = true }
                return state.isStopped || state.hasFailed
            }
            if let output { close(output) }
            if ends { return }
        }
    }

    /// Reads answers until `nettop` ends or a VPN comes or goes. False when `nettop` did not answer as it should.
    private static func follow(_ output: Int32, _ shared: Shared, hasTunnel: Bool) -> Bool {
        var answer = Answer()
        var time: UInt64 = 0
        var count = 0
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            var event = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
            // `nettop` writes an answer in one go: silence is its end.
            let ready = poll(&event, 1, answer.isEmpty ? patience : 50)
            if ready < 0, errno == EINTR { continue }
            if ready == 0 {
                if answer.isEmpty { return count > 1 }
                let bytes = answer.finish()
                count += 1
                shared.state.withLock { $0.rates.take(bytes, at: time) }
                if Self.hasTunnel() != hasTunnel { return true }
                continue
            }
            if answer.isEmpty { time = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
            // It writes line by line: a moment's wait makes this one read for many lines.
            usleep(5_000)
            let n = Darwin.read(output, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return count > 1 }
            answer.take(buffer[..<n])
        }
    }

    /// Whether a VPN is on: a tunnel with an address of its own. macOS always has some without one.
    static func hasTunnel() -> Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0?.pointee.ifa_next }).contains { interface in
            let up = IFF_UP | IFF_POINTOPOINT
            guard let interface = interface?.pointee, let address = interface.ifa_addr,
                Int32(bitPattern: interface.ifa_flags) & up == up
            else { return false }
            switch Int32(address.pointee.sa_family) {
            case AF_INET: return true
            case AF_INET6:
                // Every interface gives itself a link-local one, fe80::.
                return address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { !($0[0] == 0xfe && $0[1] & 0xc0 == 0x80) }
                }
            default: return false
            }
        }
    }

    /// Starts `nettop`. Its output is a terminal of ours: into a pipe, it writes only once it has several answers together.
    private static func start(countsLocal: Bool, hasTunnel: Bool) -> (pid: pid_t, output: Int32)? {
        let terminal = posix_openpt(O_RDWR | O_NOCTTY)
        guard terminal >= 0 else { return nil }
        // At the end of its input `nettop` spins on a whole core: it holds both ends of an input that stays silent, which
        // does not end with TaskMan either.
        var input: [Int32] = [-1, -1]
        guard fcntl(terminal, F_SETFD, FD_CLOEXEC) == 0, grantpt(terminal) == 0, unlockpt(terminal) == 0,
            let name = ptsname(terminal), pipe(&input) == 0
        else {
            close(terminal)
            return nil
        }
        defer { input.forEach { close($0) } }
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        // A copy above the numbers used here, in case one of the pipe's own is among them.
        let silent = input.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
        defer { silent.forEach { close($0) } }
        posix_spawn_file_actions_adddup2(&files, silent[0], 0)
        posix_spawn_file_actions_addopen(&files, 1, name, O_WRONLY | O_NOCTTY, 0)
        posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&files, silent[1], 3)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the four above, and a session of its own.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT) | Int16(POSIX_SPAWN_SETSID))
        // A connection through a VPN is of the kind "undefined". So are some 60 that carry nothing, and each connection
        // costs `nettop` time: without a VPN they are left out.
        let kinds = countsLocal ? [] : ["-t", "external"] + (hasTunnel ? ["-t", "undefined"] : [])
        let arguments = ["nettop", "-P", "-n", "-x", "-s", "1", "-L", "\(answers)", "-J", "bytes_in,bytes_out"] + kinds
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/usr/bin/nettop", &files, &attributes, &argv, &environment) == 0 else {
            close(terminal)
            return nil
        }
        return (pid, terminal)
    }

    /// One answer's text, as it comes: a line of titles, then `name.pid,received,sent,` for each process.
    struct Answer {
        private var text: [UInt8] = []

        var isEmpty: Bool { text.isEmpty }
        mutating func take(_ bytes: some Sequence<UInt8>) { text.append(contentsOf: bytes) }

        /// The bytes sent and received by pid, and an empty answer for the next one.
        mutating func finish() -> [pid_t: UInt64] {
            defer { text.removeAll(keepingCapacity: true) }
            var result: [pid_t: UInt64] = [:]
            for line in text.split(separator: UInt8(ascii: "\n")) {
                // From the end: a name can hold commas and full stops.
                let fields = line.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false).suffix(4)
                guard fields.count == 4, let label = fields.first, let dot = label.lastIndex(of: UInt8(ascii: ".")),
                    let pid = Self.number(label[(dot + 1)...]).flatMap(pid_t.init(exactly:)),
                    let received = Self.number(fields[fields.startIndex + 1]),
                    let sent = Self.number(fields[fields.startIndex + 2])
                else { continue }
                result[pid, default: 0] += received &+ sent
            }
            return result
        }

        private static func number(_ digits: ArraySlice<UInt8>) -> UInt64? {
            guard !digits.isEmpty, digits.count < 20 else { return nil }
            var value: UInt64 = 0
            for digit in digits {
                guard digit >= 48, digit <= 57 else { return nil }
                value = value &* 10 &+ UInt64(digit - 48)
            }
            return value
        }
    }
}
