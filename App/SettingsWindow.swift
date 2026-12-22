// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ServiceManagement
import SwiftUI

/// TaskMan → Settings… (⌘,).
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let login = LoginItem()

    init(background: BackgroundMode) {
        let window = NSWindow(
            contentViewController: NSHostingController(rootView: SettingsView(background: background, login: login)))
        window.title = "TaskMan Settings"
        window.styleMask = [.titled, .closable]
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func windowDidBecomeKey(_ notification: Notification) { login.refresh() }
}

struct SettingsView: View {
    let background: BackgroundMode
    let login: LoginItem

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { background.isOn }, set: { background.set($0) })) {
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
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View { Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
}
