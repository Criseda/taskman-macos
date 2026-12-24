// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

@Suite("Startup apps")
struct StartupTests {
    private static let zoom =
        "/Applications/zoom.us.app/Contents/Library/LaunchAgents/ZoomUpdater.app/Contents/MacOS/ZoomUpdater"

    private func item(_ contents: [String: Any], scope: StartupItem.Scope = .user) -> StartupItem? {
        StartupItem(plist: "/x/a.plist", contents: contents, scope: scope)
    }

    @Test("items are grouped by the outermost app, or the one they name; others stand alone under their label")
    func apps() {
        func make(_ label: String, _ program: String, _ apps: Any? = nil) -> StartupItem {
            var contents: [String: Any] = ["Label": label, "Program": program]
            contents["AssociatedBundleIdentifiers"] = apps
            return StartupItem(plist: "/x/\(label).plist", contents: contents, scope: .user)!
        }
        let items = [
            make("us.zoom.updater", Self.zoom), make("us.zoom.daemon", "/Library/z", ["gone", "us.zoom.xos"]),
            make("com.me.tool", "/opt/homebrew/bin/tool"), make("com.gone.helper", "/Library/g", "gone"),
        ]
        let apps = StartupApp.all(items) { $0 == "us.zoom.xos" ? "/Applications/zoom.us.app" : nil }
        #expect(apps.map(\.name) == ["zoom.us", "com.gone.helper", "com.me.tool"])
        #expect(apps.map(\.bundle) == ["/Applications/zoom.us.app", nil, nil])
        #expect(apps.first?.items.map(\.label) == ["us.zoom.daemon", "us.zoom.updater"])
        #expect(Set(apps.map(\.id)).count == 3)
    }

    /// Items of one app, with states as on a Mac where `off` is turned off and `gone` is not loaded.
    private func states(_ specs: [(label: String, scope: StartupItem.Scope)], offByDefault: Bool = false)
        -> [StartupItem]
    {
        let items = specs.map {
            StartupItem(
                plist: "/x/\($0.label).plist", label: $0.label, program: "/x", status: .atLogin, scope: $0.scope,
                isOffByDefault: offByDefault)
        }
        return StartupItem.withState(
            items, record: DisabledRecord(user: ["off": true, "on": false], system: ["root-off": true]),
            jobs: LoadedJobs(user: ["on": 7, "idle": nil], system: ["root": 8, "root-off": 9]),
            usage: { StartupItem.Usage(cpuTimeNanos: UInt64($0) * 1_000_000_000, diskBytes: 1_000_000) })
    }

    @Test("on, off or not loaded, from launchd's record and its jobs")
    func state() {
        let items = states([
            ("on", .user), ("idle", .everyone), ("off", .user), ("gone", .user), ("root", .system),
            ("root-off", .system), ("on", .system),
        ])
        #expect(items.map(\.state) == [.on, .on, .off, .notLoaded, .on, .off, .notLoaded])
        #expect(items.map(\.isRunning) == [true, false, false, false, true, true, false])
        #expect(items[5].stateText == "Off from the next start")
        #expect(items[0].usage?.cpuTimeNanos == 7_000_000_000)
        #expect(items[1].usage == nil)
        // The plist's own Disabled counts until the record has the item.
        #expect(states([("on", .user), ("idle", .user)], offByDefault: true).map(\.state) == [.on, .off])

        let locked = StartupItem(plist: "/x/on.plist", label: "on", program: nil, status: nil, scope: .user)
        let plain = StartupItem(plist: "/x/a.plist", label: "a", program: "/a", status: .atLogin, scope: .user)
        let unread = StartupItem.withState(
            [locked, plain], record: DisabledRecord(user: ["on": true], system: [:]),
            jobs: LoadedJobs(user: nil, system: nil), usage: { _ in nil })
        #expect(unread.map(\.state) == [.unknown, .unknown])
        #expect(unread.map(\.canSwitch) == [false, false])
    }

