// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A program as it is on disk now: a new version at the same path is another one.
public struct ProgramFile: Sendable, Hashable {
    public let path: String
    private let inode: UInt64
    private let changedSeconds: Int
    private let changedNanos: Int

    /// Nil when there is no such file, or the path is not a full one.
    public init?(_ path: String) {
        var info = stat()
        guard path.hasPrefix("/"), stat(path, &info) == 0 else { return nil }
        self.path = path
        inode = info.st_ino
        // When anything about it changed: an installer can keep the modification date.
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }
}

/// A program launchd starts, from its plist in one of the three folders apps install into (SPEC 4.4).
public struct StartupItem: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable {
        case atLogin = "At login"
        case keptRunning = "Kept running"
        case onDemand = "On demand"
    }

    /// The folder it is in, which says who it is installed for and who may turn it off.
    public enum Scope: String, Sendable {
        /// `~/Library/LaunchAgents`.
        case user
        /// `/Library/LaunchAgents`: runs as each user who logs in, and each turns it on or off for themselves.
        case everyone
        /// `/Library/LaunchDaemons`: runs as root, for the whole Mac.
        case system
    }

    /// Whether macOS starts it.
    public enum State: Sendable, Equatable {
        /// launchd has it. It can still be off in System Settings, if its app loaded it since the login.
        case on
        case off
        /// It is not turned off with `launchctl`, but launchd does not have it: usually it is off in System Settings, whose
        /// list no app may read, or was installed since the last login.
        case notLoaded
        /// An agent for the login window or another kind of session, which TaskMan cannot look into.
        case otherSession
        /// Its plist, or launchd's list, cannot be read.
        case unknown
    }

    /// What its processes have used since launchd first started it, those that have ended included.
    public struct Usage: Sendable, Equatable {
        public var cpuTimeNanos: UInt64
        public var diskBytes: UInt64

        public init(cpuTimeNanos: UInt64, diskBytes: UInt64) {
            self.cpuTimeNanos = cpuTimeNanos
            self.diskBytes = diskBytes
        }
    }

    /// The plist's path.
    public let plist: String
    public let label: String
    /// Nil when the plist may not be read.
    public let program: String?
    /// The program's file when the list was read; nil when it is missing.
    public let file: ProgramFile?
    public let status: Status?
    public let scope: Scope
    /// Bundle IDs of the app it belongs to, for programs outside one (`AssociatedBundleIdentifiers`).
    public let associatedApps: [String]
    /// The plist's own `Disabled`, which counts until someone turns the item on or off.
    public let isOffByDefault: Bool
    /// Whether it is for the session of a user who is logged in (`LimitLoadToSessionType`), as agents are unless they say
    /// otherwise.
    public let isForUserSession: Bool
    public internal(set) var state = State.unknown
    public internal(set) var isRunning = false
    /// Nil when it is not running, or its totals cannot be read.
    public internal(set) var usage: Usage?

    public var id: String { plist }

    /// The app the program is inside: the outermost one, as an updater deep inside an app belongs to that app.
    public var app: String? { program.flatMap(EndRequest.appBundle) }

    public init(
        plist: String, label: String, program: String?, status: Status?, scope: Scope,
        associatedApps: [String] = [], isOffByDefault: Bool = false, isForUserSession: Bool = true
    ) {
        self.plist = plist
        self.label = label
        self.program = program
        file = program.flatMap(ProgramFile.init)
        self.status = status
        self.scope = scope
        self.associatedApps = associatedApps
        self.isOffByDefault = isOffByDefault
        self.isForUserSession = isForUserSession
    }

    /// Nil for a plist that starts nothing: some updaters leave an empty one behind.
    init?(plist path: String, contents: [String: Any], scope: Scope) {
        guard let label = contents["Label"] as? String,
            let program = contents["Program"] as? String ?? (contents["ProgramArguments"] as? [String])?.first,
            !program.isEmpty
        else { return nil }
        let apps = contents["AssociatedBundleIdentifiers"]
        let session = contents["LimitLoadToSessionType"]
        let sessions = session as? [String] ?? (session as? String).map { [$0] } ?? ["Aqua"]
        self.init(
            plist: path, label: label, program: program, status: Self.status(contents), scope: scope,
            associatedApps: apps as? [String] ?? (apps as? String).map { [$0] } ?? [],
            isOffByDefault: contents["Disabled"] as? Bool == true,
            isForUserSession: scope == .system || sessions.contains("Aqua"))
    }

    /// `KeepAlive` counts first: it starts the program at login too, and again when it ends. It is true, or the conditions
    /// under which launchd does so. Older plists have `OnDemand` false instead (`man launchd.plist`).
    static func status(_ contents: [String: Any]) -> Status {
        let keepAlive = contents["KeepAlive"]
        if keepAlive == nil, contents["OnDemand"] as? Bool == false { return .keptRunning }
        if keepAlive as? Bool == true || (keepAlive as? [String: Any])?.isEmpty == false { return .keptRunning }
        return contents["RunAtLoad"] as? Bool == true ? .atLogin : .onDemand
    }

    /// Whether there is a file at `path` that TaskMan may not read.
    private static func isLocked(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, R_OK) != 0
    }

    /// The folders, and who their programs are installed for.
    public static var folders: [(path: String, scope: Scope)] {
        [
            ("\(NSHomeDirectory())/Library/LaunchAgents", .user),
            ("/Library/LaunchAgents", .everyone),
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
                    // It may still start something: only what it says is unknown. Not a link left behind, or a folder.
                    guard isLocked(path) else { return nil }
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
