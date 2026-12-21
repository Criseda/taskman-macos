// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import TaskManKit

/// The running apps the Apps tab lists: those with a Dock icon (`.regular`), as the app target reads them.
func regularApps() -> [RunningApp] {
    NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map {
        RunningApp(
            pid: $0.processIdentifier, name: $0.localizedName ?? "?", bundleID: $0.bundleIdentifier,
            bundlePath: $0.bundleURL?.path)
    }
}

/// `taskman-bench groups [app-name]...`: the live grouping, with every member and the step that placed it for
/// the named apps, and what one grouping pass costs.
func printGroups(names: [String]) {
    let processes = ProcessSampler().sample()
    let apps = regularApps()
    let clock = ContinuousClock()
    var grouping = Grouping(processes: processes, apps: apps)
    var times: [Duration] = []
    for _ in 0..<50 {
        let start = clock.now
        grouping = Grouping(processes: processes, apps: apps)
        times.append(clock.now - start)
    }
    times.sort()
    let names = Set(names)
    let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
    print("\(processes.count) processes, \(apps.count) apps; grouping p50 \(ms(times[25])), max \(ms(times[49]))")
    for section in GroupSection.allCases {
        let groups = grouping.groups(in: section)
        let processCount = groups.reduce(0) { $0 + $1.members.count }
        print("\(section.rawValue): \(groups.count) groups, \(processCount) processes")
        for g in groups where names.contains(g.name) || (names.isEmpty && section == .apps) {
            print("  \(g.name) (pid \(g.leader)): \(g.members.count) processes")
            guard names.contains(g.name) else { continue }
            if let request = EndRequest(group: g, processes: processes) {
                let others = OtherPrograms.find(in: request).map { "\($0.name) (\($0.pid))" }
                print("    End task asks about: \(others.isEmpty ? "nothing" : others.joined(separator: ", "))")
            }
            for pid in g.members {
                let p = byPID[pid]!
                let reason = grouping.reasons[pid]!.rawValue
                print(
                    "    \(pid)  \(reason.padding(toLength: 11, withPad: " ", startingAt: 0)) uid \(p.uid)  \(p.name)")
            }
        }
    }
}

/// One process as a fixture records it (Tests/TaskManKitTests/Fixtures).
struct FixtureProcess: Codable {
    var pid: pid_t
    var ppid: pid_t
    var uid: uid_t
    var name: String
    var path: String?
    var coalition: UInt64?
    var responsible: pid_t?
    /// Whether it has a controlling terminal (`OtherPrograms`); absent for other users' processes.
    var terminal: Bool?
}

struct Fixture: Codable {
    var description: String
    var recorded: String
    var apps: [RunningApp]
    var processes: [FixtureProcess]
    /// App name → the pids of its group, as reviewed when the fixture was recorded.
    var expected: [String: [pid_t]]
}

/// `taskman-bench fixture <app-name>...`: prints a grouping fixture for the named apps on stdout.
///
/// It holds the named apps and Finder, every process any grouping step relates to them, and a few macOS
/// daemons as processes that belong to no app. `expected` is today's grouping of those apps: review it before
/// committing the fixture. Home-folder paths are rewritten to /Users/user.
func printFixture(names: [String]) throws {
    let processes = ProcessSampler().sample()
    let allApps = regularApps()
    let chosen = allApps.filter { names.contains($0.name) || $0.bundleID == "com.apple.finder" }
    let missing = Set(names).subtracting(chosen.map(\.name))
    guard missing.isEmpty else {
        FileHandle.standardError.write("not running: \(missing.sorted().joined(separator: ", "))\n".data(using: .utf8)!)
        exit(1)
    }
    let grouping = Grouping(processes: processes, apps: allApps)
    let groupOf = Dictionary(
        grouping.groups.flatMap { g in g.members.map { ($0, g) } }, uniquingKeysWith: { a, _ in a })

    var keep = Set<pid_t>()
    for app in chosen {
        let coalition = processes.first { $0.pid == app.pid }?.coalitionID
        for p in processes
        where p.pid == app.pid || p.responsiblePID == app.pid || (coalition != nil && p.coalitionID == coalition)
            || (app.bundlePath.map { p.path?.hasPrefix($0 + "/") == true } ?? false)
            || groupOf[p.pid]?.leader == app.pid
        {
            keep.insert(p.pid)
        }
    }
    let daemons: Set = ["kernel_task", "launchd", "WindowServer", "logd", "mds_stores", "coreaudiod", "cfprefsd"]
    for p in processes where daemons.contains(p.name) { keep.insert(p.pid) }

    let home = NSHomeDirectory()
    func anonymized(_ path: String?) -> String? {
        guard let path, path.hasPrefix(home + "/") else { return path }
        return "/Users/user" + path.dropFirst(home.count)
    }
    let fixture = Fixture(
        description: "Grouping of \(names.joined(separator: ", ")) (with Finder and some macOS daemons)",
        recorded: "\(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])), "
            + "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
        apps: chosen.map {
            var a = $0; a.bundlePath = anonymized(a.bundlePath); return a
        },
        processes: processes.filter { keep.contains($0.pid) }.map {
            FixtureProcess(
                pid: $0.pid, ppid: $0.ppid, uid: $0.uid, name: $0.name, path: anonymized($0.path),
                coalition: $0.coalitionID, responsible: $0.responsiblePID,
                terminal: OtherPrograms.hasControllingTerminal($0.pid))
        },
        expected: Dictionary(
            uniqueKeysWithValues: chosen.map { app in
                (app.name, grouping.groups.first { $0.leader == app.pid }?.members.filter(keep.contains) ?? [])
            }))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(fixture), as: UTF8.self))
}
