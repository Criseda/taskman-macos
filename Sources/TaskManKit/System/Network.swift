// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit

/// One network interface's cumulative bytes.
public struct NetworkCounters: Sendable, Equatable {
    public var bytesReceived: UInt64
    public var bytesSent: UInt64
    /// The speed of the connection to the router or switch, in bits per second. 0 if macOS does not say.
    public var linkSpeed: UInt64

    public init(bytesReceived: UInt64, bytesSent: UInt64, linkSpeed: UInt64 = 0) {
        self.bytesReceived = bytesReceived
        self.bytesSent = bytesSent
        self.linkSpeed = linkSpeed
    }
}

/// Reads the byte counters of the physical network interfaces (SPEC 4.3).
///
/// Physical means backed by a network driver: the interface has an `IONetworkInterface` in the I/O Registry
/// (Ethernet, Wi-Fi, Thunderbolt and USB adapters). Loopback, VPN tunnels (`utun`), bridges and AWDL have none,
/// and counting them would count the same traffic twice: a VPN's packets also cross the Wi-Fi interface.
///
/// Names and counters come from `sysctl(IFMIB_IFDATA)`, one call per interface, which is what `netstat -b` shows.
/// The interface list (`NET_RT_IFLIST2`) carries counters too, but they wrap at 32 bits (seen 2026-12-18, macOS
/// 27.3: en0's 16.2 GB received came back as 3.3 GB), and so do `getifaddrs`'s; the list also costs about 80 µs
/// a call, against about 15 µs for all of these.
/// Not thread-safe: `SystemSampler` owns it.
final class NetworkReader {
    /// Each interface name seen so far, and whether it is physical. Refreshed when a new name appears.
    private var isPhysical: [String: Bool] = [:]

    /// Counters of the physical interfaces, by BSD name.
    func read() -> [String: NetworkCounters] {
        let all = Self.allInterfaces()
        if all.keys.contains(where: { isPhysical[$0] == nil }) {
            let drivers = Self.driverBackedNames()
            isPhysical = Dictionary(uniqueKeysWithValues: all.keys.map { ($0, drivers.contains($0)) })
        }
        return all.filter { isPhysical[$0.key] == true }
    }

    /// Every interface's counters, by name: one `IFMIB_IFDATA` call per interface index, up to the highest
    /// index in use. Indexes of removed interfaces fail and are skipped.
    static func allInterfaces() -> [String: NetworkCounters] {
        var result: [String: NetworkCounters] = [:]
        for index in 0..<interfaceCount() {
            if let (name, counters) = data(index: UInt32(index + 1)) { result[name] = counters }
        }
        return result
    }

    /// One interface's name and 64-bit counters, by interface index. Nil if there is none at that index.
    static func data(index: UInt32) -> (name: String, counters: NetworkCounters)? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, 6, &data, &size, nil, 0) == 0 else { return nil }
        let name = withUnsafeBytes(of: data.ifmd_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard !name.isEmpty else { return nil }
        let counters = NetworkCounters(
            bytesReceived: data.ifmd_data.ifi_ibytes, bytesSent: data.ifmd_data.ifi_obytes,
            linkSpeed: UInt64(data.ifmd_data.ifi_baudrate))
        return (name, counters)
    }

    /// The highest interface index in use.
    static func interfaceCount() -> Int {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_SYSTEM, IFMIB_IFCOUNT]
        var count: UInt32 = 0
        var size = MemoryLayout<UInt32>.size
        return sysctl(&mib, 5, &count, &size, nil, 0) == 0 ? Int(count) : 0
    }

    /// BSD names of the interfaces a network driver provides.
    static func driverBackedNames() -> Set<String> {
        var interfaces: io_iterator_t = 0
        guard
            IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IONetworkInterface"), &interfaces)
                == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(interfaces) }
        var names = Set<String>()
        while case let interface = IOIteratorNext(interfaces), interface != 0 {
            defer { IOObjectRelease(interface) }
            if let name = IORegistryEntryCreateCFProperty(interface, "BSD Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            {
                names.insert(name)
            }
        }
        return names
    }
}
