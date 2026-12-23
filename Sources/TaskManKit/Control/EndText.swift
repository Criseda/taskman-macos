// SPDX-License-Identifier: GPL-3.0-only
import Darwin

/// The words of the sheet that asks before ending, and of the notice afterwards (SPEC 4.5).
public enum EndText {
    /// The sheet for `requests`, naming every row and the other programs that end with them.
    public static func question(
        mode: EndMode, requests: [EndRequest], otherPrograms: [EndTarget]
    ) -> (title: String, detail: String) {
        if requests.contains(where: \.isTree) { return treeQuestion(requests) }
        let restarted = requests.filter(\.restarts)
        let verb = restarted.count == requests.count ? "Restart" : mode == .force ? "Force end" : "End"
        let count = otherPrograms.count
        let more = count == 0 ? "" : count == 1 ? " and 1 other program" : " and \(count) other programs"
        let title =
            requests.count == 1
            ? "\(verb) “\(requests[0].name)”\(more)?" : "\(verb) \(requests.count) tasks\(more)?"

        var lines: [String] = []
        if requests.count > 1 { lines.append("\(list(requests.map(\.name))).") }
        if count > 0 { lines.append("This also ends \(list(otherPrograms.map(\.name))).") }
        if !restarted.isEmpty && restarted.count < requests.count {
            lines.append("macOS starts \(list(restarted.map(\.name))) again.")
        }
        if requests.contains(where: \.endsSession) {
            lines.append(sessionWarning)
        } else if mode == .force {
            lines.append("Unsaved work will be lost.")
        }
        return (title, lines.joined(separator: "\n"))
    }

    private static let sessionWarning = "This can log you out. Unsaved work in every app would be lost."

    /// The sheet for End Process Tree: it names everything that ends.
    private static func treeQuestion(_ requests: [EndRequest]) -> (title: String, detail: String) {
        let members = requests.flatMap(\.members)
        let started =
            members.isEmpty
            ? "" : members.count == 1 ? " and the process it started" : " and the \(members.count) processes it started"
        let title =
            requests.count == 1 ? "End “\(requests[0].name)”\(started)?" : "End \(requests.count) process trees?"
        var lines: [String] = []
        if requests.count > 1 { lines.append("\(list(requests.map(\.name))).") }
        let restarted = requests.filter(\.restarts)
        if !restarted.isEmpty { lines.append("macOS starts \(list(restarted.map(\.name))) again.") }
        if !members.isEmpty { lines.append("This also ends \(list(members.map(\.name))).") }
        if requests.contains(where: \.endsSession) { lines.append(sessionWarning) }
        return (title, lines.joined(separator: "\n"))
    }

    /// What went wrong, one line per row; nil when everything ended.
    public static func notice(
        _ results: [EndResult], userName: (uid_t) -> String = UserNames.shared.name
    ) -> String? {
        let problems = results.compactMap { result -> String? in
            guard let (target, outcome) = result.problem, let message = outcome.message(userName: userName) else {
                return nil
            }
            // Terminal asks before it closes a window with something running, others about unsaved work.
            let isApp = result.request.isTree ? target.isApp : result.request.isApp
            let hint = isApp && outcome == .stillRunning ? ". It may be asking you something first" : ""
            // The leader goes by its row's name; a member by its own, with the row's.
            let name =
                target.pid == result.request.leader.pid
                ? "“\(result.request.name)”" : "“\(target.name)” in “\(result.request.name)”"
            return "\(name): \(message)\(hint)"
        }
        guard !problems.isEmpty else { return nil }
        let shown = problems.prefix(3)
        let rest = problems.count - shown.count
        return (shown + (rest > 0 ? ["and \(rest) more"] : [])).joined(separator: "\n")
    }

    /// "node, tmux and vim"; a name that repeats is counted, "zsh (2)", and a long list is cut short.
    static func list(_ names: [String], limit: Int = 10) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for name in names {
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
        }
        var items = order.map { counts[$0]! > 1 ? "\($0) (\(counts[$0]!))" : $0 }
        if items.count > limit { items = items.prefix(limit) + ["\(items.count - limit) more"] }
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}
