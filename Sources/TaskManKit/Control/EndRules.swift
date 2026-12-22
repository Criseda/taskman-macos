// SPDX-License-Identifier: GPL-3.0-only

/// Where an End task or Force end came from.
public enum EndTrigger: Sendable {
    /// The toolbar or the row's menu, on the Processes page.
    case processesPage
    /// The toolbar or the row's menu, on the Details page.
    case detailsPage
    /// ⌫, ⌦ or ⌘⌫, on either page.
    case keys
}

/// When to ask before ending (SPEC 4.5).
public enum EndRules {
    /// Only End task on one row of the Processes page acts at once, as in Windows, and only when it ends nothing
    /// besides the app and its helpers, and cannot log the user out.
    public static func asks(
        mode: EndMode, trigger: EndTrigger, rows: Int, otherPrograms: Int, endsSession: Bool
    ) -> Bool {
        mode == .force || trigger != .processesPage || rows > 1 || otherPrograms > 0 || endsSession
    }
}

/// Keeps ⌫ from ending a task just after typing a name to jump to a row: someone correcting a typo must not end
/// what they jumped to (SPEC 4.5). Times are in seconds on any one clock.
public struct TypingGuard: Sendable {
    /// AppKit starts a new name at most 2 s after the last key.
    public static let pause = 2.0
    private var last: Double?

    public init() {}

    /// A character was typed.
    public mutating func typed(at time: Double) { last = time }

    /// ⌫ was pressed: true when it may end a task. One that corrects a typo counts as typing, so the next does too.
    public mutating func allowsDelete(at time: Double) -> Bool {
        guard let last, time - last < Self.pause else { return true }
        self.last = time
        return false
    }
}
