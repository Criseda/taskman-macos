// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The macOS programs launchd starts again whenever they end, such as Finder and the Dock: their rows offer Restart in
/// place of End task, as Windows does for Explorer (SPEC 4.5). Read from macOS's own launchd plists, never a list of names.
public enum RestartedAgents {
    public static let folder = "/System/Library/LaunchAgents"

    /// The executables of the user's agents in `folder` that launchd restarts. Reads about 500 small files: not for
    /// the main thread.
    public static func programs(in folder: String = Self.folder) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        var programs = Set<String>()
        for name in names where name.hasSuffix(".plist") {
            autoreleasepool {
                guard let data = FileManager.default.contents(atPath: "\(folder)/\(name)"),
                    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                    let program = program(restartedBy: plist)
                else { return }
                programs.insert(program)
            }
        }
        return programs
    }

    /// The job's executable if launchd starts it again after a SIGTERM. That is `KeepAlive` set to true, or with
    /// `SuccessfulExit` false: a process ended by a signal did not exit successfully. The other conditions (a crash,
    /// a file that exists) do not cover it.
    static func program(restartedBy plist: [String: Any]) -> String? {
        let keepAlive = plist["KeepAlive"]
        guard keepAlive as? Bool == true || (keepAlive as? [String: Any])?["SuccessfulExit"] as? Bool == false else {
            return nil
        }
        // Jobs of the login window's own session do not run in the user's.
        if let session = plist["LimitLoadToSessionType"] {
            let sessions = session as? [String] ?? [session as? String ?? ""]
            guard sessions.contains("Aqua") || sessions.contains("Background") else { return nil }
        }
        return plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
    }
}
