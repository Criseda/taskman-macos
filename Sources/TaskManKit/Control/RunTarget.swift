// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What Run New Task opens for what was typed (SPEC 4.5): a path, or an app by its name.
public enum RunTarget: Sendable, Equatable {
    /// An app, file or folder that exists.
    case path(String)
    /// Nothing to open, and what to tell the user.
    case problem(String)

    /// Where apps are, the user's own first.
    public static let appFolders = [
        "/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
        "/System/Cryptexes/App/System/Applications", "/System/Library/CoreServices/Applications",
    ]
    /// Where Finder is, among many helpers no one means to open: its apps are found by their whole name only.
    public static let systemFolder = "/System/Library/CoreServices"

    /// Finds what `text` names; nil when it is empty. Text with a "/", or "~", is a path, a relative one from the home
    /// folder. Anything else is an app's whole name ("Safari", in any case), then a file or folder in the home folder
    /// ("Desktop"), then the start of a word in an app's name, if only one app fits ("chrome"). Reads folders: not for
    /// the main thread.
    public static func find(
        _ text: String, appFolders: [String] = Self.appFolders, systemFolder: String = Self.systemFolder,
        home: String = NSHomeDirectory()
    ) -> RunTarget? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Finder's Copy as Pathname quotes a path with spaces.
        for quote in ["\"", "'"] where text.count > 1 && text.hasPrefix(quote) && text.hasSuffix(quote) {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return nil }

        var path = text
        if text == "~" || text.hasPrefix("~/") {
            path = home + text.dropFirst()
        } else if !text.hasPrefix("/") {
            path = home + "/" + text
        }
        let isName = !text.contains("/") && text != "~"
        var matches: [(names: [String], path: String)] = []
        if isName {
            let apps = apps(in: appFolders, deep: true)
            let wanted = text.lowercased().hasSuffix(".app") ? String(text.dropLast(4)) : text
            for app in apps + Self.apps(in: [systemFolder], deep: false)
            where app.names.contains(where: { same($0, wanted) }) {
                return .path(app.path)
            }
            matches = apps.filter { $0.names.contains { hasWord(in: $0, startingWith: wanted) } }
        }
        if FileManager.default.fileExists(atPath: path) { return .path(path) }
        if matches.count == 1 { return .path(matches[0].path) }
        if matches.count > 1 {
            return .problem("Several apps match “\(text)”: \(EndText.list(matches.map { $0.names[0] }, limit: 5)).")
        }
        return .problem(isName ? "There is no app, file or folder called “\(text)”." : "“\(text)” does not exist.")
    }

    /// The apps in `folders` and, if `deep`, one level of folders below, such as Utilities: each with its file's name, and
    /// the name Finder shows when it is another (a translated one). Of several with one file name, the first: Safari is
    /// in two folders, one a link to the other.
    private static func apps(in folders: [String], deep: Bool) -> [(names: [String], path: String)] {
        let files = FileManager.default
        func contents(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        var apps: [(names: [String], path: String)] = []
        var seen = Set<String>()
        func add(_ name: String, in folder: String) {
            guard seen.insert(name.lowercased()).inserted else { return }
            let path = "\(folder)/\(name)"
            var names = [String(name.dropLast(4))]
            var shown = files.displayName(atPath: path)
            if shown.hasSuffix(".app") { shown = String(shown.dropLast(4)) }
            if shown != names[0] { names.append(shown) }
            apps.append((names, path))
        }
        for folder in folders {
            let names = contents(folder)
            for name in names where name.hasSuffix(".app") { add(name, in: folder) }
            // Also "Python 3.13" and "Chrome Apps.localized". What is a file has no contents.
            for name in names where deep && !name.hasSuffix(".app") {
                for inner in contents("\(folder)/\(name)") where inner.hasSuffix(".app") {
                    add(inner, in: "\(folder)/\(name)")
                }
            }
        }
        return apps
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    private static func hasWord(in name: String, startingWith text: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var rest = name[...]
        while let found = rest.range(of: text, options: options) {
            if found.lowerBound == name.startIndex || name[name.index(before: found.lowerBound)] == " " { return true }
            rest = rest[name.index(after: found.lowerBound)...]
        }
        return false
    }
}
