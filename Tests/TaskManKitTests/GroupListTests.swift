// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Testing

@testable import TaskManKit

@Suite("Processes page rows")
struct GroupListTests {
    static let me = getuid()

    /// `cpu` is CPU time used over the one second between the two snapshots, in milliseconds.
    static func process(
        _ pid: pid_t, _ name: String, uid: uid_t = me, coalition: UInt64?, responsible: pid_t? = nil,
        path: String? = nil, cpuMs: UInt64 = 0, memoryMB: UInt64 = 1
    ) -> (ProcessSample, ProcessSample) {
        func at(_ cpu: UInt64) -> ProcessSample {
            ProcessSample(
                pid: pid, ppid: 1, uid: uid, name: name, path: path, coalitionID: coalition,
                responsiblePID: uid == me ? responsible : nil,
                usage: uid == me
                    ? ProcessUsage(
                        cpuTimeNanos: cpu, footprintBytes: memoryMB << 20, diskBytesRead: 0, diskBytesWritten: 0,
                        threadCount: nil, startTime: 1)
                    : nil)
        }
        return (at(0), at(cpuMs * 1_000_000))
    }

    static let pairs = [
        process(100, "Safari", coalition: 10, path: "/Applications/Safari.app/Contents/MacOS/Safari", cpuMs: 50),
        process(101, "com.apple.WebKit.WebContent", coalition: 10, responsible: 100, cpuMs: 200, memoryMB: 300),
        process(300, "ghostty", coalition: 30, path: "/Applications/Ghostty.app/Contents/MacOS/ghostty", cpuMs: 10),
        process(301, "zsh", coalition: 30, responsible: 300, path: "/bin/zsh", cpuMs: 5),
        process(302, "login", uid: 0, coalition: 30, path: "/usr/bin/login"),
        // An app started from the terminal: it shares the terminal's coalition.
        process(400, "MyApp", coalition: 30, path: "/Users/x/MyApp.app/Contents/MacOS/MyApp", cpuMs: 30),
        // Root daemons: alone in a coalition, two in one, and one whose coalition also holds Safari's helper.
        process(501, "lonely", uid: 0, coalition: 51, path: "/usr/libexec/lonely"),
        process(502, "pair-a", uid: 0, coalition: 52, path: "/usr/sbin/pair"),
        process(503, "pair-b", uid: 0, coalition: 52, path: "/usr/sbin/pair"),
        process(504, "crowded", uid: 0, coalition: 54, path: "/usr/libexec/crowded"),
        process(600, "helper", coalition: 54, responsible: 100, cpuMs: 1),
        process(700, "agent", coalition: 70, path: "/opt/agent/bin/agent", cpuMs: 2),
    ]

    static let apps = [
        RunningApp(pid: 100, name: "Safari", bundleID: "com.apple.Safari", bundlePath: "/Applications/Safari.app"),
        RunningApp(
            pid: 300, name: "Ghostty", bundleID: "com.mitchellh.ghostty", bundlePath: "/Applications/Ghostty.app"),
        RunningApp(pid: 400, name: "MyApp", bundleID: "com.example.MyApp", bundlePath: "/Users/x/MyApp.app"),
    ]

    /// Coalition totals over the same second: CPU in milliseconds, memory in MB.
    static let coalitions: [UInt64: (cpuMs: UInt64, memoryMB: UInt64)] = [
        10: (400, 512), 30: (900, 64), 51: (70, 9), 52: (20, 6), 54: (8, 3), 70: (2, 1),
    ]

    static func snapshot(coalitions: [UInt64: (cpuMs: UInt64, memoryMB: UInt64)] = coalitions) -> Snapshot {
        func usage(_ cpuMs: UInt64, _ memoryMB: UInt64) -> CoalitionUsage {
            CoalitionUsage(
                cpuTimeNanos: cpuMs * 1_000_000, footprintBytes: memoryMB << 20, diskBytesRead: 0,
                diskBytesWritten: 0)
        }
        let first = Snapshot(
            timeNanos: 1_000_000_000, processes: pairs.map(\.0),
            coalitionUsage: coalitions.mapValues { usage(0, $0.memoryMB) }, previous: nil)
        return Snapshot(
            timeNanos: 2_000_000_000, processes: pairs.map(\.1),
            coalitionUsage: coalitions.mapValues { usage($0.cpuMs, $0.memoryMB) }, previous: first)
    }

    static func listing(
        _ snapshot: Snapshot = snapshot(), sort: GroupSort = .cpuDescending, query: String = "",
        expanded: Set<pid_t> = []
    ) -> GroupListing {
        GroupListing(
            grouping: Grouping(processes: snapshot.processes, apps: apps), snapshot: snapshot, sort: sort,
            query: query, expanded: expanded)
    }

