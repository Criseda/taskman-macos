// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation

/// The Details page's columns (SPEC 4.2).
public enum ProcessColumn: String, CaseIterable, Sendable {
    case name, pid, status, user, cpu, memory, threads, diskRead, diskWrite
    case network, gpu, cpuTime, commandLine, kind, publisher, preventsSleep

    public var title: String {
        switch self {
        case .name: "Name"
        case .pid: "PID"
        case .status: "Status"
        case .user: "User"
        case .cpu: "CPU %"
        case .memory: "Memory"
        case .threads: "Threads"
        case .diskRead: "Disk read"
        case .diskWrite: "Disk write"
        case .network: "Network"
        case .gpu: "GPU %"
        case .cpuTime: "CPU time"
        case .commandLine: "Command line"
        case .kind: "Kind"
        case .publisher: "Publisher"
        case .preventsSleep: "Preventing sleep"
        }
    }

    /// Numbers are right-aligned.
    public var isNumeric: Bool {
        switch self {
        case .pid, .cpu, .memory, .threads, .diskRead, .diskWrite, .network, .gpu, .cpuTime: true
        case .name, .status, .user, .commandLine, .kind, .publisher, .preventsSleep: false
        }
    }

    /// The first click on its header sorts largest first, and Yes before no.
    public var sortsLargestFirst: Bool { isNumeric || self == .preventsSleep }

    /// Shown only once chosen in the header's menu. The others fit the default window without scrolling sideways.
    public var startsHidden: Bool {
        [.user, .threads, .network, .gpu, .cpuTime, .commandLine, .kind, .publisher, .preventsSleep].contains(self)
    }

    /// What the sampler has to read for it, beyond what every list shows.
    public var details: ProcessDetails {
        switch self {
        case .threads: .threadCounts
        case .status: .state
        case .commandLine: .commandLine
        case .kind: .translation
        case .preventsSleep: .sleepPrevention
        case .network: .network
        case .gpu: .gpu
        case .name, .pid, .user, .cpu, .memory, .diskRead, .diskWrite, .cpuTime, .publisher: []
        }
    }

    /// Columns macOS gives only for the current user's processes: "—" for other users' (SPEC 4.2, decision D1).
    public var needsOwnProcess: Bool {
        [.cpu, .memory, .threads, .diskRead, .diskWrite, .network, .cpuTime, .commandLine].contains(self)
    }
}

/// A column and a direction.
public struct ProcessSort: Sendable, Equatable {
    public var column: ProcessColumn
    public var ascending: Bool

    public init(column: ProcessColumn, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    /// Activity Monitor's default: busiest first.
    public static let cpuDescending = ProcessSort(column: .cpu, ascending: false)
}

/// Flat list, or tree by parent pid (SPEC 4.2).
public enum ProcessListMode: String, Sendable, CaseIterable {
    case flat, tree
}

/// The rows of the Details page for one snapshot: filtered, sorted and, in tree mode, nested by parent pid.
public struct ProcessListing: Sendable, Equatable {
    /// Top-level rows, in display order. In flat mode, every row.
    public var roots: [pid_t]
    /// Children by parent pid, in display order. Empty in flat mode.
    public var children: [pid_t: [pid_t]]

