// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// One network interface's addresses (SPEC 4.3), read from the Mac itself: no network request.
public struct InterfaceAddresses: Sendable, Equatable {
    public var ipv4: [String] = []
    public var ipv6: [String] = []

    public init(ipv4: [String] = [], ipv6: [String] = []) {
        self.ipv4 = ipv4
        self.ipv6 = ipv6
    }

    /// Every interface that has an address, by BSD name.
    static func read() -> [String: InterfaceAddresses] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [:] }
        defer { freeifaddrs(list) }
        var result: [String: InterfaceAddresses] = [:]
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST)
                    == 0
            else { continue }
            let bytes = text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            // "fe80::1%en0": the interface is named beside it.
            let value = String(String(decoding: bytes, as: UTF8.self).prefix { $0 != "%" })
            let name = String(cString: entry.ifa_name)
            if family == AF_INET {
                result[name, default: InterfaceAddresses()].ipv4.append(value)
            } else {
                result[name, default: InterfaceAddresses()].ipv6.append(value)
            }
        }
        return result
    }
}
