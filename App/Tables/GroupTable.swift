// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Processes page's table (SPEC 4.1): apps with their helpers, then background processes and macOS, each
/// group expandable, with CPU, Memory and Disk tinted by load and the machine's totals in their headers (SPEC 4.0).
///
/// An `NSOutlineView`, as in Finder's and Activity Monitor's lists: the system draws the disclosure triangles and
/// handles ←, →, ⌥-click and VoiceOver's levels. Like the Details table it is updated by row, never reloaded whole
/// on a tick (rows move within their section or group), and keeps its selection and scroll position. Grouping runs
/// again only when the processes or the apps change.
struct GroupTable: NSViewRepresentable {
    let snapshot: Snapshot?
    /// Nil until the first read of the running apps: until then nothing is shown, rather than every app's
    /// processes under "Background processes" for a moment.
    let apps: [RunningApp]?
    let query: String
    let endTasks: EndTasks
    let goToDetails: (pid_t) -> Void

    func makeCoordinator() -> GroupTableCoordinator { GroupTableCoordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: GroupTableCoordinator) {
        if coordinator.endTasks?.source === coordinator { coordinator.endTasks?.source = nil }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = TaskOutlineView()
        for column in GroupColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.headerCell.alignment = column.isNumeric ? .right : .left
            tableColumn.width = column.width
            tableColumn.minWidth = 50
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: !column.isNumeric)
            table.addTableColumn(tableColumn)
        }
        table.outlineTableColumn = table.tableColumns.first
        table.indentationPerLevel = TableCell.indent
        table.autoresizesOutlineColumn = false
        table.style = .fullWidth
        // Tinted cells meet with a hairline between columns, as in Windows; no stripes under the tint.
        table.intercellSpacing = NSSize(width: 1, height: 0)
        table.rowHeight = 22
        table.floatsGroupRows = false
        table.allowsMultipleSelection = true
        // Columns keep their widths and spare room stays empty on the right, as in Windows: stretched to the edge,
        // the last column's right-aligned numbers sat against the scroller.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.autosaveName = "groups"
        table.autosaveTableColumns = true
        if table.sortDescriptors.isEmpty {
            table.sortDescriptors = [NSSortDescriptor(key: GroupColumn.cpu.rawValue, ascending: false)]
        }
        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(GroupTableCoordinator.doubleClicked(_:))
        let rowMenu = NSMenu()
        rowMenu.delegate = coordinator
        table.menu = rowMenu
        coordinator.table = table
        coordinator.endTasks = endTasks
        endTasks.source = coordinator
        table.endKeys.end = { [weak endTasks] in endTasks?.end($0, fromKeys: true) }
        ProcessIcons.shared.observe(coordinator) { [weak coordinator] in coordinator?.iconsChanged() }
        BundleIDs.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.bundleIDsArrived() }
        coordinator.updateTitles()
        coordinator.adoptSort(from: table)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        focusWhenShown(table)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.goToDetails = goToDetails
        context.coordinator.update(snapshot: snapshot, apps: apps, query: query)
    }
}

extension GroupColumn {
    /// The widest total the header can show (`GroupFormat.headerTotal`): the column is never narrower.
    fileprivate var widestTotal: String? {
        switch self {
        case .name: nil
        case .cpu, .memory: "100%"
        case .disk: "8888.8 MB/s"
        }
    }

    fileprivate var width: CGFloat {
        switch self {
        case .name: 300
        case .cpu, .memory: 90
        case .disk: 100
        }
    }
}

