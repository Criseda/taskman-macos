// SPDX-License-Identifier: GPL-3.0-only
import AppKit

// Entry point: a plain AppKit application (decision D3 as revised 2026-12-20, AGENTS.md). `AppDelegate` owns the
// main window and the menus; SwiftUI draws the sidebar and the pages inside the window.
MainActor.assumeIsolated {
    // AppKit draws a view of more than 147,456 pixels with the GPU, and setting that up takes about 93 MB. The two-line
    // column header passes that in a window wider than about 1,000 points. AppKit reads this setting of its own before it
    // first decides (undocumented, found in macOS 27.3); a macOS without it ignores it. It must be a true Bool:
    // `-NSViewCanUseGPUAcceleration NO` does nothing.
    UserDefaults.standard.register(defaults: ["NSViewCanUseGPUAcceleration": false])
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
}
