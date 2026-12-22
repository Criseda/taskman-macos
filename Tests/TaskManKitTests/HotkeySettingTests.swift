// SPDX-License-Identifier: GPL-3.0-only
import Testing

@testable import TaskManKit

@Suite("Hotkey setting")
struct HotkeySettingTests {
    @Test("off until the user accepts, and asked only while there is no saved choice")
    func stored() {
        #expect(HotkeySetting(stored: nil) == .notAsked)
        #expect(HotkeySetting(stored: true) == .on)
        #expect(HotkeySetting(stored: false) == .off)
    }

    @Test("only a login launch with the hotkey on opens no window")
    func window() {
        for setting in [HotkeySetting.notAsked, .on, .off] {
            #expect(setting.opensWindow(atLogin: false))
            #expect(setting.opensWindow(atLogin: true) == (setting != .on))
        }
    }
}
