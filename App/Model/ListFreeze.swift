// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import TaskManKit

/// Follows the Ctrl key for the lists (SPEC 4.0): while it is held they keep the snapshot they show. Sampling and the
/// graphs go on.
@MainActor
@Observable
final class ListFreeze {
    private var hold = ListHold(active: false)
    @ObservationIgnored private var started = false
    @ObservationIgnored private let controlIsDown: () -> Bool

    init(controlIsDown: @escaping () -> Bool = { NSEvent.modifierFlags.contains(.control) }) {
        self.controlIsDown = controlIsDown
    }

    /// Asks the keyboard too: a menu takes the keys while it is open, so a release may not have been seen yet.
    var isOn: Bool { hold.isOn && controlIsDown() }

    /// Once the window's first frame is on screen (budget P6).
    func start() {
        guard !started else { return }
        started = true
        if NSApp.isActive { change { $0.activated(controlDown: controlIsDown()) } }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let down = event.modifierFlags.contains(.control)
            MainActor.assumeIsolated { self?.change { $0.controlChanged(down: down) } }
            return event
        }
        observe(NSApplication.didBecomeActiveNotification) { $0.activated(controlDown: $1) }
        observe(NSApplication.didResignActiveNotification) { hold, _ in hold.deactivated() }
        observe(NSMenu.didEndTrackingNotification) { $0.controlChanged(down: $1) }
    }

    /// The window was opened again.
    func windowShown() { change { $0.windowShown() } }

    private func observe(_ name: Notification.Name, _ update: @escaping @MainActor (inout ListHold, Bool) -> Void) {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let down = self.controlIsDown()
                self.change { update(&$0, down) }
            }
        }
    }

    private func change(_ update: (inout ListHold) -> Void) {
        var new = hold
        update(&new)
        if new != hold { hold = new }
    }
}
