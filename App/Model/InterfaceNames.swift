// SPDX-License-Identifier: GPL-3.0-only
import Observation
import SystemConfiguration

/// What System Settings calls a network interface: "Wi-Fi" for `en0`. Read off the main thread, again when an unknown
/// interface appears.
@MainActor
@Observable
final class InterfaceNames {
    static let shared = InterfaceNames()

    private var names: [String: String] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    /// "Wi-Fi (en0)", or "en0" until the name is known or if there is none.
    func title(_ interface: String) -> String {
        if names[interface] == nil, asked.insert(interface).inserted {
            Task { names.merge(await Self.read()) { $1 } }
        }
        return names[interface].map { "\($0) (\(interface))" } ?? interface
    }

    @concurrent
    private nonisolated static func read() async -> [String: String] {
        let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return all.reduce(into: [:]) { names, interface in
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            else { return }
            names[bsd] = name
        }
    }
}
