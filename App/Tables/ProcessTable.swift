// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Details page's table (SPEC 4.2): every process, flat or as a tree under its parents. `TaskOutlineCoordinator` is
/// the table; this is its rows, cells and menus.
struct ProcessTable: NSViewRepresentable {
    let snapshot: Snapshot?
    let mode: ProcessListMode
    let query: String
    /// While the user holds Ctrl (`TaskOutlineCoordinator.keeps`).
    let keepFrom: UInt64?
    let endTasks: EndTasks
    /// A process to select and scroll to (Go to Details, SPEC 4.1); `selected` is called once it is.
    let select: pid_t?
    let selected: @MainActor () -> Void
    /// Called instead when the search hides that process, so the search can be cleared.
    let hiddenBySearch: @MainActor () -> Void
    /// Called with what the shown columns need the sampler to read.
    let columnsShown: (ProcessDetails) -> Void
    let selectionChanged: (ListSelection) -> Void

    func makeCoordinator() -> ProcessTableCoordinator { ProcessTableCoordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ProcessTableCoordinator) {
        coordinator.dismantle()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        // "processes" until 0.1.0: its saved layouts would put Status, a default column since, last.
        let scroll = coordinator.makeTable(
            autosaveName: "details", minColumnWidth: 40, endTasks: endTasks, columnsShown: columnsShown,
            selectionChanged: selectionChanged
        ) { $0.usesAlternatingRowBackgroundColors = true }
        UserNames.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.answersArrived() }
        Publishers.names.observe(coordinator) { [weak coordinator] in coordinator?.answersArrived() }
        BundleIDs.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.bundleIDsArrived() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(snapshot: snapshot, mode: mode, query: query, keepFrom: keepFrom)
        reveal(in: context.coordinator)
    }

    /// Go to Details: selects the process, now or once the list has it.
    private func reveal(in coordinator: ProcessTableCoordinator) {
        coordinator.retryReveal = nil
        guard let select else { return }
        switch coordinator.reveal(select) {
        // An exited process ends the request as a shown one does.
        case .shown, .gone: DispatchQueue.main.async { [selected] in selected() }
        case .hiddenBySearch: DispatchQueue.main.async { [hiddenBySearch] in hiddenBySearch() }
        // The next snapshot tries again, but with updates paused there is none.
        case .notYet:
            coordinator.retryReveal = { [weak coordinator] in
                if let coordinator { reveal(in: coordinator) }
            }
        }
    }
}

extension ProcessColumn: TaskColumn {
    /// The columns shown at first are 800 points together, with the space between them: the default window's list.
    var width: CGFloat {
        switch self {
        case .name: 184
        case .pid: 54
        case .user: 90
        case .cpu: 60
        case .memory: 82
        case .threads: 60
        case .diskRead, .diskWrite: 94
        case .status: 100
        case .network: 94
        case .gpu: 60
        case .cpuTime: 84
        case .commandLine: 320
        case .kind: 95
        case .publisher: 190
        case .preventsSleep: 115
        }
    }
}

@MainActor
final class ProcessTableCoordinator: TaskOutlineCoordinator<pid_t, ProcessColumn> {
    private let stability = SortStability(cores: ProcessInfo.processInfo.activeProcessorCount)
    private var snapshot: Snapshot?
    private var mode = ProcessListMode.flat
    /// The mode the rows on screen were made for.
    private var shownMode: ProcessListMode?
    private var query = ""
    private var sort = ProcessSort.cpuDescending
    private var listing: ProcessListing?
    private var byPID: [pid_t: ProcessSample] = [:]
    /// Rows the user collapsed in tree mode; every other row is expanded.
    private var collapsed = Set<pid_t>()
    /// Set when user names or publishers arrive: every cell on hand is looked at again.
    private var answersChanged = false
    /// Processes the search may still find: their bundle IDs were not read yet when the rows were made.
    private var unreadBundleIDs = Set<pid_t>()
    /// Tries Go to Details again, while it waits for a bundle ID.
    var retryReveal: (() -> Void)?
    /// Blank until the name is looked up, a moment after a user is first seen.
    private let userName: (uid_t) -> String = { UserNames.shared.known($0) ?? "" }
    /// Likewise.
    private let publisher: (ProcessSample) -> String = { $0.path.flatMap(Publishers.names.known) ?? "" }
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    func update(snapshot new: Snapshot?, mode: ProcessListMode, query: String, keepFrom: UInt64?) {
        let snapshot = keeps(self.snapshot, from: keepFrom) ? self.snapshot : new
        guard snapshot?.completedNanos != self.snapshot?.completedNanos || mode != self.mode || query != self.query
        else {
            return
        }
        self.snapshot = snapshot
        self.mode = mode
        self.query = query
        refresh()
    }

