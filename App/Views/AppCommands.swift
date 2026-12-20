// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import TaskManKit

/// The menu commands (SPEC 4.0): pages by number and Ctrl+Tab, the sidebar, Update Speed, the Details page's tree,
/// Find, and Always on Top.
struct AppCommands: Commands {
    let window: WindowModel
    let model: LiveModel
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some Commands {
        // Replaces the standard text-editing items, whose own Find… also takes ⌘F and, coming first in the menu,
        // would get the key instead.
        CommandGroup(replacing: .textEditing) {
            Button("Find") { focusSearchField() }
                .keyboardShortcut("f")
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, page in
                Button(page.title) { window.page = page }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
            Button("Next Page") { window.step(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Page") { window.step(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            Button(window.sidebarExpanded ? "Collapse Sidebar" : "Expand Sidebar") { window.sidebarExpanded.toggle() }
                .keyboardShortcut("s", modifiers: [.control, .command])
            Picker("Update Speed", selection: Binding(get: { model.speed }, set: { model.setSpeed($0) })) {
                ForEach(UpdateSpeed.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Divider()
            Toggle("Show Processes as Tree", isOn: Binding(get: { mode == .tree }, set: { mode = $0 ? .tree : .flat }))
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(window.page != .details)
            Divider()
        }
        CommandGroup(after: .windowArrangement) {
            Toggle("Always on Top", isOn: Binding(get: { window.alwaysOnTop }, set: { window.alwaysOnTop = $0 }))
        }
    }
}

extension ProcessListMode {
    static let defaultsKey = "processes.mode"
}
