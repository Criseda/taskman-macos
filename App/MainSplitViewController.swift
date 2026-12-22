// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The main window's sidebar and page. A standard split view, except that the sidebar button and ⌃⌘S leave the pages'
/// icons when they hide the sidebar (`SidebarLayout`, SPEC 4.0).
///
/// The icons are a strip at the left of the page (`IconStrip`), not a narrow sidebar: to the split view the sidebar is
/// then collapsed, so the window's buttons, the sidebar button and the title stand side by side as in Notes. A narrow
/// sidebar ended right beside the green button and pushed the sidebar button into the toolbar's overflow menu.
@MainActor
final class MainSplitViewController: NSSplitViewController {
    private var sidebar: SidebarLayout
    private let sidebarItem: NSSplitViewItem
    private let windowModel: WindowModel
    private var collapseObservation: NSKeyValueObservation?
    /// While this class changes the sidebar itself, so that only the user's dragging counts as a choice.
    private var applying = false

    private static let iconsKey = "sidebar.iconsOnly"

    /// - width: the window's, so the first frame already shows the right sidebar.
    init(windowModel: WindowModel, page: some View, width: CGFloat) {
        self.windowModel = windowModel
        sidebar = SidebarLayout(width: width, prefersIcons: UserDefaults.standard.bool(forKey: Self.iconsKey))
        sidebarItem = NSSplitViewItem(
            sidebarWithViewController: NSHostingController(rootView: SidebarView(window: windowModel)))
        super.init(nibName: nil, bundle: nil)
        sidebarItem.minimumThickness = 160
        sidebarItem.maximumThickness = 260
        sidebarItem.canCollapse = true
        addSplitViewItem(sidebarItem)
        addSplitViewItem(NSSplitViewItem(viewController: NSHostingController(rootView: page)))
        // Keeps the sidebar's width after a relaunch.
        splitView.autosaveName = "main"
        apply(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Before the first layout the split view restores its saved widths, and with them a sidebar that was open: apply the
    /// choice again, and only then take a change for the user's dragging.
    override func viewWillAppear() {
        super.viewWillAppear()
        apply(animated: false)
        guard collapseObservation == nil else { return }
        collapseObservation = sidebarItem.observe(\.isCollapsed) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.collapseChanged() }
        }
    }

    override func toggleSidebar(_ sender: Any?) {
        sidebar.toggle()
        changed()
    }

    /// The window was resized.
    func resized(to width: CGFloat) {
        let mode = sidebar.mode
        sidebar.resize(to: width)
        if sidebar.mode != mode { apply(animated: false) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard item.action == #selector(toggleSidebar(_:)) else { return super.validateUserInterfaceItem(item) }
        (item as? NSMenuItem)?.title = sidebar.mode == .labels ? "Collapse Sidebar" : "Expand Sidebar"
        return true
    }

    /// The user dragged the sidebar's edge until it closed, or opened it again.
    private func collapseChanged() {
        let open = !sidebarItem.isCollapsed
        guard !applying, open != (sidebar.mode == .labels) else { return }
        sidebar.drag(open: open)
        changed()
    }

    private func changed() {
        UserDefaults.standard.set(sidebar.prefersIcons, forKey: Self.iconsKey)
        apply(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func apply(animated: Bool) {
        let icons = sidebar.mode == .icons
        if windowModel.sidebarShowsIcons != icons { windowModel.sidebarShowsIcons = icons }
        let collapsed = sidebar.mode != .labels
        guard sidebarItem.isCollapsed != collapsed else { return }
        applying = true
        guard animated else {
            sidebarItem.isCollapsed = collapsed
            applying = false
            return
        }
        NSAnimationContext.runAnimationGroup { _ in
            sidebarItem.animator().isCollapsed = collapsed
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.applying = false }
        }
    }
}
