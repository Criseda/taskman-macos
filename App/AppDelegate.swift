// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit

/// The application (decision D3, AGENTS.md): the main window, the menus, the hotkey and the activation policy.
///
/// Without the hotkey the app quits when its window closes. With it (`BackgroundMode`), TaskMan stays in the menu bar
/// as an accessory app, with sampling stopped, and keeps the closed window so the hotkey shows it at once (budget P7).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let windowModel = WindowModel()
    let model: LiveModel
    private var mainWindow: MainWindowController?
    private var menu: MainMenu?
    private var firstShown: NSObjectProtocol?
    private lazy var updates = Updates { [weak self] in
        self?.mainWindow?.window.flatMap { $0.isVisible ? $0 : nil }
    }
    private lazy var background = BackgroundMode(
        updates: updates, show: { [weak self] in self?.showMainWindow() },
        hide: { [weak self] in self?.hideMainWindow() },
        windowShown: { [weak self] in self?.mainWindow?.window?.isVisible == true })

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
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { self?.willClose(window) }
        }
        if !BackgroundMode.setting.opensWindow(atLogin: LoginItem.openedTaskMan) {
            background.start()
            // Without the hotkey there is no menu-bar item either, and no way to reach TaskMan: then it opens as usual.
            if background.isOn {
                model.setVisible(false)
                NSApp.setActivationPolicy(.accessory)
                return
            }
        }
        makeMainWindow().showWindow(nil)
    }

    // MARK: The main window

    private func makeMainWindow() -> MainWindowController {
        if let mainWindow { return mainWindow }
        // No window state restoration (`MainWindowController`): AppKit snapshots a restorable window's pixels each
        // time the app loses focus, and malloc kept the freed 8.5 MiB buffer dirty in the footprint (20.5 → 29 MiB,
        // seen 2026-12-18). The window keeps its size and position through its frame autosave.
        let controller = MainWindowController(
            windowModel: windowModel, model: model, background: background, updates: updates)
        mainWindow = controller
        // The menu bar is built once the window's first frame is on screen, so it does not delay it (budget P6).
        firstShown = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: controller.window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mainWindow?.window?.occlusionState.contains(.visible) == true else { return }
                self.firstFrameShown()
            }
        }
        return controller
    }

    /// From the hotkey, the menu-bar item, or opening TaskMan again while it runs: the window in front of every app.
    private func showMainWindow() {
        windowModel.freeze.windowShown()
        // Sampling starts now, not when macOS reports the window visible.
        model.setVisible(true)
        let controller = makeMainWindow()
        if controller.window?.isMiniaturized == true { controller.window?.deminiaturize(nil) }
        controller.showWindow(nil)
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        updates.windowOpened()
    }

    /// From the menu-bar item, which works while a sheet is open: the sheet's question is answered with Cancel.
    private func hideMainWindow() {
        guard let window = mainWindow?.window else { return }
        window.cancelSheets()
        window.close()
    }

    private func willClose(_ window: NSWindow) {
        if window === mainWindow?.window { model.setVisible(false) }
        // Once it is closed: with no window left, no Dock icon and no menu bar.
        DispatchQueue.main.async { [self] in
            guard background.isOn, NSApp.activationPolicy() == .regular,
                !NSApp.windows.contains(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) })
            else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func firstFrameShown() {
        if let firstShown { NotificationCenter.default.removeObserver(firstShown) }
        firstShown = nil
        guard menu == nil else { return }
        let menu = MainMenu(
            window: windowModel, model: model, updates: updates, findSearch: { [weak self] in self?.focusSearch() },
            showSettings: { [weak self] in self?.showSettings() }, runNewTask: { [weak self] in self?.runNewTask() })
        self.menu = menu
        // After this turn of the run loop, so the bench's own `windowVisible` and first-frame marks come first.
        DispatchQueue.main.async { [self] in
            mainWindow?.addTaskItems()
            NSApp.mainMenu = menu.build()
            background.start()
            windowModel.freeze.start()
            askAboutHotkey()
            updates.windowOpened()
        }
    }

    /// Once, at the first launch (SPEC 4.6). A sheet, so the lists behind it already show and update.
    private func askAboutHotkey() {
        guard BackgroundMode.setting == .notAsked, let window = mainWindow?.window, window.attachedSheet == nil
        else { return }
        let alert = NSAlert()
        alert.messageText = "Open TaskMan with Ctrl+Shift+Esc?"
        alert.informativeText =
            "The shortcut works in every app. TaskMan then stays in the menu bar when you close its window, and measures "
            + "nothing until you open it. You can change this in Settings."
        alert.addButton(withTitle: "Turn On")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self else { return }
            background.set(answer == .alertFirstButtonReturn)
            if background.problem != nil { showSettings() }  // says what went wrong
        }
    }

    private func showSettings() {
        windowModel.page = .settings
        showMainWindow()
    }

    /// File → Run New Task… (⌘N), also while the window is minimised.
    private func runNewTask() {
        showMainWindow()
        mainWindow?.runNewTask(nil)
    }

    /// Edit → Find (⌘F).
    func focusSearch() { mainWindow?.focusSearch() }

    // MARK: Closing and quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !background.isOn }

    /// Opening TaskMan while it runs without its window, from Finder, Spotlight or the Dock.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return false
    }

    /// An End task that is still running finishes first, within seconds (`EndTasks`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        mainWindow?.endTasks.finishesBeforeQuit() == true ? .terminateLater : .terminateNow
    }
}

extension NSWindow {
    /// Answers the question of an open sheet with Cancel.
    func cancelSheets() {
        guard let sheet = attachedSheet else { return }
        // Run New Task's Browse panel is a sheet on its sheet.
        sheet.cancelSheets()
        endSheet(sheet, returnCode: .cancel)
    }
}
