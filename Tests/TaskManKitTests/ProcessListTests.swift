// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Testing

@testable import TaskManKit

@Suite("Details page rows")
struct ProcessListTests {
    static let me: uid_t = 501

    static func process(
        _ pid: pid_t, _ name: String, ppid: pid_t = 1, uid: uid_t = me, path: String? = nil, cpu: Double? = nil,
        memory: UInt64 = 1_048_576, threads: Int32? = 4
    ) -> ProcessSample {
        let own = uid == me
        return ProcessSample(
            pid: pid, ppid: ppid, uid: uid, name: name, path: path, coalitionID: nil, responsiblePID: nil,
            usage: own
                ? ProcessUsage(
                    cpuTimeNanos: 0, footprintBytes: memory, diskBytesRead: 0, diskBytesWritten: 0,
                    threadCount: threads, startTime: 0)
                : nil,
            rates: own && cpu != nil
                ? UsageRates(cpuPercent: cpu!, diskReadBytesPerSecond: 2_500, diskWriteBytesPerSecond: 0) : nil)
    }

    static func names(_ uid: uid_t) -> String { uid == me ? "alice" : uid == 0 ? "root" : "_\(uid)" }

    static let tree = [
        process(0, "kernel_task", ppid: 0, uid: 0),
        process(1, "launchd", ppid: 0, uid: 0),
        process(100, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", cpu: 5),
        process(101, "com.apple.WebKit.WebContent", ppid: 1, cpu: 20),
        process(200, "zsh", ppid: 300, path: "/bin/zsh", cpu: 0.5),
        process(201, "yes", ppid: 200, path: "/usr/bin/yes", cpu: 99),
        process(300, "Ghostty", path: "/Applications/Ghostty.app/Contents/MacOS/ghostty", cpu: 1),
        process(400, "WindowServer", uid: 88),
    ]

    @Test("other users' processes show — for what macOS refuses, with the admin-helper tooltip text")
    func unavailable() {
        let root = Self.process(400, "WindowServer", uid: 88)
        for column in ProcessColumn.allCases {
            let text = ProcessFormat.text(column, of: root, userName: Self.names, cores: 1)
            #expect((text == "—") == column.needsOwnProcess, "\(column)")
        }
        #expect(ProcessFormat.text(.user, of: root, userName: Self.names, cores: 1) == "_88")
        #expect(ProcessFormat.text(.name, of: root, userName: Self.names, cores: 1) == "WindowServer")
        #expect(ProcessFormat.unavailableHelp == "Needs admin helper (v1.1)")
        var mine = Self.process(201, "yes", cpu: 99.04, memory: 3_355_443, threads: 1)
        mine.usage?.cpuTimeNanos = 3_725_900_000_000
        mine.state = .suspended
        mine.commandLine = "yes\nno"
        mine.isTranslated = true
        mine.preventsSleep = true
        mine.network = .value(31_250)
        mine.gpu = .value(1.04)
        #expect(
            ProcessColumn.allCases.map {
                ProcessFormat.text($0, of: mine, userName: Self.names, publisher: { _ in "Unsigned" }, cores: 1)
            } == [
                "yes", "201", "Suspended", "alice", "99.0", "3.2 MB", "1", "2.5 KB/s", "0 B/s", "0.2 Mbps", "1.0",
                "1:02:05",
                "yes no", "Intel", "Unsigned", "Yes",
            ])
    }

    @Test("columns that were not read are blank")
    func notRead() {
        let mine = Self.process(201, "yes", cpu: 1)
        for column in [ProcessColumn.status, .network, .gpu, .commandLine, .kind, .publisher, .preventsSleep] {
            #expect(ProcessFormat.text(column, of: mine, userName: Self.names, cores: 1) == "", "\(column)")
        }
    }

    @Test("sorting by the added columns")
    func sortsAddedColumns() {
        var processes = Self.tree.filter { [100, 101, 200].contains($0.pid) }  // Safari, WebContent, zsh
        processes[0].preventsSleep = false
        processes[1].preventsSleep = true
        processes[2].preventsSleep = false
        processes[0].state = .running
        processes[1].state = .notResponding
        processes[2].state = .suspended
        processes[0].commandLine = "b"
        processes[1].commandLine = "C"
        processes[2].commandLine = "a"
        processes[0].usage?.cpuTimeNanos = 1
        processes[2].usage?.cpuTimeNanos = 2
        func sorted(_ column: ProcessColumn, _ ascending: Bool) -> [pid_t] {
            ProcessListing.sorted(
                processes, by: ProcessSort(column: column, ascending: ascending), userName: Self.names,
                publisher: { $0.name })
        }
        #expect(sorted(.preventsSleep, false) == [101, 100, 200])
        #expect(sorted(.status, true) == [101, 100, 200])
        #expect(sorted(.commandLine, true) == [200, 100, 101])
        #expect(sorted(.cpuTime, false) == [200, 100, 101])
        #expect(sorted(.publisher, true) == [101, 100, 200])
    }