    override func rebuild() {
        guard let snapshot else { return }
        let previous = byPID
        var byPID: [pid_t: ProcessSample] = [:]
        byPID.reserveCapacity(snapshot.processes.count)
        for p in snapshot.processes { byPID[p.pid] = p }
        self.byPID = byPID
        collapsed.formIntersection(byPID.keys)
        selected.formIntersection(byPID.keys)

        var unread = Set<pid_t>()
        let listing = ProcessListing(
            processes: snapshot.processes, mode: mode, sort: sort, query: query, userName: userName,
            publisher: publisher,
            bundleID: { p in
                if let id = BundleIDs.shared.known(of: p) { return id }
                unread.insert(p.pid)
                return nil
            }, stability: stability)
        unreadBundleIDs = unread
        self.listing = listing
        let rows = listing.rows(collapsed: mode == .tree ? collapsed : [])
        let parents = Set(rows.lazy.filter(\.hasChildren).map(\.pid))
        let redrawAll = answersChanged
        answersChanged = false
        let modeChanged = mode != shownMode
        shownMode = mode
        show(
            RowTree(rows.map { ($0.pid, $0.depth) }), expandable: parents, open: parents.subtracting(collapsed),
            reload: modeChanged,
            changed: { pid in
                guard !redrawAll, let now = byPID[pid], let then = previous[pid] else { return true }
                return then.usage != now.usage || then.rates != now.rates || then.name != now.name
                    || then.state != now.state || then.preventsSleep != now.preventsSleep
                    || then.gpu != now.gpu || then.network != now.network
                    || then.commandLine != now.commandLine || then.isTranslated != now.isTranslated
            })
    }

    override func sort(by column: ProcessColumn, ascending: Bool) {
        sort = ProcessSort(column: column, ascending: ascending)
    }

    override func setOpen(_ pid: pid_t, _ open: Bool, all: Bool) {
        var rows = [pid]
        while let row = rows.popLast() {
            let children = listing?.children[row] ?? []
            if open { collapsed.remove(row) } else if !children.isEmpty { collapsed.insert(row) }
            if all { rows += children }
        }
    }

    enum Reveal { case shown, hiddenBySearch, notYet, gone }

    /// Selects `pid` and scrolls to it, clearing the selection elsewhere. In tree mode its collapsed ancestors are
    /// expanded first. A process missing from a list that has processes has exited: the request ends there, so a
    /// later process given the same pid is never selected in its place.
    func reveal(_ pid: pid_t) -> Reveal {
        guard byPID[pid] != nil else { return byPID.isEmpty ? .notYet : .gone }
        if mode == .tree {
            let closed = collapsed.intersection(ProcessListing.ancestors(of: pid, in: byPID))
            collapsed.subtract(closed)
            if !closed.isEmpty { refresh() }
        }
        if reveal(row: pid) { return .shown }
        return query.isEmpty || unreadBundleIDs.contains(pid) ? .notYet : .hiddenBySearch
    }

    override func listSelection() -> ListSelection { ListSelection(pids: selectedIDs()) }

    override var endTrigger: EndTrigger { .detailsPage }

    override func endRequests() -> [EndRequest] {
        selectedIDs().compactMap { byPID[$0].map(EndRequest.init(process:)) }
    }

    // MARK: Menus

    override func addRowCommands(to menu: NSMenu) {
        RowMenu.addEndCommands(to: menu, endTasks: endTasks, alwaysAsks: true) { [weak self] in
            guard let self, let snapshot else { return }
            endTasks?.endTrees(of: selectedIDs(), processes: snapshot.processes)
        }
        RowMenu.addShowInFinder(to: menu, paths: selectedIDs().compactMap { byPID[$0]?.path })
    }

    // MARK: Cells

    /// A PID has up to five digits, wider than its title: never cut short, also at a width saved before.
    override func total(of column: ProcessColumn) -> (now: String?, widest: String?) {
        (nil, column == .pid ? "99999" : nil)
    }

    override func name(of pid: pid_t) -> String? { byPID[pid]?.name }

    override func configure(_ cell: TableCell, column: ProcessColumn, id pid: pid_t) {
        guard let process = byPID[pid] else { return }
        cell.show(
            ProcessFormat.text(column, of: process, userName: userName, publisher: publisher, cores: cores),
            full: column == .commandLine ? process.commandLine : nil)
        if column == .name { cell.showIcon(ProcessIcons.shared.icon(forPID: pid), reserve: true) }
    }

    /// User names or publishers were looked up in the background: shows them, and sorts by them if the list is.
    func answersArrived() {
        answersChanged = true
        refresh()
    }

    /// Bundle IDs were read in the background: only a search uses them.
    func bundleIDsArrived() {
        guard !query.isEmpty else { return }
        refresh()
        retryReveal?()
    }
}