@MainActor
final class GroupTableCoordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate,
    EndTaskSource
{
    weak var table: NSOutlineView?
    weak var endTasks: EndTasks?
    var goToDetails: (pid_t) -> Void = { _ in }

    private var snapshot: Snapshot?
    private var apps: [RunningApp]?
    private var query = ""
    private var sort = GroupSort.cpuDescending
    private var grouping: Grouping?
    /// The pids and apps `grouping` was made from.
    private var groupedPIDs = Set<pid_t>()
    private var groupedApps: [RunningApp] = []
    private var listing: GroupListing?
    private var rows: [GroupRow] = []
    /// The rows as a tree: sections at the top (key nil), their groups, and the members of expanded groups.
    private var tree: [GroupRowID?: [GroupRowID]] = [nil: []]
    private var rowByID: [GroupRowID: GroupRow] = [:]
    /// The outline's items, one per row id, kept while the row exists: the outline knows rows by object.
    private var items: [GroupRowID: RowItem] = [:]
    /// While the outline is made to match the listing's expanded groups, not the user's clicks.
    private var syncing = false
    private var byPID: [pid_t: ProcessSample] = [:]
    private var format = GroupFormat(cores: 1, totalMemoryBytes: nil, totalDiskBytesPerSecond: nil)
    /// The machine's total shown in each heat column's header.
    private var headerTotals: [GroupColumn: String] = [:]
    /// Groups the user expanded, by leader pid.
    private var expanded = Set<pid_t>()
    private var selected = Set<GroupRowID>() {
        didSet { if selected != oldValue { endTasks?.canEndMayHaveChanged() } }
    }
    private var applyingSelection = false
    private var dataShown = false
    private let stability = GroupStability(cores: ProcessInfo.processInfo.activeProcessorCount)
    private let cores = ProcessInfo.processInfo.activeProcessorCount
    private let defaults = UserDefaults.standard

    /// Right-click → Resource Values (SPEC 4.1): Memory and Disk as values or percentages, kept after a relaunch.
    static let memoryPercentKey = "processes.memoryAsPercent"
    static let diskPercentKey = "processes.diskAsPercent"

    func update(snapshot: Snapshot?, apps: [RunningApp]?, query: String) {
        guard snapshot?.timeNanos != self.snapshot?.timeNanos || apps != self.apps || query != self.query else {
            return
        }
        self.snapshot = snapshot
        self.apps = apps
        self.query = query
        refresh()
    }

    /// Rebuilds the rows and applies the difference to the table, then redraws the cells whose text, tint or icon
    /// changed and the headers whose totals did.
    private func refresh() {
        guard table != nil, let snapshot, let apps else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        var byPID: [pid_t: ProcessSample] = [:]
        byPID.reserveCapacity(snapshot.processes.count)
        for p in snapshot.processes { byPID[p.pid] = p }
        self.byPID = byPID
        let pids = Set(byPID.keys)
        if grouping == nil || pids != groupedPIDs || apps != groupedApps {
            grouping = Grouping(processes: snapshot.processes, apps: apps)
            groupedPIDs = pids
            groupedApps = apps
        }
        expanded.formIntersection(pids)

        format = GroupFormat(
            cores: cores, totalMemoryBytes: snapshot.system.memory?.totalBytes,
            totalDiskBytesPerSecond: snapshot.systemRates.map {
                $0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond
            })
        format.memoryAsPercent = defaults.bool(forKey: Self.memoryPercentKey)
        format.diskAsPercent = defaults.bool(forKey: Self.diskPercentKey)

        var unread = false
        let listing = GroupListing(
            grouping: grouping!, snapshot: snapshot, sort: sort, query: query, expanded: expanded,
            bundleID: { p in
                if let id = BundleIDs.shared.known(of: p) { return id }
                unread = true
                return nil
            }, stability: stability)
        self.listing = listing
        let oldTree = tree
        let oldRowByID = rowByID
        rows = listing.rows
        tree = Self.tree(of: rows)
        var rowByID: [GroupRowID: GroupRow] = [:]
        rowByID.reserveCapacity(rows.count)
        for row in rows { rowByID[row.id] = row }
        self.rowByID = rowByID
        items = items.filter { rowByID[$0.key] != nil }
        // While bundle IDs are still being read, the search may yet find a selected row: it stays selected.
        if !unread { selected = selected.filter { rowByID[$0] != nil } }
        applyingSelection = true
        let reloaded = applyTree(from: oldTree)
        if !reloaded, let table {
            // The outline asks once whether a row can expand: ask again for a group that gained or lost its
            // second process.
            for (id, row) in rowByID where oldRowByID[id].map({ $0.hasChildren != row.hasChildren }) == true {
                if let item = items[id] { table.reloadItem(item) }
            }
        }
        syncExpansion()
        applyingSelection = false
        if !reloaded { redrawAvailableRows() }
        updateHeaders(snapshot)
        applySelection()

        if !dataShown && !rows.isEmpty {
            dataShown = true
            BenchMode.dataRendered()
        }
    }

    /// Updates every row the table has a view for (those on screen and the few it keeps ready around them); each
    /// cell redraws only if its text, tint or icon changed.
    private func redrawAvailableRows() {
        guard let table else { return }
        let columns = table.tableColumns.map { GroupColumn(rawValue: $0.identifier.rawValue) }
        table.enumerateAvailableRowViews { _, index in
            guard let id = (table.item(atRow: index) as? RowItem)?.id, let row = self.rowByID[id] else { return }
            if case .section = id {
                if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? TableCell {
                    self.configureSection(cell, row: row)
                }
                return
            }
            for (column, kind) in columns.enumerated() {
                guard let kind,
                    let cell = table.view(atColumn: column, row: index, makeIfNecessary: false) as? TableCell
                else { continue }
                self.configure(cell, column: kind, row: row)
            }
        }
    }

    /// The flat rows as a tree: each section's groups follow it, each group's members follow the group.
    private static func tree(of rows: [GroupRow]) -> [GroupRowID?: [GroupRowID]] {
        var tree: [GroupRowID?: [GroupRowID]] = [nil: []]
        var section: GroupRowID?
        var group: GroupRowID?
        for row in rows {
            switch row.id {
            case .section:
                tree[nil, default: []].append(row.id)
                tree[row.id] = []
                section = row.id
                group = nil
            case .group:
                tree[section, default: []].append(row.id)
                tree[row.id] = []
                group = row.id
            case .member:
                if let group { tree[group, default: []].append(row.id) }
            }
        }
        return tree
    }

    private func item(_ id: GroupRowID) -> RowItem {
        if let item = items[id] { return item }
        let item = RowItem(id)
        items[id] = item
        return item
    }

    /// Moves, inserts and removes rows within each section and each expanded group, as the Details table does
    /// for its rows (`ProcessTableCoordinator.applyOrder`). Returns whether the outline was reloaded instead: at
    /// the first rows, and when a row changes parent (an app gains a Dock icon and moves to Apps, a process moves
    /// to another group). Within one batch of updates its item would be inserted under the new parent while still
    /// under the old one, and an outline holds each item in one place only.
    private func applyTree(from old: [GroupRowID?: [GroupRowID]]) -> Bool {
        guard let table else { return false }
        guard !(old[nil] ?? []).isEmpty, !Self.changesParent(from: old, to: tree) else {
            table.reloadData()
            return true
        }
        // `beginUpdates` rebuilds the header's views even when nothing follows it, and AppKit keeps some memory of
        // each: about 4 key-value dependencies a tick (`malloc_history`, 2026-12-22, macOS 27.3).
        guard old != tree else { return false }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer { NSAnimationContext.endGrouping() }
        table.beginUpdates()
        apply(old[nil] ?? [], tree[nil] ?? [], in: nil)
        for parent in tree.keys {
            // Sections are always open; a group's children are the outline's business only while it is open.
            guard let parent, let before = old[parent], let after = tree[parent], before != after,
                let item = items[parent], table.isItemExpanded(item)
            else { continue }
            apply(before, after, in: item)
        }
        table.endUpdates()
        return false
    }

    /// True when a row in both trees has a different parent in each.
    private static func changesParent(
        from old: [GroupRowID?: [GroupRowID]], to new: [GroupRowID?: [GroupRowID]]
    ) -> Bool {
        var parentOf: [GroupRowID: GroupRowID?] = [:]
        for (parent, children) in old {
            for child in children { parentOf[child] = parent }
        }
        for (parent, children) in new {
            for child in children {
                if let before = parentOf[child], before != parent { return true }
            }
        }
        return false
    }

    private func apply(_ old: [GroupRowID], _ new: [GroupRowID], in parent: RowItem?) {
        guard let table, old != new else { return }
        guard !old.isEmpty else {
            table.insertItems(at: IndexSet(new.indices), inParent: parent, withAnimation: [])
            return
        }
        guard let steps = RowMoves(from: old, to: new, limit: 200) else {
            table.reloadItem(parent, reloadChildren: true)
            return
        }
        if !steps.removed.isEmpty { table.removeItems(at: steps.removed, inParent: parent, withAnimation: []) }
        for step in steps.moves {
            switch step {
            case .move(let from, let to): table.moveItem(at: from, inParent: parent, to: to, inParent: parent)
            case .insert(let at): table.insertItems(at: [at], inParent: parent, withAnimation: [])
            }
        }
    }

    /// Opens every section, and opens or closes each group as the listing has it: the user's choice, or a search
    /// that matched some of a group's members.
    private func syncExpansion() {
        guard let table else { return }
        syncing = true
        defer { syncing = false }
        for id in tree[nil] ?? [] where !table.isItemExpanded(item(id)) {
            table.expandItem(item(id))
        }
        for row in rows {
            guard case .group = row.id, let item = items[row.id] else { continue }
            let open = table.isItemExpanded(item)
            if row.expanded && !open {
                table.reloadItem(item, reloadChildren: true)
                table.expandItem(item)
            } else if !row.expanded && open {
                table.collapseItem(item)
            }
        }
    }

    private func updateHeaders(_ snapshot: Snapshot) {
        var changed = false
        for column in GroupColumn.allCases where column.hasHeat {
            let total = GroupFormat.headerTotal(column, system: snapshot.system, rates: snapshot.systemRates)
            guard headerTotals[column] != total else { continue }
            headerTotals[column] = total
            changed = true
        }
        if changed { updateTitles() }
    }

    /// The column titles, with the totals and the sorted column in bold (`HeaderTitle`).
    func updateTitles() {
        guard let table else { return }
        HeaderTitle.apply(to: table) { key in
            GroupColumn(rawValue: key).map { ($0.title, self.headerTotals[$0], $0.widestTotal) }
        }
    }

    private func applySelection() {
        guard let table else { return }
        var indexes = IndexSet()
        for id in selected {
            guard let item = items[id] else { continue }
            let index = table.row(forItem: item)
            if index >= 0 { indexes.insert(index) }
        }
        guard indexes != table.selectedRowIndexes else { return }
        applyingSelection = true
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        applyingSelection = false
    }

    // MARK: Expanding

    /// Opens or closes a group; the outline's notifications update the rows.
    fileprivate func toggle(_ leader: pid_t) {
        guard let table, let item = items[.group(leader)] else { return }
        if table.isItemExpanded(item) { table.collapseItem(item) } else { table.expandItem(item) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !syncing, case .group(let leader)? = (notification.userInfo?["NSObject"] as? RowItem)?.id else { return }
        expanded.insert(leader)
        refresh()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !syncing, let item = notification.userInfo?["NSObject"] as? RowItem, case .group(let leader) = item.id
        else { return }
        expanded.remove(leader)
        refresh()
        // The outline keeps a closed item's children; it forgets them here, as the rows no longer have them.
        table?.reloadItem(item, reloadChildren: true)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        guard case .section = (item as? RowItem)?.id else { return true }
        return false
    }

    /// Double-clicking a group expands or collapses it, as in Windows.
    @objc func doubleClicked(_ sender: NSOutlineView) {
        guard case .group(let leader)? = (sender.item(atRow: sender.clickedRow) as? RowItem)?.id,
            rowByID[.group(leader)]?.hasChildren == true
        else { return }
        toggle(leader)
    }

    // MARK: Row menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        RowMenu.addEndCommands(to: menu, endTasks: endTasks, alwaysAsks: false)
        let ids = selectedIDs()
        if ids.count == 1, let pid = detailsPID(of: ids[0]) {
            menu.addItem(ActionMenuItem("Go to Details") { [weak self] in self?.goToDetails(pid) })
        } else {
            menu.addItem(ActionMenuItem("Go to Details", enabled: false) {})
        }
        RowMenu.addShowInFinder(to: menu, paths: ids.compactMap(path(of:)))
        menu.addItem(.separator())
        let values = NSMenuItem(title: "Resource Values", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (title, key) in [("Memory", Self.memoryPercentKey), ("Disk", Self.diskPercentKey)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let choices = NSMenu()
            let percent = defaults.bool(forKey: key)
            for (label, value) in [("Values", false), ("Percents", true)] {
                choices.addItem(
                    ActionMenuItem(label, state: percent == value ? .on : .off) { [weak self] in
                        self?.defaults.set(value, forKey: key)
                        self?.redrawAll()
                    })
            }
            item.submenu = choices
            submenu.addItem(item)
        }
        values.submenu = submenu
        menu.addItem(values)
    }

    let endTrigger = EndTrigger.processesPage

    /// A group row stands for its whole group, also while a search shows only some of its processes.
    func endRequests() -> [EndRequest] {
        guard let snapshot else { return [] }
        return selectedIDs().compactMap {
            EndRequest.row($0, groups: listing?.groups ?? [:], processes: snapshot.processes, byPID: byPID)
        }
    }

    /// The process Go to Details selects: a group's leader, or the process itself.
    private func detailsPID(of id: GroupRowID) -> pid_t? {
        switch id {
        case .group(let leader): leader
        case .member(let pid): pid
        case .section: nil
        }
    }

    /// What Show in Finder reveals: an app's bundle, or a process's executable.
    private func path(of id: GroupRowID) -> String? {
        switch id {
        case .group(let leader):
            listing?.groups[leader]?.app?.bundlePath ?? byPID[leader]?.path
        case .member(let pid): byPID[pid]?.path
        case .section: nil
        }
    }

    private func selectedIDs() -> [GroupRowID] {
        guard let table else { return [] }
        return table.selectedRowIndexes.compactMap { (table.item(atRow: $0) as? RowItem)?.id }
    }

    /// Bundle IDs were read in the background: only a search uses them.
    func bundleIDsArrived() {
        if !query.isEmpty { refresh() }
    }

    /// When icons arrive or the registered apps change.
    func iconsChanged() { redrawAvailableRows() }

    /// After a change of Resource Values.
    private func redrawAll() {
        refresh()
        redrawAvailableRows()
    }

    // MARK: Data source and delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        tree[(item as? RowItem)?.id]?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        self.item(tree[(item as? RowItem)?.id]![index])
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let id = (item as? RowItem)?.id else { return false }
        if case .section = id { return true }
        return rowByID[id]?.hasChildren ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        guard case .section = (item as? RowItem)?.id else { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSort(from: outlineView)
        updateTitles()
        refresh()
    }

    func adoptSort(from tableView: NSTableView) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
            let column = GroupColumn(rawValue: key)
        else { return }
        sort = GroupSort(column: column, ascending: descriptor.ascending)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection, let table else { return }
        selected = Set(table.selectedRowIndexes.compactMap { (table.item(atRow: $0) as? RowItem)?.id })
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let id = (item as? RowItem)?.id, let row = rowByID[id] else { return nil }
        if case .section = id {
            let cell =
                outlineView.makeView(withIdentifier: Self.sectionID, owner: nil) as? TableCell
                ?? TableCell(identifier: Self.sectionID.rawValue, numeric: false)
            configureSection(cell, row: row)
            return cell
        }
        guard let tableColumn, let column = GroupColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let cell =
            outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TableCell
            ?? TableCell(identifier: column.rawValue, numeric: column.isNumeric)
        configure(cell, column: column, row: row)
        return cell
    }

    private static let sectionID = NSUserInterfaceItemIdentifier("section")

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any)
        -> String?
    {
        guard let id = (item as? RowItem)?.id else { return nil }
        switch id {
        case .group(let leader): return listing?.groups[leader]?.name
        case .member(let pid): return byPID[pid]?.name
        case .section: return nil
        }
    }

    private func configureSection(_ cell: TableCell, row: GroupRow) {
        guard case .section(let section) = row.id else { return }
        cell.show("\(section.title) (\(listing?.sectionCounts[section] ?? 0))", bold: true)
    }

    private func configure(_ cell: TableCell, column: GroupColumn, row r: GroupRow) {
        guard let listing else { return }
        let values: GroupValues
        let name: String
        switch r.id {
        case .section: return
        case .group(let leader):
            guard let v = listing.groupValues[leader], let group = listing.groups[leader] else { return }
            values = v
            name = GroupFormat.name(group.name, count: v.processCount)
            if column == .name {
                // The leader's icon: the app's, or for a group without an app, its leader's if that is one.
                cell.showIcon(ProcessIcons.shared.icon(forPID: leader), reserve: true)
            }
        case .member(let pid):
            guard let p = byPID[pid] else { return }
            values = GroupValues(process: p)
            name = p.name
            if column == .name {
                cell.showIcon(ProcessIcons.shared.icon(forPID: pid), reserve: true)
            }
        }
        cell.show(column == .name ? name : format.text(column, of: values))
        cell.showHeat(format.share(column, of: values).map { Heat.level(share: $0) } ?? 0)
    }
}

