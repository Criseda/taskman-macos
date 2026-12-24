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
/// "CPU" (`TwoLineHeaderCell`). VoiceOver reads it as "CPU, 23%".
@MainActor enum HeaderTitle {
    /// What a column's header shows. A table's coordinator keeps it, as header cells cannot hold values.
    struct Shown: Equatable {
        var name: String
        var total: String?
        /// Nil when the table is not sorted by this column.
        var ascending: Bool?
    }

    /// Sets the titles that are not yet as in `shown`; `title` gives a column's title, its total, and the widest total it
    /// can show. The totals change with every snapshot: measuring and drawing all titles each time was a quarter of the
    /// app's CPU use (2026-12-24).
    static func apply(
        to table: NSTableView, shown: inout [String: Shown], title: (String) -> (String, String?, String?)?
    ) {
        let sort = table.sortDescriptors.first
        for (index, tableColumn) in table.tableColumns.enumerated() {
            let key = tableColumn.identifier.rawValue
            guard let (name, total, widest) = title(key) else { continue }
            let old = shown[key]
            let new = Shown(name: name, total: total, ascending: key == sort?.key ? sort?.ascending : nil)
            guard new != old else { continue }
            shown[key] = new
            let cell = tableColumn.headerCell
            let title = make(name, sorted: key == sort?.key, alignment: cell.alignment)
            // `TwoLineHeaderCell` has no margins of its own.
            if cell is TwoLineHeaderCell, cell.alignment == .right {
                let line = title.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSMutableParagraphStyle
                line.tailIndent = -TableCell.numberInset
            }
            if let sort, key == sort.key, cell.alignment == .right {
                // The whole line is aligned as its first character is.
                let line = title.attribute(.paragraphStyle, at: 0, effectiveRange: nil)!
                title.insert(arrow(ascending: sort.ascending, in: cell), at: 0)
                title.addAttribute(.paragraphStyle, value: line, range: NSRange(location: 0, length: title.length))
            }
            if cell is TwoLineHeaderCell {
                title.insert(makeTotal(total, like: title), at: 0)
            }
            cell.attributedStringValue = title
            cell.setAccessibilityLabel(total.map { "\(name), \($0)" } ?? name)
            if let old, Shown(name: old.name, total: total, ascending: old.ascending) == new,
                let header = table.headerView as? TwoLineHeaderView
            {
                header.totalChanged(ofColumn: index)
                continue
            }
            table.headerView?.needsDisplay = true
            // Wide enough for the title in bold with the sort arrow, and for the widest total, so neither is cut short.
            let bold = make(name, sorted: true, alignment: cell.alignment).size().width + arrowRoom(cell.alignment)
            let above =
                widest.map { makeTotal($0, like: title).size().width + TableCell.inset + TableCell.numberInset } ?? 0
            tableColumn.minWidth = max(tableColumn.minWidth, ceil(max(bold, above)))
        }
    }

    /// The sort arrow and the cell's margins beside a title: AppKit's arrow at the right edge, and ours to the left.
    private static func arrowRoom(_ alignment: NSTextAlignment) -> CGFloat { alignment == .right ? 28 : 32 }

