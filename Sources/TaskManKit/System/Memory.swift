// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// `kern.memorystatus_vm_pressure_level`, as Activity Monitor's pressure graph colours it.
public enum MemoryPressure: Sendable, Equatable {
    case normal, warning, critical

    init?(level: Int) {
        switch level {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: return nil
        }
    }
}

/// Physical memory at one tick, split as Activity Monitor splits it (SPEC 4.3).
public struct MemorySample: Sendable, Equatable {
    /// `hw.memsize` (A5).
    public var totalBytes: UInt64
    /// Activity Monitor's "Memory Used": all memory that is neither free nor holds files. More than App, Wired and
    /// Compressed together, as it counts purgeable memory and what macOS sets aside at startup (0.6 GB of 18).
    public var usedBytes: UInt64
    /// Anonymous memory of processes, less what they marked purgeable.
    public var appBytes: UInt64
    /// Memory the kernel cannot page out.
    public var wiredBytes: UInt64
    /// Memory the compressor holds (its compressed size).
    public var compressedBytes: UInt64
    /// File-backed pages and purgeable memory: reclaimable without writing anything.
    public var cachedBytes: UInt64
    /// Nil if the level cannot be read.
    public var pressure: MemoryPressure?
    /// Memory written out to swap files. Nil if it cannot be read.
    public var swapUsedBytes: UInt64?

    /// `usedBytes` as a share of all memory, 0–100.
    public var usedPercent: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) * 100 : 0 }
}

enum Memory {
    static func totalBytes() -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname("hw.memsize", &value, &size, nil, 0) == 0 ? value : nil
    }

    static func pageSize(host: host_t) -> UInt64? {
        var size: vm_size_t = 0
        return host_page_size(host, &size) == KERN_SUCCESS && size > 0 ? UInt64(size) : nil
    }

    /// Nil if `host_statistics64` fails.
    static func sample(host: host_t, totalBytes: UInt64, pageSize: UInt64) -> MemorySample? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let pages = { (n: natural_t) in UInt64(n) * pageSize }
        // `free_count` includes the speculative pages, which hold files read ahead and are in the external count too.
        let notUsed =
            pages(vm.free_count) - min(pages(vm.speculative_count), pages(vm.free_count))
            + pages(vm.external_page_count)
        return MemorySample(
            totalBytes: totalBytes,
            usedBytes: totalBytes - min(notUsed, totalBytes),
            appBytes: pages(vm.internal_page_count) - min(pages(vm.purgeable_count), pages(vm.internal_page_count)),
            wiredBytes: pages(vm.wire_count),
            compressedBytes: pages(vm.compressor_page_count),
            cachedBytes: pages(vm.external_page_count) + pages(vm.purgeable_count),
            pressure: sysctlInt("kern.memorystatus_vm_pressure_level").flatMap(MemoryPressure.init(level:)),
            swapUsedBytes: swapUsedBytes())
    }

    static func swapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : nil
    }
}