    /// Builds the listing.
    /// - query: matched against the name, the PID and the bundle ID, ignoring case (SPEC 4.2). In tree mode the
    ///   ancestors of each match stay, so every match can be reached.
    /// - bundleID: the bundle ID of a process, or nil; asked only while there is a query.
    /// - stability: kept from one snapshot to the next, it holds rows in place while their numbers barely move.
    public init(
        processes: [ProcessSample], mode: ProcessListMode, sort: ProcessSort, query: String = "",
        userName: (uid_t) -> String = UserNames.shared.name,
        publisher: (ProcessSample) -> String = { _ in "" },
        bundleID: (ProcessSample) -> String? = { _ in nil },
        stability: SortStability? = nil
    ) {
        let query = query.trimmingCharacters(in: .whitespaces)
        // Parent by pid: only the tree and a search need it.
        var parentOf: [pid_t: pid_t] = [:]
        if mode == .tree || !query.isEmpty {
            parentOf.reserveCapacity(processes.count)
            for p in processes { parentOf[p.pid] = p.ppid }
        }

        var shown: Set<pid_t>?  // nil: every process
        if !query.isEmpty {
            var matches = Set<pid_t>()
            for p in processes where Self.matches(p, query: query, bundleID: bundleID) {
                matches.insert(p.pid)
                guard mode == .tree else { continue }
                // Stops at a row already shown, which also ends the chain at kernel_task, its own parent.
                var parent = p.ppid
                while let up = parentOf[parent], matches.insert(parent).inserted { parent = up }
            }
            shown = matches
        }

        // One sort for both modes: appending children in this order keeps every sibling list sorted.
        let ordered = Self.sorted(
            shown.map { set in processes.filter { set.contains($0.pid) } } ?? processes, by: sort, userName: userName,
            publisher: publisher, stability: stability)
        switch mode {
        case .flat:
            roots = ordered
            children = [:]
        case .tree:
            var top: [pid_t] = []
            var kids: [pid_t: [pid_t]] = [:]
            for pid in ordered {
                let parent = parentOf[pid]!
                let parentShown = parentOf[parent] != nil && (shown?.contains(parent) ?? true)
                if parent != pid && parentShown { kids[parent, default: []].append(pid) } else { top.append(pid) }
            }
            roots = top
            children = kids
        }
    }

    /// True when the process's name, PID or bundle ID contains `query`, ignoring case.
    public static func matches(_ p: ProcessSample, query: String, bundleID: (ProcessSample) -> String?) -> Bool {
        if query.isEmpty { return true }
        if p.name.localizedStandardContains(query) || String(p.pid).contains(query) { return true }
        return bundleID(p)?.localizedStandardContains(query) ?? false
    }

    /// The pids in `sort`'s order. Each key is computed once, then plain tuples are sorted: comparing through
    /// closures and lookups took 1.6 ms for 1,000 processes. Missing numbers (other users' processes) count as
    /// lowest, and ties fall back to the pid, so rows with equal values keep their places from tick to tick.
    static func sorted(
        _ processes: [ProcessSample], by sort: ProcessSort, userName: (uid_t) -> String,
        publisher: (ProcessSample) -> String = { _ in "" }, stability: SortStability? = nil
    ) -> [pid_t] {
        if let stability, let key = Self.number(sort.column) {
            return stability.sorted(processes, by: sort, key: key)
        }
        func keyed<K: Comparable>(_ key: (ProcessSample) -> K) -> [pid_t] {
            var pairs = processes.map { (key($0), $0.pid) }
            let ascending = sort.ascending
            pairs.sort { a, b in a.0 == b.0 ? a.1 < b.1 : (ascending ? a.0 < b.0 : a.0 > b.0) }
            return pairs.map(\.1)
        }
        switch sort.column {
        case .name: return keyed { $0.name.lowercased() }
        case .pid: return keyed(\.pid)
        case .user:
            var names: [uid_t: String] = [:]
            return keyed { p in
                if let name = names[p.uid] { return name }
                let name = userName(p.uid).lowercased()
                names[p.uid] = name
                return name
            }
        case .status: return keyed { ProcessFormat.state($0.state) }
        case .commandLine: return keyed { $0.commandLine?.lowercased() ?? "" }
        case .kind: return keyed { ProcessFormat.kind($0.isTranslated) }
        case .publisher: return keyed { publisher($0).lowercased() }
        case .preventsSleep: return keyed { $0.preventsSleep == true ? 1 : 0 }
        case .cpu, .memory, .threads, .diskRead, .diskWrite, .network, .gpu, .cpuTime:
            return keyed(Self.number(sort.column)!)
        }
    }

