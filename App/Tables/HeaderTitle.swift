// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Column titles in AppKit's standard header, on both pages.
///
/// The titles are in the rows' text size (13 pt), not AppKit's default for headers (11 pt): the totals above them are
/// read at a glance, as in Windows, and at 11 pt they were too small to read comfortably (the maintainer, 2026-12-20).
/// AppKit draws a plain title in its own size whatever the cell's font, so each title is styled text, and the sorted
/// column's title is set in bold here as AppKit sets it (Finder's list view).
///
/// On the Processes page a heat column has the machine's total above its title, as in Windows (SPEC 4.0): "23%" over
/// "CPU" (`TotalsHeaderView`). VoiceOver reads it as "CPU, 23%".
@MainActor enum HeaderTitle {
    /// Sets every column's title; `title` gives a column's title, its total, and the widest total it can show.
    static func apply(to table: NSTableView, title: (String) -> (String, String?, String?)?) {
        let sort = table.sortDescriptors.first
        var totals: [NSUserInterfaceItemIdentifier: String] = [:]
        for tableColumn in table.tableColumns {
            let key = tableColumn.identifier.rawValue
            guard let (name, total, widest) = title(key) else { continue }
            totals[tableColumn.identifier] = total
            let cell = tableColumn.headerCell
            let title = make(name, sorted: key == sort?.key, alignment: cell.alignment)
            if let sort, key == sort.key, cell is LeadingArrowHeaderCell {
                // The whole line is aligned as its first character is.
                let line = title.attribute(.paragraphStyle, at: 0, effectiveRange: nil)!
                title.insert(arrow(ascending: sort.ascending), at: 0)
                title.addAttribute(.paragraphStyle, value: line, range: NSRange(location: 0, length: title.length))
            }
            cell.attributedStringValue = title
            cell.setAccessibilityLabel(total.map { "\(name), \($0)" } ?? name)
            // Wide enough for the title in bold with the sort arrow, and for the widest total, so neither is cut short.
            let bold = make(name, sorted: true, alignment: cell.alignment).size().width + arrowRoom(cell.alignment)
            let above =
                widest.map { TotalsHeaderView.text($0).size().width + TableCell.inset + TableCell.numberInset } ?? 0
            tableColumn.minWidth = max(tableColumn.minWidth, ceil(max(bold, above)))
        }
        (table.headerView as? TotalsHeaderView)?.totals = totals
        table.headerView?.needsDisplay = true
    }

    /// The sort arrow and the cell's margins beside a title: AppKit's arrow at the right edge, and ours to the left.
    private static func arrowRoom(_ alignment: NSTextAlignment) -> CGFloat { alignment == .right ? 28 : 32 }

    /// The sort arrow as AppKit draws it, and the space before the title.
    private static func arrow(ascending: Bool) -> NSAttributedString {
        let look = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)
            .applying(.init(paletteColors: [.secondaryLabelColor]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(
            systemSymbolName: ascending ? "chevron.up" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(look)
        if let size = attachment.image?.size {
            // In the middle of the capitals' height.
            let middle = NSFont.systemFont(ofSize: NSFont.systemFontSize).capHeight / 2
            attachment.bounds = NSRect(x: 0, y: middle - size.height / 2, width: size.width, height: size.height)
        }
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: "  "))
        return text
    }

    private static func make(_ title: String, sorted: Bool, alignment: NSTextAlignment) -> NSMutableAttributedString {
        // Styled text overrides the cell's alignment, so it carries the column's own.
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        // Ending with the numbers below: AppKit leaves 2 pt less than the rows' inset, and 1 pt more once sorted.
        if alignment == .right { style.tailIndent = (sorted ? 3 : 2) - TableCell.numberInset }
        return NSMutableAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: sorted ? .semibold : .regular),
                .foregroundColor: sorted ? NSColor.labelColor : NSColor.secondaryLabelColor, .paragraphStyle: style,
            ])
    }
}

/// AppKit's header cell for a right-aligned title, whose sort arrow is part of the title, to its left (`HeaderTitle`).
/// AppKit puts its own at the right edge, where it pushed the title off its numbers with every sort (the maintainer,
/// 2026-12-24). It must not override `draw` nor hold a value (`TotalsHeaderView` says why).
final class LeadingArrowHeaderCell: NSTableHeaderCell {
    /// AppKit ends the title where its arrow starts. At the edge and with no width, it shows none and leaves the title
    /// in place, but for 1 pt.
    override func sortIndicatorRect(forBounds bounds: NSRect) -> NSRect {
        NSRect(x: bounds.maxX, y: bounds.minY, width: 0, height: 0)
    }
}

