// SPDX-License-Identifier: GPL-3.0-only

/// The user's choice about the global hotkey (SPEC 4.6), and what follows from it. Off until the user accepts.
public enum HotkeySetting: Sendable, Equatable {
    case notAsked, on, off

    public static let defaultsKey = "hotkey"

    /// - stored: the saved choice; nil when there is none.
    public init(stored: Bool?) {
        self =
            switch stored {
            case true?: .on
            case false?: .off
            case nil: .notAsked
            }
    }

    /// Whether a launch opens the window. When macOS opens TaskMan at login, the hotkey's users find it ready in the
    /// menu bar; for everyone else it would quit without a window.
    public func opensWindow(atLogin: Bool) -> Bool { !(atLogin && self == .on) }
}