    @Test("an app's switch is on while any item is, and changes only the items that differ and can be changed")
    func appSwitch() {
        func app(_ specs: [(label: String, scope: StartupItem.Scope)]) -> StartupApp {
            StartupApp(id: "a", name: "A", bundle: nil, items: states(specs))
        }
        let mixed = app([("on", .user), ("off", .user), ("gone", .user), ("root", .system)])
        #expect(mixed.isOn && mixed.stateText == "2 of 4 on")
        #expect(mixed.toSwitch(false).map(\.label) == ["on", "root"])
        #expect(mixed.toSwitch(true).map(\.label) == ["off"])
        #expect(mixed.needsAdmin)
        #expect(mixed.usage == StartupItem.Usage(cpuTimeNanos: 15_000_000_000, diskBytes: 2_000_000))
        let off = app([("off", .user), ("gone", .user)])
        #expect(!off.isOn && off.stateText == "Off" && !off.needsAdmin)
        #expect(off.usage == nil)
        let gone = app([("gone", .user)])
        #expect(gone.stateText == "Not loaded" && gone.switchable.isEmpty)
        #expect(app([("on", .user), ("idle", .user)]).stateText == "On")
        #expect(app([("root-off", .system)]).stateText == "Off from the next start")
    }

    @Test("the commands: root's first, each domain in one")
    func commands() {
        let items = states([("off", .everyone), ("root-off", .system)])
        let off = StartupSwitch.commands(false, items, name: "A", uid: 501)
        #expect(off.map(\.program) == ["/usr/bin/osascript", "/bin/sh"])
        #expect(off[0].arguments[6] == "/bin/launchctl disable 'system/root-off'")
        #expect(off[1].arguments == ["-c", "/bin/launchctl disable 'gui/501/off'"])
        #expect(StartupSwitch.commands(true, [items[0]], name: "A", uid: 501).map(\.program) == ["/bin/sh"])
        #expect(StartupSwitch.accepts("com.a b") && !StartupSwitch.accepts("a/b") && !StartupSwitch.accepts("a\nb"))
        #expect(!StartupSwitch.accepts(""))
    }

    /// Stands in for `launchctl`: writes down what it is asked, and fails at the verbs named in `failing`.
    @Test(
        "turning on loads the item, and is undone when launchd does not take it",
        arguments: [
            ("", ["enable", "bootstrap"]),
            // Loaded already.
            ("bootstrap", ["enable", "bootstrap", "print"]),
            // Held back in System Settings.
            ("bootstrap print", ["enable", "bootstrap", "print", "disable"]),
        ])
    func turningOn(_ failing: String, _ verbs: [String]) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "switch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (fake, log) = (folder.appending(path: "launchctl"), folder.appending(path: "log"))
        let text = """
            #!/bin/sh
            echo "$1" >> '\(log.path)'
            case " \(failing) " in *" $1 "*) exit 5;; esac
            """
        try Data(text.utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let script = StartupSwitch.script(
            true, states([("off", .user)]), domain: "gui/501", launchctl: StartupSwitch.quoted(fake.path))
        let result = await StartupSwitch.run(.init(program: "/bin/sh", arguments: ["-c", script]))
        #expect(result.status == 0)
        #expect(try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init) == verbs)
    }

