// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import IOKit

/// One disk's cumulative bytes, from its `IOBlockStorageDriver`'s `Statistics`.
public struct DiskCounters: Sendable, Equatable {
    public var bytesRead: UInt64
    public var bytesWritten: UInt64
    public var operations: UInt64
    /// The time each operation took, added up. Operations overlap, so this grows by more than a second a second on a busy
    /// disk (seen: 7 s), and says how long one takes but not how much of the time the disk was busy.
    public var operationNanos: UInt64

    public init(bytesRead: UInt64, bytesWritten: UInt64, operations: UInt64 = 0, operationNanos: UInt64 = 0) {
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
        self.operations = operations
        self.operationNanos = operationNanos
    }
}

/// Reads every physical disk's byte counters. Disk images are left out: their I/O also reaches the disk that
/// holds the image file, so counting both would count it twice.
/// Not thread-safe: `SystemSampler` owns it.
final class DiskReader {
    /// Whether each driver, by registry entry ID, sits on a disk image. Drivers come and go with disks; the
    /// answer for one never changes.
    private var isDiskImage: [UInt64: Bool] = [:]

    /// Counters by the driver's registry entry ID, which stays the same while the disk is attached.
    func read() -> [UInt64: DiskCounters] {
        var drivers: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &drivers)
                == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(drivers) }

        var counters: [UInt64: DiskCounters] = [:]
        var seen = Set<UInt64>()
        while case let driver = IOIteratorNext(drivers), driver != 0 {
            defer { IOObjectRelease(driver) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS else { continue }
            seen.insert(id)
            let image = isDiskImage[id] ?? Self.onDiskImage(driver)
            isDiskImage[id] = image
            guard !image,
                let stats = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                let read = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value,
                let written = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value
            else { continue }
            func sum(_ key: String) -> UInt64 {
                ["(Read)", "(Write)"].reduce(0) { $0 &+ ((stats["\(key) \($1)"] as? NSNumber)?.uint64Value ?? 0) }
            }
            counters[id] = DiskCounters(
                bytesRead: read, bytesWritten: written, operations: sum("Operations"), operationNanos: sum("Total Time")
            )
        }
        isDiskImage = isDiskImage.filter { seen.contains($0.key) }
        return counters
    }

    /// The driver's provider, the block storage device, names its interconnect; disk images use a virtual one.
    private static func onDiskImage(_ driver: io_registry_entry_t) -> Bool {
        var device: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(device) }
        let characteristics =
            IORegistryEntryCreateCFProperty(
                device, "Protocol Characteristics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return characteristics?["Physical Interconnect"] as? String == "Virtual Interface"
    }
}
