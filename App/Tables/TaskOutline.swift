// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit

/// A column of either list; its raw value is the table column's identifier and sort key.
protocol TaskColumn: RawRepresentable, CaseIterable, Equatable where RawValue == String {
    var title: String { get }
    var isNumeric: Bool { get }
    var sortsLargestFirst: Bool { get }
    /// Shown only once chosen in the header's menu.
    var startsHidden: Bool { get }
    /// What the sampler has to read for it, beyond what every list shows.
    var details: ProcessDetails { get }
    var width: CGFloat { get }
    /// The list's name column: it carries the icons and the disclosure triangles.
    static var name: Self { get }
    /// The first sort is by this column, highest first.
    static var cpu: Self { get }
}

/// The table both lists use, on the Processes and the Details page. Each page subclasses it with its rows
/// (`rebuild`), its cells (`configure`) and its menu; everything a table does is here, once.
///
/// It is an `NSOutlineView`, as in Finder's and Activity Monitor's lists: the system draws the disclosure triangles
/// and handles ←, →, ⌥-click and VoiceOver's levels. Updates are by row (AGENTS.md "Architecture rules"): each
/// snapshot moves, inserts and removes rows (`RowTree`) and draws again only the cells that changed; the table is
/// never reloaded whole on a tick, so a re-sort every second costs a screenful of cells, not the 1,000 rows. The
/// selection follows its rows, and the scroll position stays.
@MainActor
class TaskOutlineCoordinator<ID: Hashable & Sendable, Column: TaskColumn>: NSObject, NSOutlineViewDataSource,
    NSOutlineViewDelegate, NSMenuDelegate, EndTaskSource
{
    weak var table: TaskOutlineView?
    weak var endTasks: EndTasks?
    /// The rows shown, without those under a closed row.
    private(set) var tree = RowTree<ID>()
    /// While the outline is brought to `tree` step by step: the rows it has by now.
    private var progress: RowTreeProgress<ID>?
    private var expandable = Set<ID>()
    /// What the header shows, by column.
    private var titles: [String: HeaderTitle.Shown] = [:]
    /// The outline's items, one per row, kept while the row exists: the outline knows rows by object.
    private var items: [ID: RowItem<ID>] = [:]
    /// The selection, by row id, so it follows its rows as they move.
    var selected = Set<ID>() {
        didSet {
            guard selected != oldValue else { return }
            endTasks?.canEndMayHaveChanged()
            // The inspector follows once the button is up: an ordinary click may close it instead.
            if table?.isPressed == true { reportWaits = true } else { reportSelection() }
        }
    }
    private var applyingSelection = false
    private var dataShown = false
    /// Called with what the shown columns need, at first and when the user shows or hides one.
    private var columnsShown: (ProcessDetails) -> Void = { _ in }
    /// A refresh came while the mouse button was down.
    private var refreshWaits = false
    private var reportWaits = false
    private var reported = ListSelection()
    /// The inspector follows the selection. Called a moment later: the selection can change while SwiftUI updates.
    private var selectionChanged: (ListSelection) -> Void = { _ in }

    // MARK: The page's part

    /// Makes the rows from the page's data and calls `show`.
    func rebuild() { fatalError("the page's part") }
    func configure(_ cell: TableCell, column: Column, id: ID) { fatalError("the page's part") }
    func sort(by column: Column, ascending: Bool) { fatalError("the page's part") }
    /// The user opened or closed a row; with `all`, everything under it too (⌥-click).
    func setOpen(_ id: ID, _ open: Bool, all: Bool) { fatalError("the page's part") }
    func addRowCommands(to menu: NSMenu) { fatalError("the page's part") }
    /// The name that typing selects (SPEC 4.0).
    func name(of id: ID) -> String? { nil }
    /// The text of a section's heading: a row that spans the columns, always open and never selected.
    func heading(of id: ID) -> String? { nil }
    /// The total in a column's header, and the widest text the column always has room for.
    func total(of column: Column) -> (now: String?, widest: String?) { (nil, nil) }
    func listSelection() -> ListSelection { fatalError("the page's part") }
    var endTrigger: EndTrigger { fatalError("the page's part") }
    func endRequests() -> [EndRequest] { fatalError("the page's part") }

    // MARK: Making the table

    /// - autosaveName: keeps the user's column widths, order and sort.
    func makeTable(
        autosaveName: String, minColumnWidth: CGFloat, endTasks: EndTasks,
        columnsShown: @escaping (ProcessDetails) -> Void, selectionChanged: @escaping (ListSelection) -> Void,
        style: (TaskOutlineView) -> Void
    ) -> NSScrollView {
        let table = TaskOutlineView()
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            if column.isNumeric { tableColumn.headerCell = LeadingArrowHeaderCell() }
            tableColumn.title = column.title
            tableColumn.headerCell.alignment = column.isNumeric ? .right : .left
            tableColumn.width = column.width
            tableColumn.minWidth = minColumnWidth
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(
                key: column.rawValue, ascending: !column.sortsLargestFirst)
            tableColumn.isHidden = column.startsHidden
            table.addTableColumn(tableColumn)
            if column == .name { table.outlineTableColumn = tableColumn }
        }
        table.indentationPerLevel = TableCell.indent
        table.autoresizesOutlineColumn = false
        table.style = .fullWidth
        table.allowsMultipleSelection = true
        // Columns keep their widths and spare room stays empty on the right, as in Windows: stretched to the edge,
        // the last column's right-aligned numbers sat against the scroller.
        table.columnAutoresizingStyle = .noColumnAutoresizing
        style(table)
        table.autosaveName = autosaveName
        table.autosaveTableColumns = true
        // The autosave restores the user's last sort; CPU, highest first, until there is one.
        if table.sortDescriptors.isEmpty {
            table.sortDescriptors = [NSSortDescriptor(key: Column.cpu.rawValue, ascending: false)]
        }
        table.dataSource = self
        table.delegate = self
        let rowMenu = NSMenu()
        rowMenu.delegate = self
        table.menu = rowMenu
        // Right-click the header to show or hide columns (all but Name); the autosave keeps the choice.
        let headerMenu = NSMenu()
        headerMenu.delegate = self
        table.headerView?.menu = headerMenu
        table.forceSelected = { [weak self] in
            guard let self else { return }
            self.selected = Set(self.selectedIDs())
            self.reportSelection()
        }
        table.released = { [weak self] in
            guard let self else { return }
            if self.reportWaits { self.reportSelection() }
            if self.refreshWaits { self.refresh() }
        }
        table.userOpens = { [weak self] item, open, all in self?.userOpens(item, open, all: all) }
        table.endKeys.end = { [weak endTasks] in endTasks?.end($0, fromKeys: true) }
        self.table = table
        self.endTasks = endTasks
        endTasks.source = self
        ProcessIcons.shared.observe(self) { [weak self] in self?.redrawRows { _ in true } }
        updateTitles()
        adoptSort()
        self.columnsShown = columnsShown
        reportColumns()
        self.selectionChanged = selectionChanged
        reportSelection()

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        focusWhenShown(table)
        return scroll
    }

    /// The page is going: its table no longer answers for End task.
    func dismantle() {
        if endTasks?.source === self { endTasks?.source = nil }
    }

    // MARK: Updating

    /// Whether the list keeps the snapshot it shows, because the user holds Ctrl (SPEC 4.0). A search, a sort or an
    /// opened row still applies, to that snapshot.
    ///
    /// - from: nil unless Ctrl is held; then the time of the first snapshot that has everything the page shows, which a
    ///   page opened meanwhile still waits for.
    final func keeps(_ shown: Snapshot?, from: UInt64?) -> Bool {
        guard let from, let shown, !tree.rows.isEmpty else { return false }
        return shown.completedNanos >= from
    }

    /// Makes the rows again and applies the difference. Cells change in place, without Core Animation's implicit fades.
    ///
    /// Not while the mouse button is down on a row, but once it is up: until then the table has not said what the click
    /// selects, so the refresh would put the old selection back, and rows would move away under the pointer.
    ///
    /// - evenPressed: for a change the click itself makes.
    final func refresh(evenPressed: Bool = false) {
        guard let table else { return }
        guard evenPressed || !table.isPressed else {
            refreshWaits = true
            return
        }
        refreshWaits = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rebuild()
        CATransaction.commit()
        // A group's name has the number of its processes.
        if !selected.isEmpty, listSelection() != reported { reportSelection() }
    }

    /// Brings the outline to `tree`.
    ///
    /// - expandable: the rows with a triangle.
    /// - open: those that are open: the user's choice, or a search that matched something under them.
    /// - reload: loads the whole table again, for a change after which no row is as it was.
    /// - changed: whether a row that stays may look different; the others are not looked at.
    final func show(
        _ tree: RowTree<ID>, expandable: Set<ID>, open: Set<ID>, reload: Bool = false, changed: (ID) -> Bool
    ) {
        guard let table else { return }
        let (oldTree, oldExpandable) = (self.tree, self.expandable)
        self.tree = tree
        self.expandable = expandable
        // Moving and removing rows shifts the outline's selection; it is put back by id below.
        applyingSelection = true
        if reload { table.reloadData() }
        let reloaded = reload || applyTree(from: oldTree)
        if !reloaded {
            // The outline asks once whether a row can expand.
            for id in expandable.symmetricDifference(oldExpandable) {
                if let item = items[id] { table.reloadItem(item) }
            }
        }
        syncExpansion(open)
        if !reloaded {
            // The outline keeps a closed row's children; it forgets them here, as the rows no longer have them.
            for id in expandable where tree.children(of: id).isEmpty && !oldTree.children(of: id).isEmpty {
                if let item = items[id] { table.reloadItem(item, reloadChildren: true) }
            }
        }
        applyingSelection = false
        // Last: the outline does not keep its items alive, and until here it may still look at those of old rows.
        if tree.rows != oldTree.rows {
            let rows = Set(tree.rows)
            items = items.filter { rows.contains($0.key) }
        }
        if !reloaded { redrawRows(where: changed) }
        applySelection()

        if !dataShown && !tree.rows.isEmpty {
            dataShown = true
            BenchMode.dataRendered()
        }
    }

    /// Moves, inserts and removes rows under each open row, so rows that only change places keep their views and are
    /// not drawn again. Returns whether the outline was reloaded instead.
    private func applyTree(from old: RowTree<ID>) -> Bool {
        guard let table else { return false }
        guard case .levels(let levels) = tree.update(from: old, limit: 200) else {
            table.reloadData()
            return true
        }
        guard !levels.isEmpty else { return false }
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer { NSAnimationContext.endGrouping() }
        // Not between `beginUpdates` and `endUpdates`: `beginUpdates` makes the header's views again, and AppKit never
        // frees about 25 objects (1 KB) of each (`malloc_history`, 2026-12-28, macOS 27.3). `RowMoves` gives
        // the steps one after the other, and `progress` has the rows the outline may ask for in between.
        progress = RowTreeProgress(from: old, to: tree, levels: levels)
        defer { progress = nil }
        for level in levels {
            let parent = level.parent.flatMap { items[$0] }
            if level.parent != nil {
                // A row's children are the outline's business only while it is open.
                guard let parent, table.isItemExpanded(parent) else { continue }
            }
            apply(level.change, under: parent)
        }
        return false
    }

    private func apply(_ change: RowTreeUpdate<ID>.Change, under parent: RowItem<ID>?) {
        guard let table else { return }
        let id = parent?.id
        switch change {
        case .insertAll(let count):
            progress?.finish(id)
            table.insertItems(at: IndexSet(0..<count), inParent: parent, withAnimation: [])
        case .reload:
            progress?.finish(id)
            table.reloadItem(parent, reloadChildren: true)
        case .moves(let steps):
            if !steps.removed.isEmpty {
                progress?.remove(steps.removed, under: id)
                table.removeItems(at: steps.removed, inParent: parent, withAnimation: [])
            }
            for step in steps.moves {
                progress?.apply(step, under: id)
                switch step {
                case .move(let from, let to): table.moveItem(at: from, inParent: parent, to: to, inParent: parent)
                case .insert(let at): table.insertItems(at: [at], inParent: parent, withAnimation: [])
                }
            }
        }
    }

    /// Opens and closes rows until the outline has open exactly those in `open`, parents before their children.
    private func syncExpansion(_ open: Set<ID>) {
        guard let table, !expandable.isEmpty else { return }
        table.syncing = true
        defer { table.syncing = false }
        for id in tree.rows where expandable.contains(id) {
            let item = item(id)
            let isOpen = table.isItemExpanded(item)
            if open.contains(id) && !isOpen {
                table.reloadItem(item, reloadChildren: true)
                table.expandItem(item)
            } else if !open.contains(id) && isOpen {
                table.collapseItem(item)
            }
        }
    }

    /// Updates the rows the table has a view for (those on screen and the few it keeps ready around them); a cell is
    /// drawn again only if its text, tint or icon changed. In place: handing cells back to the table
    /// (`reloadData(forRowIndexes:)`) cost 40 µs a cell.
    final func redrawRows(where changed: (ID) -> Bool) {
        guard let table else { return }
        // Columns by position on screen: the user can reorder them.
        let columns = table.tableColumns.map { Column(rawValue: $0.identifier.rawValue) }
        table.enumerateAvailableRowViews { _, row in
            guard let id = self.id(atRow: row), changed(id) else { return }
            if let heading = self.heading(of: id) {
                (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TableCell)?.show(heading, bold: true)
                return
            }
            for (index, column) in columns.enumerated() {
                if let column, let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? TableCell {
                    self.configure(cell, column: column, id: id)
                }
            }
        }
    }

    /// The column titles, with the totals and the sorted column in bold (`HeaderTitle`).
    final func updateTitles() {
        guard let table else { return }
        HeaderTitle.apply(to: table, shown: &titles) { key in
            Column(rawValue: key).map { ($0.title, self.total(of: $0).now, self.total(of: $0).widest) }
        }
    }

    // MARK: Rows

    private func item(_ id: ID) -> RowItem<ID> {
        if let item = items[id] { return item }
        let item = RowItem(id)
        items[id] = item
        return item
    }

    final func id(atRow row: Int) -> ID? {
        guard let table, row >= 0, row < table.numberOfRows else { return nil }
        return (table.item(atRow: row) as? RowItem<ID>)?.id
    }

    final func isShown(_ column: Column) -> Bool {
        table?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue))?.isHidden == false
    }

    /// The selected rows, in the order shown.
    final func selectedIDs() -> [ID] { table?.selectedRowIndexes.compactMap(id(atRow:)) ?? [] }

    final func applySelection() {
        guard let table else { return }
        var indexes = IndexSet()
        if !selected.isEmpty {
            // By the rows, not `items`: the outline loads rows as it needs them, so one off screen may have no item yet.
            for id in tree.rows where selected.contains(id) {
                let index = table.row(forItem: item(id))
                if index >= 0 { indexes.insert(index) }
            }
        }
        guard indexes != table.selectedRowIndexes else { return }
        applyingSelection = true
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        applyingSelection = false
    }

    /// Selects only `id`, scrolls to it and gives the list the keyboard. False if it is not shown.
    final func reveal(row id: ID) -> Bool {
        guard let table, tree.rows.contains(id) else { return false }
        let row = table.row(forItem: item(id))
        guard row >= 0 else { return false }
        selected = [id]
        applySelection()
        // `selected` told the toolbar before the table had the selection, which is what it asks for.
        endTasks?.canEndMayHaveChanged()
        table.scrollRowToVisible(row)
        table.window?.makeFirstResponder(table)
        return true
    }

    // MARK: Opening and closing

    /// Opens a closed row or closes an open one, as its triangle does.
    final func toggle(_ id: ID) {
        guard let table, expandable.contains(id), let item = items[id] else { return }
        if table.isItemExpanded(item) { table.collapseItem(item) } else { table.expandItem(item) }
    }

    /// The user opened or closed a row, by its triangle, a key or VoiceOver: the outline does it, then the rows follow.
    ///
    /// Not from the outline's notifications: closing a row posts one for every open row under it too, while the outline
    /// is still at work. Those rows stay open for when the row is opened again, and changing rows then throws.
    private func userOpens(_ item: Any, _ open: Bool, all: Bool) {
        guard let table, let id = (item as? RowItem<ID>)?.id, expandable.contains(id) else { return }
        setOpen(id, open, all: all)
        table.syncing = true
        if open { table.expandItem(item) } else { table.collapseItem(item) }
        table.syncing = false
        refresh(evenPressed: true)
    }

    func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
    }

    // MARK: Menus

    private func addHeaderCommands(to menu: NSMenu) {
        for column in table?.tableColumns ?? [] where column.identifier.rawValue != Column.name.rawValue {
            // The table column's own title has the total in it.
            let title = Column(rawValue: column.identifier.rawValue)?.title ?? column.title
            menu.addItem(
                ActionMenuItem(title, state: column.isHidden ? .off : .on) { [weak self] in
                    column.isHidden.toggle()
                    self?.reportColumns()
                    // A column shown while updates are paused gets its total, too.
                    self?.refresh()
                })
        }
    }

    private func reportSelection() {
        reportWaits = false
        DispatchQueue.main.async { [weak self] in
            // A page that is gone has nothing selected.
            guard let self, self.table?.window != nil || self.selected.isEmpty else { return }
            self.reported = self.selected.isEmpty ? ListSelection() : self.listSelection()
            self.selectionChanged(self.reported)
        }
    }

    private func reportColumns() {
        let shown = (table?.tableColumns ?? []).filter { !$0.isHidden }
        columnsShown(
            shown.reduce(into: []) { $0.formUnion(Column(rawValue: $1.identifier.rawValue)?.details ?? []) })
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table?.menu { addRowCommands(to: menu) } else { addHeaderCommands(to: menu) }
    }

    // MARK: Data source and delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        self.item(children(of: item)[index])
    }

    private func children(of item: Any?) -> [ID] {
        let id = (item as? RowItem<ID>)?.id
        return progress?.children(of: id) ?? tree.children(of: id)
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? RowItem<ID>).map { expandable.contains($0.id) } ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? RowItem<ID>).flatMap { heading(of: $0.id) } != nil
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !self.outlineView(outlineView, isGroupItem: item)
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSort()
        updateTitles()
        refresh()
    }

    private func adoptSort() {
        guard let descriptor = table?.sortDescriptors.first, let column = descriptor.key.flatMap(Column.init(rawValue:))
        else { return }
        sort(by: column, ascending: descriptor.ascending)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !applyingSelection else { return }
        selected = Set(selectedIDs())
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let id = (item as? RowItem<ID>)?.id else { return nil }
        if let heading = heading(of: id) {
            let cell = cell(in: outlineView, "section", numeric: false)
            cell.show(heading, bold: true)
            return cell
        }
        guard let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
        let cell = cell(in: outlineView, column.rawValue, numeric: column.isNumeric)
        configure(cell, column: column, id: id)
        return cell
    }

    private func cell(in table: NSTableView, _ identifier: String, numeric: Bool) -> TableCell {
        table.makeView(withIdentifier: NSUserInterfaceItemIdentifier(identifier), owner: nil) as? TableCell
            ?? TableCell(identifier: identifier, numeric: numeric)
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any)
        -> String?
    {
        (item as? RowItem<ID>).flatMap { name(of: $0.id) }
    }
}