    /// Follows light and dark mode, which `labelColor.withAlphaComponent` does not in a symbol.
    private static let arrowColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.75 : 0.67)
    }

    /// The sort arrow as AppKit draws it, and the space before the title.
    private static func arrow(ascending: Bool, in cell: NSTableHeaderCell) -> NSAttributedString {
        // AppKit's own cells brighten what is on their glass; a `TwoLineHeaderCell` starts from the shade that gives.
        let color = cell is TwoLineHeaderCell ? arrowColor : .secondaryLabelColor
        let look = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)
            .applying(.init(paletteColors: [color]))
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

    private static let totalFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .semibold)

    /// The line above a title; empty without a total, so that all titles stand on one line.
    private static func makeTotal(_ total: String?, like title: NSAttributedString) -> NSAttributedString {
        NSAttributedString(
            string: (total ?? " ") + "\n",
            attributes: [
                .font: totalFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: title.attribute(.paragraphStyle, at: 0, effectiveRange: nil)!,
            ])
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
/// 2026-12-24). It must not override `draw`, or AppKit takes the header's glass away (`TwoLineHeaderView`), nor hold a
/// value, as AppKit copies header cells byte for byte.
final class LeadingArrowHeaderCell: NSTableHeaderCell {
    /// AppKit ends the title where its arrow starts. At the edge and with no width, it shows none and leaves the title
    /// in place, but for 1 pt.
    override func sortIndicatorRect(forBounds bounds: NSRect) -> NSRect {
        NSRect(x: bounds.maxX, y: bounds.minY, width: 0, height: 0)
    }
}

/// A header cell of two lines, the machine's total above the title (SPEC 4.0). It draws all of itself, so it is
/// highlighted, dragged and moved as one. A total in a layer above AppKit's cell came apart from its title when a column
/// was dragged (the maintainer, 2026-12-24).
final class TwoLineHeaderCell: NSTableHeaderCell {
    /// AppKit's header is 28 pt high; this is another line of 13 pt text.
    private static let height: CGFloat = 44
    /// Where AppKit starts a title.
    private static let leading: CGFloat = 17
    /// Above and below a divider.
    private static let dividerMargin: CGFloat = 6
    /// Of a line of either font, so the totals' height and the titles'.
    fileprivate static let lineHeight = NSAttributedString(
        string: "0", attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
    ).size().height

    static func use(in table: NSTableView) {
        for column in table.tableColumns {
            let cell = TwoLineHeaderCell(textCell: column.title)
            cell.alignment = column.headerCell.alignment
            column.headerCell = cell
        }
        table.headerView = TwoLineHeaderView(
            frame: NSRect(x: 0, y: 0, width: table.headerView?.frame.width ?? 0, height: height))
    }

    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) { draw(withFrame: frame, in: view) }

    override func draw(withFrame frame: NSRect, in view: NSView) {
        let header = view as? TwoLineHeaderView
        header?.wipeGrey()
        // AppKit sets the state of the cell that is held, but may leave it set after a drag.
        let held = state == .on && header?.isPressed == true
        // AppKit also draws the space past the last column, with a copy that has no title.
        let text = attributedStringValue
        guard text.length > 0 else { return }
        if held {
            let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            fill(frame, NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.08 : 0.05))
        }
        fill(
            NSRect(x: frame.maxX - 1, y: frame.minY, width: 1, height: frame.height)
                .insetBy(dx: 0, dy: held ? 0 : Self.dividerMargin), .separatorColor)
        if held, header?.draggedColumn == -1 {
            // Completes the divider of the column before, as AppKit does.
            for y in [frame.minY, frame.maxY - Self.dividerMargin] {
                fill(
                    NSRect(x: frame.minX - 1, y: y, width: 1, height: Self.dividerMargin - (y > frame.minY ? 1 : 0)),
                    .separatorColor)
            }
        }
        let table = header?.tableView
        let column = table?.tableColumns.first { $0.headerCell === self }
        let height = 2 * Self.lineHeight
        // The last column's header is wider than the column.
        var line = NSRect(
            x: frame.minX, y: frame.midY - height / 2, width: column?.width ?? frame.width - 1, height: height)
        if alignment != .right {
            line = line.insetBy(dx: Self.leading, dy: 0)
            if let sort = table?.sortDescriptors.first, sort.key == column?.identifier.rawValue {
                let lower = NSRect(x: frame.minX, y: frame.midY - 6, width: frame.width, height: 28)
                super.drawSortIndicator(withFrame: lower, in: view, ascending: sort.ascending, priority: 0)
            }
        }
        // Often only the total is drawn again (`totalChanged`). Not `needsToDraw`: a drag draws into an image.
        let clip = NSGraphicsContext.current?.cgContext.boundingBoxOfClipPath ?? .infinite
        let (above, below) = line.divided(atDistance: Self.lineHeight, from: .minYEdge)
        let end = (text.string as NSString).range(of: "\n")
        if clip.intersects(above) { text.attributedSubstring(from: NSRange(0..<end.location)).draw(in: above) }
        if clip.intersects(below) {
            text.attributedSubstring(from: NSRange(end.upperBound..<text.length)).draw(in: below)
        }
    }

    private func fill(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        rect.fill(using: .sourceOver)
    }
}

/// The header for `TwoLineHeaderCell`s. AppKit draws and moves the cells. But once a cell draws itself, it also takes
/// its glass away and paints the header a flat grey first. This wipes the grey before the first cell is drawn, and puts
/// Apple's header material where AppKit has its own glass: in the clip view, right behind the header.
final class TwoLineHeaderView: NSTableHeaderView {
    private let glass = NSVisualEffectView()
    private var hasGrey = false
    /// Whether the mouse button is down on the header.
    private(set) var isPressed = false

    /// Not in `draw`: a header that overrides it does not slide the other columns aside in a drag, as the rows below do.
    override func viewWillDraw() {
        super.viewWillDraw()
        hasGrey = true
    }

    /// Draws the upper line of one column again. In a drag the columns are not where the table has them.
    func totalChanged(ofColumn index: Int) {
        var rect = headerRect(ofColumn: index)
        guard !isPressed else { return needsDisplay = true }
        rect.size.height = (bounds.height / 2).rounded(.down)
        setNeedsDisplay(rect)
    }

    /// Called by each cell before it draws.
    func wipeGrey() {
        guard hasGrey else { return }
        hasGrey = false
        bounds.fill(using: .clear)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        needsDisplay = true
        // Returns when the button is up.
        super.mouseDown(with: event)
        isPressed = false
        needsDisplay = true
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self)
        guard let clip = superview as? NSClipView else { return glass.removeFromSuperview() }
        glass.material = .headerView
        glass.blendingMode = .withinWindow
        if glass.subviews.isEmpty {
            // Along the bottom. Drawn by the cells, it broke while they slid.
            let line = NSBox(frame: NSRect(x: 0, y: 0, width: glass.bounds.width, height: 1))
            line.boxType = .custom
            line.borderWidth = 0
            line.fillColor = .separatorColor
            line.autoresizingMask = [.width, .maxYMargin]
            glass.addSubview(line)
        }
        clip.addSubview(glass, positioned: .below, relativeTo: self)
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(fitGlass), name: name, object: clip)
        }
        fitGlass()
    }

    /// The glass stays in place while the header scrolls sideways.
    @objc private func fitGlass() {
        if let clip = superview { glass.frame = clip.bounds }
    }
}
