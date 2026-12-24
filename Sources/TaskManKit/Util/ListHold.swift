// SPDX-License-Identifier: GPL-3.0-only

/// Whether the lists keep still (SPEC 4.0): while Ctrl, pressed in TaskMan, is down and TaskMan is the active app.
public struct ListHold: Sendable, Equatable {
    public private(set) var isOn = false
    private var controlDown = false
    private var active: Bool

    public init(active: Bool) { self.active = active }

    /// Ctrl went down or up, or another key changed while it was down.
    public mutating func controlChanged(down: Bool) {
        let pressed = down && !controlDown
        controlDown = down
        isOn = active && down && (isOn || pressed)
    }

    /// TaskMan became the active app. A Ctrl that is already down belongs to what brought it to the front, such as
    /// Ctrl+Shift+Esc: the lists must catch up then, not stay as they were when the window was last seen.
    public mutating func activated(controlDown: Bool) {
        active = true
        self.controlDown = controlDown
    }

    /// The window was opened again, as by Ctrl+Shift+Esc while it was minimised: the Ctrl that did it does not hold.
    public mutating func windowShown() { isOn = false }

    public mutating func deactivated() {
        active = false
        isOn = false
    }
}
