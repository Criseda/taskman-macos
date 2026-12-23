// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import TaskManKit

/// A page's table, as the End task commands see it.
@MainActor
protocol EndTaskSource: AnyObject {
    /// The selected rows, as the list shows them now.
    func endRequests() -> [EndRequest]
    /// The trigger the toolbar and the row's menu count as on this page.
    var endTrigger: EndTrigger { get }
}

/// End task and Force end (SPEC 4.5), from the toolbar, the row menus and the keys: asks when `EndRules` says so,
/// ends the rows with `TaskEnder`, and keeps what went wrong for the page to show. Nothing here waits on the main
/// thread.
@MainActor
@Observable
final class EndTasks {
    /// What did not end, shown under the list until it is closed or another task is ended.
    var notice: String?

    /// The table on screen; nil on pages without one.
    @ObservationIgnored weak var source: (any EndTaskSource)? { didSet { canEndMayHaveChanged() } }
    /// The window the sheet belongs to.
    @ObservationIgnored weak var window: NSWindow?
    /// From the command until its sheet is answered: a second command meanwhile does nothing.
    @ObservationIgnored private var asking = false { didSet { canEndMayHaveChanged() } }
    /// Commands still ending something. TaskMan quits only once they are done (`finishesBeforeQuit`): an app's group
    /// is ended after the app has quit, and would otherwise be left running.
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var quitWaits = false
    @ObservationIgnored private let ender = TaskEnder(quitApp: EndTasks.quitApp)
    /// The programs launchd starts again; empty until they are read (`readRestartedPrograms`).
    @ObservationIgnored private var restartedPrograms = Set<String>()

    /// Called when `canEnd` may have changed: AppKit checks toolbar items again only after a click or a key, but the
    /// selection also changes when a selected process exits or another page opens.
    @ObservationIgnored var canEndMayHaveChanged: () -> Void = {}

    var canEnd: Bool { !asking && source?.endRequests().isEmpty == false }

    /// True while every selected row is one launchd starts again: Restart then takes the place of End task and Force
    /// end, as in Windows for Explorer. Such a process always comes back, so "Force End" would promise too much.
    var restarts: Bool {
        guard !restartedPrograms.isEmpty, let requests = source?.endRequests(), !requests.isEmpty else { return false }
        return requests.allSatisfy { $0.restarting(ifIn: restartedPrograms).restarts }
    }

    /// Reads which programs launchd starts again, in the background. Once, after the first frame (budget P6).
    func readRestartedPrograms() {
        Task {
            restartedPrograms = await Self.restartedPrograms()
            canEndMayHaveChanged()
        }
    }

    /// Ends the selected rows. The sheet names, and `TaskEnder` ends, the processes as they are listed now.
    func end(_ mode: EndMode, fromKeys: Bool = false) {
        guard let source else { return }
        let requests = source.endRequests().map { $0.restarting(ifIn: restartedPrograms) }
        // ⌘⌫ on a row with Restart restarts it, after asking.
        let mode = requests.allSatisfy(\.restarts) ? .end : mode
        end(requests, mode: mode, trigger: fromKeys ? .keys : source.endTrigger)
    }

    /// End Process Tree, on the Details page. A process launchd starts again, selected beside others, is restarted: its
    /// tree would be asked to quit, and Finder would stay closed.
    func endTrees(of pids: [pid_t], processes: [ProcessSample]) {
        // The apps `quitApp` asks to quit. The list is read on the main thread (AGENTS.md).
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
        let trees = EndRequest.trees(of: pids, processes: processes, apps: Set(apps.map(\.processIdentifier)))
        end(trees.map { $0.restarting(ifIn: restartedPrograms) }, mode: .end, trigger: .detailsPage)
    }

    private func end(_ requests: [EndRequest], mode: EndMode, trigger: EndTrigger) {
        guard !asking, let window, window.attachedSheet == nil else { return }
        let requests = EndRequest.withoutOverlap(requests)
        guard !requests.isEmpty else { return }
        asking = true
        notice = nil
        Task {
            let go = await confirm(requests, mode: mode, trigger: trigger, window: window)
            asking = false
            guard go else { return }
            // TaskMan itself, if selected, quits after the rest, as from its menu. Force end kills it in `ender`.
            let quits = mode == .end && requests.contains { $0.leader.pid == getpid() }
            running += 1
            let results = await ender.end(quits ? requests.filter { $0.leader.pid != getpid() } : requests, mode: mode)
            let problems = await Self.notice(results)
            running -= 1
            if let problems { show(problems) }
            if running == 0 && quitWaits {
                NSApp.reply(toApplicationShouldTerminate: true)
            } else if quits {
                // From the run loop, not from this task: while a quit waits, AppKit runs a loop of its own inside
                // `terminate`, and tasks on the main actor could not finish if one of them had called it.
                RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            }
            // No longer `running`: nothing is left to end, so a quit need not wait for launchd.
            if let problems = await Self.notice(await ender.notRestarted(results)) { show(problems) }
        }
    }

