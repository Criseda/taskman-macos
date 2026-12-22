// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Observation
import ServiceManagement

/// "Open at login" (SPEC 4.6), through `SMAppService`. macOS keeps the setting, and the user can change it in System
/// Settings too, so it is read each time Settings comes to the front. Its calls wait for a system service, so none
/// runs on the main thread.
@MainActor
@Observable
final class LoginItem {
    private(set) var isOn = false
    /// macOS waits for the user to allow it in System Settings.
    private(set) var needsApproval = false
    private(set) var problem: String?

    func refresh() {
        Task { show(await Self.status()) }
    }

    func set(_ on: Bool) {
        isOn = on  // at once, as a switch should; corrected below if macOS refuses
        Task {
            problem = await Self.change(to: on)
            show(await Self.status())
        }
    }

    private func show(_ status: SMAppService.Status) {
        needsApproval = status == .requiresApproval
        isOn = status == .enabled || needsApproval
    }

    @concurrent
    private nonisolated static func status() async -> SMAppService.Status { SMAppService.mainApp.status }

    @concurrent
    private nonisolated static func change(to on: Bool) async -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// True while macOS opens TaskMan at login rather than the user. Only during launch.
    static var openedTaskMan: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
