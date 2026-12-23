// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, state: NSControl.StateValue = .off, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: enabled ? #selector(run) : nil, keyEquivalent: "")
        target = self
        self.state = state
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// Items both tables' row menus share (SPEC 4.0).
@MainActor
enum RowMenu {
    /// End task and Force end (SPEC 4.5), first as in Windows. "…" marks the ones that always ask.
    /// - endTrees: End Process Tree, on the Details page. Left out where Restart shows, like Force end.
    static func addEndCommands(
        to menu: NSMenu, endTasks: EndTasks?, alwaysAsks: Bool, endTrees: (() -> Void)? = nil
    ) {
        let enabled = endTasks?.canEnd == true
        let restarts = endTasks?.restarts == true
        let title = restarts ? "Restart" : "End Task"
        menu.addItem(
            ActionMenuItem(alwaysAsks ? "\(title)…" : title, enabled: enabled) { [weak endTasks] in
                endTasks?.end(.end)
            })
        if !restarts {
            menu.addItem(ActionMenuItem("Force End…", enabled: enabled) { [weak endTasks] in endTasks?.end(.force) })
        }
        if let endTrees, !restarts {
            menu.addItem(ActionMenuItem("End Process Tree…", enabled: enabled, handler: endTrees))
        }
        menu.addItem(.separator())
    }

    /// Show in Finder (Windows' "Open file location"): reveals every path in one Finder window.
    static func addShowInFinder(to menu: NSMenu, title: String = "Show in Finder", paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        menu.addItem(
            ActionMenuItem(title, enabled: !urls.isEmpty) {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            })
    }
}
