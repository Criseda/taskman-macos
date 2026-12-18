// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The AppKit side of the hybrid shell (decision D3, AGENTS.md).
///
/// Ticket 1: the app quits when its window closes. Ticket 10 adds the Carbon hotkey and, while it is on,
/// keeps TaskMan running as an accessory app with sampling stopped (SPEC 4.6).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        BenchMode.start()  // before the window opens, so its first `windowVisible` is seen
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidBecomeMain(_:)), name: NSWindow.didBecomeMainNotification, object: nil)
    }

    /// No window state restoration. AppKit snapshots a restorable window's pixels each time the app loses focus;
    /// malloc keeps the freed 8.5 MiB buffer dirty, so it stayed in the footprint (20.5 → 29 MiB, peak 37 MiB;
    /// seen 2026-12-18). The window still keeps its size and position through its frame autosave, which
    /// `restorationBehavior(.disabled)` on the scene would turn off too. Set on every window that becomes main,
    /// since SwiftUI may create the window again when it reopens.
    @objc private func windowDidBecomeMain(_ notification: Notification) {
        (notification.object as? NSWindow)?.isRestorable = false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
