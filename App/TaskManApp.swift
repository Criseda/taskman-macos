// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Entry point. SwiftUI owns the app lifecycle and the main window (decision D3, AGENTS.md);
/// `AppDelegate` handles what SwiftUI does not: window control, the global hotkey and the
/// activation policy.
@main
struct TaskManApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: LiveModel
    @State private var window: WindowModel

    init() {
        let window = WindowModel()
        // Sampling starts before the window exists, so its first frame can show data (budget P6).
        let model = LiveModel(page: window.page)
        model.setVisible(true)
        _model = State(initialValue: model)
        _window = State(initialValue: window)
    }

    var body: some Scene {
        Window("TaskMan", id: MainWindow.id) {
            MainView(model: model, window: window)
        }
        .defaultSize(width: 900, height: 600)
        .commands { AppCommands(window: window, model: model) }
    }
}

/// Identifies the single main window, so the app delegate and menu-bar item can open it.
enum MainWindow {
    static let id = "main"
}
