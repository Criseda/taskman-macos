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
    /// Called with whether the Threads column is shown: thread counts cost the sampler a call per process.
    let threadsShown: (Bool) -> Void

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
        // Right-click the header to show or hide columns (all but Name); the autosave keeps the choice.
        let menu = NSMenu()
        menu.delegate = context.coordinator
        table.headerView?.menu = menu
        context.coordinator.table = table
        context.coordinator.threadsShown = threadsShown
        context.coordinator.adoptSort(from: table)
        context.coordinator.reportThreadsShown()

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
final class ProcessTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    weak var table: NSTableView?
    var threadsShown: (Bool) -> Void = { _ in }
    private let stability = SortStability()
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

        let listing = ProcessListing(
            processes: snapshot.processes, mode: mode, sort: sort, query: query, userName: userName,
            bundleID: query.isEmpty ? { _ in nil } : bundleIDs.id, stability: stability)
        let old = rows
        rows = listing.rows(collapsed: mode == .tree ? collapsed : [])
        let reloaded = applyOrder(from: old.map(\.pid), to: rows.map(\.pid))

        // Rows keep their views as they move, so only rows whose own numbers changed are drawn again.
        var oldRow: [pid_t: ProcessRow] = [:]
        oldRow.reserveCapacity(old.count)
        for r in old { oldRow[r.pid] = r }
        let visible = table.rows(in: table.visibleRect)
        var changed = IndexSet()
        for row in visible.lowerBound..<min(visible.upperBound, rows.count) where !reloaded {
            let now = rows[row]
            if oldRow[now.pid] == now, let p = byPID[now.pid], let then = previous[now.pid],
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

    /// Brings the table from the `old` order of pids to the `new` one by moving, inserting and removing rows, so
    /// rows that only change places keep their views and are not drawn again: when one process passed others,
    /// rewriting the rows in place redrew every row it passed. Returns true if it reloaded the whole table
    /// instead, after a change of sort, mode or search, where nearly every row moves.
    private func applyOrder(from old: [pid_t], to new: [pid_t]) -> Bool {
        guard let table, old != new else { return false }
        let maxMoves = 200
        if old.isEmpty {
            table.reloadData()
            return true
        }
        let kept = Set(new)
        var current = old
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        defer { NSAnimationContext.endGrouping() }
        table.beginUpdates()
        var gone = IndexSet()
        for (i, pid) in current.enumerated() where !kept.contains(pid) { gone.insert(i) }
        if !gone.isEmpty {
            table.removeRows(at: gone, withAnimation: [])
            current = current.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        }
        var moves = 0
        for i in new.indices {
            if i < current.count && current[i] == new[i] { continue }
            moves += 1
            if moves > maxMoves {
                table.endUpdates()
                table.reloadData()
                return true
            }
            if i < current.count, let j = current[(i + 1)...].firstIndex(of: new[i]) {
                table.moveRow(at: j, to: i)
                current.insert(current.remove(at: j), at: i)
            } else {
                table.insertRows(at: [i], withAnimation: [])
                current.insert(new[i], at: i)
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

    // MARK: Columns

    func reportThreadsShown() {
        let column = table?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(ProcessColumn.threads.rawValue))
        threadsShown(column.map { !$0.isHidden } ?? false)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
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

    init(column: ProcessColumn, coordinator: ProcessTableCoordinator) {
        self.coordinator = coordinator
        numeric = column.isNumeric
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier(column.rawValue)
        // Drawn again only when asked (a new text, a new selection state, a new width), not when AppKit moves it.
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Truncation and right alignment depend on the width.
        if newSize.width != frame.width { needsDisplay = true }
        super.setFrameSize(newSize)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let lines = numeric ? TextLines.digits : TextLines.plain
        var (line, width) = lines.line(text)
        let available = max(0, bounds.width - textX - 2)
        if width > available {
            line = CTLineCreateTruncatedLine(line, Double(available), .end, lines.ellipsis) ?? line
            width = available
        }
        let font = lines.font
        let height = ceil(font.ascender - font.descender)
        let top = ((bounds.height - height) / 2).rounded()
        // The text takes its colour from the context (kCTForegroundColorFromContextAttributeName).
        (backgroundStyle == .emphasized ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor).setFill()
        let x = numeric ? bounds.width - 2 - width : textX
        if isFlipped {
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: x, y: top + font.ascender)
        } else {
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: bounds.height - top - font.ascender)
        }
        CTLineDraw(line, context)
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

/// Laid-out text by string, so a cell drawing a string seen before draws the line already laid out: CPU % and
/// memory values come back often, and laying text out was most of a cell's drawing time. The cache holds at most
/// `capacity` lines and starts over when full, so it cannot grow without bound.
@MainActor
private final class TextLines {
    static let plain = TextLines(font: .systemFont(ofSize: NSFont.systemFontSize))
    static let digits = TextLines(font: .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular))
    static let capacity = 4096

    let font: NSFont
    let ellipsis: CTLine
    private var lines: [String: (line: CTLine, width: CGFloat)] = [:]

    private init(font: NSFont) {
        self.font = font
        ellipsis = CTLineCreateWithAttributedString(Self.attributed("…", font: font))
    }

    private static func attributed(_ string: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(
            string: string,
            attributes: [
                .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
    }

    func line(_ string: String) -> (line: CTLine, width: CGFloat) {
        if let cached = lines[string] { return cached }
        if lines.count >= Self.capacity { lines.removeAll(keepingCapacity: true) }
        let line = CTLineCreateWithAttributedString(Self.attributed(string, font: font))
        let entry = (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        lines[string] = entry
        return entry
    }
}
