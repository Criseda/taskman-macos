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
    let goToDetails: (pid_t) -> Void

    func makeCoordinator() -> GroupTableCoordinator { GroupTableCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = TaskOutlineView()
        table.headerView = TallHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: TotalHeaderCell.height))
        for column in GroupColumn.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            let header = TotalHeaderCell(textCell: column.title)
            header.alignment = column.isNumeric ? .right : .left
            tableColumn.headerCell = header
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
    fileprivate var width: CGFloat {
        switch self {
        case .name: 300
        case .cpu, .memory: 90
        case .disk: 100
        }
    }
}

@MainActor
final class GroupTableCoordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    weak var table: NSOutlineView?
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
    private var headerTotals: [GroupColumn: String] = [:]
    /// Groups the user expanded, by leader pid.
    private var expanded = Set<pid_t>()
    private var selected = Set<GroupRowID>()
    private var applyingSelection = false
    private var dataShown = false
    private let stability = GroupStability(cores: ProcessInfo.processInfo.activeProcessorCount)
    private let bundleIDs = BundleIDs()
    private let icons = AppIcons()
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

        let listing = GroupListing(
            grouping: grouping!, snapshot: snapshot, sort: sort, query: query, expanded: expanded,
            bundleID: query.isEmpty ? { _ in nil } : bundleIDs.id, stability: stability)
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
        selected = selected.filter { rowByID[$0] != nil }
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
    /// for its rows (`ProcessTableCoordinator.applyOrder`). Returns whether the outline was reloaded instead.
    private func applyTree(from old: [GroupRowID?: [GroupRowID]]) -> Bool {
        guard let table else { return false }
        guard !(old[nil] ?? []).isEmpty else {
            table.reloadData()
            return true
        }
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
        guard let table, let header = table.headerView as? TallHeaderView else { return }
        for (index, tableColumn) in table.tableColumns.enumerated() {
            guard let column = GroupColumn(rawValue: tableColumn.identifier.rawValue), column.hasHeat else { continue }
            let total = GroupFormat.headerTotal(column, system: snapshot.system, rates: snapshot.systemRates)
            guard header.totals[tableColumn.identifier] != total else { continue }
            header.totals[tableColumn.identifier] = total
            // VoiceOver reads the header as "CPU, 12 %", the title then the total shown above it.
            tableColumn.headerCell.setAccessibilityLabel(total.map { "\(tableColumn.title), \($0)" })
            header.setNeedsDisplay(header.headerRect(ofColumn: index))
        }
    }

    private func applySelection() {
        guard let table else { return }
        var indexes = IndexSet()
        for id in selected {
            let index = table.row(forItem: items[id])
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

    private var iconRedrawPending = false

    /// Icons arrive one by one at launch: the rows are redrawn once for all that arrive in the same turn of the
    /// run loop, not once per icon.
    private func iconsLoaded() {
        guard !iconRedrawPending else { return }
        iconRedrawPending = true
        DispatchQueue.main.async { [weak self] in
            self?.iconRedrawPending = false
            self?.redrawAvailableRows()
        }
    }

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
                cell.showIcon(
                    group.app.flatMap { icons.icon(for: $0, then: { [weak self] in self?.iconsLoaded() }) },
                    reserve: group.section == .apps)
            }
        case .member(let pid):
            guard let p = byPID[pid] else { return }
            values = GroupValues(process: p)
            name = p.name
            if column == .name {
                cell.showIcon(nil)
            }
        }
        cell.show(column == .name ? name : format.text(column, of: values))
        cell.showHeat(format.share(column, of: values).map { Heat.level(share: $0) } ?? 0)
    }
}

/// App icons for the Processes page, loaded off the main thread the first time each is asked for, so the
/// window's first frame does not wait for them (budget P6).
@MainActor
final class AppIcons {
    private var icons: [String: NSImage] = [:]
    private var loading = Set<String>()

    /// The app's icon if loaded; otherwise starts loading it and calls `then` when it is ready.
    func icon(for app: RunningApp, then: @escaping @MainActor () -> Void) -> NSImage? {
        guard let path = app.bundlePath else { return nil }
        if let icon = icons[path] { return icon }
        guard loading.insert(path).inserted else { return nil }
        Task.detached(priority: .utility) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            icon.size = NSSize(width: 16, height: 16)
            let image = SendableImage(icon)
            await MainActor.run {
                self.icons[path] = image.image
                then()
            }
        }
        return nil
    }
}

/// An image handed from the loading task to the main actor once, never touched by both.
private struct SendableImage: @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}

