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
    /// The sidebar shows icons without names (`MainSplitViewController`).
    var sidebarShowsIcons = false
    /// Opens the Settings window, from the sidebar's button.
    @ObservationIgnored var showSettings: () -> Void = {}
    /// The Performance page's selected graph.
    var resource: PerformanceResource = .cpu
    /// Change Graph To → Logical Processors (SPEC 4.3), kept after a relaunch.
    var showsCores: Bool {
        didSet { UserDefaults.standard.set(showsCores, forKey: Self.showsCoresKey) }
    }

    /// Window → Always on Top.
    var alwaysOnTop: Bool {
        didSet { UserDefaults.standard.set(alwaysOnTop, forKey: Self.alwaysOnTopKey) }
    }

    private static let alwaysOnTopKey = "alwaysOnTop"
    private static let showsCoresKey = "performance.logicalProcessors"

    init() {
        showsCores = UserDefaults.standard.bool(forKey: Self.showsCoresKey)
        alwaysOnTop = UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey)
    }

    /// The selected graph, or CPU once its disk or network is gone.
    func shownResource(in snapshot: Snapshot?) -> PerformanceResource {
        PerformanceResource.all(in: snapshot?.system).contains(resource) ? resource : .cpu
    }

    /// Ctrl+Tab and Ctrl+Shift+Tab: the next or previous page, wrapping around.
    func step(_ offset: Int) {
        let pages = Page.built
        let index = pages.firstIndex(of: page)!
        page = pages[(index + offset + pages.count) % pages.count]
    }

    func goToDetails(_ pid: pid_t) {
        detailsSelection = pid
        page = .details
    }
}
