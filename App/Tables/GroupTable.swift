// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Processes page's table (SPEC 4.1): apps with their helpers, then background processes and macOS, each
/// group expandable, with CPU, Memory and Disk tinted by load and the machine's totals in their headers (SPEC 4.0).
///
/// Like the Details table it is updated by row, never reloaded whole on a tick, and keeps its selection and scroll
/// position. Grouping runs again only when the processes or the apps change.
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
        let table = TaskTableView()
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
        table.onArrow = { [weak coordinator] expand, row in coordinator?.arrow(expand: expand, row: row) ?? false }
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
final class GroupTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    weak var table: NSTableView?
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
        let old = rows
        rows = listing.rows
        selected = selected.filter { id in rows.contains { $0.id == id } }
        applyingSelection = true
        let reloaded = applyOrder(from: old.map(\.id), to: rows.map(\.id))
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
        table.enumerateAvailableRowViews { _, row in
            guard row >= 0, row < self.rows.count else { return }
            if case .section = self.rows[row].id {
                if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TableCell {
                    self.configureSection(cell, row: row)
                }
                return
            }
            for (index, column) in columns.enumerated() {
                guard let column, let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? TableCell
                else { continue }
                self.configure(cell, column: column, row: row)
            }
        }
    }

    /// The Details table's way of moving rows (`ProcessTableCoordinator.applyOrder`), by row id.
    private func applyOrder(from old: [GroupRowID], to new: [GroupRowID]) -> Bool {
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

    private func updateHeaders(_ snapshot: Snapshot) {
        guard let table, let header = table.headerView as? TallHeaderView else { return }
        for (index, tableColumn) in table.tableColumns.enumerated() {
            guard let column = GroupColumn(rawValue: tableColumn.identifier.rawValue), column.hasHeat else { continue }
            let total = GroupFormat.headerTotal(column, system: snapshot.system, rates: snapshot.systemRates)
            guard header.totals[tableColumn.identifier] != total else { continue }
            header.totals[tableColumn.identifier] = total
            header.setNeedsDisplay(header.headerRect(ofColumn: index))
        }
    }

    private func applySelection() {
        guard let table else { return }
        var indexes = IndexSet()
        if !selected.isEmpty {
            for (i, row) in rows.enumerated() where selected.contains(row.id) { indexes.insert(i) }
        }
        guard indexes != table.selectedRowIndexes else { return }
        applyingSelection = true
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        applyingSelection = false
    }

    // MARK: Expanding

    fileprivate func toggle(_ leader: pid_t) {
        if expanded.remove(leader) == nil { expanded.insert(leader) }
        refresh()
    }

    /// → expands a group, ← collapses it; ← on a process inside a group selects the group (SPEC 4.0).
    func arrow(expand: Bool, row: Int) -> Bool {
        guard row < rows.count else { return false }
        switch rows[row].id {
        case .group(let leader):
            guard rows[row].hasChildren, rows[row].expanded != expand else { return false }
            toggle(leader)
            return true
        case .member:
            guard !expand,
                let parent = rows[..<row].lastIndex(where: { if case .group = $0.id { true } else { false } })
            else { return false }
            table?.selectRowIndexes([parent], byExtendingSelection: false)
            table?.scrollRowToVisible(parent)
            return true
        case .section:
            return false
        }
    }

    /// Double-clicking a group expands or collapses it, as in Windows.
    @objc func doubleClicked(_ sender: NSTableView) {
        let row = sender.clickedRow
        guard row >= 0, row < rows.count, case .group(let leader) = rows[row].id, rows[row].hasChildren else { return }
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
        return table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil }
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

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard row < rows.count, case .section = rows[row].id else { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !self.tableView(tableView, isGroupRow: row)
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSort(from: tableView)
        refresh()
    }

    func adoptSort(from tableView: NSTableView) {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
            let column = GroupColumn(rawValue: key)
        else { return }
        sort = GroupSort(column: column, ascending: descriptor.ascending)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection, let table else { return }
        selected = Set(table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0].id : nil })
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < rows.count else { return nil }
        if case .section = rows[row].id {
            let cell =
                tableView.makeView(withIdentifier: Self.sectionID, owner: nil) as? TableCell
                ?? TableCell(identifier: Self.sectionID.rawValue, numeric: false)
            configureSection(cell, row: row)
            return cell
        }
        guard let tableColumn, let column = GroupColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let cell =
            tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TableCell ?? makeCell(column)
        configure(cell, column: column, row: row)
        return cell
    }

    private static let sectionID = NSUserInterfaceItemIdentifier("section")

    private func makeCell(_ column: GroupColumn) -> TableCell {
        let cell = TableCell(identifier: column.rawValue, numeric: column.isNumeric)
        cell.onToggle = { [weak self] leader in self?.toggle(leader) }
        return cell
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard row < rows.count else { return nil }
        switch rows[row].id {
        case .group(let leader): return listing?.groups[leader]?.name
        case .member(let pid): return byPID[pid]?.name
        case .section: return nil
        }
    }

    private func configureSection(_ cell: TableCell, row: Int) {
        guard case .section(let section) = rows[row].id else { return }
        cell.show("\(section.title) (\(listing?.sectionCounts[section] ?? 0))", bold: true)
    }

    private func configure(_ cell: TableCell, column: GroupColumn, row: Int) {
        guard row < rows.count, let listing else { return }
        let r = rows[row]
        let values: GroupValues
        let name: String
        switch r.id {
        case .section: return
        case .group(let leader):
            guard let v = listing.groupValues[leader], let group = listing.groups[leader] else { return }
            values = v
            name = GroupFormat.name(group.name, count: v.processCount)
            if column == .name {
                cell.key = leader
                cell.showTree(disclosable: true, depth: 0, hasChildren: r.hasChildren, expanded: r.expanded)
                cell.showIcon(
                    group.app.flatMap { icons.icon(for: $0, then: { [weak self] in self?.iconsLoaded() }) },
                    reserve: group.section == .apps)
            }
        case .member(let pid):
            guard let p = byPID[pid] else { return }
            values = GroupValues(process: p)
            name = p.name
            if column == .name {
                cell.key = pid
                cell.showTree(disclosable: true, depth: 1, hasChildren: false, expanded: false)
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

/// A header tall enough for two lines, holding each column's total (SPEC 4.0).
final class TallHeaderView: NSTableHeaderView {
    /// The machine's total above each column that has one, by column identifier.
    var totals: [NSUserInterfaceItemIdentifier: String] = [:]

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: newSize.width, height: TotalHeaderCell.height))
    }
}