    @Test("CPU % is a share of the whole machine: the per-core figure over the logical cores")
    func cpuShare() {
        let busy = Self.process(201, "yes", cpu: 99.0)
        #expect(ProcessFormat.text(.cpu, of: busy, userName: Self.names, cores: 11) == "9.0")
        #expect(ProcessFormat.text(.cpu, of: busy, userName: Self.names, cores: 1) == "99.0")
    }

    @Test("a process's first snapshot has no rates yet: blank CPU % and disk, not —")
    func firstSnapshot() {
        let p = Self.process(5, "new")
        #expect(ProcessFormat.text(.cpu, of: p, userName: Self.names, cores: 1) == "")
        #expect(ProcessFormat.text(.diskRead, of: p, userName: Self.names, cores: 1) == "")
        #expect(ProcessFormat.text(.memory, of: p, userName: Self.names, cores: 1) == "1.0 MB")
    }

    @Test(
        "search filters by name, PID or bundle ID, ignoring case",
        arguments: [
            ("safari", [100]), ("WEBKIT", [101]), ("20", [200, 201]), ("com.mitchellh", [300]),
            ("", [0, 1, 100, 101, 200, 201, 300, 400]),
            ("  zsh ", [200]), ("nothing", []),
        ])
    func search(_ query: String, _ expected: [pid_t]) {
        let ids: [pid_t: String] = [100: "com.apple.Safari", 300: "com.mitchellh.ghostty"]
        let listing = ProcessListing(
            processes: Self.tree, mode: .flat, sort: ProcessSort(column: .pid, ascending: true), query: query,
            userName: Self.names, bundleID: { ids[$0.pid] })
        #expect(listing.roots == expected)
    }

    @Test("tree mode nests by parent pid; a search keeps the matches' ancestors")
    func treeMode() {
        let sort = ProcessSort(column: .pid, ascending: true)
        let full = ProcessListing(processes: Self.tree, mode: .tree, sort: sort, userName: Self.names)
        #expect(full.roots == [0])
        #expect(full.children[0] == [1])
        #expect(full.children[1] == [100, 101, 300, 400])
        #expect(full.children[300] == [200])
        #expect(full.children[200] == [201])

        let found = ProcessListing(processes: Self.tree, mode: .tree, sort: sort, query: "yes", userName: Self.names)
        #expect(found.roots == [0])
        #expect(found.children == [0: [1], 1: [300], 300: [200], 200: [201]])
    }

    @Test("tree rows run depth first, and collapsing a row hides its descendants")
    func treeRows() {
        let listing = ProcessListing(
            processes: Self.tree, mode: .tree, sort: ProcessSort(column: .pid, ascending: true), userName: Self.names)
        #expect(listing.rows().map(\.pid) == [0, 1, 100, 101, 300, 200, 201, 400])
        #expect(listing.rows().map(\.depth) == [0, 1, 2, 2, 2, 3, 4, 2])
        #expect(listing.rows().filter(\.hasChildren).map(\.pid) == [0, 1, 300, 200])
        #expect(listing.rows(collapsed: [300]).map(\.pid) == [0, 1, 100, 101, 300, 400])
        let flat = ProcessListing(
            processes: Self.tree, mode: .flat, sort: ProcessSort(column: .pid, ascending: true), userName: Self.names)
        #expect(flat.rows() == flat.roots.map { ProcessRow(pid: $0) })
    }

    @Test("a process whose parent is gone is a root in tree mode")
    func orphan() {
        let processes = [Self.process(10, "a", ppid: 9999), Self.process(11, "b", ppid: 10)]
        let listing = ProcessListing(
            processes: processes, mode: .tree, sort: ProcessSort(column: .pid, ascending: true), userName: Self.names)
        #expect(listing.roots == [10])
        #expect(listing.children == [10: [11]])
    }

    @Test("sorting: by each column, other users' missing numbers last when largest come first, ties by pid")
    func sorting() {
        func order(_ column: ProcessColumn, ascending: Bool) -> [pid_t] {
            ProcessListing(
                processes: Self.tree, mode: .flat, sort: ProcessSort(column: column, ascending: ascending),
                userName: Self.names
            ).roots
        }
        #expect(order(.cpu, ascending: false) == [201, 101, 100, 300, 200, 0, 1, 400])
        #expect(order(.cpu, ascending: true) == [0, 1, 400, 200, 300, 100, 101, 201])
        #expect(order(.name, ascending: true) == [101, 300, 0, 1, 100, 400, 201, 200])
        #expect(order(.user, ascending: true) == [400, 100, 101, 200, 201, 300, 0, 1])
        #expect(order(.memory, ascending: false) == [100, 101, 200, 201, 300, 0, 1, 400])
    }

