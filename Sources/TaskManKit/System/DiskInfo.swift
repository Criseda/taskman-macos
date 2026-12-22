// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit

/// What a disk is, as the Performance page names it (SPEC 4.3).
public struct DiskInfo: Sendable, Equatable {
    /// 0 for `disk0`.
    public var number: Int
    /// "APPLE SSD AP0512Z".
    public var model: String?
    public var isSolidState: Bool?
    /// How it is connected, as macOS names it: "USB", "PCI-Express", "SATA", "Apple Fabric", "Secure Digital".
    public var connection: String?
    public var isExternal: Bool
    public var capacityBytes: UInt64
    /// The names of its volumes that Finder shows.
    public var volumes: [String]
    /// Free space on those volumes. Nil if none is mounted.
    public var availableBytes: UInt64?

    /// "SSD", "Hard drive (USB)", "USB drive", "SD card". A USB stick does not say what it is made of.
    public var type: String {
        if connection == "Secure Digital" { return "SD card" }
        guard let isSolidState else { return connection == "USB" ? "USB drive" : isExternal ? "External disk" : "Disk" }
        let medium = isSolidState ? "SSD" : "Hard drive"
        if connection == "USB" { return "\(medium) (USB)" }
        return isExternal ? "\(medium) (external)" : medium
    }
}

/// Finds what each disk is and which volumes are on it. Not thread-safe: `SystemSampler` owns it.
final class DiskInfoReader {
    /// Which driver a mounted device ("/dev/disk3s5") belongs to. Forgotten when a disk comes or goes: macOS gives the
    /// next disk the same device names.
    private var drivers: [String: UInt64] = [:]
    private var known: Set<UInt64> = []

    /// By the driver's registry entry ID, as `DiskReader` gives them. A driver without a disk, such as an empty card
    /// reader's, is left out.
    func read(_ ids: some Sequence<UInt64>) -> [UInt64: DiskInfo] {
        if Set(ids) != known {
            known = Set(ids)
            drivers = [:]
        }
        var disks: [UInt64: DiskInfo] = [:]
        for id in ids {
            let driver = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
            guard driver != 0 else { continue }
            defer { IOObjectRelease(driver) }
            disks[id] = Self.describe(driver)
        }
        addVolumes(to: &disks)
        return disks
    }

    private static func describe(_ driver: io_registry_entry_t) -> DiskInfo? {
        var media: io_registry_entry_t = 0
        guard IORegistryEntryGetChildEntry(driver, kIOServicePlane, &media) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(media) }
        guard let bsd = property(media, "BSD Name") as? String, let number = Int(bsd.dropFirst("disk".count)),
            let size = (property(media, "Size") as? NSNumber)?.uint64Value, size > 0
        else { return nil }

        var device: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(device) }
        let characteristics = property(device, "Device Characteristics") as? [String: Any]
        let connection = property(device, "Protocol Characteristics") as? [String: Any]
        let model = (characteristics?["Product Name"] as? String)?.trimmingCharacters(in: .whitespaces)
        let medium = characteristics?["Medium Type"] as? String
        return DiskInfo(
            number: number, model: model?.isEmpty == false ? model : nil,
            isSolidState: medium == "Solid State" ? true : medium == "Rotational" ? false : nil,
            connection: connection?["Physical Interconnect"] as? String,
            isExternal: connection?["Physical Interconnect Location"] as? String == "External",
            capacityBytes: size, volumes: [], availableBytes: nil)
    }

    private func addVolumes(to disks: inout [UInt64: DiskInfo]) {
        // Does not ask the disks, so one that does not answer cannot hold the sampler up.
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return }
        var mounts = Array(repeating: statfs(), count: Int(count) + 4)
        let filled = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        var devices = Set<String>()
        var spaces = Set<String>()
        for var mount in mounts.prefix(Int(max(0, filled))) {
            guard mount.f_flags & UInt32(MNT_LOCAL) != 0, mount.f_flags & UInt32(MNT_DONTBROWSE) == 0 else { continue }
            let device = Self.string(&mount.f_mntfromname)
            guard device.hasPrefix("/dev/disk") else { continue }
            devices.insert(device)
            guard let driver = drivers[device] ?? Self.driver(of: device) else { continue }
            drivers[device] = driver
            guard disks[driver] != nil else { continue }
            disks[driver]?.volumes.append(Self.volumeName(Self.string(&mount.f_mntonname)))
            // The volumes of an APFS container ("disk3" of "disk3s5") share its free space.
            let container = "disk" + device.dropFirst("/dev/disk".count).prefix { $0.isNumber }
            guard spaces.insert(Self.isAPFS(&mount) ? container : device).inserted else { continue }
            let free = mount.f_bavail * UInt64(mount.f_bsize)
            let others = disks[driver]?.availableBytes ?? 0
            disks[driver]?.availableBytes = others + free
        }
        drivers = drivers.filter { devices.contains($0.key) }
    }

    private static func isAPFS(_ mount: inout statfs) -> Bool { string(&mount.f_fstypename) == "apfs" }

    /// The startup volume is mounted at "/", under another name than its own.
    private static func volumeName(_ path: String) -> String {
        guard path == "/" else { return (path as NSString).lastPathComponent }
        let name = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName
        return name ?? "/"
    }

    /// Up from the volume, through its APFS container if it has one, to the driver of the disk it is on.
    private static func driver(of device: String) -> UInt64? {
        let name = String(device.dropFirst("/dev/".count))
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        while entry != 0 {
            if IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0 {
                var id: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(entry, &id)
                IOObjectRelease(entry)
                return id
            }
            var parent: io_registry_entry_t = 0
            let found = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS
            IOObjectRelease(entry)
            entry = found ? parent : 0
        }
        return nil
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