    /// The sort key of a numeric column. Missing numbers (other users' processes) are -1, below every real one.
    static func number(_ column: ProcessColumn) -> ((ProcessSample) -> Double)? {
        switch column {
        case .name, .pid, .status, .user, .commandLine, .kind, .publisher, .preventsSleep: nil
        case .cpu: { $0.usage == nil ? -1 : $0.rates?.cpuPercent ?? 0 }
        case .memory: { $0.usage.map { Double($0.footprintBytes) } ?? -1 }
        case .threads: { $0.usage?.threadCount.map(Double.init) ?? -1 }
        case .diskRead: { $0.usage == nil ? -1 : $0.rates?.diskReadBytesPerSecond ?? 0 }
        case .diskWrite: { $0.usage == nil ? -1 : $0.rates?.diskWriteBytesPerSecond ?? 0 }
        case .network: { $0.network.number }
        case .gpu: { $0.gpu.number }
        case .cpuTime: { $0.usage.map { Double($0.cpuTimeNanos) } ?? -1 }
        }
    }
}

/// Holds rows in place while their numbers barely move, so a list sorted by CPU % does not reshuffle every
/// second: each process sorts by a shown key that follows its number only once the two differ by more than a
/// small step (hysteresis), and processes with equal shown keys keep their previous order. Rows then move only
/// when a number really changed, and an unchanged order costs the table no work.
///
/// Used by one table from one thread; changing the sort starts it afresh.
public final class SortStability {
    private let order = StableOrder<pid_t>()
    private let cores: Double

    /// - cores: the logical cores CPU % is shown over (SPEC 4.2), so the CPU step is half a point as shown.
    public init(cores: Int = 1) {
        self.cores = Double(max(1, cores))
    }

    /// How far a number may move before its row does: 10 % of it, and at least a floor per column (half a point
    /// of CPU as shown, 1 MB, one thread, 4 KB/s, 0.1 Mbps). CPU is shown as a share of the machine but sorted per core,
    /// so its floor is 0.5 × `cores` per-core points: a smaller step moved rows for changes the shown number,
    /// with its one decimal, did not show.
    static func step(_ column: ProcessColumn, at value: Double, cores: Double = 1) -> Double {
        let floor: Double =
            switch column {
            case .cpu: 0.5 * cores
            case .memory: 1_000_000
            case .threads: 1
            case .diskRead, .diskWrite: 4_000
            case .network: 12_500
            case .gpu: 0.5
            case .cpuTime: 1e9
            case .name, .pid, .status, .user, .commandLine, .kind, .publisher, .preventsSleep: 0
            }
        return StableOrder<pid_t>.step(floor: floor, at: value)
    }

    func sorted(_ processes: [ProcessSample], by sort: ProcessSort, key: (ProcessSample) -> Double) -> [pid_t] {
        order.sorted(
            processes.map { ($0.pid, key($0)) }, sortKey: "\(sort.column.rawValue) \(sort.ascending)",
            ascending: sort.ascending, step: { [cores] in Self.step(sort.column, at: $0, cores: cores) }, tieBreak: <)
    }
}

/// The hysteresis behind `SortStability`, for rows of any kind: each row sorts by a shown key that follows its
/// number only once the two differ by more than `step`, and rows with equal shown keys keep their previous order.
final class StableOrder<ID: Hashable> {
    private var sortKey: String?
    private var shown: [ID: Double] = [:]
    private var rank: [ID: Int] = [:]

    /// 10 % of the value, and at least `floor`.
    static func step(floor: Double, at value: Double) -> Double { max(floor, abs(value) * 0.1) }

    /// The ids by value. Negative values are missing numbers, which never blend with real ones. A new `sortKey`
    /// (another column or direction) starts afresh; ties after the previous order fall back to `tieBreak`.
    func sorted(
        _ entries: [(id: ID, value: Double)], sortKey: String, ascending: Bool, step: (Double) -> Double,
        tieBreak: (ID, ID) -> Bool = { _, _ in false }
    ) -> [ID] {
        if sortKey != self.sortKey {
            self.sortKey = sortKey
            shown.removeAll()
            rank.removeAll()
        }
        var next: [ID: Double] = [:]
        next.reserveCapacity(entries.count)
        var keyed: [(key: Double, rank: Int, id: ID)] = []
        keyed.reserveCapacity(entries.count)
        for (id, value) in entries {
            var k = value
            if let old = shown[id], (old < 0) == (value < 0), abs(value - old) <= step(old) { k = old }
            next[id] = k
            keyed.append((k, rank[id] ?? Int.max, id))
        }
        keyed.sort { a, b in
            if a.key != b.key { return ascending ? a.key < b.key : a.key > b.key }
            if a.rank != b.rank { return a.rank < b.rank }
            return tieBreak(a.id, b.id)
        }
        shown = next
        var newRank: [ID: Int] = [:]
        newRank.reserveCapacity(keyed.count)
        for (i, e) in keyed.enumerated() { newRank[e.id] = i }
        rank = newRank
        return keyed.map(\.id)
    }
}

/// The text each cell shows.
public enum ProcessFormat {
    /// Shown for numbers macOS gives only to a privileged helper (SPEC 4.2).
    public static let unavailable = "—"
    /// The tooltip on `unavailable` (SPEC 4.2).
    public static let unavailableHelp = "Needs admin helper (v1.1)"

