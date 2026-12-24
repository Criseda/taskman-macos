// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// The Processes page's columns (SPEC 4.1). A group's process count is in its name, as in Windows.
public enum GroupColumn: String, CaseIterable, Sendable {
    case name, cpu, memory, disk, network, gpu, preventsSleep

    public var title: String {
        switch self {
        case .name: "Name"
        case .cpu: "CPU"
        case .memory: "Memory"
        case .disk: "Disk"
        case .network: "Network"
        case .gpu: "GPU"
        case .preventsSleep: ProcessColumn.preventsSleep.title
        }
    }

    /// Numbers are right-aligned, and Preventing sleep, which would touch the numbers beside it.
    public var isNumeric: Bool { self != .name }

    /// The first click on its header sorts largest first, and Yes before no.
    public var sortsLargestFirst: Bool { self != .name }

    /// Shown only once chosen in the header's menu. Windows' page also opens with Network and without GPU.
    public var startsHidden: Bool { self == .gpu || self == .preventsSleep }

    /// What the sampler has to read for it, beyond what every list shows.
    public var details: ProcessDetails {
        switch self {
        case .name, .cpu, .memory, .disk: []
        case .network: .network
        case .gpu: .gpu
        case .preventsSleep: .sleepPrevention
        }
    }

    /// The columns tinted by load, with the machine's total in their header (SPEC 4.0).
    public var hasHeat: Bool { self != .name && self != .preventsSleep }
}

/// A column and a direction.
public struct GroupSort: Sendable, Equatable {
    public var column: GroupColumn
    public var ascending: Bool

    public init(column: GroupColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// Busiest first, as Windows opens it.
    public static let cpuDescending = GroupSort(column: .cpu, ascending: false)
}

/// The numbers of a group row or a process row on the Processes page.
public struct GroupValues: Sendable, Equatable {
    /// 100 % is one fully busy core, as in `UsageRates`; the page shows it as a share of the machine. Nil on the
    /// first snapshot, before there is an interval.
    public var cpuPercent: Double?
    public var footprintBytes: UInt64?
    /// Read plus write.
    public var diskBytesPerSecond: Double?
    public var processCount: Int
    /// Whether it, or any process of the group, keeps the Mac or its display awake; nil when that was not read.
    public var preventsSleep: Bool?
    /// Bytes sent and received per second.
    public var network: OptionalLoad
    /// Percent of the GPU's time.
    public var gpu: OptionalLoad
    /// False when macOS gives no CPU, memory and disk without the admin helper: the row shows "—".
    public var available: Bool

    public init(
        cpuPercent: Double?, footprintBytes: UInt64?, diskBytesPerSecond: Double?, processCount: Int,
        preventsSleep: Bool? = nil, network: OptionalLoad = .notRead, gpu: OptionalLoad = .notRead, available: Bool
    ) {
        self.cpuPercent = cpuPercent
        self.footprintBytes = footprintBytes
        self.diskBytesPerSecond = diskBytesPerSecond
        self.processCount = processCount
        self.preventsSleep = preventsSleep
        self.network = network
        self.gpu = gpu
        self.available = available
    }

    /// One process's own numbers.
    public init(process p: ProcessSample) {
        let rates = p.rates
        self.init(
            cpuPercent: p.usage == nil ? nil : rates?.cpuPercent, footprintBytes: p.usage?.footprintBytes,
            diskBytesPerSecond: rates.map { $0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond },
            processCount: 1, preventsSleep: p.preventsSleep, network: p.network, gpu: p.gpu,
            available: p.usage != nil)
    }

    /// The sort key of a numeric column. Missing numbers are -1, below every real one.
    func number(_ column: GroupColumn) -> Double {
        switch column {
        case .name: 0
        case .cpu: available ? cpuPercent ?? 0 : -1
        case .memory: footprintBytes.map(Double.init) ?? -1
        case .disk: available ? diskBytesPerSecond ?? 0 : -1
        case .network: network.number
        case .gpu: gpu.number
        case .preventsSleep: preventsSleep == true ? 1 : 0
        }
    }
}

/// A row of the Processes page.
public enum GroupRowID: Hashable, Sendable {
    /// A section's heading: "Apps", "Background processes", "macOS".
    case section(GroupSection)
    /// A group, by its leader's pid.
    case group(pid_t)
    /// A process inside an expanded group.
    case member(pid_t)
}

/// One row, with what the table needs to draw it.
public struct GroupRow: Sendable, Equatable {
    public var id: GroupRowID
    /// Groups of one process have no children and cannot expand.
    public var hasChildren: Bool
    public var expanded: Bool