    @Test("with stability, rows hold their places while CPU % moves by less than the hysteresis step")
    func sortHysteresis() {
        let stability = SortStability()
        func order(_ cpu: [pid_t: Double]) -> [pid_t] {
            let processes = cpu.keys.sorted().map { Self.process($0, "p\($0)", cpu: cpu[$0]) }
            return ProcessListing(processes: processes, mode: .flat, sort: .cpuDescending, stability: stability).roots
        }
        #expect(order([10: 5.0, 11: 4.8, 12: 0.0, 13: 0.0]) == [10, 11, 12, 13])
        // 11 passes 10 by less than 10 % of 5: no move. Idle processes stay in place.
        #expect(order([10: 4.9, 11: 5.2, 12: 0.2, 13: 0.0]) == [10, 11, 12, 13])
        // 11 is now well above 10's shown 5.0: it moves up.
        #expect(order([10: 4.9, 11: 9.0, 12: 0.2, 13: 0.4]) == [11, 10, 12, 13])
        // 13 crosses the 0.5-point floor: it moves above 12.
        #expect(order([10: 4.9, 11: 9.0, 12: 0.2, 13: 0.7]) == [11, 10, 13, 12])
    }

    @Test("the CPU step is half a point as shown: on 10 cores, per-core moves under 5 points hold rows in place")
    func sortHysteresisShownUnits() {
        let stability = SortStability(cores: 10)
        func order(_ cpu: [pid_t: Double]) -> [pid_t] {
            let processes = cpu.keys.sorted().map { Self.process($0, "p\($0)", cpu: cpu[$0]) }
            return ProcessListing(processes: processes, mode: .flat, sort: .cpuDescending, stability: stability).roots
        }
        #expect(order([10: 2.0, 11: 0.0]) == [10, 11])
        // 0.0 → 4.0 per core is 0.4 shown points: no move.
        #expect(order([10: 2.0, 11: 4.0]) == [10, 11])
        // 6 per core is 0.6 shown points above 11's shown 0: it moves up.
        #expect(order([10: 2.0, 11: 6.0]) == [11, 10])
    }

    @Test("stability starts afresh when the sort changes, and keeps other users' missing numbers last")
    func sortHysteresisReset() {
        let stability = SortStability()
        let processes = [
            Self.process(10, "a", cpu: 1.0), Self.process(11, "b", cpu: 1.2), Self.process(12, "root-daemon", uid: 0),
        ]
        let down = ProcessListing(processes: processes, mode: .flat, sort: .cpuDescending, stability: stability)
        #expect(down.roots == [11, 10, 12])
        let up = ProcessListing(
            processes: processes, mode: .flat, sort: ProcessSort(column: .cpu, ascending: true), stability: stability)
        #expect(up.roots == [12, 10, 11])
    }

    @Test("memory and rates are written as Activity Monitor writes them")
    func units() {
        #expect(ProcessFormat.memory(512 * 1024) == "512 KB")
        #expect(ProcessFormat.memory(150 * 1_048_576) == "150.0 MB")
        #expect(ProcessFormat.memory(3 * 1_073_741_824 / 2) == "1.50 GB")
        #expect(ProcessFormat.rate(0.4) == "0 B/s")
        #expect(ProcessFormat.rate(999) == "999 B/s")
        #expect(ProcessFormat.rate(1_234_567) == "1.2 MB/s")
    }

    @Test("bundle IDs come from the innermost .app around the executable", .tags(.liveSystem))
    func bundleIDs() async throws {
        let ids = BundleIDs()
        let finder = Self.process(1, "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder")
        #expect(ids.known(of: finder) == nil)
        let deadline = ContinuousClock.now + .seconds(10)
        while ids.known(of: finder) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ids.known(of: finder) == "com.apple.finder")
        // Known to have none, which is not the same as not read yet.
        #expect(ids.known(of: Self.process(2, "zsh", path: "/bin/zsh")) == .some(nil))
        #expect(ids.known(of: Self.process(3, "x", path: nil)) == .some(nil))
    }

    @Test("user names come from the system's user database", .tags(.liveSystem))
    func userNames() {
        #expect(UserNames.shared.name(0) == "root")
        #expect(UserNames.shared.name(4_000_000_000) == "4000000000")
    }
}