    /// For `applicationShouldTerminate`: true when a command is still running. It then answers AppKit when done.
    func finishesBeforeQuit() -> Bool {
        quitWaits = running > 0
        return quitWaits
    }

    private func confirm(
        _ requests: [EndRequest], mode: EndMode, trigger: EndTrigger, window: NSWindow
    ) async -> Bool {
        // Nothing to ask when nothing can be ended: the notice says why.
        guard requests.contains(where: { $0.leader.uid == getuid() }) else { return true }
        let others = await Self.otherPrograms(in: requests)
        guard
            EndRules.asks(
                mode: mode, trigger: trigger, rows: requests.count, otherPrograms: others.count,
                endsSession: requests.contains(where: \.endsSession))
        else { return true }
        let (title, detail) = EndText.question(mode: mode, requests: requests, otherPrograms: others)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let button =
            mode == .force
            ? "Force End"
            : requests.contains(where: \.isTree)
                ? "End Process Tree" : requests.allSatisfy(\.restarts) ? "Restart" : "End Task"
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    /// A system call per process, so off the main thread.
    @concurrent
    private nonisolated static func otherPrograms(in requests: [EndRequest]) async -> [EndTarget] {
        // The sheet for a tree names everything in it.
        requests.filter { !$0.isTree }.flatMap { OtherPrograms.find(in: $0) }
    }

    /// Reads about 500 files, so off the main thread.
    @concurrent
    private nonisolated static func restartedPrograms() async -> Set<String> { RestartedAgents.programs() }

    /// "Owned by …" looks up the user's name, which can wait on a directory server, so off the main thread.
    @concurrent
    private nonisolated static func notice(_ results: [EndResult]) async -> String? { EndText.notice(results) }

    /// Below what another command, running at the same time, has shown since this one started.
    private func show(_ problems: String) {
        notice = [notice, problems].compactMap { $0 }.joined(separator: "\n")
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: problems, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Apps are asked to quit, or killed, through AppKit; anything else gets a signal from `TaskEnder`. Helpers that
    /// macOS registers as apps without a face (`.prohibited`) are left to signals: they do not answer a quit request.
    private nonisolated static func quitApp(_ pid: pid_t, _ mode: EndMode) -> Bool? {
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited else {
            return nil
        }
        return mode == .end ? app.terminate() : app.forceTerminate()
    }
}

/// The End task keys, for both tables: ⌫ and ⌦ are End task, ⌘⌫ is Force end (SPEC 4.5). They act only while the
/// table has the keyboard focus, so in the search field they still edit text.
@MainActor
final class EndTaskKeys {
    var end: (EndMode) -> Void = { _ in }
    private var typing = TypingGuard()

    private static let delete: UInt16 = 51  // kVK_Delete, ⌫
    private static let forwardDelete: UInt16 = 117  // kVK_ForwardDelete, ⌦

    /// Call first in `keyDown`. Returns whether the key was one of these.
    func keyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == Self.delete || event.keyCode == Self.forwardDelete {
            // A held key repeats: only the first press counts.
            if modifiers.isEmpty, !event.isARepeat, typing.allowsDelete(at: event.timestamp) { end(.end) }
            return modifiers.isEmpty
        }
        // What AppKit takes as typing a name: characters, not arrows and function keys (U+F700 and up).
        if modifiers.isDisjoint(with: [.command, .control]), let c = event.characters?.unicodeScalars.first,
            c.value >= 0x20, !(0xF700...0xF8FF).contains(c.value)
        {
            typing.typed(at: event.timestamp)
        }
        return false
    }

    /// ⌘⌫ comes as a key equivalent. Call from `performKeyEquivalent` while the table has the focus.
    func keyEquivalent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == Self.delete,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return false }
        if !event.isARepeat { end(.force) }
        return true
    }
}