    public init(id: GroupRowID, hasChildren: Bool = false, expanded: Bool = false) {
        self.id = id
        self.hasChildren = hasChildren
        self.expanded = expanded
    }
}

extension GroupRowID {
    /// Sections, their groups, and the groups' members.
    var depth: Int {
        switch self {
        case .section: 0
        case .group: 1
        case .member: 2
        }
    }
}

extension GroupSection {
    /// The section heading (SPEC 4.1); "macOS" is Windows' "Windows processes".
    public var title: String {
        switch self {
        case .apps: "Apps"
        case .background: "Background processes"
        case .macOS: "macOS"
        }
    }
}

/// The Processes page for one snapshot: sections, groups and the members of expanded groups, filtered and
/// sorted, with every row's numbers.
public struct GroupListing: Sendable {
    public let rows: [GroupRow]
    /// Group rows' numbers, by leader pid.
    public let groupValues: [pid_t: GroupValues]
    /// Groups by leader pid.
    public let groups: [pid_t: ProcessGroup]
    /// Groups shown per section, after the search.
    public let sectionCounts: [GroupSection: Int]

    /// The rows as a tree: sections, their groups, and the members of expanded groups.
    public var tree: RowTree<GroupRowID> { RowTree(rows.map { ($0.id, $0.id.depth) }) }

    /// - expanded: groups the user expanded; a search that matches only some of a group's members expands it too,
    ///   showing just those.
    /// - query: matched like the Details page's search (name, PID, bundle ID), against the group's name and each
    ///   member; a group whose own name matches keeps all its members.
    public init(
        grouping: Grouping, snapshot: Snapshot, sort: GroupSort, query: String = "", expanded: Set<pid_t> = [],
        bundleID: (ProcessSample) -> String? = { _ in nil }, stability: GroupStability? = nil
    ) {
        var byPID: [pid_t: ProcessSample] = [:]
        byPID.reserveCapacity(snapshot.processes.count)
        for p in snapshot.processes { byPID[p.pid] = p }
        let values = Self.values(of: grouping.groups, snapshot: snapshot, byPID: byPID)

        let query = query.trimmingCharacters(in: .whitespaces)
        var groups: [pid_t: ProcessGroup] = [:]
        var shownMembers: [pid_t: [pid_t]] = [:]  // groups whose search hits only some members
        var shown: [ProcessGroup] = []
        for group in grouping.groups {
            groups[group.leader] = group
            if query.isEmpty || Self.matches(group, query: query) {
                shown.append(group)
                continue
            }
            let hits = group.members.filter { pid in
                byPID[pid].map { ProcessListing.matches($0, query: query, bundleID: bundleID) } ?? false
            }
            if !hits.isEmpty {
                shown.append(group)
                shownMembers[group.leader] = hits
            }
        }

        var rows: [GroupRow] = []
        rows.reserveCapacity(shown.count + 3)
        var counts: [GroupSection: Int] = [:]
        var opened = Set<pid_t>()
        for section in GroupSection.allCases {
            let inSection = shown.filter { $0.section == section }
            guard !inSection.isEmpty else { continue }
            counts[section] = inSection.count
            rows.append(GroupRow(id: .section(section)))
            let ordered = Self.sorted(
                inSection.map { ($0.leader, $0.name, values[$0.leader]!) }, by: sort,
                order: stability?.groups(section), cores: stability?.cores ?? 1)
            for leader in ordered {
                let group = groups[leader]!
                let members = shownMembers[leader] ?? group.members
                let open = group.members.count > 1 && (expanded.contains(leader) || shownMembers[leader] != nil)
                rows.append(GroupRow(id: .group(leader), hasChildren: group.members.count > 1, expanded: open))
                guard open else { continue }
                opened.insert(leader)
                let memberOrder = Self.sorted(
                    members.compactMap { pid in byPID[pid].map { (pid, $0.name, GroupValues(process: $0)) } },
                    by: sort, order: stability?.members(leader), cores: stability?.cores ?? 1)
                for pid in memberOrder { rows.append(GroupRow(id: .member(pid))) }
            }
        }
        stability?.keepMembers(of: opened)
        self.rows = rows
        self.groupValues = values
        self.groups = groups
        self.sectionCounts = counts
    }