/// AppKit's header, taller by one line, with the machine's totals above the titles.
///
/// AppKit draws its one-line header in the lower part, and `Overlay` the totals and what is beside them. Neither the
/// header nor its cells may override `draw`: AppKit then drops the frosted backing, and rows show through. Nor may a
/// cell hold a Swift value: AppKit copies cells byte for byte, and the copy crashes.
final class TotalsHeaderView: NSTableHeaderView {
    /// A line of 13 pt text.
    private static let totalHeight: CGFloat = 16

    /// AppKit's dividers start this far below the top of its header, and end as far above the bottom.
    private static let dividerMargin: CGFloat = 6

    /// The total of each column that has one.
    fileprivate(set) var totals: [NSUserInterfaceItemIdentifier: String] = [:] {
        didSet { if totals != oldValue { overlay.needsDisplay = true } }
    }
    private let overlay = Overlay()
    /// The column whose total is under a held mouse button, while AppKit does not follow the mouse.
    private var heldColumn: Int? { didSet { overlay.needsDisplay = true } }

    init(replacing header: NSTableHeaderView) {
        var frame = header.frame
        frame.size.height += Self.totalHeight
        super.init(frame: frame)
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        // Above what AppKit adds to the header while a column is dragged, which covered half of the totals.
        overlay.wantsLayer = true
        overlay.layer?.zPosition = 1
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Where AppKit draws a column's title, arrow, divider and bottom line: below the totals.
    override func headerRect(ofColumn column: Int) -> NSRect {
        var rect = super.headerRect(ofColumn: column)
        rect.origin.y += Self.totalHeight
        rect.size.height -= Self.totalHeight
        return rect
    }

    /// A click on a total counts as one on the title below it, also for sorting, moving and resizing.
    override func column(at point: NSPoint) -> Int { super.column(at: title(below: point)) }

    /// AppKit follows the mouse itself once the button is down. For a click the release has to be on the title too, and
    /// a drag has to start sideways, so the event after the press is moved down with it.
    override func mouseDown(with event: NSEvent) {
        guard convert(event.locationInWindow, from: nil).y < Self.totalHeight, let press = onTitle(event) else {
            return follow(event)
        }
        // Until then AppKit does not know of the press, so the column is shown held from here.
        heldColumn = column(at: convert(event.locationInWindow, from: nil))
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let moved = abs(next.locationInWindow.x - event.locationInWindow.x)
            guard next.type == .leftMouseUp || moved > 8 else { continue }
            NSApp.postEvent(onTitle(next) ?? next, atStart: true)
            break
        }
        heldColumn = nil
        follow(press)
    }

    /// AppKit follows the mouse until the button is up. It moves a dragged column without redrawing the header, so
    /// meanwhile the totals are redrawn with the screen whenever it has moved.
    private func follow(_ press: NSEvent) {
        let link = displayLink(target: self, selector: #selector(dragged))
        link.add(to: .main, forMode: .eventTracking)
        super.mouseDown(with: press)
        link.invalidate()
        overlay.needsDisplay = true
    }

    @objc private func dragged() {
        guard draggedColumn >= 0, drawnDistance != draggedDistance else { return }
        drawnDistance = draggedDistance
        overlay.needsDisplay = true
    }
    private var drawnDistance: CGFloat = 0

    /// The same event, on the title below the total it happened on.
    private func onTitle(_ event: NSEvent) -> NSEvent? {
        let point = title(below: convert(event.locationInWindow, from: nil))
        return NSEvent.mouseEvent(
            with: event.type, location: convert(point, to: nil), modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
    }

    private func title(below point: NSPoint) -> NSPoint { NSPoint(x: point.x, y: max(point.y, Self.totalHeight + 1)) }

    /// AppKit redraws the header when a column is resized, moved, shown or hidden: the rest follows.
    override var needsDisplay: Bool {
        didSet { if needsDisplay { columnsMayHaveChanged() } }
    }

    override func setNeedsDisplay(_ rect: NSRect) {
        super.setNeedsDisplay(rect)
        columnsMayHaveChanged()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        columnsMayHaveChanged()
    }

    /// Past the last column AppKit draws the bottom line of a one-line header, too high for this one. That part is
    /// masked out, but for the bottom, where `Overlay` draws the line.
    private func columnsMayHaveChanged() {
        overlay.needsDisplay = true
        let columns = NSRect(x: bounds.minX, y: bounds.minY, width: columnsEnd - bounds.minX, height: bounds.height)
        let line = NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1)
        guard shown.columns != columns || shown.line != line else { return }
        shown = (columns, line)
        let mask = CAShapeLayer(), path = CGMutablePath()
        path.addRects([columns, line])
        mask.path = path
        wantsLayer = true
        layer?.mask = mask
    }
    private var shown = (columns: NSRect.zero, line: NSRect.zero)

    private var columnsEnd: CGFloat {
        (0..<(tableView?.numberOfColumns ?? 0)).map { headerRect(ofColumn: $0).maxX }.max() ?? 0
    }

    fileprivate static func text(_ total: String) -> NSAttributedString {
        NSAttributedString(
            string: total,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ])
    }

