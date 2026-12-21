// SPDX-License-Identifier: GPL-3.0-only
import AppKit

// Entry point: a plain AppKit application (decision D3 as revised 2026-12-20, AGENTS.md). `AppDelegate` owns the
// main window and the menus; SwiftUI draws the sidebar and the pages inside the window.
MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
}
