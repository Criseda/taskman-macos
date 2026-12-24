// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Processes page's table (SPEC 4.1): apps with their helpers, then background processes and macOS, each
/// group expandable, with the numbers tinted by load and the machine's totals in their headers (SPEC 4.0).
/// `TaskOutlineCoordinator` is the table; this is its rows, cells and menu. Grouping runs again only when the
/// processes or the apps change.
struct GroupTable: NSViewRepresentable {
    let snapshot: Snapshot?
    /// Nil until the first read of the running apps: until then nothing is shown, rather than every app's
    /// processes under "Background processes" for a moment.
    let apps: [RunningApp]?
    let query: String
    /// While the user holds Ctrl (`TaskOutlineCoordinator.keeps`).
    let keepFrom: UInt64?
    let endTasks: EndTasks
    let goToDetails: (pid_t) -> Void
    /// Called with what the shown columns need the sampler to read.
    let columnsShown: (ProcessDetails) -> Void
    let selectionChanged: (ListSelection) -> Void

    func makeCoordinator() -> GroupTableCoordinator { GroupTableCoordinator() }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: GroupTableCoordinator) { coordinator.dismantle() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let scroll = coordinator.makeTable(
            autosaveName: "groups", minColumnWidth: 50, endTasks: endTasks, columnsShown: columnsShown,
            selectionChanged: selectionChanged
        ) { table in
            table.layout = .sections
            // Tinted cells meet with a hairline between columns, as in Windows; no stripes under the tint.
            table.intercellSpacing = NSSize(width: 1, height: 0)
            table.rowHeight = 22
            table.floatsGroupRows = false
            table.headerView = table.headerView.map(TotalsHeaderView.init(replacing:))
            table.target = coordinator
            table.doubleAction = #selector(GroupTableCoordinator.doubleClicked(_:))
        }
        BundleIDs.shared.lookup.observe(coordinator) { [weak coordinator] in coordinator?.bundleIDsArrived() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.goToDetails = goToDetails
        context.coordinator.update(snapshot: snapshot, apps: apps, query: query, keepFrom: keepFrom)
    }
}

extension GroupColumn: TaskColumn {
    /// The widest total the header can show (`GroupFormat.headerTotal`): the column is never narrower.
    fileprivate var widestTotal: String? {
        switch self {
        case .name, .preventsSleep: nil
        case .cpu, .memory, .gpu: "100%"
        case .disk: "8888.8 MB/s"
        case .network: "8888.8 Mbps"
        }
    }

    var width: CGFloat {
        switch self {
        case .name: 300
        case .cpu, .memory, .gpu: 90
        case .disk, .network: 100
        case .preventsSleep: 130
        }
    }
}

@MainActor
final class GroupTableCoordinator: TaskOutlineCoordinator<GroupRowID, GroupColumn> {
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
    private var byPID: [pid_t: ProcessSample] = [:]
    private var format = GroupFormat(cores: 1, totalMemoryBytes: nil, totalDiskBytesPerSecond: nil)
    /// The machine's total shown in each heat column's header.
    private var headerTotals: [GroupColumn: String] = [:]
    /// Groups the user expanded, by leader pid.
    private var expanded = Set<pid_t>()
    private let stability = GroupStability(cores: ProcessInfo.processInfo.activeProcessorCount)
    private let cores = ProcessInfo.processInfo.activeProcessorCount
    private let defaults = UserDefaults.standard

    /// Right-click → Resource Values (SPEC 4.1): Memory and Disk as values or percentages, kept after a relaunch.
    static let memoryPercentKey = "processes.memoryAsPercent"
    static let diskPercentKey = "processes.diskAsPercent"

    func update(snapshot newSnapshot: Snapshot?, apps newApps: [RunningApp]?, query: String, keepFrom: UInt64?) {
        let keeps = keeps(self.snapshot, from: keepFrom)
        let snapshot = keeps ? self.snapshot : newSnapshot
        let apps = keeps ? self.apps : newApps
        guard snapshot?.timeNanos != self.snapshot?.timeNanos || apps != self.apps || query != self.query else {
            return
        }
        self.snapshot = snapshot
        self.apps = apps
        self.query = query
        refresh()
    }

