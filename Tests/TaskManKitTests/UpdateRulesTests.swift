// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing

@testable import TaskManKit

@Suite("Updates")
struct UpdateRulesTests {
    @Test("Homebrew updates TaskMan when its folder for the cask exists; otherwise TaskMan does")
    func installer() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "taskman-\(UUID().uuidString)")
        #expect(UpdateInstaller(caskroom: folder.path) == .taskMan)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(UpdateInstaller(caskroom: folder.path) == .homebrew)

        let file = folder.appending(path: "file")
        try Data().write(to: file)
        #expect(UpdateInstaller(caskroom: file.path) == .taskMan)
    }

    @Test("the folder and the command are the ones SPEC 4.8 names")
    func homebrew() {
        #expect(UpdateInstaller.caskroom == "/opt/homebrew/Caskroom/taskman")
        #expect(UpdateInstaller.homebrewCommand == "brew upgrade --cask taskman")
    }

    @Test("at most one check a day, and a clock that was wrong does not stop them")
    func due() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        #expect(UpdateRules.isDue(last: nil, now: now))
        #expect(!UpdateRules.isDue(last: now, now: now))
        #expect(!UpdateRules.isDue(last: now - (day - 1), now: now))
        #expect(UpdateRules.isDue(last: now - day, now: now))
        #expect(UpdateRules.isDue(last: now + 60, now: now))
    }

    @Test("a failed check counts as the day's one only when a server answered it")
    func counts() {
        func sparkle(_ code: Int) -> NSError { NSError(domain: "SUSparkleErrorDomain", code: code) }
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let wrapped = NSError(domain: "SUSparkleErrorDomain", code: 2001, userInfo: [NSUnderlyingErrorKey: offline])
        #expect(!UpdateRules.counts(failure: offline))
        #expect(!UpdateRules.counts(failure: wrapped))
        #expect(UpdateRules.counts(failure: sparkle(2001)), "a server without a list")
        #expect(UpdateRules.counts(failure: sparkle(1000)), "a list with a bad signature")
        #expect(!UpdateRules.counts(failure: sparkle(1003)), "run from a disk image")
        #expect(!UpdateRules.counts(failure: sparkle(1005)), "translocated by macOS")
    }

    @Test("versions are compared number by number")
    func newer() {
        #expect(UpdateRules.isNewer("0.10.0", than: "0.9.1"))
        #expect(UpdateRules.isNewer("1.0.0", than: "0.10.0"))
        #expect(!UpdateRules.isNewer("0.2.0", than: "0.2.0"))
        #expect(!UpdateRules.isNewer("0.1.9", than: "0.2.0"))
    }
}
