// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// The menu-bar item (SPEC 4.7): shows or hides the window, installs an update that was found, and quits. No live
/// figures, so it costs nothing while the window is closed.
@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let updates: Updates
    private let show: () -> Void
    private let hide: () -> Void
    private let windowShown: () -> Bool

    init(
        updates: Updates, show: @escaping () -> Void, hide: @escaping () -> Void, windowShown: @escaping () -> Bool
    ) {
        self.updates = updates
        self.show = show
        self.hide = hide
        self.windowShown = windowShown
        super.init()
        let image = NSImage(systemSymbolName: "waveform.path.ecg.rectangle", accessibilityDescription: "TaskMan")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "TaskMan"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if windowShown() {
            menu.addItem(ActionMenuItem("Hide TaskMan", handler: hide))
        } else {
            let item = ActionMenuItem("Show TaskMan", handler: show)
            item.keyEquivalent = "\u{1b}"
            item.keyEquivalentModifierMask = [.control, .shift]
            menu.addItem(item)
        }
        if let notice = updates.noticeTitle {
            menu.addItem(.separator())
            menu.addItem(ActionMenuItem(notice, enabled: updates.canCheck, handler: updates.install))
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit TaskMan", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }
}
