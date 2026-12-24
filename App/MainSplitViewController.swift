// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The main window's sidebar and page. There is one sidebar: the sidebar button, ⌃⌘S and dragging its edge make it
/// narrow enough that only the icons are left, which stay where they are (`SidebarLayout`, SPEC 4.0).
///
/// It starts below the title bar, as in Windows 11 (the window has no full-size content), so its edge never runs between
/// the window's buttons, and the sidebar button beside them does not move.
@MainActor
final class MainSplitViewController: NSSplitViewController {
    private var sidebar: SidebarLayout
    private let sidebarItem: NSSplitViewItem
    private let windowModel: WindowModel
    /// The width with names, kept after a relaunch.
    private var labelsWidth: CGFloat
    private var widthBeforeDrag: CGFloat?
    /// While this class moves the edge itself, so that only the user's dragging counts as a choice.
    private var applying = false
    private var slide: (link: CADisplayLink, from: CGFloat, start: CFTimeInterval)?
    /// Summary View (SPEC 4.3) has no sidebar, whatever the window's width; without it the sidebar is as it was.
    var isSummary = false {
        didSet {
            guard isSummary != oldValue else { return }
            apply(animated: false)
            showInspector(animated: false)
        }
    }
    /// Made when first shown: it costs the launch nothing (budget P6).
    private var inspectorItem: NSSplitViewItem?
    private let inspector: () -> NSViewController
    private var isWindowShown = false

    private static let iconsKey = "sidebar.iconsOnly"
    private static let widthKey = "sidebar.width"
    private static let iconsWidth: CGFloat = 56
    static let slideDuration = 0.2
    private static let labelsWidths: ClosedRange<CGFloat> = 160...260

