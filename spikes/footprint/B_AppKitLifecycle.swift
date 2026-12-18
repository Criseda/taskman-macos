// SPDX-License-Identifier: GPL-3.0-only
// Variant B: AppKit lifecycle; the SwiftUI content is hosted in an NSWindow created on demand and
// released completely when closed.
import AppKit
import SwiftUI
import Darwin
import QuartzCore

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let bg = Background()
    var window: NSWindow?
    var tableModel: TableModel?
    func applicationDidFinishLaunching(_ n: Notification) {
        bg.install {}
        if CommandLine.arguments.contains("--time-show") {
            // Simulates a hotkey press in a fresh background process: time until the window has drawn.
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let t0 = CACurrentMediaTime()
                self.showWindow()
                self.window?.displayIfNeeded()
                CATransaction.flush()
                let t1 = CACurrentMediaTime()
                self.window?.close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    let t2 = CACurrentMediaTime(); self.showWindow(); self.window?.displayIfNeeded(); CATransaction.flush()
                    print(String(format: "first show %.1f ms, second show %.1f ms", (t1 - t0) * 1000, (CACurrentMediaTime() - t2) * 1000))
                    fflush(stdout); exit(0)
                }
            }
            return
        }
        showWindow()
        phase("open")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            self.window?.close()
            phase("closed")
        }
    }
    func showWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        if CommandLine.arguments.contains("--appkit-only") {
            // Same 1,000-row table, without SwiftUI, to find the floor.
            let model = TableModel(); tableModel = model
            let table = NSTableView()
            for t in ["Name", "PID", "CPU", "Memory"] { let c = NSTableColumn(identifier: .init(t)); c.title = t; table.addTableColumn(c) }
            table.dataSource = model; table.delegate = model
            let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
            w.contentView = scroll
        } else {
            w.contentView = NSHostingView(rootView: ContentView())
        }
        w.delegate = self
        w.center(); w.makeKeyAndOrderFront(nil)
        NSApp.setActivationPolicy(.regular); NSApp.activate()
        window = w
    }
    func windowWillClose(_ n: Notification) {
        // Drop every reference so the view tree is freed, then leave the Dock.
        DispatchQueue.main.async {
            self.window?.contentView = nil
            self.window = nil
            NSApp.setActivationPolicy(.accessory)
            if ProcessInfo.processInfo.environment["SPIKE_RELIEF"] != nil || CommandLine.arguments.contains("--relief") {
                // Give freed malloc pages back to the system once the view tree is gone.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { malloc_zone_pressure_relief(nil, 0); print("relief done") }
            }
        }
    }
}

@main @MainActor enum SpikeB {
    static let delegate = Delegate()
    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}
