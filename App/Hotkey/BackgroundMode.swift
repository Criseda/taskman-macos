// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import TaskManKit

/// The hotkey and what comes with it (SPEC 4.6, 4.7): while it is on, TaskMan has a menu-bar item, and closing the
/// window leaves it running without a Dock icon and without sampling. While it is off, closing the window quits.
@MainActor
@Observable
final class BackgroundMode {
    /// The user's choice. It stays on when macOS refuses the hotkey, so the next launch tries again.
    private(set) var isChosen = BackgroundMode.setting == .on
    /// True while the hotkey is registered. Only then does TaskMan keep running without a window: the menu-bar item
    /// and the hotkey are the ways back to it.
    private(set) var isOn = false
    /// Why the hotkey could not be turned on, for Settings.
    private(set) var problem: String?

    @ObservationIgnored private let updates: Updates
    @ObservationIgnored private let show: () -> Void
    @ObservationIgnored private let hide: () -> Void
    @ObservationIgnored private let windowShown: () -> Bool
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var menuBarItem: MenuBarItem?

    init(
        updates: Updates, show: @escaping () -> Void, hide: @escaping () -> Void, windowShown: @escaping () -> Bool
    ) {
        self.updates = updates
        self.show = show
        self.hide = hide
        self.windowShown = windowShown
    }

    /// The user's choice. Bench mode measures the hotkey's budgets (P1, P2, P7), so there it is on.
    static var setting: HotkeySetting {
        BenchMode.isOn
            ? .on : HotkeySetting(stored: UserDefaults.standard.object(forKey: HotkeySetting.defaultsKey) as? Bool)
    }

    /// Registers the hotkey if the user has turned it on.
    func start() {
        if Self.setting == .on { turnOn() }
    }

    /// From the first launch's question or from Settings; kept after a relaunch.
    func set(_ on: Bool) {
        isChosen = on
        if on { turnOn() } else { turnOff() }
        if !BenchMode.isOn { UserDefaults.standard.set(on, forKey: HotkeySetting.defaultsKey) }
    }

    private func turnOn() {
        guard !isOn else { return }
        let hotKey = HotKey(pressed: show)
        guard hotKey.register() else {
            problem = "Ctrl+Shift+Esc is not available. Another app may be using it."
            return
        }
        problem = nil
        self.hotKey = hotKey
        menuBarItem = MenuBarItem(updates: updates, show: show, hide: hide, windowShown: windowShown)
        isOn = true
    }

    private func turnOff() {
        problem = nil
        hotKey?.unregister()
        hotKey = nil
        menuBarItem?.remove()
        menuBarItem = nil
        isOn = false
    }
}
