// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import Testing

@testable import TaskManKit

@Suite("End Process Tree")
struct EndTreeTests {
    private static func process(_ pid: pid_t, _ ppid: pid_t, path: String? = nil) -> ProcessSample {
        var p = TaskEnderRuleTests.process(pid)
        p.ppid = ppid
        if let path { p.path = path }
        return p
    }

    /// 5 started 6 and 7, 6 started 8, 8 started 9. 20 is another program.
    private static let processes = [
        process(1, 0), process(9, 8), process(8, 6), process(5, 1), process(6, 5), process(7, 5), process(20, 1),
    ]

    @Test("covers the process and all its descendants, parents first, and nothing else")
    func descendants() throws {
        let request = try #require(EndRequest.trees(of: [5], processes: Self.processes).first)
        #expect(request.leader.pid == 5)
        #expect(request.members.map(\.pid) == [6, 7, 8, 9])
        #expect(request.members.map(\.startTime) == [1_006, 1_007, 1_008, 1_009])
        #expect(EndRequest.trees(of: [20], processes: Self.processes).first?.members.isEmpty == true)
        #expect(EndRequest.trees(of: [99], processes: Self.processes).isEmpty)
    }

    @Test("a selected process inside another selected one's tree ends with that tree, once")
    func nested() {
        let requests = EndRequest.withoutOverlap(EndRequest.trees(of: [8, 5, 20], processes: Self.processes))
        #expect(requests.map(\.leader.pid) == [5, 20])
        #expect(requests[0].members.map(\.pid) == [6, 7, 8, 9])
    }

    @Test("TaskMan is never ended as part of a tree; parents that lead round in a circle end the search")
    func leftOut() {
        #expect(EndRequest.trees(of: [5], processes: Self.processes, ownPID: 7).first?.members.map(\.pid) == [6, 8, 9])
        let circle = [Self.process(5, 6), Self.process(6, 5)]
        #expect(EndRequest.trees(of: [5], processes: circle).first?.members.map(\.pid) == [6])
    }

    @Test("an app that does not quit keeps what it started; anything else ends together")
    func appFirst() async throws {
        let app = Self.process(5, 1, path: "/Applications/A.app/Contents/MacOS/A")
        let system = FakeSystem([app, Self.process(6, 5)], apps: [5: false])
        let trees = EndRequest.trees(of: [5], processes: [app, Self.process(6, 5)])
        let result = try #require(await system.ender().end(trees, mode: .end).first)
        #expect(system.log == ["quit 5"])
        #expect(result.leader == .stillRunning)

        let plain = FakeSystem(Self.processes)
        _ = await plain.ender().end(EndRequest.trees(of: [5], processes: Self.processes), mode: .end)
        #expect(plain.log == ["TERM 5", "TERM 6", "TERM 7", "TERM 8", "TERM 9"])
    }

    @Test("a real tree: what a shell started ends, also when the shell itself ignores the signal")
    func realTree() async throws {
        // Bounded, as in `ignoresTerm`. The child starts before the trap, which it would inherit.
        let script =
            "/bin/bash -c '/bin/sleep 30 & wait' & trap '' TERM; for i in {1..600}; do /bin/sleep 0.05; done"
        let shell = try spawn("/bin/bash", ["-c", script])
        defer { kill(shell.processIdentifier, SIGKILL) }
        try await Task.sleep(for: .milliseconds(300))
        let request = try #require(
            EndRequest.trees(of: [shell.processIdentifier], processes: ProcessSampler().sample()).first)
        #expect(request.members.contains { $0.ppid != shell.processIdentifier })  // the sleep under the inner shell
        let result = try #require(
            await TaskEnderLiveTests.ender(timeout: .milliseconds(500)).end([request], mode: .end).first)
        #expect(result.leader == .stillRunning)
        #expect(result.members.allSatisfy { $0 == .ended || $0 == .alreadyExited })
    }

    @Test("the sheet names everything that ends")
    func question() {
        func text(_ pids: [pid_t]) -> (title: String, detail: String) {
            EndText.question(
                mode: .end, requests: EndRequest.trees(of: pids, processes: Self.processes), otherPrograms: [])
        }
        #expect(text([5]).title == "End “p5” and the 4 processes it started?")
        #expect(text([5]).detail == "This also ends p6, p7, p8 and p9.")
        #expect(text([8]).title == "End “p8” and the process it started?")
        #expect(text([20]).title == "End “p20”?")
        #expect(text([5, 20]).title == "End 2 process trees?")
        #expect(text([5, 20]).detail == "p5 and p20.\nThis also ends p6, p7, p8 and p9.")
    }
}

