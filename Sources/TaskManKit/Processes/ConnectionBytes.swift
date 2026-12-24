// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Synchronization

/// The Network columns (SPEC 4.9): the bytes each of the current user's processes has sent and received, from the framework
/// behind `nettop` (`PrivateAPI.NetworkStatistics`).
///
/// macOS tells of each connection that opens, of its bytes when asked, and once more when it closes, so that the short ones
/// between two passes count too. That costs time for each connection also while nobody asks: `ProcessSampler` keeps one
/// only while a column shows it.
final class ConnectionBytes: Sendable {
    /// What the callbacks, on `queue`, and the sampler share.
    private struct Totals {
        var bytes: [pid_t: UInt64] = [:]
        /// Set by the first answer. What a connection had carried by then is from before.
        var hasStarted = false
    }
    /// One connection's counts so far. Only used on `queue`.
    final class Connection {
        private var bytes: UInt64?
        /// Counted, but not yet known for which process or over which network.
        private var waiting: UInt64 = 0
        private var isLoopback = false
        private var hasNetwork = false
        private let countsLocal: Bool

        init(countsLocal: Bool = false) { self.countsLocal = countsLocal }

        /// Takes a count or a description of the connection. Returns the bytes to add, and to which process. The first
        /// counts of a new connection name process 0: their bytes wait until a description has the pid. They also wait
        /// for an interface, or bytes by kind of network. One within this Mac that closes at once never has either, and
        /// is left out; over a network, no connection opens and closes that fast.
        /// - hasStarted: the first answer had the counts of every connection that had carried anything, so that a first
        ///   count is news as well.
        func take(_ facts: CFDictionary, hasStarted: Bool) -> (pid: pid_t, bytes: UInt64)? {
            // Known once it is connected, and no longer when it has closed.
            if ConnectionBytes.number(API.loopbackKey, in: facts) ?? 0 != 0 { isLoopback = true }
            if !hasNetwork {
                hasNetwork = ([API.interfaceKey] + API.networkKeys).contains {
                    ConnectionBytes.number($0, in: facts) ?? 0 != 0
                }
            }
            if let received = ConnectionBytes.number(API.receivedKey, in: facts),
                let sent = ConnectionBytes.number(API.sentKey, in: facts)
            {
                let now = UInt64(max(0, received)) + UInt64(max(0, sent))
                let before = bytes ?? (hasStarted ? 0 : now)
                bytes = max(now, before)
                if now > before { waiting += now - before }
            }
            guard countsLocal || (hasNetwork && !isLoopback),
                let pid = ConnectionBytes.number(API.pidKey, in: facts).flatMap(pid_t.init(exactly:)), pid > 0
            else { return nil }
            defer { waiting = 0 }
            return (pid, waiting)
        }
    }
    private final class Shared: Sendable {
        let totals = Mutex(Totals())
        /// Signalled when the open question is answered; nil when there is none.
        let question = Mutex<DispatchSemaphore?>(nil)
    }

    private typealias API = PrivateAPI.NetworkStatistics
    private let functions: API.Functions
    nonisolated(unsafe) private let manager: API.Manager
    private let queue = DispatchQueue(label: "io.github.criseda.taskman.network", qos: .userInitiated)
    private let shared = Shared()

    /// Nil when macOS does not let this program see any connection.
    /// - countsLocal: also connections between programs on this Mac, which never reach the network.
    init?(countsLocal: Bool = false) {
        guard API.isAllowed, let functions = API.functions() else { return nil }
        let shared = shared
        let manager = functions.create(kCFAllocatorDefault, queue) { source, _ in
            guard let source else { return }
            let connection = Connection(countsLocal: countsLocal)
            let take: (CFDictionary?) -> Void = { facts in
                let hasStarted = shared.totals.withLock { $0.hasStarted }
                guard let facts, let (pid, bytes) = connection.take(facts, hasStarted: hasStarted) else { return }
                guard bytes > 0 else { return }
                shared.totals.withLock { $0.bytes[pid, default: 0] += bytes }
            }
            functions.setCountsBlock(source, take)
            functions.setDescriptionBlock(source, take)
            functions.queryDescription(source)
        }
        guard let manager else { return nil }
        self.functions = functions
        self.manager = manager
        nonisolated(unsafe) let new = manager
        queue.sync {
            functions.addAllTCP(new, API.withoutSilent, 0)
            functions.addAllUDP(new, API.withoutSilent, 0)
        }
    }

    deinit {
        nonisolated(unsafe) let old = manager
        let functions = functions
        queue.async { functions.destroy(old) }
    }

    fileprivate static func number(_ key: CFString, in counts: CFDictionary) -> Int64? {
        guard let value = CFDictionaryGetValue(counts, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
        let object = Unmanaged<CFTypeRef>.fromOpaque(value).takeUnretainedValue()
        return (object as? NSNumber)?.int64Value
    }

    /// Asks for new counts, which `read` waits for. In between, the caller can do other work.
    func ask() {
        let answered = DispatchSemaphore(value: 0)
        let isFree = shared.question.withLock {
            guard $0 == nil else { return false }
            $0 = answered
            return true
        }
        guard isFree else { return }
        nonisolated(unsafe) let manager = manager
        queue.async { [functions, shared] in
            functions.queryAll(manager) {
                shared.totals.withLock { $0.hasStarted = true }
                shared.question.withLock { $0 = nil }
                answered.signal()
            }
        }
    }

    /// The bytes of each process since the first answer, by pid. Only the difference between two calls means anything.
    /// - alive: the pids of all processes; the others are forgotten.
    func read(alive: Set<pid_t>) -> [pid_t: UInt64] {
        // Usually there by now, or within 3 ms. After the limit, the counts of the last answer have to do.
        if let answered = shared.question.withLock({ $0 }) { _ = answered.wait(timeout: .now() + .milliseconds(20)) }
        return shared.totals.withLock {
            $0.bytes = $0.bytes.filter { alive.contains($0.key) }
            return $0.bytes
        }
    }
}
