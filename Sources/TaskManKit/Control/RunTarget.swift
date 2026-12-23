// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// What Run New Task opens for what was typed (SPEC 4.5): a path, or an app by its name.
public enum RunTarget: Sendable, Equatable {
    /// An app, file or folder that exists.
    case path(String)
    /// Nothing to open, and what to tell the user.
    case problem(String)

    /// Where apps are, the user's own first. `CoreServices` holds Finder.
    public static let appFolders = [
        "/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
        "/System/Cryptexes/App/System/Applications",
        "/System/Library/CoreServices", "/System/Library/CoreServices/Applications",
    ]

    /// Finds what `text` names; nil when it is empty. Text with a "/", or "~", is a path, a relative one from the home
    /// folder. Anything else is an app's name, whole ("Safari", in any case) or, if only one app fits, the start of one
    /// of its words ("chrome"); then a file or folder in the home folder. Reads folders: not for the main thread.
    public static func find(
        _ text: String, appFolders: [String] = Self.appFolders, home: String = NSHomeDirectory()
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
        if isName {
            let apps = apps(in: appFolders)
            let wanted = text.lowercased().hasSuffix(".app") ? String(text.dropLast(4)) : text
            if let app = apps.first(where: { $0.names.contains { same($0, wanted) } }) { return .path(app.path) }
            let matches = apps.filter { $0.names.contains { hasWord(in: $0, startingWith: wanted) } }
            if matches.count == 1 { return .path(matches[0].path) }
            if matches.count > 1 && !FileManager.default.fileExists(atPath: path) {
                return .problem("Several apps match “\(text)”: \(EndText.list(matches.map { $0.names[0] }, limit: 5)).")
            }
        }
        if FileManager.default.fileExists(atPath: path) { return .path(path) }
        return .problem(isName ? "There is no app, file or folder called “\(text)”." : "“\(text)” does not exist.")
    }

    /// The apps in `folders` and one level of folders below, such as Utilities: each with its file's name, and the name
    /// Finder shows when it is another (a translated one).
    private static func apps(in folders: [String]) -> [(names: [String], path: String)] {
        let files = FileManager.default
        func contents(_ folder: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        }
        var apps: [(names: [String], path: String)] = []
        var seen = Set<String>()
        func add(_ name: String, in folder: String) {
            let path = "\(folder)/\(name)"
            guard seen.insert(path).inserted else { return }
            var names = [String(name.dropLast(4))]
            var shown = files.displayName(atPath: path)
            if shown.hasSuffix(".app") { shown = String(shown.dropLast(4)) }
            if shown != names[0] { names.append(shown) }
            apps.append((names, path))
        }
        for folder in folders {
            let names = contents(folder)
            for name in names where name.hasSuffix(".app") { add(name, in: folder) }
            for name in names where !name.contains(".") {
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
