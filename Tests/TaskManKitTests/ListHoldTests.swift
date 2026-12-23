// SPDX-License-Identifier: GPL-3.0-only
import Testing

@testable import TaskManKit

@Suite("Holding Ctrl keeps the lists still")
struct ListHoldTests {
    @Test("from the press to the release")
    func pressAndRelease() {
        var hold = ListHold(active: true)
        #expect(!hold.isOn)
        hold.controlChanged(down: true)
        #expect(hold.isOn)
        hold.controlChanged(down: true)  // Shift or another key joined it
        #expect(hold.isOn)
        hold.controlChanged(down: false)
        #expect(!hold.isOn)
        hold.controlChanged(down: true)
        #expect(hold.isOn)
    }

    @Test("never once TaskMan is no longer the active app, nor when it comes back with Ctrl still down")
    func otherApp() {
        var hold = ListHold(active: true)
        hold.controlChanged(down: true)
        hold.deactivated()
        #expect(!hold.isOn)
        hold.controlChanged(down: true)
        #expect(!hold.isOn)
        hold.activated(controlDown: true)
        #expect(!hold.isOn)
    }

    @Test("Ctrl+Shift+Esc opens TaskMan with Ctrl down: the lists catch up, and the next press holds them")
    func openedByShortcut() {
        var hold = ListHold(active: false)
        hold.activated(controlDown: true)
        hold.controlChanged(down: true)  // Shift is released first
        #expect(!hold.isOn)
        hold.controlChanged(down: false)
        hold.controlChanged(down: true)
        #expect(hold.isOn)
    }

    @Test("Ctrl+Shift+Esc brings a minimised window back while TaskMan is active: the same")
    func unminimisedByShortcut() {
        var hold = ListHold(active: true)
        hold.controlChanged(down: true)
        hold.windowShown()
        hold.controlChanged(down: true)  // Shift is released first
        #expect(!hold.isOn)
        hold.controlChanged(down: false)
        hold.controlChanged(down: true)
        #expect(hold.isOn)
    }

    @Test("activated twice while held, as after a sheet, goes on holding")
    func activatedAgain() {
        var hold = ListHold(active: true)
        hold.controlChanged(down: true)
        hold.activated(controlDown: true)
        #expect(hold.isOn)
    }
}
