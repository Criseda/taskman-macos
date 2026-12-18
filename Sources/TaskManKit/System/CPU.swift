// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit

/// Performance or efficiency core (SPEC 4.3: each core labelled P or E).
public enum CoreKind: String, Sendable, Equatable {
    case performance = "P"
    case efficiency = "E"
}

/// One core's cumulative scheduler ticks, from `host_processor_info`. The kernel keeps them as 32-bit
/// counters that wrap, so differences use wrapping arithmetic.
public struct CoreTicks: Sendable, Equatable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

enum CPU {
    /// Each logical CPU's kind, indexed as `host_processor_info` indexes them. Nil when the kinds cannot be read
    /// or do not agree with `hw.perflevel*`: then cores are shown unlabelled rather than mislabelled.
    ///
    /// The I/O Registry's `IODeviceTree:/cpus` nodes carry `cluster-type` (`E` or `P`) and `logical-cpu-id`
    /// (docs/spikes.md). `CPUTests` checks that `logical-cpu-id` is the `host_processor_info` index.
    static func coreKinds() -> [CoreKind]? {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return nil }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }

        var byID: [Int: CoreKind] = [:]
        while case let cpu = IOIteratorNext(children), cpu != 0 {
            defer { IOObjectRelease(cpu) }
            guard let type = bytes(of: cpu, "cluster-type"), let id = integer(of: cpu, "logical-cpu-id") else {
                return nil
            }
            switch type.first {
            case UInt8(ascii: "P"): byID[id] = .performance
            case UInt8(ascii: "E"): byID[id] = .efficiency
            default: return nil
            }
        }
        let kinds = (0..<byID.count).compactMap { byID[$0] }
        guard !kinds.isEmpty, kinds.count == byID.count,  // ids are exactly 0..<n
            kinds.count == logicalCPUCount(),
            kinds.count(where: { $0 == .performance }) == sysctlInt("hw.perflevel0.logicalcpu"),
            kinds.count(where: { $0 == .efficiency }) == (sysctlInt("hw.perflevel1.logicalcpu") ?? 0)
        else { return nil }
        return kinds
    }

    /// Every core's ticks, in `host_processor_info` order. Nil if the call fails.
    static func ticks(host: host_t) -> [CoreTicks]? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
            let info
        else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_, vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        guard Int(infoCount) >= Int(count) * states else { return nil }
        return (0..<Int(count)).map { cpu in
            let t = { (state: Int32) in UInt32(bitPattern: info[cpu * states + Int(state)]) }
            return CoreTicks(
                user: t(CPU_STATE_USER), system: t(CPU_STATE_SYSTEM), idle: t(CPU_STATE_IDLE), nice: t(CPU_STATE_NICE))
        }
    }

    static func logicalCPUCount() -> Int? { sysctlInt("hw.logicalcpu") }

    private static func bytes(of entry: io_registry_entry_t, _ key: String) -> [UInt8]? {
        guard
            let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue(), let data = value as? Data
        else { return nil }
        return [UInt8](data)
    }

    /// A device-tree integer: stored as little-endian bytes, or as a number.
    private static func integer(of entry: io_registry_entry_t, _ key: String) -> Int? {
        guard
            let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue()
        else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        guard let data = value as? Data, (1...8).contains(data.count) else { return nil }
        return data.reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}

func sysctlInt(_ name: String) -> Int? {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    switch size {
    case 4: return Int(Int32(truncatingIfNeeded: value))
    case 8: return Int(value)
    default: return nil
    }
}
