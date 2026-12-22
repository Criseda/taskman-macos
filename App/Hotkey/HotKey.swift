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

    /// Returns false when another app has claimed the keys for itself, or macOS refuses.
    func register() -> Bool {
        guard key == nil else { return true }
        guard !Self.isClaimed else { return false }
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
        guard Self.register(&key, options: 0) == noErr else {
            unregister()
            return false
        }
        return true
    }

    /// Whether another app holds the keys exclusively. A shared registration then succeeds but is never called; only an
    /// exclusive one is refused (tested 2026-12-22, macOS 27.3). TaskMan does not keep the exclusive one: that would
    /// silence other apps in the same way.
    private static var isClaimed: Bool {
        var trial: EventHotKeyRef?
        let status = register(&trial, options: OptionBits(kEventHotKeyExclusive))
        if let trial { UnregisterEventHotKey(trial) }
        return status == OSStatus(eventHotKeyExistsErr)
    }

    private static func register(_ key: inout EventHotKeyRef?, options: OptionBits) -> OSStatus {
        let id = EventHotKeyID(signature: 0x544B_4D4E, id: 1)  // 'TKMN'
        return RegisterEventHotKey(
            UInt32(kVK_Escape), UInt32(controlKey | shiftKey), id, GetApplicationEventTarget(), options, &key)
    }

    /// Call before letting go of this object: the handler points to it.
    func unregister() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
    }
}