    /// The cell text. CPU % and disk rates are blank on a process's first snapshot, before there is an interval.
    /// CPU % is a share of the whole machine, as in Windows (SPEC 4.2): the per-core figure over `cores`.
    public static func text(
        _ column: ProcessColumn, of p: ProcessSample, userName: (uid_t) -> String,
        publisher: (ProcessSample) -> String = { _ in "" }, cores: Int
    ) -> String {
        if column.needsOwnProcess && p.usage == nil { return unavailable }
        switch column {
        case .name: return p.name
        case .pid: return String(p.pid)
        case .status: return state(p.state)
        case .user: return userName(p.uid)
        case .cpu: return p.rates.map { String(format: "%.1f", $0.cpuPercent / Double(max(1, cores))) } ?? ""
        case .memory: return memory(p.usage!.footprintBytes)
        case .threads: return p.usage!.threadCount.map(String.init) ?? ""
        case .diskRead: return p.rates.map { rate($0.diskReadBytesPerSecond) } ?? ""
        case .diskWrite: return p.rates.map { rate($0.diskWriteBytesPerSecond) } ?? ""
        case .network: return load(p.network, networkRate)
        case .gpu: return load(p.gpu) { String(format: "%.1f", $0) }
        case .cpuTime: return cpuTime(p.usage!.cpuTimeNanos)
        case .commandLine: return line(p.commandLine ?? "")
        case .kind: return kind(p.isTranslated)
        case .publisher: return publisher(p)
        case .preventsSleep: return preventsSleep(p.preventsSleep)
        }
    }

    static func load(_ load: OptionalLoad, _ text: (Double) -> String) -> String {
        load == .unavailable ? unavailable : load.value.map(text) ?? ""
    }

    /// In megabits, as Windows writes a process's: "0.1 Mbps".
    static func networkRate(_ bytesPerSecond: Double) -> String {
        String(format: "%.1f Mbps", bytesPerSecond * 8 / 1e6)
    }

    /// Blank until it is read.
    static func state(_ state: ProcessState?) -> String {
        switch state {
        case .running: "Running"
        case .suspended: "Suspended"
        case .notResponding: "Not responding"
        case nil: ""
        }
    }

    static func kind(_ isTranslated: Bool?) -> String {
        isTranslated.map { $0 ? "Intel" : "Apple silicon" } ?? ""
    }

    /// Blank for no: the few that do stand out.
    static func preventsSleep(_ value: Bool?) -> String { value == true ? "Yes" : "" }

    /// Hours, minutes and seconds, as Windows writes it: "0:01:05".
    static func cpuTime(_ nanos: UInt64) -> String {
        let seconds = nanos / 1_000_000_000
        return String(format: "%llu:%02llu:%02llu", seconds / 3_600, seconds / 60 % 60, seconds % 60)
    }

    /// A command line as one line, no longer than any column is wide: some run to thousands of characters, which would
    /// all be laid out at each drawing. The tooltip has all of it.
    private static func line(_ text: String) -> String {
        String(text.prefix(500).map { $0.isNewline ? " " : $0 })
    }

