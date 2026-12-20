// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation
import TaskManKit

/// What the main window shows, shared by the window and its menus: the page, the search, and the window settings
/// kept after a relaunch (SPEC 4.0).
@MainActor
@Observable
final class WindowModel {
    /// TaskMan opens on the Processes page (SPEC 4.0).
    var page: Page = .processes
    /// One search for whichever page is shown.
    var query = ""
    /// A process for the Details page to select and scroll to (Go to Details, SPEC 4.1).
    var detailsSelection: pid_t?

    /// The sidebar's ☰ button, or View → Collapse Sidebar (⌃⌘S): collapsed, it shows the pages' icons only.
    var sidebarExpanded: Bool {
        didSet { UserDefaults.standard.set(!sidebarExpanded, forKey: Self.sidebarCollapsedKey) }
    }
    /// Window → Always on Top.
    var alwaysOnTop: Bool {
        didSet { UserDefaults.standard.set(alwaysOnTop, forKey: Self.alwaysOnTopKey) }
    }

    private static let sidebarCollapsedKey = "sidebarCollapsed"
    private static let alwaysOnTopKey = "alwaysOnTop"

    init() {
        sidebarExpanded = !UserDefaults.standard.bool(forKey: Self.sidebarCollapsedKey)
        alwaysOnTop = UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey)
    }

    /// Ctrl+Tab and Ctrl+Shift+Tab: the next or previous page, wrapping around.
    func step(_ offset: Int) {
        let pages = Page.allCases
        let index = pages.firstIndex(of: page)!
        page = pages[(index + offset + pages.count) % pages.count]
    }

    func goToDetails(_ pid: pid_t) {
        detailsSelection = pid
        page = .details
    }
}
