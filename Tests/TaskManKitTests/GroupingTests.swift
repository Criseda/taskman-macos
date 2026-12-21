// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

/// A recorded process tree (Fixtures/*.json, made with `taskman-bench fixture`).
struct GroupingFixture: Decodable {
    struct Process: Decodable {
        var pid: pid_t
        var ppid: pid_t
        var uid: uid_t
        var name: String
        var path: String?
        var coalition: UInt64?
        var responsible: pid_t?
        /// Whether it had a controlling terminal; recorded since 2026-12-21.
        var terminal: Bool?
    }
    var description: String
    var recorded: String
    var apps: [RunningApp]
    var processes: [Process]
    /// App name → the pids of its group, reviewed when the fixture was recorded.
    var expected: [String: [pid_t]]

    var samples: [ProcessSample] {
        processes.map {
            ProcessSample(
                pid: $0.pid, ppid: $0.ppid, uid: $0.uid, name: $0.name, path: $0.path, coalitionID: $0.coalition,
                responsiblePID: $0.responsible)
        }
    }

    static var names: [String] {
        let dir = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.sorted()
    }

    static func load(_ name: String) throws -> GroupingFixture {
        let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(name)
        return try JSONDecoder().decode(GroupingFixture.self, from: Data(contentsOf: url))
    }
}

@Suite("Grouping")
struct GroupingTests {
    static let me: uid_t = 501

    /// `path` defaults to one outside macOS's locations; pass `.some(nil)` for a process with no path.
    static func process(
        _ pid: pid_t, _ name: String, uid: uid_t = me, path: String?? = nil, coalition: UInt64? = nil,
        responsible: pid_t? = nil
    ) -> ProcessSample {
        ProcessSample(
            pid: pid, ppid: 1, uid: uid, name: name, path: path ?? "/Applications/Other/\(name)",
            coalitionID: coalition, responsiblePID: uid == me ? responsible : nil)
    }

    @Test("fixtures: every app's helpers fold under it, and nothing else does", arguments: GroupingFixture.names)
    func fixture(_ name: String) throws {
        let fixture = try GroupingFixture.load(name)
        let grouping = Grouping(processes: fixture.samples, apps: fixture.apps)
        for (appName, expected) in fixture.expected {
            let group = try #require(grouping.groups(in: .apps).first { $0.name == appName }, "\(appName) has no group")
            #expect(Set(group.members) == Set(expected), "\(name): \(appName)")
            #expect(group.members.first == group.app?.pid)
        }
        // Every process is in exactly one group.
        let all = grouping.groups.flatMap(\.members)
        #expect(all.count == fixture.processes.count)
        #expect(Set(all).count == all.count)
    }

    @Test("fixtures cover the apps SPEC 4.1 names: Safari, Google Chrome, Visual Studio Code and Discord")
    func fixturesCoverTheSpecApps() throws {
        let covered = try GroupingFixture.names.reduce(into: Set<String>()) { set, name in
            let fixture = try GroupingFixture.load(name)
            for (app, pids) in fixture.expected where pids.count > 1 { set.insert(app) }
        }
        for app in ["Safari", "Google Chrome", "Code", "Discord"] {
            #expect(covered.contains(app), "no fixture with \(app)'s helpers")
        }
    }