/// A column header with the machine's total above the column's name, as in Windows (SPEC 4.0).
///
/// The cell stores nothing of its own: AppKit copies header cells byte for byte (to draw the header beyond the last
/// column, for one), which does not retain a Swift property, and reading a String kept in the cell then crashed
/// (2026-12-20). The total comes from the header view, by the column under the cell; beyond the last column there
/// is none.
final class TotalHeaderCell: NSTableHeaderCell {
    static let height: CGFloat = 38

    private static let totalFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    private static let titleFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        // AppKit passes a one-line strip in the middle; the two lines use the header's whole height, with room for
        // the sort indicator on the right.
        let full = NSRect(x: cellFrame.minX, y: 0, width: cellFrame.width, height: controlView.bounds.height)
        let frame = full.insetBy(dx: 5, dy: 4).divided(atDistance: 12, from: .maxXEdge).remainder
        let half = frame.height / 2
        if let total = Self.total(at: cellFrame, in: controlView) {
            (total as NSString).draw(
                in: NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: half),
                withAttributes: [.font: Self.totalFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        }
        (stringValue as NSString).draw(
            in: NSRect(x: frame.minX, y: frame.minY + half + 1, width: frame.width, height: half),
            withAttributes: [
                .font: Self.titleFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ])
    }

    /// The total of the column this cell is drawn for, if it has one.
    private static func total(at cellFrame: NSRect, in controlView: NSView) -> String? {
        guard let header = controlView as? TallHeaderView, let table = header.tableView else { return nil }
        let index = header.column(at: NSPoint(x: cellFrame.midX, y: cellFrame.midY))
        guard index >= 0, index < table.tableColumns.count else { return nil }
        return header.totals[table.tableColumns[index].identifier]
    }
}
