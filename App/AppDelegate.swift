// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The application (decision D3, AGENTS.md): the main window and the menus, and from ticket 10 the hotkey and the
/// activation policy.
///
/// Ticket 1: the app quits when its window closes. Ticket 10 adds the Carbon hotkey and, while it is on,
/// keeps TaskMan running as an accessory app with sampling stopped (SPEC 4.6).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let windowModel = WindowModel()
    let model: LiveModel
    private var mainWindow: MainWindowController?
    private var menu: MainMenu?
    private var firstShown: NSObjectProtocol?

    override init() {
        // Sampling starts before the window exists, so its first frame can show data (budget P6).
        model = LiveModel(page: windowModel.page)
        model.setVisible(true)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        BenchMode.start()  // before the window opens, so its first `windowVisible` is seen
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No window state restoration (`MainWindowController`): AppKit snapshots a restorable window's pixels each
        // time the app loses focus, and malloc kept the freed 8.5 MiB buffer dirty in the footprint (20.5 → 29 MiB,
        // seen 2026-12-18). The window keeps its size and position through its frame autosave.
        let controller = MainWindowController(windowModel: windowModel, model: model)
        mainWindow = controller
        // The menu bar is built once the window's first frame is on screen, so it does not delay it (budget P6).
        firstShown = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: controller.window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mainWindow?.window?.occlusionState.contains(.visible) == true else { return }
                self.buildMenu()
            }
        }
        controller.showWindow(nil)
    }

    private func buildMenu() {
        if let firstShown { NotificationCenter.default.removeObserver(firstShown) }
        firstShown = nil
        guard menu == nil else { return }
        let menu = MainMenu(window: windowModel, model: model, findSearch: { [weak self] in self?.focusSearch() })
        self.menu = menu
        // After this turn of the run loop, so the bench's own `windowVisible` and first-frame marks come first.
        DispatchQueue.main.async { [mainWindow] in
            mainWindow?.addEndTaskItem()
            NSApp.mainMenu = menu.build()
        }
    }

    /// Edit → Find (⌘F).
    func focusSearch() { mainWindow?.focusSearch() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// An End task that is still running finishes first, within seconds (`EndTasks`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        mainWindow?.endTasks.finishesBeforeQuit() == true ? .terminateLater : .terminateNow
    }
}