    @Test("an agent for the login window is neither on nor off, and does not count in its app's row")
    func otherSessions() {
        func make(_ session: Any?, _ scope: StartupItem.Scope = .everyone) -> StartupItem {
            var contents: [String: Any] = ["Label": "on", "Program": "/x"]
            contents["LimitLoadToSessionType"] = session
            return StartupItem.withState(
                [StartupItem(plist: "/x/a.plist", contents: contents, scope: scope)!],
                record: DisabledRecord(user: [:], system: [:]),
                jobs: LoadedJobs(user: ["on": nil], system: ["on": nil]),
                usage: { _ in nil })[0]
        }
        let login = make("LoginWindow")
        #expect(login.state == .otherSession && !login.canSwitch)
        #expect(
            [make(nil), make("Aqua"), make(["LoginWindow", "Aqua"]), make("System", .system)].map(\.state)
                == [.on, .on, .on, .on])
        #expect(StartupApp(id: "a", name: "A", bundle: nil, items: [login, make(nil)]).stateText == "On")
        #expect(StartupApp(id: "a", name: "A", bundle: nil, items: [login, login]).stateText == "Other session")
    }

    @Test("a label cannot add a command of its own to root's", arguments: ["a'; touch x; '", "$(id)", "`id`", #"a"\"#])
    func quoting(_ label: String) async throws {
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "printf %s \(StartupSwitch.quoted(label))"]
        shell.standardOutput = output
        try shell.run()
        let read = try output.fileHandleForReading.readToEnd() ?? Data()
        #expect(String(decoding: read, as: UTF8.self) == label)
    }

    @Test("a program's failure and its words come back")
    func running() async {
        let failed = await StartupSwitch.run(.init(program: "/bin/sh", arguments: ["-c", "echo no >&2; exit 3"]))
        #expect(failed.status == 3 && failed.message == "no")
        #expect(await StartupSwitch.run(.init(program: "/usr/bin/true", arguments: [])).status == 0)
        #expect(await StartupSwitch.run(.init(program: "/nowhere", arguments: [])).status == -1)
    }

    @Test("CPU time and disk in few digits")
    func usageText() {
        func usage(_ seconds: Double, _ bytes: UInt64) -> [String] {
            let usage = StartupItem.Usage(cpuTimeNanos: UInt64(seconds * 1e9), diskBytes: bytes)
            return [usage.cpuText, usage.diskText]
        }
        #expect(usage(0.44, 0) == ["0.4 s", "0 KB"])
        #expect(usage(20.49, 51_300_000) == ["20 s", "51 MB"])
        #expect(usage(300, 999_900) == ["5 min", "1 MB"])
        #expect(usage(26_078, 2_196_000_000) == ["7.2 h", "2.2 GB"])
    }

    @Test("the program is Program, otherwise the first argument; a plist without one starts nothing")
    func programs() {
        #expect(item(["Label": "a", "ProgramArguments": ["/bin/a", "--key=secret"]])?.program == "/bin/a")
        #expect(item(["Label": "a", "Program": "/bin/b", "ProgramArguments": ["a"]])?.program == "/bin/b")
        #expect(item(["Label": "a"]) == nil)
        #expect(item(["Label": "a", "ProgramArguments": [String]()]) == nil)
        #expect(item(["Program": "/bin/a"]) == nil)
        #expect(item([:]) == nil)
    }

    @Test("Status from RunAtLoad and KeepAlive")
    func status() {
        #expect(StartupItem.status(["RunAtLoad": true]) == .atLogin)
        #expect(StartupItem.status(["RunAtLoad": true, "KeepAlive": false]) == .atLogin)
        #expect(StartupItem.status(["RunAtLoad": true, "KeepAlive": true]) == .keptRunning)
        #expect(StartupItem.status(["KeepAlive": ["SuccessfulExit": false]]) == .keptRunning)
        #expect(StartupItem.status(["RunAtLoad": false, "KeepAlive": [String: Any]()]) == .onDemand)
        #expect(StartupItem.status(["StartInterval": 3600]) == .onDemand)
        #expect(StartupItem.status([:]) == .onDemand)
        // Before KeepAlive there was OnDemand.
        #expect(StartupItem.status(["OnDemand": false]) == .keptRunning)
        #expect(StartupItem.status(["OnDemand": true, "RunAtLoad": true]) == .atLogin)
        #expect(StartupItem.status(["OnDemand": false, "KeepAlive": false]) == .onDemand)
    }

    @Test("reads the plists of each folder, in both formats, and leaves out what is not one")
    func folders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "startup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["user", "system"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        func write(_ contents: [String: Any], _ path: String, _ format: PropertyListSerialization.PropertyListFormat)
            throws
        {
            try PropertyListSerialization.data(fromPropertyList: contents, format: format, options: 0)
                .write(to: root.appending(path: path))
        }
        try write(["Label": "a", "Program": "/bin/a", "RunAtLoad": true], "user/a.plist", .xml)
        try write(["Label": "b", "Program": "/bin/b"], "system/b.plist", .binary)
        try write([:], "user/empty.plist", .xml)
        try write(["Label": "c", "Program": "/bin/c"], "user/c.plist.disabled", .xml)
        try Data("not a plist".utf8).write(to: root.appending(path: "user/broken.plist"))
        try FileManager.default.createDirectory(
            at: root.appending(path: "user/folder.plist"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: root.appending(path: "user/left.plist").path, withDestinationPath: "/nowhere/left.plist")
        let locked = root.appending(path: "system/locked.plist")
        try Data().write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)

        let items = StartupItem.all(in: [
            (root.appending(path: "user").path, .user), (root.appending(path: "system").path, .system),
            (root.appending(path: "missing").path, .system),
        ])
        #expect(items.map(\.label) == ["a", "b", "locked"])
        #expect(items.map(\.scope) == [.user, .system, .system])
        #expect(items.map(\.status) == [.atLogin, .onDemand, nil])
        #expect(items.last?.program == nil)
    }

    @Test("a program replaced at the same path is another file, so its publisher is read again")
    func replacedProgram() throws {
        let program = FileManager.default.temporaryDirectory.appending(path: "program-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: program) }
        func file() -> ProgramFile? { item(["Label": "a", "Program": program.path])?.file }
        #expect(file() == nil)
        try Data("1".utf8).write(to: program)
        let first = try #require(file())
        #expect(file() == first)
        try Data("2".utf8).write(to: program, options: .atomic)
        #expect(file() != first)
        #expect(item(["Label": "a", "Program": "tool"])?.file == nil)
    }

    @Test("this Mac's three folders are read")
    func thisMac() {
        #expect(StartupItem.folders.map(\.scope) == [.user, .everyone, .system])
        for item in StartupItem.all() { #expect(!item.label.isEmpty && item.plist.hasSuffix(".plist")) }
    }

    @Test("search finds the app's name, publisher and state, and its items' labels and programs")
    func search() {
        let app = StartupApp.all([
            StartupItem(
                plist: "/x/a.plist", label: "us.zoom.updater", program: Self.zoom, status: .atLogin, scope: .user)
        ]) { _ in nil }[0]
        func finds(_ query: String) -> Bool { app.matches(query, publisher: "Zoom Communications, Inc.") }
        for query in ["", " ", "zoom.us", "communications", "UPDATER", "at login", " /Contents/MacOS ", "unknown"] {
            #expect(finds(query), "\(query)")
        }
        #expect(!finds("nothing"))
        #expect(!app.matches("communications", publisher: nil))
    }

    @Test("the publisher in a certificate's name")
    func publishers() {
        #expect(Publisher.name(apple: true, certificate: "macOS Software Signing") == "Apple")
        #expect(Publisher.name(apple: false, certificate: nil) == nil)
        #expect(
            Publisher.name(
                apple: false, certificate: "Developer ID Application: Zoom Communications, Inc. (BJ4HAAB9B3)")
                == "Zoom Communications, Inc.")
        #expect(
            Publisher.name(apple: false, certificate: "Developer ID Application: Orbital Labs, LLC (U.S.) (HUAQ24HBR6)")
                == "Orbital Labs, LLC (U.S.)")
        #expect(Publisher.name(apple: false, certificate: "Apple Mac OS Application Signing") == nil)
    }
}