    /// True when the group's own name, its app's bundle ID or its leader's PID contains `query`, ignoring case.
    static func matches(_ group: ProcessGroup, query: String) -> Bool {
        group.name.localizedStandardContains(query) || String(group.leader).contains(query)
            || (group.app?.bundleID?.localizedStandardContains(query) ?? false)
    }

    /// Each group's numbers. A group shows its resource coalition's totals (SPEC 4.1), which count members of other
    /// users and tasks that have exited, when that coalition is the group's alone: every live process in it
    /// belongs to this group. Members outside that coalition (a helper the app is responsible for that runs in a
    /// coalition of its own) add their own numbers to the totals, so the group row is never less than its member
    /// rows add up to. Otherwise (an app started from a terminal shares the terminal's coalition, or
    /// coalition totals are off) it shows the sum of its members' own numbers. So a single process of another
    /// user shows its coalition's totals only while it is alone in it, re-checked every snapshot, and "—"
    /// otherwise.
    static func values(
        of groups: [ProcessGroup], snapshot: Snapshot, byPID: [pid_t: ProcessSample]
    ) -> [pid_t: GroupValues] {
        // The one group each coalition's processes belong to; nil when they belong to several.
        var owner: [UInt64: pid_t?] = [:]
        for group in groups {
            for pid in group.members {
                guard let id = byPID[pid]?.coalitionID else { continue }
                if let seen = owner[id] {
                    if seen != group.leader { owner[id] = .some(nil) }
                } else {
                    owner[id] = group.leader
                }
            }
        }
        var values: [pid_t: GroupValues] = [:]
        values.reserveCapacity(groups.count)
        for group in groups {
            // Nil when it was not read.
            var awake: Bool?
            var network = OptionalLoad.notRead
            var gpu = OptionalLoad.notRead
            for pid in group.members {
                guard let p = byPID[pid] else { continue }
                if let one = p.preventsSleep { awake = one || awake == true }
                network = network + p.network
                gpu = gpu + p.gpu
            }
            if let id = group.coalitionID, let totals = snapshot.coalitions[id], owner[id] == .some(group.leader) {
                var cpu = totals.rates?.cpuPercent
                var memory = totals.usage.footprintBytes
                var disk = totals.rates.map { $0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond }
                for pid in group.members {
                    guard let p = byPID[pid], p.coalitionID != id, let usage = p.usage else { continue }
                    memory += usage.footprintBytes
                    if let r = p.rates {
                        cpu = cpu.map { $0 + r.cpuPercent }
                        disk = disk.map { $0 + r.diskReadBytesPerSecond + r.diskWriteBytesPerSecond }
                    }
                }
                values[group.leader] = GroupValues(
                    cpuPercent: cpu, footprintBytes: memory, diskBytesPerSecond: disk,
                    processCount: group.members.count, preventsSleep: awake, network: network, gpu: gpu, available: true
                )
                continue
            }
            var cpu: Double?
            var memory: UInt64?
            var disk: Double?
            for pid in group.members {
                guard let p = byPID[pid], let usage = p.usage else { continue }
                memory = (memory ?? 0) + usage.footprintBytes
                if let r = p.rates {
                    cpu = (cpu ?? 0) + r.cpuPercent
                    disk = (disk ?? 0) + r.diskReadBytesPerSecond + r.diskWriteBytesPerSecond
                }
            }
            values[group.leader] = GroupValues(
                cpuPercent: cpu, footprintBytes: memory, diskBytesPerSecond: disk, processCount: group.members.count,
                preventsSleep: awake, network: network, gpu: gpu, available: memory != nil)
        }
        return values
    }

