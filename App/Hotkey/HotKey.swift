// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Carbon.HIToolbox

/// Ctrl+Shift+Esc, in every app (SPEC 4.6), through Carbon's `RegisterEventHotKey`: the one system-wide shortcut call
/// that needs no Accessibility permission. macOS sends TaskMan only this key, never what else is typed.
@MainActor
final class HotKey {
    private let pressed: () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(pressed: @escaping () -> Void) {
        self.pressed = pressed
    }

    /// Returns false when macOS refuses, for example because another app has claimed the keys for itself.
    func register() -> Bool {
        guard key == nil else { return true }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                // Carbon calls this from the main thread's event loop.
                MainActor.assumeIsolated {
                    Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().pressed()
                }
                return noErr
            }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return false }
        let id = EventHotKeyID(signature: 0x544B_4D4E, id: 1)  // 'TKMN'
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape), UInt32(controlKey | shiftKey), id, GetApplicationEventTarget(), 0, &key)
        if status != noErr { unregister() }
        return status == noErr
    }

    /// Call before letting go of this object: the handler points to it.
    func unregister() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
    }
}
