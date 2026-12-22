// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Testing

@testable import TaskManKit

@Suite("Ending tasks: other programs in a group")
struct OtherProgramsTests {
    /// One app at `/Applications/A.app` with `members`, each (pid, parent, path, has a terminal).
    static func others(
        _ members: [(pid_t, pid_t, String, Bool?)], leader: String = "/Applications/A.app/a", app: Bool = true
    )
        throws -> [String]
    {
        func sample(_ pid: pid_t, _ ppid: pid_t, _ path: String) -> ProcessSample {
            ProcessSample(
                pid: pid, ppid: ppid, uid: GroupingTests.me, name: String(path.split(separator: "/").last!), path: path)
        }
        let processes = [sample(100, 1, leader)] + members.map { sample($0.0, $0.1, $0.2) }
        let group = ProcessGroup(
            section: app ? .apps : .background, name: "A",
            app: app ? RunningApp(pid: 100, name: "A", bundlePath: "/Applications/A.app") : nil, leader: 100,
            members: processes.map(\.pid), coalitionID: 1)
        let request = try #require(EndRequest(group: group, processes: processes))
        return OtherPrograms.find(in: request) { pid in members.first { $0.0 == pid }?.3 }.map(\.name)
    }

    @Test(
        "fixtures: apps with only their helpers have none; Terminal's dev server is one",
        arguments: GroupingFixture.names)
    func fixtures(_ name: String) throws {
        let fixture = try GroupingFixture.load(name)
        let grouping = Grouping(processes: fixture.samples, apps: fixture.apps)
        // The older fixtures were recorded without terminals, in apps where nothing ran in one.
        let terminal = Dictionary(uniqueKeysWithValues: fixture.processes.map { ($0.pid, $0.terminal ?? false) })
        for app in fixture.expected.keys {
            let group = try #require(grouping.groups(in: .apps).first { $0.name == app })
            let request = try #require(EndRequest(group: group, processes: fixture.samples, ownPID: -1))
            let found = OtherPrograms.find(in: request) { terminal[$0] }
            #expect(found.map(\.name) == (app == "Terminal" ? ["Python"] : []), "\(name): \(app)")
        }
    }

    @Test("a program started in a terminal is named, wherever it is installed; idle shells and login are not")
    func inTerminal() throws {
        let found = try Self.others([
            (101, 100, "/usr/bin/login", nil), (102, 101, "/bin/zsh", true), (103, 100, "/opt/homebrew/bin/fish", true),
            (104, 102, "/usr/bin/ssh", true), (105, 102, "/Users/me/Library/pnpm/node", true),
        ])
        #expect(found == ["ssh", "node"])
    }

    @Test("without a terminal: helpers, updaters, macOS services and editor extensions are the app's own")
    func helpers() throws {
        let found = try Self.others([
            (101, 100, "/Applications/A.app/Contents/helper", true),
            (102, 1, "/System/Library/x.xpc/x", false),
            (103, 1, "/Users/me/Library/Application Support/Google/GoogleUpdater", false),
            (104, 100, "/Users/me/.vscode/extensions/rust/server", false),
        ])
        #expect(found.isEmpty)
    }

    @Test("when it cannot tell, it asks: a detached tmux, a tool elsewhere in the home folder, another user's sudo")
    func unclear() throws {
        let found = try Self.others([
            (101, 1, "/opt/homebrew/Cellar/tmux/3.6/bin/tmux", false), (102, 100, "/Users/me/dev/server", false),
            (103, 100, "/usr/bin/sudo", nil), (104, 100, "/Users/me/.nvm/versions/node", false),
        ])
        #expect(found == ["tmux", "server", "sudo", "node"])
    }

    @Test("a program is named without what it started itself, also through a shell")
    func topmostOnly() throws {
        let found = try Self.others([
            (102, 100, "/bin/zsh", true), (103, 102, "/usr/bin/make", true), (104, 103, "/bin/sh", true),
            (105, 104, "/usr/bin/clang", true), (106, 102, "/usr/bin/vim", true),
        ])
        #expect(found == ["make", "vim"])
    }

