// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import TaskManKit

/// One cell of the Details and Processes tables: one line of text, numbers right-aligned in monospaced digits.
/// A name cell can be indented with a disclosure button (tree rows, groups) and carry an icon; a number cell can
/// be tinted by load (the Processes page's heat map, SPEC 4.0).
///
/// The cell draws its text itself, without an `NSTextField`: a screenful is about 250 cells, and with text fields
/// filling the first one added about 45 ms to the window's first frame (budget P6). Cells are updated in place
/// every tick, so an update only redraws a cell whose text, tint or icon changed. For VoiceOver the text is a
/// static text element, as a text field's would be, made only when an assistive app asks for it.
final class TableCell: NSTableCellView {
    /// The row's key (a pid), passed to `onToggle` when the disclosure button is clicked.
    var key: Int32 = 0
    var onToggle: ((Int32) -> Void)?

    private var text = ""
    private var heat: Int?
    private var bold = false
    private var icon: NSImage?
    private var reserveIcon = false
    private var disclosure: NSButton?
    private var textX: CGFloat = TableCell.inset
    private let numeric: Bool

    static let inset: CGFloat = 4
    static let indent: CGFloat = 16
    private static let iconSize: CGFloat = 16
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let boldFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    private static let digits = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static func style(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return style
    }
    private static let left = style(.left)
    private static let right = style(.right)
    /// The heat map's tints, by level (`Heat.level`): the system accent colour, stronger for higher loads. The lowest,
    /// for 0 %, makes each column a solid block, as in Windows.
    private static let heatAlpha: [CGFloat] = [0.05, 0.10, 0.18, 0.28, 0.40, 0.55]

    init(identifier: String, numeric: Bool) {
        self.numeric = numeric
        super.init(frame: .zero)
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The table sets the cell's frame and the cell lays out its own contents, so it needs no constraints. With
    /// the default (true), which the table sets on every cell it adds, AppKit gives each cell in a window that uses
    /// Auto Layout (the split view's) an engine of its own: about 250 for a screenful, 1.5 to 2.7 MB (budget P4).
    override var translatesAutoresizingMaskIntoConstraints: Bool {
        get { false }
        set {}
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = backgroundStyle == .emphasized
        // The tint is the layer's background, not part of the drawing: macOS keeps a drawing of grey text in far less
        // memory than one with colour (budget P2). Set here, it follows the accent colour and the appearance.
        let tint = selected ? nil : heat.map { Self.heatAlpha[min($0, Heat.levels)] }
        layer?.backgroundColor = tint.map { NSColor.controlAccentColor.withAlphaComponent($0).cgColor }
        if let icon {
            let y = ((bounds.height - Self.iconSize) / 2).rounded()
            icon.draw(in: NSRect(x: textX, y: y, width: Self.iconSize, height: Self.iconSize))
        }
        guard !text.isEmpty else { return }
        let font = font
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : NSColor.labelColor,
            .paragraphStyle: numeric ? Self.right : Self.left,
        ]
        (text as NSString).draw(
            with: textRect(font), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes)
    }

    private var font: NSFont { numeric ? Self.digits : bold ? Self.boldFont : Self.font }

    private func textRect(_ font: NSFont) -> NSRect {
        let x = textX + (icon == nil && !reserveIcon ? 0 : Self.iconSize + 6)
        let height = ceil(font.ascender - font.descender)
        return NSRect(
            x: x, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - x - Self.inset),
            height: height)
    }

    // MARK: Accessibility

    private var textElement: NSAccessibilityElement?

    /// The disclosure button, then the text, as in a standard outline row.
    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        if let disclosure, !disclosure.isHidden {
            children.append(NSAccessibility.unignoredDescendant(of: disclosure) ?? disclosure)
        }
        if !text.isEmpty {
            let element = textElement ?? NSAccessibilityElement()
            if textElement == nil {
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityParent(self)
                textElement = element
            }
            element.setAccessibilityValue(text)
            element.setAccessibilityHelp(toolTip)
            element.setAccessibilityFrameInParentSpace(textRect(font))
            children.append(element)
        }
        return children
    }

    override func layout() {
        super.layout()
        if let disclosure {
            disclosure.frame.origin = CGPoint(
                x: textX - Self.indent, y: ((bounds.height - disclosure.frame.height) / 2).rounded())
        }
    }

    /// The text, with the admin-helper tooltip on "—" (SPEC 4.2).
    func show(_ text: String, bold: Bool = false) {
        guard self.text != text || self.bold != bold else { return }
        self.text = text
        self.bold = bold
        needsDisplay = true
        let help = text == ProcessFormat.unavailable ? ProcessFormat.unavailableHelp : nil
        if toolTip != help { toolTip = help }
    }

    /// The heat-map tint, nil for none.
    func showHeat(_ level: Int?) {
        guard heat != level else { return }
        heat = level
        needsDisplay = true
    }

    /// An icon before the text; with `reserve`, rows without one keep its space, so names line up.
    func showIcon(_ icon: NSImage?, reserve: Bool = false) {
        guard self.icon !== icon || reserveIcon != reserve else { return }
        self.icon = icon
        reserveIcon = reserve
        needsDisplay = true
    }

    /// Indents the text by `depth` levels; with `disclosable`, leaves room for a disclosure button, shown when
    /// the row `hasChildren`.
    func showTree(disclosable: Bool, depth: Int, hasChildren: Bool, expanded: Bool) {
        let x = disclosable ? Self.inset + CGFloat(depth + 1) * Self.indent : Self.inset
        if x != textX {
            textX = x
            needsLayout = true
            needsDisplay = true
        }
        guard disclosable else {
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

    @objc private func toggle() { onToggle?(key) }
}

/// The table both pages use: ← and → collapse and expand the selected row, and ← on a child row selects its parent
/// (SPEC 4.0), as in Windows' and Finder's lists.
final class TaskTableView: NSTableView {
    /// Called with true for →, false for ←, and the row; returns whether it handled the key.
    var onArrow: ((_ expand: Bool, _ row: Int) -> Bool)?
    let endKeys = EndTaskKeys()

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, endKeys.keyEquivalent(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if endKeys.keyDown(event) { return }
        let row = selectedRow
        if row >= 0, selectedRowIndexes.count == 1, let onArrow,
            event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        {
            switch event.specialKey {
            case .leftArrow?: if onArrow(false, row) { return }
            case .rightArrow?: if onArrow(true, row) { return }
            default: break
            }
        }
        super.keyDown(with: event)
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

/// Gives a page's table the keyboard focus once it is in the window, so arrows, typing a name and Delete act on
/// the list, as in Windows, rather than the search field taking the first keys.
@MainActor func focusWhenShown(_ table: NSTableView) {
    DispatchQueue.main.async { [weak table] in
        guard let table, let window = table.window else { return }
        window.makeFirstResponder(table)
    }
}