    /// Memory as Activity Monitor writes it: units of 1,024, labelled KB, MB, GB.
    public static func memory(_ bytes: UInt64) -> String {
        let b = Double(bytes)
        if b < 1024 * 1024 { return String(format: "%.0f KB", b / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB", b / 1_048_576) }
        return String(format: "%.2f GB", b / 1_073_741_824)
    }

    /// A disk rate in units of 1,000, as Activity Monitor's Disk tab writes them.
    public static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond < 1 { return "0 B/s" }
        if bytesPerSecond < 1_000 { return String(format: "%.0f B/s", bytesPerSecond) }
        if bytesPerSecond < 1_000_000 { return String(format: "%.1f KB/s", bytesPerSecond / 1e3) }
        if bytesPerSecond < 1_000_000_000 { return String(format: "%.1f MB/s", bytesPerSecond / 1e6) }
        return String(format: "%.2f GB/s", bytesPerSecond / 1e9)
    }
}

/// User names by uid, looked up once each. On a managed Mac a lookup can wait on a directory server.
public final class UserNames: Sendable {
    public static let shared = UserNames()

    public let lookup = BackgroundLookup<uid_t, String> { uid in
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1024)
        return getpwuid_r(uid, &pwd, &buffer, buffer.count, &result) == 0 && result != nil
            ? String(cString: pwd.pw_name) : String(uid)
    }

    /// The name, or nil until it is looked up in the background. For the main thread.
    public func known(_ uid: uid_t) -> String? { lookup.known(uid) }

    /// The name, waiting for it if need be. Not for the main thread.
    public func name(_ uid: uid_t) -> String { lookup.value(uid) }

    /// Starts looking up the users of `processes`, so their names are there when the Details page opens.
    public func prepare(for processes: [ProcessSample]) {
        for uid in Set(processes.lazy.map(\.uid)) { _ = lookup.known(uid) }
    }
}

/// The bundle ID of the innermost `.app` bundle an executable is in, read once per bundle, in the background:
/// opening the bundles of 110 running apps took 170 ms the first time and 18 ms once macOS had them cached
/// (2026-12-22). Both pages share one, so a search that follows the user to Details finds the same processes.
public final class BundleIDs: Sendable {
    public static let shared = BundleIDs()

    public let lookup = BackgroundLookup<String, String?> { Bundle(path: $0)?.bundleIdentifier }

    public init() {}

    /// The bundle ID, `.some(nil)` for a process that has none, or nil until it is read.
    public func known(of p: ProcessSample) -> String?? {
        guard let path = p.path, let range = path.range(of: ".app/", options: .backwards) else { return .some(nil) }
        return lookup.known(String(path[..<range.upperBound].dropLast()))
    }
}

/// One row of the table: in tree mode, a process at its depth under its parents.
public struct ProcessRow: Sendable, Equatable {
    public var pid: pid_t
    public var depth: Int
    public var hasChildren: Bool

    public init(pid: pid_t, depth: Int = 0, hasChildren: Bool = false) {
        self.pid = pid
        self.depth = depth
        self.hasChildren = hasChildren
    }
}

extension ProcessListing {
    /// The parents of `pid` that are in the list, nearest first: the rows to open to show it. Parent pids are cached, so
    /// a stale one can lead round in a circle: each process is visited once.
    public static func ancestors(of pid: pid_t, in processes: [pid_t: ProcessSample]) -> [pid_t] {
        var ancestors: [pid_t] = []
        var visited: Set<pid_t> = [pid]
        var next = processes[pid]?.ppid
        while let up = next, visited.insert(up).inserted, let process = processes[up] {
            ancestors.append(up)
            next = process.ppid
        }
        return ancestors
    }

    /// The rows in display order. In tree mode: depth first, without the descendants of collapsed rows.
    public func rows(collapsed: Set<pid_t> = []) -> [ProcessRow] {
        var rows: [ProcessRow] = []
        rows.reserveCapacity(roots.count)
        var stack: [(pid: pid_t, depth: Int)] = roots.reversed().map { ($0, 0) }
        while let (pid, depth) = stack.popLast() {
            let kids = children[pid] ?? []
            rows.append(ProcessRow(pid: pid, depth: depth, hasChildren: !kids.isEmpty))
            if !collapsed.contains(pid) {
                for kid in kids.reversed() { stack.append((kid, depth + 1)) }
            }
        }
        return rows
    }
}