    @Test("parent pids that lead round in a circle end the search")
    func parentCycle() throws {
        #expect(
            try Self.others([
                (102, 103, "/bin/zsh", true), (103, 102, "/bin/sh", true), (104, 103, "/usr/bin/vim", true),
            ]) == ["vim"])
    }

    @Test("without an app: a daemon's own workers are not other programs, what runs under tmux is")
    func withoutApp() throws {
        let postgres = "/opt/homebrew/bin/postgres"
        #expect(try Self.others([(101, 100, postgres, false)], leader: postgres, app: false).isEmpty)
        let tmux = "/opt/homebrew/bin/tmux"
        #expect(
            try Self.others([(101, 100, "/bin/zsh", true), (102, 101, "/usr/bin/vim", true)], leader: tmux, app: false)
                == ["vim"])
    }

    @Test("without an app: a second server on the same interpreter is another program, with a terminal or not")
    func sameInterpreter() throws {
        let python =
            "/opt/homebrew/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        for path in ["/opt/homebrew/bin/node", python] {
            for terminal in [true, false] {
                let found = try Self.others([(101, 1, path, terminal)], leader: path, app: false)
                #expect(found == [String(path.split(separator: "/").last!)])
            }
        }
    }

    @Test("a program whose executable was deleted has no path, and is named; a shell without one is not")
    func deletedExecutable() throws {
        var server = TaskEnderRuleTests.process(6), shell = TaskEnderRuleTests.process(7)
        server.path = nil
        shell.path = nil
        shell.name = "zsh"
        let request = try TaskEnderRuleTests.group([TaskEnderRuleTests.process(5), server, shell])
        #expect(OtherPrograms.find(in: request) { _ in false }.map(\.pid) == [6])
    }

    @Test("a menu-bar app, grouped without an app, ends like one: its helpers are its own, and wait for it")
    func menuBarApp() async throws {
        func sample(_ pid: pid_t, _ path: String) -> ProcessSample {
            var p = TaskEnderRuleTests.process(pid)
            p.path = path
            return p
        }
        let processes = [
            sample(5, "/Applications/Raycast.app/Contents/MacOS/Raycast"),
            sample(6, "/Applications/Raycast.app/Contents/XPCServices/Paste.xpc/Contents/MacOS/Paste"),
            sample(7, "/opt/homebrew/bin/node"),
        ]
        let request = try TaskEnderRuleTests.group(processes, app: false)
        #expect(request.isApp)
        #expect(request.bundlePath == "/Applications/Raycast.app")
        #expect(OtherPrograms.find(in: request) { _ in false }.map(\.pid) == [7])
        #expect(EndRequest.appBundle(of: "/opt/homebrew/bin/node") == nil)
    }

    @Test("macOS tells whether a process has a terminal; not for other users' processes")
    func controllingTerminal() throws {
        // script(1) gives its command a terminal of its own.
        let script = try spawn("/usr/bin/script", ["-q", "/dev/null", "/bin/sleep", "20"])
        defer { script.terminate() }
        var sleep: ProcessSample?
        for _ in 0..<100 where sleep?.name != "sleep" {
            usleep(20_000)
            sleep = ProcessSampler().sample().first { $0.ppid == script.processIdentifier }
        }
        let pid = try #require(sleep).pid
        defer { kill(pid, SIGKILL) }
        #expect(OtherPrograms.hasControllingTerminal(pid) == true)
        #expect(OtherPrograms.hasControllingTerminal(1) == nil)
        let finder = ProcessSampler().sample().first { $0.name == "cfprefsd" && $0.uid == getuid() }
        if let finder { #expect(OtherPrograms.hasControllingTerminal(finder.pid) == false) }
    }
}

@Suite("Ending tasks: asking first, and the keys")
struct EndRulesTests {
    @Test("only End task on one Processes row without other programs acts at once")
    func asks() {
        #expect(!EndRules.asks(mode: .end, trigger: .processesPage, rows: 1, otherPrograms: 0, endsSession: false))
        #expect(EndRules.asks(mode: .end, trigger: .processesPage, rows: 1, otherPrograms: 1, endsSession: false))
        #expect(EndRules.asks(mode: .end, trigger: .processesPage, rows: 2, otherPrograms: 0, endsSession: false))
        #expect(EndRules.asks(mode: .end, trigger: .detailsPage, rows: 1, otherPrograms: 0, endsSession: false))
        #expect(EndRules.asks(mode: .end, trigger: .keys, rows: 1, otherPrograms: 0, endsSession: false))
        #expect(EndRules.asks(mode: .force, trigger: .processesPage, rows: 1, otherPrograms: 0, endsSession: false))
        #expect(EndRules.asks(mode: .end, trigger: .processesPage, rows: 1, otherPrograms: 0, endsSession: true))
    }

    @Test("loginwindow: the sheet warns about being logged out")
    func session() {
        var process = TaskEnderRuleTests.process(5)
        #expect(!EndRequest(process: process).endsSession)
        process.path = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
        let request = EndRequest(process: process)
        #expect(request.endsSession)
        for mode in [EndMode.end, .force] {
            #expect(
                EndText.question(mode: mode, requests: [request], otherPrograms: []).detail
                    == "This can log you out. Unsaved work in every app would be lost.")
        }
    }

    @Test("⌫ just after typing a name does nothing, however often; after a pause it works")
    func typing() {
        var typing = TypingGuard()
        var allowed = [typing.allowsDelete(at: 10)]
        typing.typed(at: 20)
        // 23 is 3 s after the name, but the name was being corrected since.
        for time in [21.5, 23, 25.1, 25.2] { allowed.append(typing.allowsDelete(at: time)) }
        #expect(allowed == [true, false, false, true, true])
    }

    @Test("the sheet names the rows and the other programs")
    func question() throws {
        let one = EndRequest(process: TaskEnderRuleTests.process(5)),
            two = EndRequest(process: TaskEnderRuleTests.process(6))
        let program = two.leader
        let plain = EndText.question(mode: .end, requests: [one], otherPrograms: [])
        #expect(plain.title == "End “p5”?")
        #expect(plain.detail.isEmpty)
        let others = EndText.question(mode: .end, requests: [one], otherPrograms: [program, program])
        #expect(others.title == "End “p5” and 2 other programs?")
        #expect(others.detail == "This also ends p6 (2).")
        let force = EndText.question(mode: .force, requests: [one, two], otherPrograms: [])
        #expect(force.title == "Force end 2 tasks?")
        #expect(force.detail == "p5 and p6.\nUnsaved work will be lost.")
        #expect(EndText.list((1...12).map { "n\($0)" }, limit: 3) == "n1, n2, n3 and 9 more")
    }

    @Test("the notice names each row that did not end, and is empty when all did")
    func notice() {
        let request = EndRequest(process: TaskEnderRuleTests.process(5))
        #expect(EndText.notice([EndResult(request: request, leader: .ended, members: [])]) == nil)
        let root = EndResult(request: request, leader: .notOwned(0), members: [])
        #expect(EndText.notice([root]) == "“p5”: Owned by root — not supported yet")
        var app = request
        app.isApp = true
        #expect(
            EndText.notice([EndResult(request: app, leader: .stillRunning, members: [])])
                == "“p5”: Still running. It may be asking you something first")
        #expect(EndText.notice([root, root, root, root, root])?.hasSuffix("\nand 2 more") == true)
    }
}
