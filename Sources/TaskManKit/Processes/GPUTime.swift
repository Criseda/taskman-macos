// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit

/// The GPU columns (SPEC 4.9): the GPU time of every process, those of other users included, from the I/O Registry.
///
/// Each program that uses the GPU has clients under the accelerator's entry, which name its pid and hold the GPU time of
/// each of its command queues. Apple does not document these properties. Added up over all processes they give the GPU
/// utilisation macOS shows (docs/system-apis.md).
/// Not thread-safe: `ProcessSampler` owns it.
final class GPUTime {
    struct Client {
        var pid: pid_t
        /// Nil when the GPU does not report them.
        var queues: [UInt64]?
        /// The CPU time its process had used when the queues were read. Nil for other users' processes.
        var cpuNanos: UInt64?
        /// Readings in a row that found neither CPU nor GPU time added.
        var quietReadings = 0

        /// A process has to run to give the GPU work, so while it does not, its queues need no reading: that is most of
        /// a pass's cost, and most programs with a client are idle (36 of 54 on 2026-12-24, none of whose times moved in
        /// 40 passes). The GPU's time is added when its work ends, which wakes the process: a few readings more, in case
        /// it is added just after.
        func isIdle(cpuNanos now: UInt64?) -> Bool { quietReadings >= 3 && now != nil && now == cpuNanos }
    }

    private let accelerators: [io_registry_entry_t]
    private var clients: [UInt64: Client] = [:]
    /// An idle program's queues are still read every `recheckPeriod` passes, not all in the same one.
    private static let recheckPeriod: UInt64 = 10
    private var pass: UInt64 = 0
    /// GPU time by pid, in nanoseconds: of the queues that ended since the reader was made, too.
    private var nanos: [pid_t: UInt64] = [:]

    /// Whether the GPU has reported the use of any program.
    private var hasReported = false

    /// For tests, which give `update` its clients.
    init(accelerators: [io_registry_entry_t]) { self.accelerators = accelerators }

    /// Nil on a Mac without a GPU.
    convenience init?() {
        var found: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &found)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(found) }
        var accelerators: [io_registry_entry_t] = []
        while case let one = IOIteratorNext(found), one != 0 { accelerators.append(one) }
        guard !accelerators.isEmpty else { return nil }
        self.init(accelerators: accelerators)
    }

    deinit { accelerators.forEach { IOObjectRelease($0) } }

    /// The time each process has used so far. Only the difference between two calls means anything. A process that is not
    /// in it has not used the GPU. Nil while the GPU has not reported anyone's use, as in some virtual machines.
    /// - alive: the pids of all processes; the others are forgotten.
    /// - cpuNanos: the CPU time of the processes for which it is known, read just before.
    func read(alive: Set<pid_t>, cpuNanos: [pid_t: UInt64]) -> [pid_t: UInt64]? {
        pass += 1
        return update(with: readClients(cpuNanos: cpuNanos), alive: alive)
    }

    /// - now: nil when they could not all be read. The clients stay as they were then: one that is forgotten would count
    ///   as new the next time, with all the time it ever used.
    func update(with now: [UInt64: Client]?, alive: Set<pid_t>) -> [pid_t: UInt64]? {
        if let now {
            for (id, client) in now {
                guard let queues = client.queues else { continue }
                hasReported = true
                nanos[client.pid, default: 0] += Self.gain(from: clients[id]?.queues ?? [], to: queues)
            }
            clients = now
        }
        nanos = nanos.filter { alive.contains($0.key) }
        return hasReported ? nanos : nil
    }

    private func readClients(cpuNanos: [pid_t: UInt64]) -> [UInt64: Client]? {
        var all: [UInt64: Client] = [:]
        all.reserveCapacity(clients.count)
        for accelerator in accelerators {
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else {
                return nil
            }
            defer { IOObjectRelease(children) }
            // The iterator also ends when a program starts or stops using the GPU meanwhile, and is then no longer valid.
            var attempts = 0
            repeat {
                guard attempts < 4 else { return nil }
                if attempts > 0 { IOIteratorReset(children) }
                attempts += 1
                while case let entry = IOIteratorNext(children), entry != 0 {
                    defer { IOObjectRelease(entry) }
                    var id: UInt64 = 0
                    guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { continue }
                    // An entry's program never changes: asking for it again would double the cost of a pass.
                    let known = clients[id]
                    guard let pid = known?.pid ?? Self.pid(of: entry) else { continue }
                    let cpu = cpuNanos[pid]
                    if let known, known.isIdle(cpuNanos: cpu), (id &+ pass) % Self.recheckPeriod != 0 {
                        all[id] = known
                        continue
                    }
                    let queues = Self.queues(of: entry)
                    let isQuiet = known.map { $0.queues == queues && $0.cpuNanos == cpu } ?? false
                    all[id] = Client(
                        pid: pid, queues: queues, cpuNanos: cpu,
                        quietReadings: isQuiet ? (known?.quietReadings ?? 0) + 1 : 0)
                }
            } while IOIteratorIsValid(children) == 0
        }
        return all
    }

    /// The time added between two readings of one client. Its queues have no identity, and one that ends takes its time
    /// with it: each queue is taken for the one that had the most time before without having more than it has now.
    static func gain(from before: [UInt64], to now: [UInt64]) -> UInt64 {
        var left = before.sorted()
        return now.sorted(by: >).reduce(0) { sum, time in
            guard let match = left.lastIndex(where: { $0 <= time }) else { return sum + time }
            return sum + time - left.remove(at: match)
        }
    }

    /// From "pid 423, WindowServer".
    static func pid(fromCreator text: String) -> pid_t? {
        guard text.hasPrefix("pid ") else { return nil }
        return pid_t(text.dropFirst(4).prefix { $0.isNumber })
    }

    private static func pid(of entry: io_registry_entry_t) -> pid_t? {
        (property("IOUserClientCreator", of: entry) as? String).flatMap(pid(fromCreator:))
    }

    private static func queues(of entry: io_registry_entry_t) -> [UInt64]? {
        guard let usage = property("AppUsage", of: entry) as? NSArray else { return nil }
        return usage.compactMap { (($0 as? NSDictionary)?["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
    }

    private static func property(_ name: String, of entry: io_registry_entry_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
