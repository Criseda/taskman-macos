// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Startup apps page's table (SPEC 4.4). `TaskOutlineCoordinator` is the table; this is its rows, cells and menu.
struct StartupTable: NSViewRepresentable {
    let items: [StartupItem]
    let query: String
    let endTasks: EndTasks

    func makeCoordinator() -> StartupTableCoordinator { StartupTableCoordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: StartupTableCoordinator) {
        coordinator.dismantle()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = coordinator.makeTable(autosaveName: "startup", minColumnWidth: 50, endTasks: endTasks) { table in
            table.usesAlternatingRowBackgroundColors = true
        }
        Publishers.lookup.observe(coordinator) { [weak coordinator] in coordinator?.publishersArrived() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(items: items, query: query)
    }
}

extension StartupColumn: TaskColumn {
    static var firstSort: Self { .name }
    var isNumeric: Bool { false }

    var width: CGFloat {
        switch self {
        case .name: 250
        case .publisher: 180
        case .status: 90
        case .scope: 60
        case .program: 420
        }
    }
}

@MainActor
final class StartupTableCoordinator: TaskOutlineCoordinator<String, StartupColumn> {
    private var items: [StartupItem]?
    private var query = ""
    private var sort = (column: StartupColumn.name, ascending: true)
    private var byID: [String: StartupItem] = [:]
    private var publishersChanged = false
    private let listing = StartupListing(publisher: { $0.file.flatMap { Publishers.lookup.known($0) ?? nil } })

    func update(items: [StartupItem], query: String) {
        guard items != self.items || query != self.query else { return }
        self.items = items
        self.query = query
        refresh()
    }

    /// Developers were read in the background.
    func publishersArrived() {
        publishersChanged = true
        refresh()
    }

    override func rebuild() {
        guard let items else { return }
        let previous = byID
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        selected.formIntersection(byID.keys)
        let rows = listing.rows(items, query: query, sort: sort.column, ascending: sort.ascending)
        let redrawAll = publishersChanged
        publishersChanged = false
        show(
            RowTree(rows.map { ($0.id, 0) }), expandable: [], open: [],
            changed: { redrawAll || previous[$0] != self.byID[$0] })
    }

    override func sort(by column: StartupColumn, ascending: Bool) { sort = (column, ascending) }

    override func name(of id: String) -> String? { byID[id]?.name }

    override func configure(_ cell: TableCell, column: StartupColumn, id: String) {
        guard let item = byID[id] else { return }
        cell.show(listing.text(column, of: item), unavailable: "TaskMan may not read this item's plist")
        if column == .name {
            cell.showIcon(item.app.flatMap { ProcessIcons.shared.icon(forBundle: $0) }, reserve: true)
        }
    }

    override func addRowCommands(to menu: NSMenu) {
        let items = selectedIDs().compactMap { byID[$0] }
        RowMenu.addShowInFinder(to: menu, title: "Reveal Plist in Finder", paths: items.map(\.plist))
        RowMenu.addShowInFinder(to: menu, title: "Reveal Program in Finder", paths: items.compactMap(\.program))
    }

    // The page is read-only: nothing here for End task.
    override var endTrigger: EndTrigger { .detailsPage }
    override func endRequests() -> [EndRequest] { [] }
}