/// Column titles in AppKit's standard header, on both pages.
///
/// The titles are in the rows' text size (13 pt), not AppKit's default for headers (11 pt): the totals in them are
/// read at a glance, as in Windows, and at 11 pt they were too small to read comfortably (the maintainer, 2026-12-20).
/// AppKit draws a plain title in its own size whatever the cell's font, so each title is styled text, and the sorted
/// column's title is set in bold here as AppKit sets it (Finder's list view).
///
/// A heat column's title carries the machine's total after it (SPEC 4.0): "CPU  23%". The total is semibold and in
/// the primary text colour, and ends where the numbers below it end, so it reads as Windows' total at the top of the
/// column. VoiceOver reads it as "CPU, 23%".
@MainActor enum HeaderTitle {
    /// Sets every column's title; `title` gives a column's title, its total, and the widest total it can show.
    static func apply(to table: NSTableView, title: (String) -> (String, String?, String?)?) {
        let sorted = table.sortDescriptors.first?.key
        for tableColumn in table.tableColumns {
            let key = tableColumn.identifier.rawValue
            guard let (name, total, widest) = title(key) else { continue }
            let cell = tableColumn.headerCell
            cell.attributedStringValue = make(name, total: total, sorted: key == sorted, alignment: cell.alignment)
            cell.setAccessibilityLabel(total.map { "\(name), \($0)" } ?? name)
            // Wide enough for the title in bold, its widest total and the sort arrow, so neither is ever cut short.
            let bold = make(name, total: widest, sorted: true, alignment: cell.alignment).size().width
            tableColumn.minWidth = max(tableColumn.minWidth, ceil(bold) + sortArrowRoom)
        }
        table.headerView?.needsDisplay = true
    }

