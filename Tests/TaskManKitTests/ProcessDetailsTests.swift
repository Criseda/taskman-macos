// SPDX-License-Identifier: GPL-3.0-only
import Darwin
import Foundation
import IOKit.pwr_mgt
import Testing

@testable import TaskManKit

@Suite("What the Details columns read")
struct ProcessDetailsTests {
    /// The kernel's reply: the count, the path with zeros up to a multiple of 8, then arguments and environment.
    static func reply(count: Int32, path: String = "/bin/tool", _ strings: [String]) -> [UInt8] {
        var bytes = withUnsafeBytes(of: count) { Array($0) }
        bytes += Array(path.utf8) + [UInt8](repeating: 0, count: 8 - path.utf8.count % 8)
        for string in strings { bytes += Array(string.utf8) + [0] }
        return bytes
    }

    static func parse(_ bytes: [UInt8]) -> String? { bytes.withUnsafeBytes(CommandLines.parse) }

    @Test("a command line stops at the last argument: the environment never shows")
    func commandLine() {
        #expect(Self.parse(Self.reply(count: 2, ["tool", "-v", "SECRET=1"])) == "tool -v")
        #expect(Self.parse(Self.reply(count: 1, path: "/a/tool", ["tool", "SECRET=1"])) == "tool")
        #expect(Self.parse(Self.reply(count: 3, ["tool", "", "a b", "SECRET=1"])) == "tool \"\" \"a b\"")
    }

    @Test("a program started with an empty name does not make the environment show")
    func emptyName() {
        for path in ["/bin/tool", "/a/tool", "/ab/tool"] {
            #expect(Self.parse(Self.reply(count: 2, path: path, ["", "-v", "SECRET=1"])) == "\"\" -v")
        }
    }

    @Test("a title a program writes over its arguments shows alone, without the environment behind it")
    func rewrittenArguments() {
        #expect(Self.parse(Self.reply(count: 3, ["My Backend", "", "", "SECRET=1"])) == "\"My Backend\"")
        #expect(Self.parse(Self.reply(count: 3, ["my server", "SECRET=1", "B=2", "C=3"])) == "\"my server\"")
        // The environment can have names with any character, after others.
        #expect(
            Self.parse(Self.reply(count: 3, ["my server", "SECRET=1", "BASH_FUNC_which%%=() {", "C=3"]))
                == "\"my server\"")
        // Options are not variables, so those of a program started under another name stay.
        #expect(Self.parse(Self.reply(count: 3, ["other", "--port=80", "-v", "SECRET=1"])) == "other --port=80 -v")
        // Arguments of that form stay when nothing was rewritten.
        #expect(Self.parse(Self.reply(count: 2, ["tool", "CC=clang", "SECRET=1"])) == "tool CC=clang")
        #expect(Self.parse(Self.reply(count: 2, path: "/bin/zsh", ["-zsh", "A=1", "SECRET=1"])) == "-zsh A=1")
    }

    @Test("replies that are cut off or empty give what they have, or nothing")
    func brokenReplies() {
        #expect(Self.parse([]) == nil)
        #expect(Self.parse([1, 0, 0, 0]) == nil)
        #expect(Self.parse(Self.reply(count: 0, ["SECRET=1"])) == nil)
        #expect(Self.parse(Self.reply(count: 1, [])) == nil)
        #expect(Self.parse(Array(Self.reply(count: 2, ["tool", "-verbose"]).dropLast(4))) == "tool -verb")
    }

    @Test("only assertions that stop sleep count, and for the process they are held for")
    func assertions() {
        func assertion(_ type: String, level: Int = 255, for pid: Int32? = nil) -> [String: Any] {
            var a: [String: Any] = [kIOPMAssertionTypeKey: type, kIOPMAssertionLevelKey: level]
            if let pid { a["AssertionOnBehalfOfPID"] = pid }
            return a
        }
        let pids = SleepPrevention.pids(in: [
            1: [assertion(kIOPMAssertPreventUserIdleSystemSleep)],
            2: [assertion(kIOPMAssertPreventUserIdleDisplaySleep), assertion("UserIsActive")],
            3: [assertion("UserIsActive")],
            4: [assertion("BackgroundTask")],
            5: [assertion(kIOPMAssertPreventUserIdleSystemSleep, level: 0)],
            // coreaudiod, for an app that plays sound.
            6: [assertion(kIOPMAssertPreventUserIdleSystemSleep, for: 60)],
        ])
        #expect(pids == [1, 2, 60])
    }

    @Test("a process that holds an assertion shows, until it lets go", .tags(.liveSystem))
    func liveAssertion() {
        var id = IOPMAssertionID(0)
        let made = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "TaskMan test" as CFString, &id)
        #expect(made == kIOReturnSuccess)
        #expect(SleepPrevention.pids().contains(getpid()))
        IOPMAssertionRelease(id)
        #expect(!SleepPrevention.pids().contains(getpid()))
    }

    @Test("a process that is not an app is never not responding")
    func responsiveness() {
        #expect(AppResponsiveness().notResponding(among: [getpid(), 1]).isEmpty)
    }

    @Test("the inspector reads everything about one process, whatever the columns read", .tags(.liveSystem))
    func inspect() throws {
        let sampler = ProcessSampler()
        let own = try #require(sampler.sample(details: []).first { $0.pid == getpid() })
        #expect(own.commandLine == nil)
        let read = try #require(sampler.inspect(own, isApp: false))
        #expect(read.state == .running)
        #expect(read.commandLine?.isEmpty == false)
        #expect((read.usage?.threadCount ?? 0) > 0)
        #expect(read.isTranslated != nil)
        #expect(read.preventsSleep != nil)
    }

    @Test("a command line that is only the path has no arguments, also when the path has a space")
    func arguments() {
        func sample(_ path: String, _ line: String?) -> ProcessSample {
            var p = ProcessSample(pid: 1, ppid: 0, uid: 0, name: "a", path: path, usage: nil)
            p.commandLine = line
            return p
        }
        #expect(!sample("/bin/tool", "/bin/tool").hasArguments)
        #expect(sample("/bin/tool", "/bin/tool -v").hasArguments)
        #expect(!sample("/A B/tool", "\"/A B/tool\"").hasArguments)
        #expect(sample("/A B/tool", "\"/A B/tool\" -v").hasArguments)
        #expect(!sample("/bin/tool", nil).hasArguments)
    }

    @Test("the inspector says nothing about a process that has exited", .tags(.liveSystem))
    func inspectExited() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let sampler = ProcessSampler()
        let sample = sampler.sample(details: []).first { $0.pid == child.processIdentifier }
        child.terminate()
        child.waitUntilExit()
        #expect(sampler.inspect(try #require(sample), isApp: false) == nil)
    }
}
