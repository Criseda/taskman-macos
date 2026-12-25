// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ServiceManagement
import SwiftUI

/// Settings (⌘,, or at the bottom of the sidebar): a page of the main window, as in Windows, not a window of its own (the
/// maintainer's decision, 2026-12-22).
struct SettingsPage: View {
    let background: BackgroundMode
    let login: LoginItem
    let updates: Updates

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { background.isChosen }, set: { background.set($0) })) {
                    Text("Open TaskMan with Ctrl+Shift+Esc")
                    Text(
                        "TaskMan stays in the menu bar when you close its window, and measures nothing until you open it."
                    )
                }
                if let problem = background.problem { ProblemText(problem) }
            }
            Section {
                Toggle(isOn: Binding(get: { login.isOn }, set: { login.set($0) })) {
                    Text("Open at login")
                    Text("With the shortcut on, TaskMan opens without its window.")
                }
                if login.needsApproval {
                    LabeledContent("Allow TaskMan in System Settings, under Login Items.") {
                        Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let problem = login.problem { ProblemText(problem) }
            }
            Section {
                Toggle(isOn: Binding(get: { updates.isAutomatic }, set: { updates.setAutomatic($0) })) {
                    Text("Check for updates automatically")
                    Text("Once a day, when you open TaskMan. Nothing about you or your Mac is sent.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The user can change it in System Settings too.
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
    }
}

private struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
}