/// A header tall enough for two lines, holding each column's total (SPEC 4.0), drawn as one block as in Windows:
/// dividers the full height between columns, a line along the bottom, the totals lined up with the numbers below.
///
/// The header view draws AppKit's backing as usual. The cells draw nothing: their dividers and bottom edge are laid
/// out for a one-line header, so in this taller one the line ran through the titles and the dividers were short
/// marks (2026-12-20). `TotalsOverlay`, a transparent view on top that lets clicks through, draws the columns.
final class TallHeaderView: NSTableHeaderView {
    /// The machine's total above each column that has one, by column identifier.
    var totals: [NSUserInterfaceItemIdentifier: String] = [:]
    private let overlay = TotalsOverlay()

    override init(frame: NSRect) {
        super.init(frame: frame)
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: TotalHeaderCell.height))
    }

    // An opaque layer of the list's own colour under AppKit's translucent header backing: the header looks as
    // AppKit draws it, and rows scrolled under it are hidden rather than showing through, as in Windows.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateUnderlay()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateUnderlay()
    }

    private func updateUnderlay() {
        wantsLayer = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (tableView?.backgroundColor ?? .controlBackgroundColor).cgColor
        }
    }

    // AppKit redraws the header when columns are sorted, resized or moved; the overlay follows.
    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        overlay.setNeedsDisplay(invalidRect)
    }

    override var needsDisplay: Bool {
        didSet { if needsDisplay { overlay.needsDisplay = true } }
    }
}

/// Draws `TallHeaderView`'s columns over the header AppKit draws (whose cells draw nothing).
private final class TotalsOverlay: NSView {
    override var isFlipped: Bool { true }

    /// Clicks reach the header below: sorting, resizing and moving columns.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let header = superview as? TallHeaderView, let table = header.tableView else { return }
        let sort = table.sortDescriptors.first
        for (index, column) in table.tableColumns.enumerated() {
            let rect = header.headerRect(ofColumn: index)
            guard rect.intersects(dirtyRect) else { continue }
            // On the gap between the rows' cells (the table's intercell spacing), so it meets the tinted columns.
            NSColor.separatorColor.setFill()
            NSRect(x: rect.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
            guard let cell = column.headerCell as? TotalHeaderCell else { continue }
            let ascending = sort?.key == column.identifier.rawValue ? sort?.ascending : nil
            cell.draw(in: rect, total: header.totals[column.identifier], sortedAscending: ascending, view: self)
        }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// A column header with the machine's total above the column's name, as in Windows (SPEC 4.0).
///
/// The cell stores nothing of its own: AppKit copies header cells byte for byte, which does not retain a Swift
/// property, and reading a String kept in the cell then crashed (2026-12-20). `TallHeaderView` passes the total in.
final class TotalHeaderCell: NSTableHeaderCell {
    static let height: CGFloat = 40

    private static let totalFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private static let titleFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    /// The total on the first line and the title on the second, inset as the rows' text is, so a right-aligned
    /// total ends where the numbers below it end. The sort indicator goes at the end of the title line.
    func draw(in rect: NSRect, total: String?, sortedAscending: Bool?, view: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        // The rows' cells end 1 pt before the column does (the intercell spacing) and inset their text 4 pt.
        let inner = NSRect(
            x: rect.minX + TableCell.inset, y: 0, width: rect.width - 1 - 2 * TableCell.inset,
            height: rect.height - 1)
        let totalHeight = ceil(Self.totalFont.ascender - Self.totalFont.descender)
        let titleHeight = ceil(Self.titleFont.ascender - Self.titleFont.descender)
        let top = ((inner.height - totalHeight - titleHeight) / 2).rounded()
        if let total {
            (total as NSString).draw(
                in: NSRect(x: inner.minX, y: top, width: inner.width, height: totalHeight),
                withAttributes: [.font: Self.totalFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        }
        var titleLine = NSRect(x: inner.minX, y: top + totalHeight, width: inner.width, height: titleHeight)
        if let sortedAscending {
            let indicator = sortIndicatorRect(forBounds: titleLine)
            drawSortIndicator(withFrame: titleLine, in: view, ascending: sortedAscending, priority: 0)
            titleLine.size.width = max(0, indicator.minX - 3 - titleLine.minX)
        }
        (stringValue as NSString).draw(
            in: titleLine,
            withAttributes: [
                .font: Self.titleFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ])
    }

    /// In the header the overlay draws the column, so the cell draws nothing there. A column being dragged shows its
    /// title.
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard !(controlView is TallHeaderView) else { return }
        draw(
            in: NSRect(x: cellFrame.minX, y: 0, width: cellFrame.width, height: Self.height), total: nil,
            sortedAscending: nil, view: controlView)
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
