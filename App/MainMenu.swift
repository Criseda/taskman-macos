// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit

/// The menu bar (SPEC 4.0): the standard Mac menus, with TaskMan's pages by number and Ctrl+Tab, Update Speed, the
/// Details page's tree, Find and Always on Top. Built in AppKit after the window's first frame is on screen, so it
/// costs the launch nothing (budget P6); SwiftUI's `Commands` built the menus before the window, about 20 ms.
@MainActor
final class MainMenu: NSObject, NSMenuItemValidation {
    private let window: WindowModel
    private let model: LiveModel
    private let updates: Updates
    private let findSearch: () -> Void
    private let showSettings: () -> Void
    private let runNewTask: () -> Void

    init(
        window: WindowModel, model: LiveModel, updates: Updates, findSearch: @escaping () -> Void,
        showSettings: @escaping () -> Void, runNewTask: @escaping () -> Void
    ) {
        self.window = window
        self.model = model
        self.updates = updates
        self.findSearch = findSearch
        self.showSettings = showSettings
        self.runNewTask = runNewTask
    }

    func build() -> NSMenu {
        let bar = NSMenu()
        bar.addItem(submenu(appMenu()))
        bar.addItem(submenu(fileMenu()))
        bar.addItem(submenu(editMenu()))
        bar.addItem(submenu(viewMenu()))
        let windowMenu = windowMenu()
        bar.addItem(submenu(windowMenu))
        let help = NSMenu(title: "Help")
        bar.addItem(submenu(help))
        NSApp.windowsMenu = windowMenu
        NSApp.helpMenu = help
        return bar
    }

    // MARK: Menus

    private func appMenu() -> NSMenu {
        let name = ProcessInfo.processInfo.processName
        let menu = NSMenu(title: name)
        menu.addItem(
            withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: "")
        menu.addItem(item("Check for Updates…", #selector(checkForUpdates(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(settings(_:)), ","))
        menu.addItem(.separator())
        let services = NSMenu(title: "Services")
        menu.addItem(submenu(services))
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(
            chained("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(
            withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Run New Task…", #selector(runTask(_:)), "n"))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        menu.addItem(chained("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        menu.addItem(item("Find", #selector(find(_:)), "f"))
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        for (index, page) in Page.built.enumerated() {
            let item = item(page.title, #selector(showPage(_:)), String(index + 1))
            item.representedObject = page.rawValue
            menu.addItem(item)
        }
        menu.addItem(item("Next Page", #selector(nextPage(_:)), "\t", [.control]))
        menu.addItem(item("Previous Page", #selector(previousPage(_:)), "\t", [.control, .shift]))
        menu.addItem(.separator())
        // `MainSplitViewController` handles it and names it Collapse Sidebar or Expand Sidebar.
        menu.addItem(
            chained("Collapse Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.control, .command]))
        // It too, as Show Inspector or Hide Inspector.
        menu.addItem(
            chained("Show Inspector", #selector(NSSplitViewController.toggleInspector(_:)), "i", [.command, .option]))
        let speeds = NSMenu(title: "Update Speed")
        for speed in UpdateSpeed.allCases {
            let item = item(speed.title, #selector(setSpeed(_:)), "")
            item.representedObject = speed.rawValue
            speeds.addItem(item)
        }
        menu.addItem(submenu(speeds))
        menu.addItem(item("Refresh Now", #selector(refresh(_:)), "r"))
        // Windows' key for it: an item of its own, as an item has one key.
        let f5 = item("Refresh Now", #selector(refresh(_:)), String(UnicodeScalar(NSF5FunctionKey)!), [])
        f5.isHidden = true
        f5.allowsKeyEquivalentWhenHidden = true
        menu.addItem(f5)
        // Grey: it only says that the key exists.
        menu.addItem(NSMenuItem(title: "Hold Ctrl to Pause the List", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        let graphs = NSMenu(title: "Change Graph To")
        for (title, cores) in [("Overall Utilisation", false), ("Logical Processors", true)] {
            let item = item(title, #selector(changeGraph(_:)), "")
            item.representedObject = cores
            graphs.addItem(item)
        }
        menu.addItem(submenu(graphs))
        menu.addItem(chained("Summary View", #selector(MainWindowController.toggleSummaryView(_:)), ""))
        menu.addItem(item("Show Processes as Tree", #selector(toggleTree(_:)), "t", [.command, .option]))
        // AppKit adds Enter Full Screen itself.
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(item("Always on Top", #selector(toggleAlwaysOnTop(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        return menu
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// An item whose action this object handles.
    private func item(
        _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = chained(title, action, key, modifiers)
        item.target = self
        return item
    }

    /// An item sent along the responder chain (the window, its split view controller, the application).
    private func chained(
        _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    // MARK: Actions

    @objc private func find(_ sender: Any?) { findSearch() }
    @objc private func settings(_ sender: Any?) { showSettings() }
    @objc private func checkForUpdates(_ sender: Any?) { updates.check() }
    @objc private func runTask(_ sender: Any?) { runNewTask() }

    @objc private func showPage(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let page = Page(rawValue: raw) { window.page = page }
    }

    @objc private func nextPage(_ sender: Any?) { window.step(1) }
    @objc private func previousPage(_ sender: Any?) { window.step(-1) }

    @objc private func setSpeed(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let speed = UpdateSpeed(rawValue: raw) {
            model.setSpeed(speed)
        }
    }

    /// Once for each press: a key held down would fill the graphs with samples.
    @objc private func refresh(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        model.refresh()
        if window.page == .startupApps { window.startup.load() }
    }

    @objc private func changeGraph(_ sender: NSMenuItem) {
        if let cores = sender.representedObject as? Bool { window.showsCores = cores }
    }

    @objc private func toggleTree(_ sender: Any?) {
        let tree = ProcessListMode.current == .tree
        UserDefaults.standard.set((tree ? ProcessListMode.flat : .tree).rawValue, forKey: ProcessListMode.defaultsKey)
    }

    @objc private func toggleAlwaysOnTop(_ sender: Any?) { window.alwaysOnTop.toggle() }

    /// Check marks and enabled states, read when a menu opens or a key equivalent is pressed.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(checkForUpdates(_:)):
            return updates.canCheck
        case #selector(showPage(_:)):
            item.state = (item.representedObject as? String) == window.page.rawValue ? .on : .off
        case #selector(setSpeed(_:)):
            item.state = (item.representedObject as? String) == model.speed.rawValue ? .on : .off
        case #selector(refresh(_:)):
            return model.visible && window.page != .settings
        case #selector(changeGraph(_:)):
            item.state = (item.representedObject as? Bool) == window.showsCores ? .on : .off
            return window.page == .performance && window.shownResource(in: model.snapshot) == .cpu
        case #selector(toggleTree(_:)):
            item.state = ProcessListMode.current == .tree ? .on : .off
            return window.page == .details
        case #selector(toggleAlwaysOnTop(_:)):
            item.state = window.alwaysOnTop ? .on : .off
        default:
            break
        }
        return true
    }
}

extension ProcessListMode {
    static let defaultsKey = "processes.mode"

    /// The Details page's mode as stored (View → Show Processes as Tree).
    static var current: ProcessListMode {
        ProcessListMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .flat
    }
}
