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
    var page: Page = BenchMode.page ?? .processes {
        didSet {
            // The other pages have no Summary View.
            if summaryView && page != .performance { toggleSummaryView() }
            if isPeeking && page != oldValue { showsInspector = false }
        }
    }
    /// One search for whichever page is shown.
    var query = ""
    /// Holding Ctrl keeps the lists still (SPEC 4.0).
    let freeze = ListFreeze()
    let startup = StartupList()
    /// A process for the Details page to select and scroll to (Go to Details, SPEC 4.1).
    var detailsSelection: pid_t?
    /// The rows selected in the list, for the inspector.
    var selection = ListSelection()
    /// The inspector is on screen, also while it slides away. Without this it would go on reading its process when closed.
    var isInspectorOpen = false
    /// The inspector shows what a Force click asked for, even if it was open before: the next ordinary click in the list or
    /// another page closes it, and a relaunch does not bring it back.
    @ObservationIgnored var isPeeking = false {
        didSet { saveShowsInspector() }
    }
    /// View → Show Inspector, kept after a relaunch. It shows beside the lists only.
    var showsInspector: Bool {
        didSet {
            if !showsInspector { isPeeking = false }
            saveShowsInspector()
        }
    }
    /// The sidebar shows icons without names (`MainSplitViewController`).
    var sidebarShowsIcons = false
    /// The Performance page's selected graph.
    var resource: PerformanceResource = .cpu
    /// Summary View (SPEC 4.3): the window holds only the list of small graphs. Not kept after a relaunch.
    /// `MainWindowController` sets it, with the window's size.
    var summaryView = false
    /// In full screen, and on the way in and out, there is no Summary View. `MainWindowController` keeps this up to date.
    var isFullScreen = false
    @ObservationIgnored var toggleSummaryView: () -> Void = {}
    /// Change Graph To → Logical Processors (SPEC 4.3), kept after a relaunch.
    var showsCores: Bool {
        didSet { UserDefaults.standard.set(showsCores, forKey: Self.showsCoresKey) }
    }

    /// Window → Always on Top.
    var alwaysOnTop: Bool {
        didSet { UserDefaults.standard.set(alwaysOnTop, forKey: Self.alwaysOnTopKey) }
    }

    private static let showsInspectorKey = "inspector.shown"
    private static let alwaysOnTopKey = "alwaysOnTop"
    private static let showsCoresKey = "performance.logicalProcessors"

    private func saveShowsInspector() {
        UserDefaults.standard.set(showsInspector && !isPeeking, forKey: Self.showsInspectorKey)
    }

    init() {
        showsInspector = UserDefaults.standard.bool(forKey: Self.showsInspectorKey)
        showsCores = UserDefaults.standard.bool(forKey: Self.showsCoresKey)
        alwaysOnTop = UserDefaults.standard.bool(forKey: Self.alwaysOnTopKey)
    }

    /// The selected graph, or CPU once its disk or network is gone.
    func shownResource(in snapshot: Snapshot?) -> PerformanceResource {
        PerformanceResource.all(in: snapshot?.system).contains(resource) ? resource : .cpu
    }

    /// Ctrl+Tab and Ctrl+Shift+Tab: the next or previous page, wrapping around. From Settings, the first or the last.
    func step(_ offset: Int) {
        let pages = Page.built
        let index = pages.firstIndex(of: page) ?? (offset > 0 ? -1 : 0)
        page = pages[(index + offset + pages.count) % pages.count]
    }

    func goToDetails(_ pid: pid_t) {
        detailsSelection = pid
        page = .details
    }
}

/// What is selected in a list: its processes, and for a group on the Processes page its name, as its main process stands
/// for it.
struct ListSelection: Equatable {
    var pids: [pid_t] = []
    var group: String?
}
