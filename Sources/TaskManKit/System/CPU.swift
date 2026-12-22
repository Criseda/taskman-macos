// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit

/// A core's type, by the name macOS gives it (SPEC 4.3). M1 to M4 have performance and efficiency cores, M5 super and
/// efficiency, M5 Pro and Max super and performance, M6 all three.
public enum CoreKind: String, Sendable, Equatable, CaseIterable {
    case `super` = "S"
    case performance = "P"
    case efficiency = "E"

    /// As `hw.perflevelN.name` spells it.
    public var name: String {
        switch self {
        case .super: "Super"
        case .performance: "Performance"
        case .efficiency: "Efficiency"
        }
    }

    init?(name: String) {
        guard let kind = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = kind
    }

    /// The kind behind a letter of the device tree's `cluster-type` or of an IOReport channel. "P" is the fastest type,
    /// which M5 and later call super; "M" is the performance core beside it.
    static func of(letter: Character, among kinds: [CoreKind]) -> CoreKind? {
        let kind: CoreKind? =
            switch letter {
            case "E": .efficiency
            case "M": .performance
            case "P": kinds.contains(.super) ? .super : .performance
            default: nil
            }
        return kind.flatMap { kinds.contains($0) ? $0 : nil }
    }
}

/// One of the chip's core types (`hw.perflevelN`).
public struct CoreLevel: Sendable, Equatable {
    public var kind: CoreKind
    public var cores: Int
    /// Per core. Nil if macOS does not say.
    public var l1InstructionBytes: Int?
    public var l1DataBytes: Int?
    /// Shared by `coresPerL2` cores.
    public var l2Bytes: Int?
    public var coresPerL2: Int?
    /// The highest speed in the chip's own table. Nil until the clock speeds are first read, or if they cannot be.
    public var maxMegahertz: Double?

    /// Instructions and data, of all the cores.
    public var l1TotalBytes: Int? {
        guard let l1InstructionBytes, let l1DataBytes else { return nil }
        return (l1InstructionBytes + l1DataBytes) * cores
    }

    /// Of all the clusters: an M1 Max has two of performance cores, each with its own.
    public var l2TotalBytes: Int? {
        guard let l2Bytes, let coresPerL2, coresPerL2 > 0 else { return nil }
        return l2Bytes * ((cores + coresPerL2 - 1) / coresPerL2)
    }
}

/// What the Mac says about its processor. Read from macOS, never from a list of chips, so it holds for chips newer than
/// this version of TaskMan. The system level cache is left out: macOS does not report it, and published sizes disagree.
public struct CPUInfo: Sendable, Equatable {
    /// "Apple M3 Pro".
    public var name: String?
    /// Fastest first. Empty if a type has a name TaskMan does not know.
    public var levels: [CoreLevel]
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
    static func info() -> CPUInfo {
        var levels: [CoreLevel] = []
        for i in 0..<(sysctlInt("hw.nperflevels") ?? 0) {
            let key = "hw.perflevel\(i)."
            guard let kind = sysctlString(key + "name").flatMap(CoreKind.init(name:)),
                let cores = sysctlInt(key + "logicalcpu")
            else {
                levels = []
                break
            }
            levels.append(
                CoreLevel(
                    kind: kind, cores: cores, l1InstructionBytes: sysctlInt(key + "l1icachesize"),
                    l1DataBytes: sysctlInt(key + "l1dcachesize"), l2Bytes: sysctlInt(key + "l2cachesize"),
                    coresPerL2: sysctlInt(key + "cpusperl2")))
        }
        return CPUInfo(name: sysctlString("machdep.cpu.brand_string"), levels: levels)
    }

    /// Each logical CPU's kind, indexed as `host_processor_info` indexes them. Nil when the kinds cannot be read
    /// or do not agree with `hw.perflevel*`: then cores are shown unlabelled rather than mislabelled.
    ///
    /// The I/O Registry's `IODeviceTree:/cpus` nodes carry `cluster-type` (`E`, `P` or `M`) and `logical-cpu-id`
    /// (docs/spikes.md). `CPUTests` checks that `logical-cpu-id` is the `host_processor_info` index.
    static func coreKinds(levels: [CoreLevel] = info().levels) -> [CoreKind]? {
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
            guard let letter = type.first.map({ Character(UnicodeScalar($0)) }),
                let kind = CoreKind.of(letter: letter, among: levels.map(\.kind))
            else { return nil }
            byID[id] = kind
        }
        let kinds = (0..<byID.count).compactMap { byID[$0] }
        guard !kinds.isEmpty, kinds.count == byID.count,  // ids are exactly 0..<n
            kinds.count == logicalCPUCount(),
            levels.allSatisfy({ level in kinds.count(where: { $0 == level.kind }) == level.cores })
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

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
    return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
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
