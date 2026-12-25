// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The main window (SPEC 4.0), built in AppKit as a standard Mac window such as Notes': a sidebar of pages in a
/// split view, and a toolbar with the sidebar button, the page's title and the search field, centred where
/// Windows 11 has it. The sidebar and the pages are SwiftUI views.
///
/// AppKit rather than SwiftUI's `NavigationSplitView` and `.searchable` for budget P6 (maintainer's approval,
/// 2026-12-20): measured on mains power, the SwiftUI window reached its first frame in 417 ms, against 320 ms for
/// the same pages without a sidebar split view or toolbar.
@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate,
    NSMenuItemValidation, NSWindowDelegate
{
    private let windowModel: WindowModel
    private let model: LiveModel
    private let updates: Updates
    let endTasks = EndTasks()
    private let runTask = RunTask()
    private let splitViewController: MainSplitViewController
    /// The window's frame before Summary View; nil outside it.
    private var fullFrame: NSRect?
    /// Shows that Ctrl holds the list, once it has for a moment; nil while it does not.
    private var holdNotice: Task<Void, Never>?
    private weak var inspectorButton: NSToolbarItem?
    private weak var searchField: NSSearchField?
    private weak var searchToolbarItem: NSSearchToolbarItem?

    private static let minSize = NSSize(width: 600, height: 420)
    private static let searchItem = NSToolbarItem.Identifier("search")
    private static let endTaskItem = NSToolbarItem.Identifier("endTask")
    private static let runTaskItem = NSToolbarItem.Identifier("runTask")
    private static let updateItem = NSToolbarItem.Identifier("update")
    private static let inspectorItem = NSToolbarItem.Identifier("inspector")

    init(windowModel: WindowModel, model: LiveModel, background: BackgroundMode, updates: Updates) {
        self.windowModel = windowModel
        self.updates = updates
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: true)
        window.minSize = Self.minSize
        window.toolbarStyle = .unified
        // See `AppDelegate`: a restorable window keeps a snapshot of its pixels in memory (budget P4).
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        let size = NSSize(width: 960, height: 640)
        let opened = window.setFrameUsingName("main") ? window.frame.width : size.width
        splitViewController = MainSplitViewController(
            windowModel: windowModel,
            page: PageView(
                model: model, window: windowModel, endTasks: endTasks, background: background, updates: updates),
            inspector: ProcessInspector(model: model, window: windowModel), width: opened)
        super.init(window: window)
        endTasks.window = window

        window.contentViewController = splitViewController

        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.searchItem]
        window.toolbar = toolbar
        // After the toolbar, which makes the window taller.
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)

        windowModel.toggleSummaryView = { [weak self] in self?.toggleSummaryView(nil) }
        window.setFrameAutosaveName("main")
        if !window.setFrameUsingName("main") { window.center() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(resized(_:)), name: NSWindow.didResizeNotification, object: window)
        window.delegate = self
        follow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func resized(_ note: Notification) {
        if let window { splitViewController.resized(to: window.frame.width) }
    }

    // Full screen counts from the start of its animation to the end of the one back: in between, the window's frame is
    // neither size, and not one for Summary View to keep.
    func windowWillEnterFullScreen(_ notification: Notification) { windowModel.isFullScreen = true }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { windowModel.isFullScreen = false }
    func windowDidExitFullScreen(_ notification: Notification) { windowModel.isFullScreen = false }

    /// Keeps the title, the search text and the window level in step with the model.
    private func follow() {
        withObservationTracking {
            window?.title = windowModel.page.title
            splitViewController.pageChanged()
            inspectorButton?.validate()
            showHold(windowModel.freeze.isOn && windowModel.page.isList)
            if let searchField, searchField.stringValue != windowModel.query {
                searchField.stringValue = windowModel.query
            }
            let level: NSWindow.Level = windowModel.alwaysOnTop && !updates.isShowing ? .floating : .normal
            if window?.level != level { window?.level = level }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    /// Says under the page's title why the list keeps still (SPEC 4.0): people who press Ctrl by accident see it too. Not
    /// for the moment that Ctrl+Tab or a Ctrl-click takes.
    private func showHold(_ held: Bool) {
        guard held != (holdNotice != nil) else { return }
        holdNotice?.cancel()
        holdNotice = nil
        guard held else {
            window?.subtitle = ""
            return
        }
        holdNotice = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.window?.subtitle = "Paused while you hold Ctrl" }
        }
    }

    // MARK: Summary View

    /// View → Summary View, or a double click in the Performance page's list (SPEC 4.3): the window shrinks to the small
    /// graphs, without sidebar and toolbar, and the same again restores it.
    @objc func toggleSummaryView(_ sender: Any?) {
        guard let window else { return }
        // One change on screen: hiding the toolbar draws the window at once, with the new list in the old size.
        CATransaction.begin()
        defer { CATransaction.commit() }
        if let frame = fullFrame {
            fullFrame = nil
            window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            window.collectionBehavior.remove(.fullScreenNone)
            window.toolbar?.isVisible = true
            // The display it was on may be gone.
            window.setFrame(
                WindowPlacement.restored(frame, in: NSScreen.screens.map(\.visibleFrame)), display: false)
            window.minSize = Self.minSize
            splitViewController.isSummary = false
            windowModel.summaryView = false
            // Setting the name also applies the frame saved under it.
            window.saveFrame(usingName: "main")
            window.setFrameAutosaveName("main")
        } else if canSummarise {
            let frame = window.frame
            fullFrame = frame
            // The small size is not the one to open with next time.
            window.saveFrame(usingName: "main")
            window.setFrameAutosaveName("")
            windowModel.summaryView = true
            splitViewController.isSummary = true
            window.toolbar?.isVisible = false
            window.collectionBehavior.insert(.fullScreenNone)
            window.minSize = NSSize(width: 200, height: 120)
            window.maxSize = NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude)
            // The page's own smallest width goes with its large graph.
            window.layoutIfNeeded()
            let size = window.frameRect(
                forContentRect: NSRect(origin: .zero, size: PerformancePage.summarySize(model.snapshot))
            ).size
            let area = (window.screen ?? NSScreen.main)?.visibleFrame ?? frame
            window.setFrame(WindowPlacement.shrunk(frame, to: size, in: area), display: true)
        }
    }

    private var canSummarise: Bool {
        windowModel.page == .performance && !windowModel.isFullScreen
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .flexibleSpace, Self.searchItem, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [
            Self.updateItem, Self.runTaskItem, Self.endTaskItem, Self.inspectorItem,
        ]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if identifier == Self.endTaskItem { return endTaskToolbarItem() }
        if identifier == Self.updateItem { return updateToolbarItem() }
        if identifier == Self.runTaskItem { return runTaskToolbarItem() }
        if identifier == Self.inspectorItem { return inspectorToolbarItem() }
        guard identifier == Self.searchItem else { return nil }
        let item = NSSearchToolbarItem(itemIdentifier: identifier)
        item.preferredWidthForSearchField = 360
        let field = item.searchField
        field.placeholderString = "Type a name, PID or bundle ID to search"
        field.sendsSearchStringImmediately = true
        field.delegate = self
        // The clear button and Escape change the text without a text-change notification; they send the action.
        field.target = self
        field.action = #selector(searched(_:))
        field.stringValue = windowModel.query
        searchField = field
        searchToolbarItem = item
        return item
    }

    /// The sidebar button stands beside the window's buttons, before the title, and stays in a narrow window: there it is
    /// the way to the other pages.
    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem, item.itemIdentifier == .toggleSidebar
        else { return }
        item.isNavigational = true
        item.visibilityPriority = .user
    }

    /// Adds Run new task and End task once the window's first frame is on screen, as the menu bar is built: made with
    /// the window, End task delayed that frame by about 18 ms (budget P6, 2026-12-21).
    func addTaskItems() {
        guard let toolbar = window?.toolbar, !toolbar.items.contains(where: { $0.itemIdentifier == Self.endTaskItem })
        else { return }
        toolbar.insertItem(withItemIdentifier: Self.runTaskItem, at: toolbar.items.count)
        toolbar.insertItem(withItemIdentifier: Self.endTaskItem, at: toolbar.items.count)
        toolbar.insertItem(withItemIdentifier: Self.inspectorItem, at: toolbar.items.count)
        splitViewController.windowShown()
        endTasks.readRestartedPrograms()
        followUpdates()
    }

    /// Shows the notice of a new version (SPEC 4.8) while there is one.
    private func followUpdates() {
        withObservationTracking {
            guard let toolbar = window?.toolbar else { return }
            let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.updateItem }
            if let title = updates.noticeTitle {
                if index == nil {
                    let first = toolbar.items.firstIndex { $0.itemIdentifier == Self.runTaskItem }
                    toolbar.insertItem(withItemIdentifier: Self.updateItem, at: first ?? toolbar.items.count)
                }
                let item = toolbar.items.first { $0.itemIdentifier == Self.updateItem }
                item?.title = title
                item?.label = title
            } else if let index {
                toolbar.removeItem(at: index)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followUpdates() }
        }
    }

    /// In the accent colour, as it is there only while there is a new version.
    private func updateToolbarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.updateItem)
        item.toolTip =
            UpdateInstaller() == .homebrew
            ? "Shows how to update TaskMan with Homebrew"
            : "Downloads and installs the new version, and opens TaskMan again"
        item.isBordered = true
        item.style = .prominent
        // In a narrow window End Task stays, and the notice goes behind the arrows with Run New Task.
        item.visibilityPriority = .low
        item.target = self
        item.action = #selector(installUpdate(_:))
        return item
    }

    @objc private func installUpdate(_ sender: Any?) { updates.install() }

    /// Run new task, left of End task as in Windows 11. In a narrow window it is the first to go: ⌘N stays.
    private func runTaskToolbarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.runTaskItem)
        item.label = "Run New Task"
        item.title = "Run New Task"
        item.toolTip = "Open an app, file or folder"
        item.isBordered = true
        item.visibilityPriority = .low
        item.target = self
        item.action = #selector(runNewTask(_:))
        return item
    }

    /// At the right end, over the inspector, as in Apple's apps. It answers itself whether it is enabled:
    /// AppKit kept its own `.toggleInspector`, and any item with that action, disabled whatever the split view controller
    /// answered (2026-12-24, macOS 27.3).
    private func inspectorToolbarItem() -> NSToolbarItem {
        let item = InspectorToolbarItem(itemIdentifier: Self.inspectorItem)
        item.canShow = { [splitViewController] in splitViewController.canShowInspector }
        inspectorButton = item
        item.label = "Inspector"
        item.image = NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: "Inspector")
        item.toolTip = "Show or hide the inspector. On a Force Touch trackpad, you can also press a row harder."
        item.isBordered = true
        item.target = splitViewController
        item.action = #selector(NSSplitViewController.toggleInspector(_:))
        return item
    }

    @objc func runNewTask(_ sender: Any?) {
        if let window { runTask.show(in: window) }
    }

    /// End task, at the right end as in Windows 11, with Force end in its menu (SPEC 4.5).
    private func endTaskToolbarItem() -> NSToolbarItem {
        let item = EndTaskToolbarItem(itemIdentifier: Self.endTaskItem)
        item.canEnd = { [endTasks] in endTasks.canEnd }
        item.restarts = { [endTasks] in endTasks.restarts }
        endTasks.canEndMayHaveChanged = { [weak item] in item?.validate() }
        item.label = "End Task"
        item.title = "End Task"
        item.toolTip = "End the selected tasks"
        item.target = self
        item.action = #selector(endTask(_:))
        let menu = NSMenu()
        menu.addItem(withTitle: "Force End…", action: #selector(forceEnd(_:)), keyEquivalent: "").target = self
        item.menu = menu
        return item
    }

    @objc private func endTask(_ sender: Any?) { endTasks.end(.end) }
    @objc private func forceEnd(_ sender: Any?) { endTasks.end(.force) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) { return windowModel.page == .performance && model.snapshot != nil }
        if menuItem.action == #selector(toggleSummaryView(_:)) {
            menuItem.state = windowModel.summaryView ? .on : .off
            return windowModel.summaryView || canSummarise
        }
        return endTasks.canEnd && !endTasks.restarts  // Force End
    }

    /// Edit → Copy on the Performance page: the selected resource's figures as text (SPEC 4.3). A text field with the
    /// focus copies its own selection first.
    @objc func copy(_ sender: Any?) { PerformancePage.copyFigures(model: model, window: windowModel) }

    // MARK: Search

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        searched(field)
    }

    @objc private func searched(_ field: NSSearchField) {
        if windowModel.query != field.stringValue { windowModel.query = field.stringValue }
    }

    /// Edit → Find (⌘F).
    /// ⌘F. The standard item's own way in: in a narrow window, where the toolbar shows the search as a button,
    /// it opens the field first.
    func focusSearch() {
        // Summary View has no toolbar.
        if windowModel.summaryView { toggleSummaryView(nil) }
        searchToolbarItem?.beginSearchInteraction()
    }
}

private final class InspectorToolbarItem: NSToolbarItem {
    var canShow: () -> Bool = { false }

    override func validate() { isEnabled = canShow() }
}

/// AppKit never asks the target of a toolbar item with a menu whether it is enabled, so this one answers itself
/// (seen 2026-12-22, macOS 27.3: End Task stayed enabled with nothing selected).
private final class EndTaskToolbarItem: NSMenuToolbarItem {
    var canEnd: () -> Bool = { false }

    var restarts: () -> Bool = { false }

    override func validate() {
        isEnabled = canEnd()
        let restarts = restarts()
        let now = restarts ? "Restart" : "End Task"
        guard title != now else { return }
        title = now
        label = now
        toolTip = restarts ? "End the selected tasks; macOS starts them again" : "End the selected tasks"
        // Its menu holds only Force End, which Restart replaces.
        showsIndicator = !restarts
    }
}
