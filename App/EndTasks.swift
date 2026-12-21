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
    @ObservationIgnored weak var source: (any EndTaskSource)?
    /// The window the sheet belongs to.
    @ObservationIgnored weak var window: NSWindow?
    /// From the command until its sheet is answered: a second command meanwhile does nothing.
    @ObservationIgnored private var asking = false
    @ObservationIgnored private let ender = TaskEnder(quitApp: EndTasks.quitApp)

    var canEnd: Bool { !asking && source?.endRequests().isEmpty == false }

    /// Ends the selected rows. The sheet names, and `TaskEnder` ends, the processes as they are listed now.
    func end(_ mode: EndMode, fromKeys: Bool = false) {
        guard !asking, let source, let window, window.attachedSheet == nil else { return }
        let requests = EndRequest.withoutOverlap(source.endRequests())
        guard !requests.isEmpty else { return }
        let trigger = fromKeys ? .keys : source.endTrigger
        asking = true
        notice = nil
        Task {
            let go = await confirm(requests, mode: mode, trigger: trigger, window: window)
            asking = false
            guard go else { return }
            let results = await ender.end(requests, mode: mode)
            show(EndText.notice(results))
        }
    }

    private func confirm(
        _ requests: [EndRequest], mode: EndMode, trigger: EndTrigger, window: NSWindow
    ) async -> Bool {
        // Nothing to ask when nothing can be ended: the notice says why.
        guard requests.contains(where: { $0.leader.uid == getuid() }) else { return true }
        let others = await Self.otherPrograms(in: requests)
        guard EndRules.asks(mode: mode, trigger: trigger, rows: requests.count, otherPrograms: others.count) else {
            return true
        }
        let (title, detail) = EndText.question(mode: mode, requests: requests, otherPrograms: others)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: mode == .end ? "End Task" : "Force End").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    /// A system call per process, so off the main thread.
    @concurrent
    private nonisolated static func otherPrograms(in requests: [EndRequest]) async -> [EndTarget] {
        requests.flatMap { OtherPrograms.find(in: $0) }
    }

    private func show(_ notice: String?) {
        self.notice = notice
        guard let notice else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: notice, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Apps are asked to quit, or killed, through AppKit; anything else gets a signal from `TaskEnder`. Helpers that
    /// macOS registers as apps without a face (`.prohibited`) are left to signals: they do not answer a quit request.
    private nonisolated static func quitApp(_ pid: pid_t, _ mode: EndMode) -> Bool? {
        if pid == getpid() {
            guard mode == .end else { return nil }
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return true
        }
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