    @Test("steps run in order: responsible pid, then coalition, then bundle path")
    func stepOrder() {
        let a = RunningApp(pid: 100, name: "A", bundlePath: "/Applications/A.app")
        let b = RunningApp(pid: 200, name: "B", bundlePath: "/Applications/B.app")
        let processes = [
            Self.process(100, "A", path: "/Applications/A.app/Contents/MacOS/A", coalition: 10, responsible: 100),
            Self.process(200, "B", path: "/Applications/B.app/Contents/MacOS/B", coalition: 20, responsible: 200),
            // Responsible to A, but in B's coalition and inside B's bundle: A wins.
            Self.process(101, "helper1", path: "/Applications/B.app/Contents/x", coalition: 20, responsible: 100),
            // Another user's (no responsible pid), in A's coalition, inside B's bundle: the coalition wins.
            Self.process(102, "helper2", uid: 0, path: "/Applications/B.app/Contents/y", coalition: 10),
            // Only the bundle path relates it to B.
            Self.process(
                201, "helper3", path: "/Applications/B.app/Contents/Helpers/z", coalition: 30, responsible: 201),
        ]
        let g = Grouping(processes: processes, apps: [a, b])
        #expect(g.reasons == [100: .app, 200: .app, 101: .responsible, 102: .coalition, 201: .bundlePath])
        #expect(g.groups(in: .apps).map(\.members) == [[100, 101, 102], [200, 201]])
    }