@Suite("Restart")
struct RestartTests {
    @Test("launchd restarts a job after SIGTERM when it is kept alive, or unless it exits successfully")
    func plists() {
        func restarts(_ keepAlive: Any?, _ more: [String: Any] = [:]) -> Bool {
            var plist: [String: Any] = ["ProgramArguments": ["/a", "-x"]]
            plist["KeepAlive"] = keepAlive
            return RestartedAgents.program(restartedBy: plist.merging(more) { $1 }) == "/a"
        }
        #expect(restarts(true))
        #expect(restarts(["SuccessfulExit": false, "AfterInitialDemand": true] as [String: Any]))
        #expect(!restarts(nil))
        #expect(!restarts(false))
        #expect(!restarts(["SuccessfulExit": true]))
        #expect(!restarts(["Crashed": true]))
        #expect(!restarts(["PathState": ["/tmp/x": true]]))
        #expect(!restarts(true, ["LimitLoadToSessionType": "LoginWindow"]))
        #expect(restarts(true, ["LimitLoadToSessionType": ["Aqua", "LoginWindow"]]))
        #expect(RestartedAgents.program(restartedBy: ["KeepAlive": true, "Program": "/b"]) == "/b")
    }

    @Test("this Mac's Finder, Dock and Control Center are restarted; an on-demand agent and a missing folder are not")
    func thisMac() {
        let programs = RestartedAgents.programs()
        for name in ["Finder", "Dock", "ControlCenter"] {
            #expect(programs.contains("/System/Library/CoreServices/\(name).app/Contents/MacOS/\(name)"), "\(name)")
        }
        #expect(!programs.contains("/usr/sbin/cfprefsd"))
        #expect(!programs.contains { $0.contains("loginwindow") })
        #expect(RestartedAgents.programs(in: "/nonexistent").isEmpty)
    }

    @Test("Restart covers only the process itself, started by launchd and owned by the user")
    func rows() throws {
        let processes = [5, 6].map { TaskEnderRuleTests.process($0) }
        let me = GroupingTests.me
        let group = try TaskEnderRuleTests.group(processes)
        let restart = group.restarting(ifIn: ["/opt/a/p5"], currentUID: me)
        #expect(restart.restarts)
        #expect(restart.members.isEmpty)
        #expect(group.restarting(ifIn: ["/opt/a/p6"], currentUID: me) == group)
        #expect(group.restarting(ifIn: ["/opt/a/p5"], currentUID: me + 1) == group)
        var child = processes[0]
        child.ppid = 20
        #expect(!EndRequest(process: child).restarting(ifIn: ["/opt/a/p5"], currentUID: me).restarts)
        // End Process Tree ends the tree, whatever launchd does next.
        let tree = try #require(EndRequest.trees(of: [5], processes: processes).first)
        #expect(!tree.restarting(ifIn: ["/opt/a/p5"], currentUID: me).restarts)
    }

    @Test("Restart sends a signal, never a quit request, and reports one that does not come back")
    func signals() async throws {
        let processes = [5].map { TaskEnderRuleTests.process($0) }
        let request = EndRequest(process: processes[0]).restarting(ifIn: ["/opt/a/p5"], currentUID: GroupingTests.me)
        for (restarts, outcome) in [(true, EndOutcome.ended), (false, .notRestarted)] {
            let system = FakeSystem(processes, apps: [5: true], restarts: restarts)
            let result = try #require(await system.ender().end([request], mode: .end).first)
            #expect(system.log == ["TERM 5"])
            #expect(result.leader == outcome)
        }
    }

    @Test(
        "Restart kills a process that ignores the signal; beside a forced row it is killed at once, without its group")
    func stubborn() async throws {
        let processes = [5, 6, 7].map { TaskEnderRuleTests.process($0) }
        let me = GroupingTests.me
        let restart = try TaskEnderRuleTests.group([processes[0], processes[1]]).restarting(
            ifIn: ["/opt/a/p5"], currentUID: me)
        let system = FakeSystem(processes, apps: [5: true], stubborn: [5])
        let result = try #require(await system.ender().end([restart], mode: .end).first)
        #expect(system.log == ["TERM 5", "KILL 5"])
        #expect(result.leader == .ended)

        let forced = FakeSystem(processes, apps: [5: true])
        _ = await forced.ender().end([restart, EndRequest(process: processes[2])], mode: .force)
        #expect(Set(forced.log) == ["KILL 5", "KILL 7"])
    }

