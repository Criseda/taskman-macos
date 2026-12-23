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

    @Test("the name is the outermost app's, otherwise the label")
    func names() {
        #expect(item(["Label": "us.zoom.updater", "Program": Self.zoom])?.name == "zoom.us")
        #expect(item(["Label": "us.zoom.updater", "Program": Self.zoom])?.app == "/Applications/zoom.us.app")
        #expect(item(["Label": "com.me.tool", "Program": "/opt/homebrew/bin/tool"])?.name == "com.me.tool")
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
        #expect(items.map(\.name) == ["a", "b", "locked"])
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
        #expect(StartupItem.folders.map(\.scope) == [.user, .system, .system])
        for item in StartupItem.all() { #expect(!item.name.isEmpty && item.plist.hasSuffix(".plist")) }
    }

    @Test("search finds every column and the label; sorting keeps equal rows by name")
    func listing() {
        func make(_ label: String, _ program: String, _ status: StartupItem.Status, _ scope: StartupItem.Scope)
            -> StartupItem
        {
            StartupItem(plist: "/x/\(label).plist", label: label, program: program, status: status, scope: scope)
        }
        let items = [
            make("us.zoom.updater", Self.zoom, .onDemand, .system), make("com.b", "/opt/b", .atLogin, .user),
            make("com.a", "/opt/a", .atLogin, .user),
        ]
        let listing = StartupListing(publisher: { $0.program == Self.zoom ? "Zoom Communications, Inc." : nil })
        func rows(_ query: String = "", _ column: StartupColumn = .name, _ ascending: Bool = true) -> [String] {
            listing.rows(items, query: query, sort: column, ascending: ascending).map(\.label)
        }
        #expect(rows() == ["com.a", "com.b", "us.zoom.updater"])
        #expect(rows("", .name, false) == ["us.zoom.updater", "com.b", "com.a"])
        #expect(rows("", .status, true) == ["com.a", "com.b", "us.zoom.updater"])
        #expect(rows("", .status, false) == ["us.zoom.updater", "com.a", "com.b"])
        #expect(rows("communications") == ["us.zoom.updater"])
        #expect(rows("us.zoom.updater") == ["us.zoom.updater"])
        #expect(rows("at login") == ["com.a", "com.b"])
        #expect(rows(" /opt/A ") == ["com.a"])
        #expect(rows("nothing").isEmpty)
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
