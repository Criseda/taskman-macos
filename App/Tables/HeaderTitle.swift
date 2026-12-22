// SPDX-License-Identifier: GPL-3.0-only
import AppKit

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
