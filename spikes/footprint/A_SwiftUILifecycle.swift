// SPDX-License-Identifier: GPL-3.0-only
// Variant A: SwiftUI App lifecycle with a Window scene; closing it switches to accessory mode.
import AppKit
import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
    let bg = Background()
    func applicationDidFinishLaunching(_ n: Notification) {
        bg.install {}
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            print("visible windows: \(NSApp.windows.filter { $0.isVisible }.map { $0.className })")
            phase("open")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            NSApp.windows.filter { $0.isVisible && $0.className != "NSStatusBarWindow" }.forEach { $0.close() }
            NSApp.setActivationPolicy(.accessory)
            phase("closed")
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

@main struct SpikeA: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene { Window("TaskMan", id: "main") { ContentView() } }
}
