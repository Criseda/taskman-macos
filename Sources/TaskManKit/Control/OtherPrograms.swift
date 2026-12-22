// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// Finds the programs a group holds besides the row's own helpers: a dev server started in Terminal, or `tmux`.
/// Someone ending the app may not expect them to end too, so TaskMan asks first and names them (SPEC 4.5).
///
/// The best sign is the controlling terminal. What the user starts in a terminal window has one, in Terminal and in
/// an editor's terminal alike; helpers, updaters and editor extensions have none. Paths alone cannot tell:
/// `GoogleUpdater` and a user's own tool both run from the home folder.
public enum OtherPrograms {
    /// The programs in `request` that are not the row's own, each without those it started itself, by pid.
    /// - hasTerminal: whether a process has a controlling terminal; nil when macOS does not say (other users'
    ///   processes).
    public static func find(
        in request: EndRequest, hasTerminal: (pid_t) -> Bool? = Self.hasControllingTerminal
    ) -> [EndTarget] {
        var parentOf: [pid_t: pid_t] = [:]
        for t in request.members { parentOf[t.pid] = t.ppid }
        /// Whether one of `pids` started `target`, directly or through other members.
        func descends(_ target: EndTarget, from pids: Set<pid_t>) -> Bool {
            var visited: Set<pid_t> = [target.pid]
            var parent = target.ppid
            while visited.insert(parent).inserted {
                if pids.contains(parent) { return true }
                guard let up = parentOf[parent] else { break }
                parent = up
            }
            return false
        }

        let programs = request.members.filter { member in
            !isOwn(
                member, of: request, startedByLeader: { descends(member, from: [request.leader.pid]) },
                hasTerminal: { hasTerminal(member.pid) })
        }
        // What a program started ends with it: naming the program is enough.
        let pids = Set(programs.map(\.pid))
        return programs.filter { !descends($0, from: pids) }.sorted { $0.pid < $1.pid }
    }

    /// True for the app's helpers, macOS's services and idle shells. When in doubt, false: a sheet too many costs
    /// a click, one too few can cost work.
    private static func isOwn(
        _ target: EndTarget, of request: EndRequest, startedByLeader: () -> Bool, hasTerminal: () -> Bool?
    ) -> Bool {
        // The shell itself holds no work; what runs in it is a member of its own.
        if sessionPrograms.contains(target.name) { return true }
        // No path: its executable was deleted or replaced, as an upgrade does to a running dev server's.
        guard let path = target.path else { return false }
        if let bundle = request.bundlePath, path.hasPrefix(bundle + "/") { return true }
        // Without an app: the workers of a daemon, such as postgres's. Two separate node servers share a path too,
        // but neither started the other.
        if path == request.leader.path && startedByLeader() { return true }
        if hasTerminal() == true { return false }
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
            || isSupportFile(path)
    }

    /// The shells in `/etc/shells`, common ones from Homebrew, and Terminal's `login`.
    private static let sessionPrograms: Set = [
        "login", "zsh", "bash", "sh", "dash", "csh", "tcsh", "ksh", "fish", "nu",
    ]

    /// True inside a home folder's `Library` (updaters and runtimes that apps install) or an editor's extensions
    /// (`~/.vscode/extensions`).
    private static func isSupportFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/", maxSplits: 5)
        guard parts.count > 4, parts[0] == "Users" else { return false }
        return parts[2] == "Library" || (parts[2].hasPrefix(".") && parts[3] == "extensions")
    }

    /// Whether `pid` has a controlling terminal. One system call: not for the main thread.
    public static func hasControllingTerminal(_ pid: pid_t) -> Bool? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.e_tdev != UInt32.max
    }
}