    override func rebuild() {
        guard let snapshot, let apps else { return }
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
            },
            totalNetworkBytesPerSecond: snapshot.systemRates.map {
                $0.networkReceivedBytesPerSecond + $0.networkSentBytesPerSecond
            })
        format.memoryAsPercent = defaults.bool(forKey: Self.memoryPercentKey)
        format.diskAsPercent = defaults.bool(forKey: Self.diskPercentKey)

        var unread = false
        let listing = GroupListing(
            grouping: grouping!, snapshot: snapshot, sort: sort, query: query, expanded: expanded,
            bundleID: { p in
                if let id = BundleIDs.shared.known(of: p) { return id }
                unread = true
                return nil
            }, stability: stability)
        self.listing = listing
        // While bundle IDs are still being read, the search may yet find a selected row: it stays selected.
        if !unread { selected.formIntersection(listing.rows.map(\.id)) }
        // Sections are always open.
        let sections = Set(listing.tree.roots)
        show(
            listing.tree, expandable: sections.union(listing.rows.lazy.filter(\.hasChildren).map(\.id)),
            open: sections.union(listing.rows.lazy.filter(\.expanded).map(\.id)), changed: { _ in true })
        updateHeaders(snapshot)
    }

    private func updateHeaders(_ snapshot: Snapshot) {
        var changed = false
        for column in GroupColumn.allCases where column.hasHeat && isShown(column) {
            let total = GroupFormat.headerTotal(
                column, system: snapshot.system, rates: snapshot.systemRates, gpuPercent: snapshot.gpuPercent)
            guard headerTotals[column] != total else { continue }
            headerTotals[column] = total
            changed = true
        }
        if changed { updateTitles() }
    }

    override func total(of column: GroupColumn) -> (now: String?, widest: String?) {
        (headerTotals[column], column.widestTotal)
    }

    override func sort(by column: GroupColumn, ascending: Bool) {
        sort = GroupSort(column: column, ascending: ascending)
    }

    override func setOpen(_ id: GroupRowID, _ open: Bool, all: Bool) {
        guard case .group(let leader) = id else { return }
        if open { expanded.insert(leader) } else { expanded.remove(leader) }
    }

    /// Double-clicking a group expands or collapses it, as in Windows.
    @objc func doubleClicked(_ sender: NSOutlineView) {
        if let id = id(atRow: sender.clickedRow), case .group = id { toggle(id) }
    }

    /// Bundle IDs were read in the background: only a search uses them.
    func bundleIDsArrived() {
        if !query.isEmpty { refresh() }
    }

    // MARK: Row menu

    override func addRowCommands(to menu: NSMenu) {
        RowMenu.addEndCommands(to: menu, endTasks: endTasks, alwaysAsks: false)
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
                        self?.refresh()
                    })
            }
            item.submenu = choices
            submenu.addItem(item)
        }
        values.submenu = submenu
        menu.addItem(values)
    }

    override func listSelection() -> ListSelection {
        let ids = selectedIDs()
        guard ids.count == 1, case .group(let leader) = ids[0], let group = listing?.groups[leader],
            group.members.count > 1
        else { return ListSelection(pids: ids.compactMap(detailsPID(of:))) }
        return ListSelection(pids: [leader], group: GroupFormat.name(group.name, count: group.members.count))
    }

    override var endTrigger: EndTrigger { .processesPage }

    /// A group row stands for its whole group, also while a search shows only some of its processes.
    override func endRequests() -> [EndRequest] {
        guard let snapshot else { return [] }
        return selectedIDs().compactMap {
            EndRequest.row($0, groups: listing?.groups ?? [:], processes: snapshot.processes, byPID: byPID)
        }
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

    // MARK: Cells

    override func heading(of id: GroupRowID) -> String? {
        guard case .section(let section) = id else { return nil }
        return "\(section.title) (\(listing?.sectionCounts[section] ?? 0))"
    }

    override func name(of id: GroupRowID) -> String? {
        switch id {
        case .group(let leader): listing?.groups[leader]?.name
        case .member(let pid): byPID[pid]?.name
        case .section: nil
        }
    }

    override func configure(_ cell: TableCell, column: GroupColumn, id: GroupRowID) {
        guard let listing else { return }
        let values: GroupValues
        let name: String
        switch id {
        case .section: return
        case .group(let leader):
            guard let v = listing.groupValues[leader], let group = listing.groups[leader] else { return }
            values = v
            name = GroupFormat.name(group.name, count: v.processCount)
            if column == .name {
                // The leader's icon: the app's, or for a group without an app, its leader's if that is one.
                cell.showIcon(ProcessIcons.shared.icon(forPID: leader), reserve: true)
            }
        case .member(let pid):
            guard let p = byPID[pid] else { return }
            values = GroupValues(process: p)
            name = p.name
            if column == .name {
                cell.showIcon(ProcessIcons.shared.icon(forPID: pid), reserve: true)
            }
        }
        cell.show(column == .name ? name : format.text(column, of: values))
        cell.showHeat(format.share(column, of: values).map { Heat.level(share: $0) })
    }
}
