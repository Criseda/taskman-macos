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
    /// Called with whether the Threads column is shown: thread counts cost the sampler a call per process.
    let threadsShown: (Bool) -> Void

    func makeCoordinator() -> ProcessTableCoordinator { ProcessTableCoordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ProcessTableCoordinator) {
        coordinator.dismantle()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = coordinator.makeTable(autosaveName: "processes", minColumnWidth: 40, endTasks: endTasks) { table in
            table.usesAlternatingRowBackgroundColors = true
            // Right-click the header to show or hide columns (all but Name); the autosave keeps the choice.
            let menu = NSMenu()
            menu.delegate = coordinator
            table.headerView?.menu = menu
        }
        UserNames.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.userNamesArrived() }
        BundleIDs.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.bundleIDsArrived() }
        coordinator.threadsShown = threadsShown
        coordinator.reportThreadsShown()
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
    static var firstSort: Self { .cpu }

    var width: CGFloat {
        switch self {
        case .name: 240
        case .pid: 60
        case .user: 90
        case .cpu: 60
        case .memory: 80
        case .threads: 60
        case .diskRead, .diskWrite: 90
        }
    }
}

@MainActor
final class ProcessTableCoordinator: TaskOutlineCoordinator<pid_t, ProcessColumn> {
    var threadsShown: (Bool) -> Void = { _ in }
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
    /// Set when user names arrive: every User cell on hand is drawn again.
    private var userNamesChanged = false
    /// Processes the search may still find: their bundle IDs were not read yet when the rows were made.
    private var unreadBundleIDs = Set<pid_t>()
    /// Tries Go to Details again, while it waits for a bundle ID.
    var retryReveal: (() -> Void)?
    /// Blank until the name is looked up, a moment after a user is first seen.
    private let userName: (uid_t) -> String = { UserNames.shared.known($0) ?? "" }
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    func update(snapshot new: Snapshot?, mode: ProcessListMode, query: String, keepFrom: UInt64?) {
        let snapshot = keeps(self.snapshot, from: keepFrom) ? self.snapshot : new
        guard snapshot?.timeNanos != self.snapshot?.timeNanos || mode != self.mode || query != self.query else {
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
            bundleID: { p in
                if let id = BundleIDs.shared.known(of: p) { return id }
                unread.insert(p.pid)
                return nil
            }, stability: stability)
        unreadBundleIDs = unread
        self.listing = listing
        let rows = listing.rows(collapsed: mode == .tree ? collapsed : [])
        let parents = Set(rows.lazy.filter(\.hasChildren).map(\.pid))
        let redrawAll = userNamesChanged
        userNamesChanged = false
        let modeChanged = mode != shownMode
        shownMode = mode
        show(
            RowTree(rows.map { ($0.pid, $0.depth) }), expandable: parents, open: parents.subtracting(collapsed),
            reload: modeChanged,
            changed: { pid in
                guard !redrawAll, let now = byPID[pid], let then = previous[pid] else { return true }
                return then.usage != now.usage || then.rates != now.rates || then.name != now.name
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

    override func addHeaderCommands(to menu: NSMenu) {
        for column in table?.tableColumns ?? [] where column.identifier.rawValue != ProcessColumn.name.rawValue {
            menu.addItem(
                ActionMenuItem(column.title, state: column.isHidden ? .off : .on) { [weak self] in
                    column.isHidden.toggle()
                    if column.identifier.rawValue == ProcessColumn.threads.rawValue { self?.reportThreadsShown() }
                })
        }
    }

    func reportThreadsShown() {
        let column = table?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ProcessColumn.threads.rawValue))
        threadsShown(column.map { !$0.isHidden } ?? false)
    }

    // MARK: Cells

    override func name(of pid: pid_t) -> String? { byPID[pid]?.name }

    override func configure(_ cell: TableCell, column: ProcessColumn, id pid: pid_t) {
        guard let process = byPID[pid] else { return }
        cell.show(ProcessFormat.text(column, of: process, userName: userName, cores: cores))
        if column == .name { cell.showIcon(ProcessIcons.shared.icon(forPID: pid), reserve: true) }
    }

    /// User names were looked up in the background: shows them, and sorts by them if the list is sorted by user.
    func userNamesArrived() {
        userNamesChanged = true
        refresh()
    }

    /// Bundle IDs were read in the background: only a search uses them.
    func bundleIDsArrived() {
        guard !query.isEmpty else { return }
        refresh()
        retryReveal?()
    }
}
