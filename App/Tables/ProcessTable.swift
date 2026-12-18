// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Processes tab's table: an `NSTableView` over the listing's rows, flat or as a tree (indented rows with a
/// disclosure button).
///
/// Updates are by pid (AGENTS.md "Architecture rules"). Each snapshot changes only the row count and the visible
/// rows whose process or values changed; the table is never reloaded whole, so a re-sort by CPU every second costs
/// a screenful of cells, not the 1,000 rows. The selection follows its pids, and the scroll position stays.
struct ProcessTable: NSViewRepresentable {
    let snapshot: Snapshot?
    let mode: ProcessListMode
    let query: String

    func makeCoordinator() -> ProcessTableCoordinator { ProcessTableCoordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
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
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autosaveName = "processes"
        table.autosaveTableColumns = true
        // The autosave restores the user's last sort; CPU, highest first, until there is one.
        if table.sortDescriptors.isEmpty {
            table.sortDescriptors = [NSSortDescriptor(key: ProcessColumn.cpu.rawValue, ascending: false)]
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        context.coordinator.adoptSort(from: table)

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(snapshot: snapshot, mode: mode, query: query)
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
final class ProcessTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    weak var table: NSTableView?
    private var snapshot: Snapshot?
    private var mode = ProcessListMode.flat
    private var query = ""
    private var sort = ProcessSort.cpuDescending
    private var rows: [ProcessRow] = []
    private var byPID: [pid_t: ProcessSample] = [:]
    /// Rows the user collapsed in tree mode; every other row is expanded.
    private var collapsed = Set<pid_t>()
    /// The selection, by pid, so it follows its processes as rows move.
    private var selected = Set<pid_t>()
    private var applyingSelection = false
    private var dataShown = false
    private let bundleIDs = BundleIDs()
    private let userName = UserNames.shared.name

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
        let previous = byPID
        var byPID: [pid_t: ProcessSample] = [:]
        byPID.reserveCapacity(snapshot.processes.count)
        for p in snapshot.processes { byPID[p.pid] = p }
        self.byPID = byPID
        collapsed.formIntersection(byPID.keys)
        selected.formIntersection(byPID.keys)

        let listing = ProcessListing(
            processes: snapshot.processes, mode: mode, sort: sort, query: query, userName: userName,
            bundleID: query.isEmpty ? { _ in nil } : bundleIDs.id)
        let old = rows
        rows = listing.rows(collapsed: mode == .tree ? collapsed : [])

        if rows.count != old.count { table.noteNumberOfRowsChanged() }
        let visible = table.rows(in: table.visibleRect)
        var changed = IndexSet()
        for row in visible.lowerBound..<min(visible.upperBound, rows.count) {
            let now = rows[row]
            if row < old.count, old[row] == now, let p = byPID[now.pid], let then = previous[now.pid],
                then.usage == p.usage, then.rates == p.rates, then.name == p.name
            {
                continue
            }
            changed.insert(row)
        }
        // In place: handing cells back to the table (`reloadData(forRowIndexes:)`) cost 40 µs a cell.
        // Columns by position on screen: the user can reorder them.
        let columns = table.tableColumns.map { ProcessColumn(rawValue: $0.identifier.rawValue) }
        for row in changed {
            for (index, column) in columns.enumerated() {
                if let column, let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? ProcessCell
                {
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

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSort(from: tableView)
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
            tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? ProcessCell
            ?? ProcessCell(column: column, coordinator: self)
        configure(cell, column: column, row: row, process: process)
        return cell
    }

    private func configure(_ cell: ProcessCell, column: ProcessColumn, row: Int, process: ProcessSample? = nil) {
        guard row < rows.count, let process = process ?? byPID[rows[row].pid] else { return }
        cell.show(ProcessFormat.text(column, of: process, userName: userName))
        if column == .name {
            let r = rows[row]
            cell.showTree(
                mode == .tree, pid: r.pid, depth: r.depth, hasChildren: r.hasChildren,
                expanded: !collapsed.contains(r.pid))
        }
    }
}

/// One cell: one line of text, numbers right-aligned in monospaced digits. In tree mode the name cell is
/// indented by depth and has a disclosure button for rows with children.
///
/// The cell draws its text itself, without an `NSTextField`: a screenful is about 250 cells, and with text fields
/// filling the first one added about 45 ms to the window's first frame (budget P6). Cells are updated in place
/// every second, so an update only redraws a cell whose text changed.
final class ProcessCell: NSTableCellView {
    private var text = ""
    private var disclosure: NSButton?
    private var textX: CGFloat = 2
    private var pid: pid_t = 0
    private let numeric: Bool
    private weak var coordinator: ProcessTableCoordinator?

    private static let indent: CGFloat = 16
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static func style(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return style
    }
    private static let left = style(.left)
    private static let right = style(.right)

    init(column: ProcessColumn, coordinator: ProcessTableCoordinator) {
        self.coordinator = coordinator
        numeric = column.isNumeric
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(column.rawValue)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let color: NSColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: numeric ? Self.digits : Self.font,
            .foregroundColor: color,
            .paragraphStyle: numeric ? Self.right : Self.left,
        ]
        let font = numeric ? Self.digits : Self.font
        let height = ceil(font.ascender - font.descender)
        let rect = NSRect(
            x: textX, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - textX - 2),
            height: height)
        (text as NSString).draw(
            with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func layout() {
        super.layout()
        if let disclosure {
            disclosure.frame.origin = CGPoint(
                x: textX - Self.indent, y: ((bounds.height - disclosure.frame.height) / 2).rounded())
        }
    }

    func show(_ text: String) {
        guard self.text != text else { return }
        self.text = text
        needsDisplay = true
        let help = text == ProcessFormat.unavailable ? ProcessFormat.unavailableHelp : nil
        if toolTip != help { toolTip = help }
    }

    func showTree(_ tree: Bool, pid: pid_t, depth: Int, hasChildren: Bool, expanded: Bool) {
        self.pid = pid
        let x = tree ? 2 + CGFloat(depth + 1) * Self.indent : 2
        if x != textX {
            textX = x
            needsLayout = true
            needsDisplay = true
        }
        guard tree else {
            disclosure?.isHidden = true
            return
        }
        let button = disclosure ?? makeDisclosure()
        button.isHidden = !hasChildren
        button.state = expanded ? .on : .off
    }

    private func makeDisclosure() -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 13, height: 13))
        button.bezelStyle = .disclosure
        button.setButtonType(.pushOnPushOff)
        button.title = ""
        button.target = self
        button.action = #selector(toggle)
        addSubview(button)
        disclosure = button
        needsLayout = true
        return button
    }

    @objc private func toggle() { coordinator?.toggle(pid) }
}