    /// Rows by `sort`; names ignore case. Ties keep their previous order with `order`, then fall back to the pid.
    static func sorted(
        _ entries: [(pid: pid_t, name: String, values: GroupValues)], by sort: GroupSort, order: StableOrder<pid_t>?,
        cores: Double = 1
    ) -> [pid_t] {
        if sort.column == .name {
            var named = entries.map { ($0.name.lowercased(), $0.pid) }
            named.sort { a, b in a.0 == b.0 ? a.1 < b.1 : (sort.ascending ? a.0 < b.0 : a.0 > b.0) }
            return named.map(\.1)
        }
        let keyed = entries.map { (id: $0.pid, value: $0.values.number(sort.column)) }
        if let order {
            return order.sorted(
                keyed, sortKey: "\(sort.column.rawValue) \(sort.ascending)", ascending: sort.ascending,
                step: { GroupStability.step(sort.column, at: $0, cores: cores) }, tieBreak: <)
        }
        var pairs = keyed
        pairs.sort { a, b in a.value == b.value ? a.id < b.id : (sort.ascending ? a.value < b.value : a.value > b.value)
        }
        return pairs.map(\.id)
    }
}

/// `SortStability` for the Processes page: holds groups, and the members of each expanded group, in place while
/// their numbers barely move. Kept by one table from one snapshot to the next.
public final class GroupStability {
    private var bySection: [GroupSection: StableOrder<pid_t>] = [:]
    /// Each open group's members, by leader: one order per group, as each keeps its own history.
    private var byGroup: [pid_t: StableOrder<pid_t>] = [:]
    let cores: Double

    /// - cores: the logical cores CPU is shown over, so the CPU step is half a point as shown (`SortStability`).
    public init(cores: Int = 1) {
        self.cores = Double(max(1, cores))
    }

    func groups(_ section: GroupSection) -> StableOrder<pid_t> {
        if let order = bySection[section] { return order }
        let order = StableOrder<pid_t>()
        bySection[section] = order
        return order
    }

    func members(_ leader: pid_t) -> StableOrder<pid_t> {
        if let order = byGroup[leader] { return order }
        let order = StableOrder<pid_t>()
        byGroup[leader] = order
        return order
    }

    /// Forgets the member orders of groups that are no longer open.
    func keepMembers(of open: Set<pid_t>) {
        byGroup = byGroup.filter { open.contains($0.key) }
    }

    /// 10 % of the value, and at least half a point of CPU as shown, 1 MB, 4 KB/s or 0.1 Mbps.
    static func step(_ column: GroupColumn, at value: Double, cores: Double = 1) -> Double {
        let floor: Double =
            switch column {
            case .cpu: 0.5 * cores
            case .memory: 1_000_000
            case .disk: 4_000
            case .network: 12_500
            case .gpu: 0.5
            case .name, .preventsSleep: 0
            }
        return StableOrder<pid_t>.step(floor: floor, at: value)
    }
}

/// The heat map's tint (SPEC 4.0): a cell's share of the machine's total, in steps.
public enum Heat {
    /// The number of tints above the lowest, which idle cells have.
    public static let levels = 5

    /// 0 (the lowest tint) to `levels`, by share: under 0.5 %, 2 %, 5 %, 15 %, 40 %, and above.
    public static func level(share: Double) -> Int {
        let bounds = [0.005, 0.02, 0.05, 0.15, 0.40]
        return bounds.firstIndex { share < $0 } ?? levels
    }

    /// Below this much disk traffic in all, a process's share counts against this instead of the total: a share of almost nothing would
    /// tint an idle Mac's busiest process as if the disk were busy.
    public static let diskFloorBytesPerSecond = 10_000_000.0
    /// Likewise for network traffic: 10 Mbps.
    public static let networkFloorBytesPerSecond = 1_250_000.0
}

/// The Processes page's text and shares, in Windows' units: CPU as a share of the whole machine (SPEC 4.1).
public struct GroupFormat: Sendable {
    /// Logical cores, which CPU % is divided by.
    public var cores: Int
    public var totalMemoryBytes: UInt64?
    /// All disk traffic, read plus write, from the system's totals.
    public var totalDiskBytesPerSecond: Double?
    /// All traffic of the physical networks, sent plus received.
    public var totalNetworkBytesPerSecond: Double?
    /// Memory and Disk as percentages of the machine's total, instead of values (right-click → Resource Values).
    public var memoryAsPercent = false
    public var diskAsPercent = false