    @Test("a group shows its coalition's totals only while the coalition is the group's alone")
    func coalitionTotals() throws {
        let values = Self.listing().groupValues
        // Safari's coalition holds only Safari's processes: its totals, 40 % of a core and 512 MB, plus the
        // helper it is responsible for, which runs in another coalition (0.1 %, 1 MB).
        let safari = try #require(values[100])
        #expect(safari.cpuPercent.map { abs($0 - 40.1) < 1e-9 } == true)
        #expect(safari.footprintBytes == 513 << 20)
        #expect(safari.processCount == 3, "Safari, its WebContent and the helper it is responsible for")
        // Ghostty and MyApp share coalition 30: each shows the sum of its own members (root `login` has none).
        let ghostty = try #require(values[300])
        #expect(ghostty.cpuPercent.map { abs($0 - 1.5) < 1e-9 } == true)
        #expect(ghostty.footprintBytes == 2 << 20)
        #expect(ghostty.processCount == 3)
        #expect(values[400]?.cpuPercent.map { abs($0 - 3) < 1e-9 } == true)
        // Another user's lone process: its coalition's totals while it is alone in it.
        #expect(values[501]?.available == true)
        #expect(values[501]?.cpuPercent.map { abs($0 - 7) < 1e-9 } == true)
        #expect(values[502]?.available == true, "two root daemons sharing a coalition, both in this group")
        // Its coalition also holds a process of another group: "—".
        #expect(values[504]?.available == false)
        #expect(
            GroupFormat(cores: 10, totalMemoryBytes: nil, totalDiskBytesPerSecond: nil)
                .text(.cpu, of: values[504]!) == "—")
    }

    @Test("without coalition totals every group sums its members' own numbers")
    func noCoalitionTotals() throws {
        let values = Self.listing(Self.snapshot(coalitions: [:])).groupValues
        let safari = try #require(values[100])
        #expect(safari.cpuPercent.map { abs($0 - 25.1) < 1e-9 } == true, "5 + 20 + 0.1")
        #expect(safari.footprintBytes == 302 << 20)
        #expect(values[501]?.available == false)
    }

    @Test("sections in order, groups by CPU within each, members only under expanded groups")
    func rows() {
        let rows = Self.listing(expanded: [300]).rows.map(\.id)
        #expect(
            rows == [
                .section(.apps), .group(100), .group(400), .group(300), .member(300), .member(301), .member(302),
                .section(.background), .group(700),
                .section(.macOS), .group(501), .group(502), .group(504),
            ])
        let listing = Self.listing()
        #expect(listing.rows.first { $0.id == .group(700) }?.hasChildren == false, "one process: cannot expand")
        #expect(listing.rows.first { $0.id == .group(100) }?.hasChildren == true)
        #expect(listing.sectionCounts == [.apps: 3, .background: 1, .macOS: 3])
    }

    @Test(
        "search keeps a group whose name matches whole, and shows only the matching members of other groups",
        arguments: [
            ("safari", [GroupRowID.section(.apps), .group(100)]),
            ("com.mitchellh", [.section(.apps), .group(300)]),
            ("webkit", [.section(.apps), .group(100), .member(101)]),
            ("zsh", [.section(.apps), .group(300), .member(301)]),
            ("503", [.section(.macOS), .group(502), .member(503)]),
            ("nothing", []),
        ])
    func search(query: String, expected: [GroupRowID]) {
        #expect(Self.listing(query: query).rows.map(\.id) == expected)
    }

    @Test("a group prevents sleep when any of its processes does, whoever they belong to")
    func preventsSleep() {
        var processes = Self.pairs.map(\.1)
        for i in processes.indices { processes[i].preventsSleep = [101, 501].contains(processes[i].pid) }
        let snapshot = Snapshot(
            timeNanos: 1, processes: processes, coalitionUsage: [:], previous: nil)
        let listing = Self.listing(snapshot, sort: GroupSort(column: .preventsSleep, ascending: false))
        #expect(listing.groupValues[100]?.preventsSleep == true)
        #expect(listing.groupValues[300]?.preventsSleep == false)
        #expect(listing.groupValues[501]?.available == false)
        let format = GroupFormat(cores: 1, totalMemoryBytes: nil, totalDiskBytesPerSecond: nil)
        #expect(
            [100, 300, 501].map { format.text(.preventsSleep, of: listing.groupValues[$0]!) } == ["Yes", "", "Yes"])
        #expect(listing.rows.first { $0.id.depth == 1 }?.id == .group(100))
        // Not read: the column is hidden.
        #expect(Self.listing().groupValues[100]?.preventsSleep == nil)
    }

    @Test("sorting by name ignores case; missing numbers sort lowest")
    func sorting() {
        let byName = Self.listing(sort: GroupSort(column: .name, ascending: true)).rows.map(\.id)
        #expect(Array(byName.prefix(4)) == [.section(.apps), .group(300), .group(400), .group(100)])
        let byMemory = Self.listing(sort: GroupSort(column: .memory, ascending: false)).rows.map(\.id)
        #expect(byMemory.suffix(3) == [.group(501), .group(502), .group(504)])
    }

    @Test("heat levels step up with the share of the machine's total")
    func heat() {
        #expect([0, 0.004, 0.01, 0.03, 0.1, 0.3, 0.5, 1].map { Heat.level(share: $0) } == [0, 0, 1, 2, 3, 4, 5, 5])
        let format = GroupFormat(cores: 10, totalMemoryBytes: 1_000 << 20, totalDiskBytesPerSecond: 1_000)
        let busy = GroupValues(
            cpuPercent: 250, footprintBytes: 100 << 20, diskBytesPerSecond: 1_000, processCount: 2, available: true)
        #expect(format.share(.cpu, of: busy) == 0.25, "2.5 busy cores of 10")
        #expect(format.share(.memory, of: busy) == 0.1)
        // All of 1 KB/s of disk traffic is still almost nothing: shares are of at least 10 MB/s.
        #expect(format.share(.disk, of: busy) == 1_000 / Heat.diskFloorBytesPerSecond)
        #expect(format.share(.name, of: busy) == nil)
    }

    @Test("text in Windows' units: CPU as a share of the machine, disk in MB/s, or percentages")
    func text() {
        var format = GroupFormat(cores: 10, totalMemoryBytes: 1_000 << 20, totalDiskBytesPerSecond: 4_000_000)
        let v = GroupValues(
            cpuPercent: 123, footprintBytes: 250 << 20, diskBytesPerSecond: 1_000_000, processCount: 4,
            available: true)
        #expect(
            GroupColumn.allCases.map { format.text($0, of: v) } == ["", "12.3%", "250.0 MB", "1.0 MB/s", "", "", ""])
        // The process count is in the name, as in Windows, and only for a group of more than one.
        #expect(GroupFormat.name("Safari", count: 14) == "Safari (14)")
        #expect(GroupFormat.name("logd", count: 1) == "logd")
        format.memoryAsPercent = true
        format.diskAsPercent = true
        #expect(format.text(.memory, of: v) == "25.0%")
        #expect(format.text(.disk, of: v) == "25.0%")
        let first = GroupValues(
            cpuPercent: nil, footprintBytes: 1 << 20, diskBytesPerSecond: nil, processCount: 1, available: true)
        #expect(format.text(.cpu, of: first) == "", "no interval yet: blank, not —")
    }

    @Test("the Processes page opens with Windows' columns: Network, but not GPU")
    func columnsAtFirst() {
        #expect(GroupColumn.allCases.filter { !$0.startsHidden } == [.name, .cpu, .memory, .disk, .network])
    }

    @Test("header totals: CPU busy %, memory used %, disk MB/s")
    func headerTotals() {
        let memory = MemorySample(
            totalBytes: 1_000, usedBytes: 450, appBytes: 300, wiredBytes: 100, compressedBytes: 50, cachedBytes: 200,
            pressure: nil)
        let system = SystemSample(cores: [], coreKinds: nil, memory: memory, disks: [:], interfaces: [:])
        let rates = SystemRates(
            corePercents: [], totalCPUPercent: 23.4, diskReadBytesPerSecond: 1_500_000, diskWriteBytesPerSecond: 0,
            networkReceivedBytesPerSecond: 0, networkSentBytesPerSecond: 0)
        #expect(GroupFormat.headerTotal(.cpu, system: system, rates: rates) == "23%")
        #expect(GroupFormat.headerTotal(.memory, system: system, rates: rates) == "45%")
        #expect(GroupFormat.headerTotal(.disk, system: system, rates: rates) == "1.5 MB/s")
        #expect(GroupFormat.headerTotal(.cpu, system: system, rates: nil) == nil)
        #expect(GroupFormat.headerTotal(.name, system: system, rates: rates) == nil)
    }

    @Test("each open group keeps its own member order, forgotten when it closes")
    func memberOrderPerGroup() {
        let stability = GroupStability()
        _ = GroupListing(
            grouping: Grouping(processes: Self.snapshot().processes, apps: Self.apps), snapshot: Self.snapshot(),
            sort: .cpuDescending, query: "", expanded: [100, 300], stability: stability)
        let safari = stability.members(100)
        let ghostty = stability.members(300)
        #expect(safari !== ghostty, "two open groups, two orders")
        _ = GroupListing(
            grouping: Grouping(processes: Self.snapshot().processes, apps: Self.apps), snapshot: Self.snapshot(),
            sort: .cpuDescending, query: "", expanded: [100], stability: stability)
        #expect(stability.members(100) === safari, "Safari stayed open: its order is kept")
        #expect(stability.members(300) !== ghostty, "Ghostty closed: its order was dropped")
    }
}
