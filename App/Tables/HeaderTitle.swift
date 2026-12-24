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
            let bold = make(name, sorted: true, alignment: cell.alignment).size().width + sortArrowRoom
            let above = widest.map { TotalsHeaderView.text($0).size().width + 2 * TableCell.inset } ?? 0
            tableColumn.minWidth = max(tableColumn.minWidth, ceil(max(bold, above)))
        }
        (table.headerView as? TotalsHeaderView)?.totals = totals
        table.headerView?.needsDisplay = true
    }

    /// The sort arrow and the cell's margins beside a title.
    private static let sortArrowRoom: CGFloat = 32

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
/// AppKit draws everything but the totals and the dividers beside them, in the lower part, as it draws its one-line header. Neither the header nor its
/// cells may override `draw`: AppKit then drops the frosted backing, and rows show through. Nor may a cell hold a Swift
/// value: AppKit copies cells byte for byte, and the copy crashes.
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
            return super.mouseDown(with: event)
        }
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let moved = abs(next.locationInWindow.x - event.locationInWindow.x)
            guard next.type == .leftMouseUp || moved > 8 else { continue }
            NSApp.postEvent(onTitle(next) ?? next, atStart: true)
            break
        }
        super.mouseDown(with: press)
    }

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

    /// Draws the totals, each ending where the numbers below it end, and the dividers between them. Clicks go to the
    /// header.
    private final class Overlay: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draw(_ dirtyRect: NSRect) {
            guard let header = superview as? TotalsHeaderView, let table = header.tableView else { return }
            let end = header.columnsEnd
            NSColor.separatorColor.setFill()
            NSRect(x: end, y: bounds.maxY - 1, width: max(0, bounds.maxX - end), height: 1).fill()
            for (index, column) in table.tableColumns.enumerated() where !column.isHidden {
                // AppKit's divider stands beside the title only: this is the rest of it, beside the total.
                let title = header.headerRect(ofColumn: index), margin = TotalsHeaderView.dividerMargin
                // Every time: drawing a total changes the colour.
                NSColor.separatorColor.setFill()
                NSRect(x: title.maxX - 1, y: margin, width: 1, height: title.minY).fill()
                guard let total = header.totals[column.identifier] else { continue }
                let text = TotalsHeaderView.text(total), size = text.size()
                let end = title.minX + column.width - TableCell.inset
                text.draw(at: NSPoint(x: end - size.width, y: TotalsHeaderView.totalHeight + 6 - size.height))
            }
        }
    }
}