    public init(
        cores: Int, totalMemoryBytes: UInt64?, totalDiskBytesPerSecond: Double?,
        totalNetworkBytesPerSecond: Double? = nil
    ) {
        self.cores = max(1, cores)
        self.totalMemoryBytes = totalMemoryBytes
        self.totalDiskBytesPerSecond = totalDiskBytesPerSecond
        self.totalNetworkBytesPerSecond = totalNetworkBytesPerSecond
    }

    /// The share of the machine's total, 0–1, behind the cell's tint; nil for columns without a heat map.
    public func share(_ column: GroupColumn, of v: GroupValues) -> Double? {
        switch column {
        case .network:
            return v.network.value.map { $0 / max(totalNetworkBytesPerSecond ?? 0, Heat.networkFloorBytesPerSecond) }
        case .gpu: return v.gpu.value.map { $0 / 100 }
        default: break
        }
        guard v.available else { return nil }
        switch column {
        case .cpu: return v.cpuPercent.map { $0 / (100 * Double(cores)) }
        case .memory:
            guard let bytes = v.footprintBytes, let total = totalMemoryBytes, total > 0 else { return nil }
            return Double(bytes) / Double(total)
        case .disk:
            guard let rate = v.diskBytesPerSecond else { return nil }
            return rate / max(totalDiskBytesPerSecond ?? 0, Heat.diskFloorBytesPerSecond)
        case .name, .network, .gpu, .preventsSleep: return nil
        }
    }

    /// The cell text. "—" for numbers macOS gives only to the admin helper; blank before the first interval.
    public func text(_ column: GroupColumn, of v: GroupValues) -> String {
        // Each known for other processes than the rest.
        switch column {
        case .preventsSleep: return ProcessFormat.preventsSleep(v.preventsSleep)
        case .network: return ProcessFormat.load(v.network, ProcessFormat.networkRate)
        case .gpu: return ProcessFormat.load(v.gpu) { Self.percent(min(100, $0)) }
        default: break
        }
        guard v.available else { return ProcessFormat.unavailable }
        switch column {
        case .name, .network, .gpu, .preventsSleep: return ""
        case .cpu: return v.cpuPercent.map { Self.percent($0 / Double(cores)) } ?? ""
        case .memory:
            guard let bytes = v.footprintBytes else { return "" }
            if memoryAsPercent, let total = totalMemoryBytes, total > 0 {
                return Self.percent(Double(bytes) / Double(total) * 100)
            }
            return ProcessFormat.memory(bytes)
        case .disk:
            guard let rate = v.diskBytesPerSecond else { return "" }
            if diskAsPercent {
                guard let total = totalDiskBytesPerSecond, total > 0 else { return Self.percent(0) }
                return Self.percent(min(100, rate / total * 100))
            }
            return Self.megabytes(rate)
        }
    }

    /// A group's name with its process count, as Windows writes it: "Safari (14)"; a lone process has no count.
    public static func name(_ name: String, count: Int) -> String {
        count > 1 ? "\(name) (\(count))" : name
    }

    /// One decimal and a percent sign, as Windows writes CPU: "12.3%".
    public static func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }

    /// Disk rates in MB/s with one decimal, as Windows writes them: "0.1 MB/s".
    public static func megabytes(_ bytesPerSecond: Double) -> String {
        String(format: "%.1f MB/s", bytesPerSecond / 1e6)
    }

    /// The machine's total above a column's name (SPEC 4.0): CPU busy %, memory used %, disk MB/s,
    /// network Mbps, GPU busy %.
    public static func headerTotal(
        _ column: GroupColumn, system: SystemSample, rates: SystemRates?, gpuPercent: Double? = nil
    ) -> String? {
        switch column {
        case .cpu: return rates?.totalCPUPercent.map { String(format: "%.0f%%", $0) }
        case .memory:
            guard let m = system.memory, m.totalBytes > 0 else { return nil }
            return String(format: "%.0f%%", Double(m.usedBytes) / Double(m.totalBytes) * 100)
        case .disk: return rates.map { megabytes($0.diskReadBytesPerSecond + $0.diskWriteBytesPerSecond) }
        case .network:
            return rates.map {
                ProcessFormat.networkRate($0.networkReceivedBytesPerSecond + $0.networkSentBytesPerSecond)
            }
        case .gpu: return gpuPercent.map { String(format: "%.0f%%", $0) }
        case .name, .preventsSleep: return nil
        }
    }
}
