// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A program launchd starts, from its plist in one of the three folders apps install into (SPEC 4.4).
public struct StartupItem: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable {
        case atLogin = "At login"
        case keptRunning = "Kept running"
        case onDemand = "On demand"
    }

    /// Who it is installed for.
    public enum Scope: String, Sendable {
        case user = "User"
        case system = "System"
    }

    /// The plist's path.
    public let plist: String
    public let label: String
    /// Nil when the plist may not be read.
    public let program: String?
    public let status: Status?
    public let scope: Scope

    public var id: String { plist }

    /// The app the program is inside: the outermost one, as an updater deep inside an app belongs to that app.
    public var app: String? { program.flatMap(EndRequest.appBundle) }

    /// The app's name as Finder shows it, otherwise the plist's label.
    public var name: String {
        app.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? label
    }

    public init(plist: String, label: String, program: String?, status: Status?, scope: Scope) {
        self.plist = plist
        self.label = label
        self.program = program
        self.status = status
        self.scope = scope
    }

    /// Nil for a plist that starts nothing: some updaters leave an empty one behind.
    init?(plist path: String, contents: [String: Any], scope: Scope) {
        guard let label = contents["Label"] as? String,
            let program = contents["Program"] as? String ?? (contents["ProgramArguments"] as? [String])?.first,
            !program.isEmpty
        else { return nil }
        self.init(plist: path, label: label, program: program, status: Self.status(contents), scope: scope)
    }

    /// `KeepAlive` counts first: it starts the program at login too, and again when it ends. It is true, or the conditions
    /// under which launchd does so.
    static func status(_ contents: [String: Any]) -> Status {
        let keepAlive = contents["KeepAlive"]
        if keepAlive as? Bool == true || (keepAlive as? [String: Any])?.isEmpty == false { return .keptRunning }
        return contents["RunAtLoad"] as? Bool == true ? .atLogin : .onDemand
    }

    /// The folders, and who their programs are installed for.
    public static var folders: [(path: String, scope: Scope)] {
        [
            ("\(NSHomeDirectory())/Library/LaunchAgents", .user),
            ("/Library/LaunchAgents", .system),
            ("/Library/LaunchDaemons", .system),
        ]
    }

    /// Reads the folders. Not for the main thread.
    public static func all(in folders: [(path: String, scope: Scope)] = Self.folders) -> [StartupItem] {
        folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().compactMap { name in
                guard name.hasSuffix(".plist") else { return nil }
                let path = "\(folder.path)/\(name)"
                guard let data = FileManager.default.contents(atPath: path) else {
                    // It may still start something: only what it says is unknown.
                    return StartupItem(
                        plist: path, label: (name as NSString).deletingPathExtension, program: nil, status: nil,
                        scope: folder.scope)
                }
                let contents = try? PropertyListSerialization.propertyList(from: data, format: nil)
                return (contents as? [String: Any]).flatMap {
                    StartupItem(plist: path, contents: $0, scope: folder.scope)
                }
            }
        }
    }
}

/// The Startup apps page's columns, in the order shown.
public enum StartupColumn: String, CaseIterable, Sendable {
    case name, publisher, status, scope, program

    public var title: String {
        switch self {
        case .name: "Name"
        case .publisher: "Publisher"
        case .status: "Status"
        case .scope: "Scope"
        case .program: "Program"
        }
    }
}

/// The page's rows: what the search finds, sorted.
public struct StartupListing {
    /// The developer of a program; nil when unsigned, or not known yet.
    private let publisher: (String) -> String?

    public init(publisher: @escaping (String) -> String?) { self.publisher = publisher }

    public func text(_ column: StartupColumn, of item: StartupItem) -> String {
        switch column {
        case .name: item.name
        case .publisher: item.program.flatMap(publisher) ?? ""
        case .status: item.status?.rawValue ?? "—"
        case .scope: item.scope.rawValue
        case .program: item.program ?? "—"
        }
    }

    public func rows(
        _ items: [StartupItem], query: String, sort column: StartupColumn, ascending: Bool
    ) -> [StartupItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return items.filter { item in
            query.isEmpty || item.label.localizedStandardContains(query)
                || StartupColumn.allCases.contains { text($0, of: item).localizedStandardContains(query) }
        }
        .sorted { a, b in
            let order = text(column, of: a).localizedStandardCompare(text(column, of: b))
            if order != .orderedSame { return (order == .orderedAscending) == ascending }
            // The same way round whichever way the column is sorted, so equal rows keep their places.
            let names = a.name.localizedStandardCompare(b.name)
            return names == .orderedSame ? a.plist < b.plist : names == .orderedAscending
        }
    }
}

/// The developer a code signature names (SPEC 4.4).
public enum Publisher {
    /// - apple: the signature is Apple's own.
    /// - certificate: the name of the certificate it was made with, such as "Developer ID Application: Zoom
    ///   Communications, Inc. (BJ4HAAB9B3)": the kind, the developer and the team.
    public static func name(apple: Bool, certificate: String?) -> String? {
        if apple { return "Apple" }
        guard let certificate, let kind = certificate.range(of: ": ") else { return nil }
        var name = String(certificate[kind.upperBound...])
        // Only the team at the end: a developer's own name can have brackets too.
        if name.hasSuffix(")"), let team = name.range(of: " (", options: .backwards) {
            name = String(name[..<team.lowerBound])
        }
        return name.isEmpty ? nil : name
    }
}