    /// - width: the window's, so the first frame already shows the right sidebar.
    init(windowModel: WindowModel, page: some View, inspector: some View, width: CGFloat) {
        self.windowModel = windowModel
        self.inspector = {
            let controller = NSHostingController(rootView: inspector)
            controller.sizingOptions = []
            return controller
        }
        sidebar = SidebarLayout(width: width, prefersIcons: UserDefaults.standard.bool(forKey: Self.iconsKey))
        let saved = UserDefaults.standard.double(forKey: Self.widthKey)
        labelsWidth = min(max(saved, Self.labelsWidths.lowerBound), Self.labelsWidths.upperBound)
        sidebarItem = NSSplitViewItem(
            sidebarWithViewController: NSHostingController(rootView: SidebarView(window: windowModel)))
        super.init(nibName: nil, bundle: nil)
        sidebarItem.canCollapse = true  // for a narrow window; dragging stops at the icons
        sidebarItem.canCollapseFromWindowResize = false
        // Exactly the first frame's width; the user can drag it once the window is on screen.
        sidebarItem.minimumThickness = thickness(sidebar.mode)
        sidebarItem.maximumThickness = thickness(sidebar.mode)
        addSplitViewItem(sidebarItem)
        addSplitViewItem(NSSplitViewItem(viewController: NSHostingController(rootView: page)))
        sidebarItem.isCollapsed = sidebar.mode == .hidden
        windowModel.sidebarShowsIcons = sidebar.mode != .labels
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidAppear() {
        super.viewDidAppear()
        sidebarItem.minimumThickness = Self.iconsWidth
        sidebarItem.maximumThickness = Self.labelsWidths.upperBound
    }

    override func toggleSidebar(_ sender: Any?) {
        guard !isSummary else { return }
        sidebar.toggle()
        changed()
        apply(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // MARK: Inspector

    /// Beside the lists, whose selection it describes.
    var canShowInspector: Bool { windowModel.page.isList && !isSummary }
    private var showsInspector: Bool { windowModel.showsInspector && canShowInspector }

    /// Without an inspector item yet, AppKit says no, which turns off the toolbar's button and the menu's command.
    override func responds(to selector: Selector!) -> Bool {
        selector == #selector(toggleInspector(_:)) || super.responds(to: selector)
    }

    override func toggleInspector(_ sender: Any?) {
        guard canShowInspector else { return }
        windowModel.showsInspector.toggle()
        showInspector(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// A Force click on a row.
    @objc func peek(_ sender: Any?) {
        guard canShowInspector else { return }
        windowModel.isPeeking = true
        if !windowModel.showsInspector { toggleInspector(sender) }
    }

    /// A Force click on the row that was selected already: a second one closes what the first opened.
    @objc func togglePeek(_ sender: Any?) {
        if windowModel.isPeeking { toggleInspector(sender) } else { peek(sender) }
    }

    /// An ordinary click in the list. Without a Force click before it, an inspector opened with the button or menu stays.
    @objc func endPeek(_ sender: Any?) {
        if windowModel.isPeeking { toggleInspector(sender) }
    }

    func windowShown() {
        isWindowShown = true
        showInspector(animated: false)
    }

    func pageChanged() { showInspector(animated: false) }

    private func showInspector(animated: Bool) {
        let shows = showsInspector
        guard isWindowShown, shows != (inspectorItem.map { !$0.isCollapsed } ?? false) else { return }
        let item: NSSplitViewItem
        if let inspectorItem {
            item = inspectorItem
        } else {
            item = NSSplitViewItem(inspectorWithViewController: inspector())
            item.minimumThickness = 240
            item.maximumThickness = 400
            // Only the button and the menu hide it, so that they always say what it is.
            item.canCollapse = false
            item.isCollapsed = true
            addSplitViewItem(item)
            splitView.layoutSubtreeIfNeeded()
            inspectorItem = item
        }
        if shows { windowModel.isInspectorOpen = true }
        guard animated else {
            item.isCollapsed = !shows
            windowModel.isInspectorOpen = shows
            return
        }
        NSAnimationContext.runAnimationGroup { _ in
            item.animator().isCollapsed = !shows
        } completionHandler: { [weak self] in
            // It may have been opened again meanwhile.
            MainActor.assumeIsolated { self.map { $0.windowModel.isInspectorOpen = $0.showsInspector } }
        }
    }

    /// The window was resized.
    func resized(to width: CGFloat) {
        guard !isSummary else { return }
        let mode = sidebar.mode
        sidebar.resize(to: width)
        if sidebar.mode != mode { apply(animated: false) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleInspector(_:)) {
            (item as? NSMenuItem)?.title = showsInspector ? "Hide Inspector" : "Show Inspector"
            return canShowInspector
        }
        guard item.action == #selector(toggleSidebar(_:)) else { return super.validateUserInterfaceItem(item) }
        (item as? NSMenuItem)?.title = sidebar.mode == .labels ? "Collapse Sidebar" : "Expand Sidebar"
        return !isSummary
    }

    /// The user drags the edge: it stays where the names fit, and jumps to the icons' width where they do not.
    override func splitView(
        _ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat, ofSubviewAt index: Int
    ) -> CGFloat {
        guard index == 0, !applying else { return proposed }
        if widthBeforeDrag == nil {
            widthBeforeDrag = labelsWidth
            // Runs once the mouse is up: dragging keeps the run loop in another mode.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.widthBeforeDrag = nil
                    self?.changed()
                }
            }
        }
        let open = proposed > (Self.iconsWidth + Self.labelsWidths.lowerBound) / 2
        // Dragged shut, the sidebar opens again as wide as it was.
        labelsWidth =
            open
            ? min(max(proposed.rounded(), Self.labelsWidths.lowerBound), Self.labelsWidths.upperBound)
            : widthBeforeDrag ?? labelsWidth
        if open != (sidebar.mode == .labels) { sidebar.drag(open: open) }
        if windowModel.sidebarShowsIcons == open { windowModel.sidebarShowsIcons = !open }
        return open ? labelsWidth : Self.iconsWidth
    }

    private func thickness(_ mode: SidebarLayout.Mode) -> CGFloat {
        mode == .labels ? labelsWidth : Self.iconsWidth
    }

    private func changed() {
        UserDefaults.standard.set(sidebar.prefersIcons, forKey: Self.iconsKey)
        UserDefaults.standard.set(labelsWidth, forKey: Self.widthKey)
    }

    private func apply(animated: Bool) {
        let icons = sidebar.mode != .labels
        if windowModel.sidebarShowsIcons != icons { windowModel.sidebarShowsIcons = icons }
        endSlide()
        applying = true
        let hidden = isSummary || sidebar.mode == .hidden
        let wasHidden = sidebarItem.isCollapsed
        if wasHidden != hidden { sidebarItem.isCollapsed = hidden }
        if hidden || wasHidden || !animated {
            if !hidden { splitView.setPosition(thickness(sidebar.mode), ofDividerAt: 0) }
            applying = false
            return
        }
        // AppKit animates only a sidebar that hides, not its width.
        let link = splitView.displayLink(target: self, selector: #selector(slideOn(_:)))
        slide = (link, sidebarItem.viewController.view.frame.width, CACurrentMediaTime())
        link.add(to: .main, forMode: .common)
    }

    @objc private func slideOn(_ link: CADisplayLink) {
        guard let slide else { return }
        let time = min(max((link.targetTimestamp - slide.start) / Self.slideDuration, 0), 1)
        let eased = time * time * (3 - 2 * time)
        let end = thickness(sidebar.mode)
        splitView.setPosition((slide.from + (end - slide.from) * eased).rounded(), ofDividerAt: 0)
        if time == 1 { endSlide() }
    }

    private func endSlide() {
        slide?.link.invalidate()
        slide = nil
        applying = false
    }
}
