// SPDX-License-Identifier: GPL-3.0-only
// Variant M (floor): AppKit app with only the menu-bar item and hotkey, never a window or SwiftUI view.
import AppKit
@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let bg = Background()
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.accessory); bg.install {}; phase("open"); phase("closed") }
}
@main @MainActor enum SpikeM {
    static let delegate = Delegate()
    static func main() { let app = NSApplication.shared; app.delegate = delegate; app.run() }
}