    @Test("finds whether a program runs, by its path")
    func runs() throws {
        let child = try spawn("/bin/sleep", ["20"])
        defer { child.terminate() }
        #expect(ProcessControl.system.runs("/bin/sleep", getuid()))
        #expect(!ProcessControl.system.runs("/bin/slee", getuid()))
        #expect(!ProcessControl.system.runs("/sbin/launchd", getuid()))
    }

    @Test("the sheet says Restart; beside other rows it says what starts again")
    func question() {
        let finder = EndRequest(process: TaskEnderRuleTests.process(5)).restarting(
            ifIn: ["/opt/a/p5"], currentUID: GroupingTests.me)
        let other = EndRequest(process: TaskEnderRuleTests.process(6))
        let alone = EndText.question(mode: .end, requests: [finder], otherPrograms: [])
        #expect(alone.title == "Restart “p5”?")
        #expect(alone.detail.isEmpty)
        let both = EndText.question(mode: .end, requests: [finder, other], otherPrograms: [])
        #expect(both.title == "End 2 tasks?")
        #expect(both.detail == "p5 and p6.\nmacOS starts p5 again.")
        let forced = EndText.question(mode: .force, requests: [finder, other], otherPrograms: [])
        #expect(forced.title == "Force end 2 tasks?")
        #expect(forced.detail == "p5 and p6.\nmacOS starts p5 again.\nUnsaved work will be lost.")
    }
}

@Suite("Run New Task")
struct RunTargetTests {
    /// Two app folders and a home folder with a file.
    private func withFolders(_ body: (_ apps: [String], _ home: String) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "taskman-run-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        for folder in [
            "A/Notes.app", "A/Google Chrome.app", "A/Microsoft Word.app", "A/Microsoft Excel.app",
            "A/Utilities/Terminal.app", "B/Notes.app", "home/Documents/My Files",
        ] {
            try FileManager.default.createDirectory(atPath: "\(root)/\(folder)", withIntermediateDirectories: true)
        }
        try Data().write(to: URL(fileURLWithPath: "\(root)/home/todo.txt"))
        try body(["\(root)/A", "\(root)/B", "\(root)/missing"], "\(root)/home")
    }

    @Test("an app by its name, in any case, with .app or in Utilities; the first folder wins")
    func names() throws {
        try withFolders { apps, home in
            func find(_ text: String) -> RunTarget? { RunTarget.find(text, appFolders: apps, home: home) }
            #expect(find("notes") == .path("\(apps[0])/Notes.app"))
            #expect(find(" Notes.app ") == .path("\(apps[0])/Notes.app"))
            #expect(find("terminal") == .path("\(apps[0])/Utilities/Terminal.app"))
            #expect(find("chrome") == .path("\(apps[0])/Google Chrome.app"))
            #expect(find("  ") == nil)
        }
    }

    @Test("a name that fits several apps, or none, opens nothing and says so")
    func problems() throws {
        try withFolders { apps, home in
            func find(_ text: String) -> RunTarget? { RunTarget.find(text, appFolders: apps, home: home) }
            #expect(
                find("microsoft") == .problem("Several apps match “microsoft”: Microsoft Excel and Microsoft Word."))
            #expect(find("hrome") == .problem("There is no app, file or folder called “hrome”."))
            #expect(find("/no/such/file") == .problem("“/no/such/file” does not exist."))
        }
    }

    @Test("a path: whole, from the home folder, or in quotes")
    func paths() throws {
        try withFolders { apps, home in
            func find(_ text: String) -> RunTarget? { RunTarget.find(text, appFolders: apps, home: home) }
            #expect(find("~") == .path(home))
            #expect(find("~/todo.txt") == .path("\(home)/todo.txt"))
            #expect(find("todo.txt") == .path("\(home)/todo.txt"))
            #expect(find("Documents/My Files") == .path("\(home)/Documents/My Files"))
            #expect(find("\"\(home)/Documents/My Files\"") == .path("\(home)/Documents/My Files"))
        }
    }

    @Test("this Mac's Finder, Safari and Activity Monitor are found")
    func thisMac() {
        #expect(RunTarget.find("finder") == .path("/System/Library/CoreServices/Finder.app"))
        #expect(RunTarget.find("activity monitor") == .path("/System/Applications/Utilities/Activity Monitor.app"))
        guard case .path(let safari)? = RunTarget.find("safari") else { return #expect(Bool(false), "no Safari") }
        #expect(safari.hasSuffix("/Safari.app"))
    }
}
