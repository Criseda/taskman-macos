// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Entry point. SwiftUI owns the app lifecycle and the main window (decision D3, AGENTS.md);
/// `AppDelegate` handles what SwiftUI does not: window control, the global hotkey and the
/// activation policy.
@main
struct TaskManApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("TaskMan", id: MainWindow.id) {
            MainView()
        }
        .defaultSize(width: 900, height: 600)
    }
}

/// Identifies the single main window, so the app delegate and menu-bar item can open it.
enum MainWindow {
    static let id = "main"
}
