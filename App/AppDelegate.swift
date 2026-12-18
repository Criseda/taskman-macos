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
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
