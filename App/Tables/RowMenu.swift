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
    /// Show in Finder (Windows' "Open file location"): reveals every path in one Finder window.
    static func addShowInFinder(to menu: NSMenu, paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        menu.addItem(
            ActionMenuItem("Show in Finder", enabled: !urls.isEmpty) {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            })
    }
}