    /// The column that looks held. AppKit sets its cell's state while it draws its part so, which it does not when the
    /// press was on the total. One being dragged is where the pointer has taken it.
    private func held(in table: NSTableView) -> Held? {
        let own = heldColumn.flatMap { table.tableColumns.indices.contains($0) ? $0 : nil }
        let dragged = table.tableColumns.indices.contains(draggedColumn) ? draggedColumn : nil
        guard
            let column = own ?? dragged ?? table.tableColumns.firstIndex(where: { $0.headerCell.state == .on })
        else { return nil }
        return Held(
            column: column, title: headerRect(ofColumn: column),
            byAppKit: table.tableColumns[column].headerCell.state == .on,
            dragged: own == nil && dragged != nil ? draggedDistance : nil)
    }

    private struct Held {
        let column: Int
        /// Where the column stands when it is not dragged.
        let title: NSRect
        let byAppKit: Bool
        /// How far it is dragged.
        let dragged: CGFloat?
    }

    /// Draws the totals, each ending where the numbers below it end, and beside them what AppKit draws beside the
    /// titles only: the dividers, and the fill and edges of a held column. Clicks go to the header.
    private final class Overlay: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let header = superview as? TotalsHeaderView, let table = header.tableView else { return }
            let end = header.columnsEnd
            fill(NSRect(x: end, y: bounds.maxY - 1, width: max(0, bounds.maxX - end), height: 1), .separatorColor)

            let held = header.held(in: table)
            for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
                let title = header.headerRect(ofColumn: index)
                // The edges of a held column are drawn with it, but for one being dragged, which leaves its place.
                let isEdge = held.map { title.maxX == $0.title.minX || title.maxX == $0.title.maxX } ?? false
                if !isEdge || held?.dragged != nil {
                    // Down to AppKit's divider, which leaves the same margin.
                    drawEdge(
                        at: title.maxX, from: TotalsHeaderView.dividerMargin,
                        to: title.minY + TotalsHeaderView.dividerMargin)
                }
                if index != held?.column { drawTotal(of: column, at: title.minX, in: header) }
            }
            if let held { drawHeld(held, in: header, table: table) }
        }

        private func drawHeld(_ held: Held, in header: TotalsHeaderView, table: NSTableView) {
            let title = held.title.offsetBy(dx: held.dragged ?? 0, dy: 0)
            // The part beside the title too, if AppKit does not do it.
            let bottom = held.byAppKit ? title.minY : title.maxY
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // As strong as AppKit's. The system's fill colours come out opaque here and hide the title.
            fill(
                NSRect(x: title.minX, y: 0, width: title.width - 1, height: bottom),
                NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.08 : 0.05))
            for x in [title.minX, title.maxX] {
                if held.byAppKit {
                    drawEdge(at: x, from: 0, to: bottom)
                } else {
                    // Around AppKit's divider.
                    drawEdge(at: x, from: 0, to: title.minY + TotalsHeaderView.dividerMargin)
                    drawEdge(at: x, from: bottom - TotalsHeaderView.dividerMargin, to: bottom)
                }
            }
            drawTotal(of: table.tableColumns[held.column], at: title.minX, in: header)
        }

        /// The last point of a column that ends at `x`.
        private func drawEdge(at x: CGFloat, from top: CGFloat, to bottom: CGFloat) {
            fill(NSRect(x: x - 1, y: top, width: 1, height: bottom - top), .separatorColor)
        }

        private func fill(_ rect: NSRect, _ color: NSColor) {
            color.setFill()
            rect.fill(using: .sourceOver)
        }

        private func drawTotal(of column: NSTableColumn, at x: CGFloat, in header: TotalsHeaderView) {
            guard let total = header.totals[column.identifier] else { return }
            let text = TotalsHeaderView.text(total), size = text.size()
            text.draw(
                at: NSPoint(
                    x: x + column.width - TableCell.numberInset - size.width,
                    y: TotalsHeaderView.totalHeight + 6 - size.height))
        }
    }
}
