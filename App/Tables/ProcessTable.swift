// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Details page's table: an `NSTableView` over the listing's rows, flat or as a tree (indented rows with a
/// disclosure button).
///
/// Updates are by pid (AGENTS.md "Architecture rules"). Each snapshot changes only the row count and the visible
/// rows whose process or values changed; the table is never reloaded whole, so a re-sort by CPU every second costs
/// a screenful of cells, not the 1,000 rows. The selection follows its pids, and the scroll position stays.
struct ProcessTable: NSViewRepresentable {
    let snapshot: Snapshot?
    let mode: ProcessListMode
    let query: String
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
        if coordinator.endTasks?.source === coordinator { coordinator.endTasks?.source = nil }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let table = TaskTableView()
        for column in ProcessColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            tableColumn.headerCell.alignment = column.isNumeric ? .right : .left
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: !column.isNumeric)
            table.addTableColumn(tableColumn)
        }
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        // Columns keep their widths and spare room stays empty on the right, as in Windows: stretched to the edge,
        // the last column's right-aligned numbers sat against the scroller.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.autosaveName = "processes"
        table.autosaveTableColumns = true
        // The autosave restores the user's last sort; CPU, highest first, until there is one.
        if table.sortDescriptors.isEmpty {
            table.sortDescriptors = [NSSortDescriptor(key: ProcessColumn.cpu.rawValue, ascending: false)]
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        // Right-click the header to show or hide columns (all but Name); the autosave keeps the choice.
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.headerView?.menu = menu
        HeaderTitle.apply(to: table) { key in ProcessColumn(rawValue: key).map { ($0.title, nil, nil) } }
        // Right-click a row: the End task commands (SPEC 4.5) and Show in Finder (SPEC 4.0).
        let rowMenu = NSMenu()
        rowMenu.delegate = context.coordinator
        table.menu = rowMenu
        context.coordinator.rowMenu = rowMenu
        table.onArrow = { [weak coordinator = context.coordinator] expand, row in
            coordinator?.arrow(expand: expand, row: row) ?? false
        }
        context.coordinator.table = table
        context.coordinator.endTasks = endTasks
        endTasks.source = context.coordinator
        table.endKeys.end = { [weak endTasks] in endTasks?.end($0, fromKeys: true) }
        ProcessIcons.shared.observe(context.coordinator) { [weak coordinator = context.coordinator] in
            coordinator?.iconsChanged()
        }
        UserNames.shared.lookup.observe(context.coordinator) { [weak coordinator = context.coordinator] in
            coordinator?.userNamesArrived()
        }
        BundleIDs.shared.lookup.observe(context.coordinator) { [weak coordinator = context.coordinator] in
            coordinator?.bundleIDsArrived()
        }
        context.coordinator.threadsShown = threadsShown
        context.coordinator.adoptSort(from: table)
        context.coordinator.reportThreadsShown()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        focusWhenShown(table)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(snapshot: snapshot, mode: mode, query: query)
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

extension ProcessColumn {
    fileprivate var width: CGFloat {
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
final class ProcessTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
    EndTaskSource
{
    weak var table: NSTableView?
    weak var endTasks: EndTasks?
    weak var rowMenu: NSMenu?
    var threadsShown: (Bool) -> Void = { _ in }
    private let stability = SortStability(cores: ProcessInfo.processInfo.activeProcessorCount)
    private var snapshot: Snapshot?
    private var mode = ProcessListMode.flat
    private var query = ""
    private var sort = ProcessSort.cpuDescending
    private var rows: [ProcessRow] = []
    private var byPID: [pid_t: ProcessSample] = [:]
    /// Rows the user collapsed in tree mode; every other row is expanded.
    private var collapsed = Set<pid_t>()
    /// The selection, by pid, so it follows its processes as rows move.
    private var selected = Set<pid_t>() {
        didSet { if selected != oldValue { endTasks?.canEndMayHaveChanged() } }
    }
    private var applyingSelection = false
    /// The mode and collapsed rows the cells on screen were drawn for: a change redraws them all.
    private var drawnMode = ProcessListMode.flat
    private var drawnCollapsed = Set<pid_t>()
    private var dataShown = false
    /// Set when user names arrive: every User cell on hand is drawn again.
    private var userNamesChanged = false
    /// Processes the search may still find: their bundle IDs were not read yet when the rows were made.
    private var unreadBundleIDs = Set<pid_t>()
    /// Tries Go to Details again, while it waits for a bundle ID.
    var retryReveal: (() -> Void)?
    /// Blank until the name is looked up, a moment after a user is first seen.
    private let userName: (uid_t) -> String = { UserNames.shared.known($0) ?? "" }
    private let cores = ProcessInfo.processInfo.activeProcessorCount

    func update(snapshot: Snapshot?, mode: ProcessListMode, query: String) {
        guard snapshot?.timeNanos != self.snapshot?.timeNanos || mode != self.mode || query != self.query else {
            return
        }
        self.snapshot = snapshot
        self.mode = mode
        self.query = query
        refresh()
    }

    /// Rebuilds the rows from the current snapshot and applies the difference to the table.
    private func refresh() {
        guard let table, let snapshot else { return }
        // Cells change in place, without Core Animation's implicit fades.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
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
        let old = rows
        rows = listing.rows(collapsed: mode == .tree ? collapsed : [])
        // Moving and removing rows shifts the table's selection; it is put back by pid below.
        applyingSelection = true
        let reloaded = applyOrder(from: old.map(\.pid), to: rows.map(\.pid))
        applyingSelection = false

        // Rows keep their views as they move, so only rows whose own numbers changed are drawn again. Every row
        // the table has a view for counts, not only those on screen: it keeps a few ready just outside the visible
        // area, and shows them as they are when they scroll in.
        let redrawAll = mode != drawnMode || collapsed != drawnCollapsed || userNamesChanged
        userNamesChanged = false
        drawnMode = mode
        drawnCollapsed = collapsed
        var oldRow: [pid_t: ProcessRow] = [:]
        oldRow.reserveCapacity(old.count)
        for r in old { oldRow[r.pid] = r }
        var changed = IndexSet()
        if !reloaded {
            table.enumerateAvailableRowViews { _, row in
                guard row >= 0, row < rows.count else { return }
                let now = rows[row]
                if !redrawAll, oldRow[now.pid] == now, let p = byPID[now.pid], let then = previous[now.pid],
                    then.usage == p.usage, then.rates == p.rates, then.name == p.name
                {
                    return
                }
                changed.insert(row)
            }
        }
        // In place: handing cells back to the table (`reloadData(forRowIndexes:)`) cost 40 µs a cell.
        // Columns by position on screen: the user can reorder them.
        let columns = table.tableColumns.map { ProcessColumn(rawValue: $0.identifier.rawValue) }
        for row in changed {
            for (index, column) in columns.enumerated() {
                if let column, let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? TableCell {
                    configure(cell, column: column, row: row)
                }
            }
        }
        applySelection()

        if !dataShown && !rows.isEmpty {
            dataShown = true
            BenchMode.dataRendered()
        }
    }

    /// Brings the table from the `old` order of pids to the `new` one by moving, inserting and removing rows, so
    /// rows that only change places keep their views and are not drawn again: when one process passed others,
    /// rewriting the rows in place redrew every row it passed. Returns true if it reloaded the whole table
    /// instead, after a change of sort, mode or search, where nearly every row moves. The steps are worked out
    /// first, so the table is either reloaded or updated, never left halfway between the two.
    private func applyOrder(from old: [pid_t], to new: [pid_t]) -> Bool {
        guard let table, old != new else { return false }
        guard let steps = RowMoves(from: old, to: new, limit: 200) else {
            table.reloadData()
            return true
        }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer { NSAnimationContext.endGrouping() }
        table.beginUpdates()
        if !steps.removed.isEmpty { table.removeRows(at: steps.removed, withAnimation: []) }
        for step in steps.moves {
            switch step {
            case .move(let from, let to): table.moveRow(at: from, to: to)
            case .insert(let at): table.insertRows(at: [at], withAnimation: [])
            }
        }
        table.endUpdates()
        return false
    }

    private func applySelection() {
        guard let table else { return }
        var indexes = IndexSet()
        if !selected.isEmpty {
            for (i, row) in rows.enumerated() where selected.contains(row.pid) { indexes.insert(i) }
        }
        guard indexes != table.selectedRowIndexes else { return }
        applyingSelection = true
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        applyingSelection = false
    }

    fileprivate func toggle(_ pid: pid_t) {
        if collapsed.remove(pid) == nil { collapsed.insert(pid) }
        refresh()
    }

    /// ← and → in tree mode: collapse or expand the row, or from a collapsed or childless row, ← selects its parent.
    func arrow(expand: Bool, row: Int) -> Bool {
        guard mode == .tree, row < rows.count else { return false }
        let r = rows[row]
        if r.hasChildren && collapsed.contains(r.pid) == expand {
            toggle(r.pid)
            return true
        }
        guard !expand, r.depth > 0, let parent = rows[..<row].lastIndex(where: { $0.depth == r.depth - 1 }) else {
            return false
        }
        table?.selectRowIndexes([parent], byExtendingSelection: false)
        table?.scrollRowToVisible(parent)
        return true
    }

    enum Reveal { case shown, hiddenBySearch, notYet, gone }

    /// Selects `pid` and scrolls to it, clearing the selection elsewhere. In tree mode its collapsed ancestors are
    /// expanded first. A process missing from a list that has processes has exited: the request ends there, so a
    /// later process given the same pid is never selected in its place.
    func reveal(_ pid: pid_t) -> Reveal {
        guard let table else { return .notYet }
        guard byPID[pid] != nil else { return byPID.isEmpty ? .notYet : .gone }
        if mode == .tree {
            // Parent pids are cached, so a stale one can lead round in a circle: each pid is visited once.
            var visited: Set<pid_t> = [pid]
            var parent = byPID[pid]?.ppid
            var opened = false
            while let up = parent, visited.insert(up).inserted, let p = byPID[up] {
                if collapsed.remove(up) != nil { opened = true }
                parent = p.ppid
            }
            if opened { refresh() }
        }
        guard let row = rows.firstIndex(where: { $0.pid == pid }) else {
            return query.isEmpty || unreadBundleIDs.contains(pid) ? .notYet : .hiddenBySearch
        }
        selected = [pid]
        applySelection()
        table.scrollRowToVisible(row)
        table.window?.makeFirstResponder(table)
        return .shown
    }

    /// The selected processes, in row order.
    private func selectedPIDs() -> [pid_t] {
        guard let table else { return [] }
        return table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].pid : nil }
    }

    let endTrigger = EndTrigger.detailsPage

    func endRequests() -> [EndRequest] {
        selectedPIDs().compactMap { byPID[$0].map(EndRequest.init(process:)) }
    }

    // MARK: Columns

    func reportThreadsShown() {
        let column = table?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ProcessColumn.threads.rawValue))
        threadsShown(column.map { !$0.isHidden } ?? false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === rowMenu {
            RowMenu.addEndCommands(to: menu, endTasks: endTasks, alwaysAsks: true)
            RowMenu.addShowInFinder(to: menu, paths: selectedPIDs().compactMap { byPID[$0]?.path })
            return
        }
        for column in table?.tableColumns ?? [] where column.identifier.rawValue != ProcessColumn.name.rawValue {
            let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column
            item.state = column.isHidden ? .off : .on
            menu.addItem(item)
        }
    }

    @objc private func toggleColumn(_ item: NSMenuItem) {
        guard let column = item.representedObject as? NSTableColumn else { return }
        column.isHidden.toggle()
        if column.identifier.rawValue == ProcessColumn.threads.rawValue { reportThreadsShown() }
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSort(from: tableView)
        HeaderTitle.apply(to: tableView) { key in ProcessColumn(rawValue: key).map { ($0.title, nil, nil) } }
        refresh()
    }

    func adoptSort(from tableView: NSTableView) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
            let column = ProcessColumn(rawValue: key)
        else { return }
        sort = ProcessSort(column: column, ascending: descriptor.ascending)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection, let table else { return }
        selected = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].pid : nil })
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = ProcessColumn(rawValue: tableColumn.identifier.rawValue),
            row < rows.count, let process = byPID[rows[row].pid]
        else { return nil }
        let cell =
            tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TableCell
            ?? makeCell(column)
        configure(cell, column: column, row: row, process: process)
        return cell
    }

    private func makeCell(_ column: ProcessColumn) -> TableCell {
        let cell = TableCell(identifier: column.rawValue, numeric: column.isNumeric)
        cell.onToggle = { [weak self] pid in self?.toggle(pid) }
        return cell
    }

    /// Typing a name selects the first row that starts with it (SPEC 4.0).
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        row < rows.count ? byPID[rows[row].pid]?.name : nil
    }

    private func configure(_ cell: TableCell, column: ProcessColumn, row: Int, process: ProcessSample? = nil) {
        guard row < rows.count, let process = process ?? byPID[rows[row].pid] else { return }
        cell.show(ProcessFormat.text(column, of: process, userName: userName, cores: cores))
        if column == .name {
            let r = rows[row]
            cell.key = r.pid
            cell.showTree(
                disclosable: mode == .tree, depth: r.depth, hasChildren: r.hasChildren,
                expanded: !collapsed.contains(r.pid))
            cell.showIcon(ProcessIcons.shared.icon(forPID: r.pid), reserve: true)
        }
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

    /// When icons arrive or the registered apps change, the name cells on hand are drawn again.
    func iconsChanged() {
        guard let table,
            let index = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == ProcessColumn.name.rawValue })
        else { return }
        table.enumerateAvailableRowViews { _, row in
            if let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? TableCell {
                configure(cell, column: .name, row: row)
            }
        }
    }
}
