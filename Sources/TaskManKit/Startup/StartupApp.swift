// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A row of the Startup apps page: an app with the items it installed, or an item that belongs to none.
public struct StartupApp: Sendable, Equatable, Identifiable {
    /// The app's path, or the plist's.
    public let id: String
    /// The app's name as Finder shows it, otherwise the plist's label.
    public let name: String
    /// The app's bundle; nil for an item that belongs to none.
    public let bundle: String?
    public internal(set) var items: [StartupItem]

    /// Groups the items by app: the one they say they belong to, otherwise the one their program is inside. Sorted by
    /// name, apps before items that belong to none.
    /// - bundle: where the app with this bundle ID is; nil when it is not installed.
    public static func all(_ items: [StartupItem], bundle: (String) -> String?) -> [StartupApp] {
        var apps: [String: StartupApp] = [:]
        for item in items {
            let path = item.associatedApps.lazy.compactMap(bundle).first ?? item.app
            let name = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            apps[
                path ?? item.plist,
                default: StartupApp(
                    id: path ?? item.plist, name: name ?? item.label, bundle: path, items: [])
            ].items.append(item)
        }
        func inOrder(_ a: (String, String), _ b: (String, String)) -> Bool {
            let order = a.0.localizedStandardCompare(b.0)
            return order == .orderedSame ? a.1 < b.1 : order == .orderedAscending
        }
        return apps.values.map { app in
            var app = app
            app.items.sort { inOrder(($0.label, $0.plist), ($1.label, $1.plist)) }
            return app
        }
        .sorted { a, b in
            (a.bundle == nil) == (b.bundle == nil)
                ? inOrder((a.name, a.id), (b.name, b.id)) : a.bundle != nil
        }
    }

    /// The items a switch can turn on or off.
    public var switchable: [StartupItem] { items.filter(\.canSwitch) }

    /// The row's switch: on while any of its items is, so turning it off turns off all of them.
    public var isOn: Bool { items.contains { $0.state == .on } }

    /// Whether the switch asks for an administrator's password in the direction it would go.
    public var needsAdmin: Bool { toSwitch(!isOn).contains(where: \.needsAdmin) }

    /// The items to change to turn the row on or off.
    public func toSwitch(_ on: Bool) -> [StartupItem] { switchable.filter { ($0.state == .on) != on } }

    public var stateText: String {
        if items.count == 1 { return items[0].stateText }
        // Those for other sessions are neither on nor off here.
        let items = items.filter { $0.state != .otherSession }
        if items.isEmpty { return "Other session" }
        let on = items.count { $0.state == .on }
        if on == items.count { return "On" }
        if on > 0 { return "\(on) of \(items.count) on" }
        if items.contains(where: { $0.state == .off }) { return "Off" }
        return items.contains { $0.state == .notLoaded } ? "Not loaded" : "Unknown"
    }

    /// What all its items have used; nil when none is running.
    public var usage: StartupItem.Usage? {
        let all = items.compactMap(\.usage)
        guard !all.isEmpty else { return nil }
        return all.reduce(StartupItem.Usage(cpuTimeNanos: 0, diskBytes: 0)) {
            StartupItem.Usage(
                cpuTimeNanos: $0.cpuTimeNanos &+ $1.cpuTimeNanos, diskBytes: $0.diskBytes &+ $1.diskBytes)
        }
    }

    /// Whether the search finds it: by its name, state or publisher, or an item's label, program or when it runs.
    public func matches(_ query: String, publisher: String?) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return ([name, stateText, publisher] + items.flatMap { [$0.label, $0.program, $0.status?.rawValue] })
            .contains { $0?.localizedStandardContains(query) == true }
    }
}

extension StartupItem {
    /// Whether TaskMan can turn it on or off. Not one that is off in System Settings: only its own switch there helps.
    public var canSwitch: Bool { (state == .on || state == .off) && StartupSwitch.accepts(label) }

    /// It runs as root, so only an administrator may turn it on or off.
    public var needsAdmin: Bool { scope == .system }

    public var stateText: String {
        switch state {
        case .on: "On"
        case .off: isRunning ? "Off from the next start" : "Off"
        case .notLoaded: "Not loaded"
        case .otherSession: "Other session"
        case .unknown: "Unknown"
        }
    }

    public var scopeText: String {
        switch scope {
        case .user: "For you"
        case .everyone: "For all users"
        case .system: "For the whole Mac"
        }
    }
}

extension StartupItem.Usage {
    /// The CPU time: "0.4 s", "20 s", "5 min", "7.2 h".
    public var cpuText: String {
        let seconds = Double(cpuTimeNanos) / 1e9
        if seconds < 9.95 { return String(format: "%.1f s", seconds) }
        if seconds < 119.5 { return String(format: "%.0f s", seconds) }
        if seconds < 7_170 { return String(format: "%.0f min", seconds / 60) }
        return String(format: "%.1f h", seconds / 3_600)
    }

    /// Disk reads and writes together, in units of 1,000 as the rates are.
    public var diskText: String {
        let bytes = Double(diskBytes)
        if bytes < 999_500 { return String(format: "%.0f KB", bytes / 1e3) }
        if bytes < 999_500_000 { return String(format: "%.0f MB", bytes / 1e6) }
        return String(format: "%.1f GB", bytes / 1e9)
    }
}