    /// The sort arrow and the cell's margins beside a title.
    private static let sortArrowRoom: CGFloat = 32

    static func make(_ title: String, total: String?, sorted: Bool, alignment: NSTextAlignment) -> NSAttributedString {
        let size = NSFont.systemFontSize
        // Styled text overrides the cell's alignment, so it carries the column's own.
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let text = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: sorted ? .semibold : .regular),
                .foregroundColor: sorted ? NSColor.labelColor : NSColor.secondaryLabelColor, .paragraphStyle: style,
            ])
        guard let total else { return text }
        text.append(
            NSAttributedString(
                string: "  " + total,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                    .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
                ]))
        return text
    }
}

/// A row of the outline: the outline holds rows by object, so each id keeps one while its row exists.
final class RowItem: NSObject {
    let id: GroupRowID
    init(_ id: GroupRowID) { self.id = id }
}

/// The Processes page's outline. Section headings sit at the left edge without a triangle, and groups take the
/// first level, so an app's name lines up with its heading, as in Windows. Right-clicking and the keyboard focus
/// behave as in the Details table (`TaskTableView`).
final class TaskOutlineView: NSOutlineView {
    let endKeys = EndTaskKeys()

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, endKeys.keyEquivalent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !endKeys.keyDown(event) { super.keyDown(with: event) }
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        guard level(forRow: row) > 0 else { return .zero }
        var frame = super.frameOfOutlineCell(atRow: row)
        frame.origin.x -= indentationPerLevel
        return frame
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        if column == 0, level(forRow: row) > 0 {
            frame.origin.x -= indentationPerLevel
            frame.size.width += indentationPerLevel
        }
        return frame
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window, window.initialFirstResponder == nil { window.initialFirstResponder = self }
    }

    /// A right click on a row outside the selection selects that row first, so the menu acts on what it shows.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && !selectedRowIndexes.contains(row) {
            selectRowIndexes([row], byExtendingSelection: false)
        }
        return super.menu(for: event)
    }
}