    @Test("a terminal's root login folds under it through the coalition (spikes §5)")
    func terminalLogin() {
        let terminal = RunningApp(pid: 500, name: "Ghostty", bundlePath: "/Applications/Ghostty.app")
        let processes = [
            Self.process(500, "ghostty", path: "/Applications/Ghostty.app/Contents/MacOS/ghostty", coalition: 9),
            Self.process(501, "login", uid: 0, path: "/usr/bin/login", coalition: 9),
            Self.process(502, "zsh", path: "/bin/zsh", coalition: 9, responsible: 500),
        ]
        let g = Grouping(processes: processes, apps: [terminal])
        #expect(
            g.groups == [
                ProcessGroup(
                    section: .apps, name: "Ghostty", app: terminal, leader: 500, members: [500, 501, 502],
                    coalitionID: 9)
            ])
    }

    @Test("an app started from a terminal keeps its own group; the shared coalition goes to the terminal")
    func appInTerminalCoalition() {
        let terminal = RunningApp(pid: 500, name: "Terminal")
        let app = RunningApp(pid: 900, name: "Tool")
        let processes = [
            Self.process(500, "Terminal", coalition: 9, responsible: 500),
            Self.process(900, "Tool", coalition: 9, responsible: 500),
            Self.process(901, "login", uid: 0, path: "/usr/bin/login", coalition: 9),
            Self.process(902, "tool-helper", coalition: 9, responsible: 900),
        ]
        let g = Grouping(processes: processes, apps: [app, terminal])
        #expect(g.groups(in: .apps).map(\.members) == [[500, 901], [900, 902]])
    }

    @Test("an app inside another app's bundle gets its own helpers")
    func nestedBundles() {
        let outer = RunningApp(pid: 100, name: "Outer", bundlePath: "/Applications/Outer.app")
        let inner = RunningApp(pid: 200, name: "Inner", bundlePath: "/Applications/Outer.app/Contents/Inner.app")
        let processes = [
            Self.process(100, "Outer", coalition: 1, responsible: 100),
            Self.process(200, "Inner", coalition: 2, responsible: 200),
            Self.process(300, "a", path: "/Applications/Outer.app/Contents/Inner.app/Contents/a", coalition: 3),
            Self.process(301, "b", path: "/Applications/Outer.app/Contents/Library/b", coalition: 4),
            Self.process(302, "c", path: "/Applications/Outer.app.old/c", coalition: 5),  // not inside the bundle
        ]
        let g = Grouping(processes: processes, apps: [outer, inner])
        #expect(g.groups(in: .apps).map(\.members) == [[100, 301], [200, 300]])
        #expect(g.reasons[302] == .noApp)
    }

    @Test("processes without an app are grouped by coalition, in Background processes or macOS")
    func sections() {
        let processes = [
            Self.process(0, "kernel_task", uid: 0, path: .some(nil), coalition: nil),
            Self.process(1, "launchd", uid: 0, path: "/sbin/launchd", coalition: 1),
            Self.process(80, "coreaudiod", uid: 202, path: "/usr/sbin/coreaudiod", coalition: 7),
            Self.process(85, "DriverHelper", uid: 202, path: "/Library/Audio/x/DriverHelper", coalition: 7),
            Self.process(90, "cfprefsd", path: "/usr/sbin/cfprefsd", coalition: 8, responsible: 90),
            Self.process(300, "redis-server", path: "/usr/local/bin/redis-server", coalition: 30, responsible: 300),
            Self.process(310, "Raycast", path: "/Applications/Raycast.app/Contents/MacOS/Raycast", coalition: 31),
            Self.process(311, "node", path: "/Applications/Raycast.app/Contents/Resources/node", coalition: 31),
            Self.process(400, "vpnd", uid: 0, path: "/Library/PrivilegedHelperTools/vpnd", coalition: 40),
        ]
        let g = Grouping(processes: processes, apps: [])
        #expect(g.groups(in: .apps).isEmpty)
        #expect(g.groups(in: .background).map(\.members) == [[300], [310, 311], [400]])
        #expect(g.groups(in: .macOS).map(\.members) == [[0], [1], [80, 85], [90]])
        #expect(g.groups(in: .macOS)[2].name == "coreaudiod")
        #expect(g.groups.map(\.section) == [.background, .background, .background, .macOS, .macOS, .macOS, .macOS])
        #expect(Set(g.reasons.values) == [.noApp])
    }

    @Test(
        "macOS locations",
        arguments: [
            ("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", true),
            ("/System/Volumes/Preboot/Cryptexes/OS/usr/libexec/x", true),
            ("/usr/libexec/trustd", true), ("/usr/sbin/cfprefsd", true), ("/bin/zsh", true), ("/sbin/launchd", true),
            ("/Library/Apple/System/Library/x", true), ("/usr/local/bin/brew", false),
            ("/opt/homebrew/bin/node", false),
            ("/Applications/Safari.app/Contents/MacOS/Safari", false), ("/Library/PrivilegedHelperTools/x", false),
            ("/Users/user/bin/tool", false), ("/usrlocal/x", false),
        ])
    func macOSPaths(_ path: String, _ isMacOS: Bool) {
        #expect(Grouping.isMacOSPath(path) == isMacOS)
    }

    @Test("an app that quit between the two reads gets no group, and its helpers fall through to later steps")
    func staleApp() {
        let gone = RunningApp(pid: 700, name: "Gone", bundlePath: "/Applications/Gone.app")
        let processes = [
            Self.process(701, "helper", path: "/Applications/Gone.app/Contents/helper", coalition: 5, responsible: 700)
        ]
        let g = Grouping(processes: processes, apps: [gone])
        #expect(g.groups(in: .apps).isEmpty)
        #expect(g.groups(in: .background).map(\.members) == [[701]])
    }

    @Test("the group's coalition is the leader's: the totals its row shows")
    func groupCoalition() {
        let app = RunningApp(pid: 100, name: "A")
        let processes = [
            Self.process(100, "A", coalition: 10, responsible: 100),
            Self.process(101, "xpc", coalition: 11, responsible: 100),
        ]
        #expect(Grouping(processes: processes, apps: [app]).groups.first?.coalitionID == 10)
    }

    @Test(
        "live: every process is in exactly one group, and every regular app's own pid leads its group",
        .tags(.liveSystem))
    func live() {
        let processes = ProcessSampler().sample()
        let mine = processes.first { $0.pid == getpid() }!
        let me = RunningApp(pid: getpid(), name: "tests", bundlePath: nil)
        let g = Grouping(processes: processes, apps: [me])
        let all = g.groups.flatMap(\.members)
        #expect(all.count == processes.count)
        #expect(Set(all).count == all.count)
        let group = g.groups(in: .apps).first
        #expect(group?.leader == getpid())
        #expect(group?.coalitionID == mine.coalitionID)
        #expect(g.groups(in: .macOS).contains { $0.members.contains(1) })  // launchd
    }
}
