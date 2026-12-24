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
    private struct Client {
        var pid: pid_t
        var queues: [UInt64]
    }

    private let accelerators: [io_registry_entry_t]
    private var clients: [UInt64: Client] = [:]
    /// GPU time by pid, in nanoseconds: of the queues that ended since the reader was made, too.
    private var nanos: [pid_t: UInt64] = [:]

    /// Nil on a Mac without a GPU that reports these, such as some virtual machines.
    init?() {
        var found: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &found)
                == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(found) }
        var accelerators: [io_registry_entry_t] = []
        while case let one = IOIteratorNext(found), one != 0 { accelerators.append(one) }
        guard !accelerators.isEmpty else { return nil }
        self.accelerators = accelerators
    }

    deinit { accelerators.forEach { IOObjectRelease($0) } }

    /// The time each process has used so far. Only the difference between two calls means anything. A process that is not
    /// in it has not used the GPU.
    /// - alive: the pids of all processes; the others are forgotten.
    func read(alive: Set<pid_t>) -> [pid_t: UInt64] {
        var now: [UInt64: Client] = [:]
        now.reserveCapacity(clients.count)
        for accelerator in accelerators {
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(children) }
            while case let entry = IOIteratorNext(children), entry != 0 {
                defer { IOObjectRelease(entry) }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS else { continue }
                // An entry's program never changes: asking for it again would double the cost of a pass.
                guard let pid = clients[id]?.pid ?? Self.pid(of: entry) else { continue }
                let queues = Self.queues(of: entry)
                nanos[pid, default: 0] += Self.gain(from: clients[id]?.queues ?? [], to: queues)
                now[id] = Client(pid: pid, queues: queues)
            }
        }
        clients = now
        nanos = nanos.filter { alive.contains($0.key) }
        return nanos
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

    private static func queues(of entry: io_registry_entry_t) -> [UInt64] {
        guard let usage = property("AppUsage", of: entry) as? NSArray else { return [] }
        return usage.compactMap { (($0 as? NSDictionary)?["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
    }

    private static func property(_ name: String, of entry: io_registry_entry_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