/// A row of the outline, which holds its rows by object.
final class RowItem<ID>: NSObject {
    let id: ID
    init(_ id: ID) { self.id = id }
}

/// The outline of both lists: the End task keys, right-clicking and the keyboard focus, and where names start.
final class TaskOutlineView: NSOutlineView {
    enum Layout {
        case tree
        /// Section headings sit at the left edge without a triangle, and the rows under them take the first level, so an
        /// app's name lines up with its heading, as in Windows.
        case sections
    }

    var layout = Layout.tree
    let endKeys = EndTaskKeys()
    /// The user opens or closes a row; with `all`, everything under it too (⌥-click). AppKit does both through
    /// `expandItem` and `collapseItem`.
    var userOpens: ((_ item: Any, _ open: Bool, _ all: Bool) -> Void)?
    /// While the coordinator, not the user, opens and closes rows.
    var syncing = false

    private var wasForceClick = false
    /// The mouse button is down on the list.
    private(set) var isPressed = false
    var released: (() -> Void)?
    /// A Force click selected its row, with the button still down.
    var forceSelected: (() -> Void)?

    /// Every triangle made, for all tables. AppKit makes each from an archive and then has the notification centre hold it
    /// for good (`-[NSView _commonAwake]`; `leaks --trace`, 2026-12-28, macOS 27.3), but makes new ones after a reload and
    /// for each new table: about 100 to 150 objects for every row that opens. So those no row has are used again.
    private static var triangles: [NSButton] = []

    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        guard identifier == NSOutlineView.disclosureButtonIdentifier else {
            return super.makeView(withIdentifier: identifier, owner: owner)
        }
        if let unused = Self.triangles.first(where: { $0.superview == nil }) {
            unused.prepareForReuse()
            unused.target = self  // it may have opened the rows of another table
            return unused
        }
        while let triangle = super.makeView(withIdentifier: identifier, owner: owner) as? NSButton {
            if !Self.triangles.contains(triangle) { Self.triangles.append(triangle) }
            // AppKit's own queue may still have one that was handed out above.
            if triangle.superview == nil { return triangle }
        }
        return nil
    }

    /// Follows a click on a row itself until the button is up or the pointer moves, then hands it to AppKit as it was.
    ///
    /// For Force clicks: AppKit's table takes the events of the pressure while the button is down and drops them, so
    /// neither `pressureChange` nor `quickLook` is called, and reading the queue beside it found only some of them and
    /// missed presses (logged with real presses, 2026-12-24, macOS 27.3).
    override func mouseDown(with event: NSEvent) {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        wasForceClick = false
        isPressed = true
        if event.modifierFlags.isDisjoint(with: [.command, .shift, .control]), let item = item(atRow: row),
            delegate?.outlineView?(self, shouldSelectItem: item) ?? true
        {
            let wasSelected = selectedRowIndexes == [row]
            // As AppKit does: at once, but for a row of a larger selection only when the button is up.
            if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
            followPress(from: event.locationInWindow, item: item, wasSelected: wasSelected)
        }
        if !wasForceClick { super.mouseDown(with: event) }
        isPressed = false
        // Known only now: a Force click starts as an ordinary one.
        if !wasForceClick { tryToPerform(#selector(MainSplitViewController.endPeek(_:)), with: self) }
        released?()
    }

    private func followPress(from start: NSPoint, item: Any, wasSelected: Bool) {
        while let event = NSApp.nextEvent(
            matching: [.leftMouseUp, .leftMouseDragged, .pressure], until: .distantFuture, inMode: .eventTracking,
            dequeue: true)
        {
            switch event.type {
            case .pressure:
                // Stage 2 is the second, deeper click. Once a press.
                guard event.stage >= 2, !wasForceClick else { continue }
                wasForceClick = true
                forceClicked(item, wasSelected: wasSelected)
            case .leftMouseDragged:
                // A finger that presses harder also moves a little.
                let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
                if wasForceClick || moved < 4 { continue }
                fallthrough
            default:
                // A Force click has done its work: as a click it could select nothing, now that the inspector has made the
                // list narrower, or be the second of a double click.
                if !wasForceClick { NSApp.postEvent(event, atStart: true) }
                return
            }
        }
    }

    /// Opens the inspector for the row, and closes it on the row that a Force click opened it for.
    private func forceClicked(_ item: Any, wasSelected: Bool) {
        let row = self.row(forItem: item)
        guard row >= 0 else { return }
        if selectedRowIndexes != [row] { selectRowIndexes([row], byExtendingSelection: false) }
        forceSelected?()
        let action =
            wasSelected
            ? #selector(MainSplitViewController.togglePeek(_:))
            : #selector(MainSplitViewController.peek(_:))
        tryToPerform(action, with: self)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, endKeys.keyEquivalent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !endKeys.keyDown(event) { super.keyDown(with: event) }
    }

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        guard !syncing, let item, let userOpens else {
            super.expandItem(item, expandChildren: expandChildren)
            return
        }
        userOpens(item, true, expandChildren)
    }

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        guard !syncing, let item, let userOpens else {
            super.collapseItem(item, collapseChildren: collapseChildren)
            return
        }
        userOpens(item, false, collapseChildren)
    }

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        var frame = super.frameOfOutlineCell(atRow: row)
        switch layout {
        case .tree: break
        case .sections:
            guard level(forRow: row) > 0 else { return .zero }
            frame.origin.x -= indentationPerLevel
        }
        return frame
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        // A section's heading spans the columns: AppKit asks for its frame with column -1.
        guard column >= 0, tableColumns[column] === outlineTableColumn else { return frame }
        if layout == .sections, level(forRow: row) > 0 {
            frame.origin.x -= indentationPerLevel
            frame.size.width += indentationPerLevel
        }
        return frame
    }

    /// The list, not the search field, has the keyboard focus when the window opens, as in Windows; set before
    /// the window is shown, this also spares the search field's editor at launch (about 6 ms of budget P6).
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
