// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The Processes tab (SPEC 4.2): every process, flat or as a tree, with a search field above the table.
///
/// No window toolbar: SwiftUI's toolbar, with only the search field in it, took about 75 ms of the main thread
/// before the window's first frame (budget P6), measured 2026-12-18. For the same reason the flat/tree toggle is
/// in the View menu (`ViewCommands`), as in Activity Monitor.
struct ProcessesView: View {
    let model: LiveModel
    @State private var query = ""
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $query, prompt: "Name, PID or bundle ID")
                .frame(maxWidth: 260)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Divider()
            ProcessTable(snapshot: model.snapshot, mode: mode, query: query, threadsShown: model.setThreadCounts)
        }
    }
}

/// An `NSSearchField` that filters as you type; ⌘F focuses it.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        // The clear button and Escape change the text without a text-change notification; they send the action.
        field.target = context.coordinator
        field.action = #selector(Coordinator.searched(_:))
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        weak var field: NSSearchField?

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field else { return }
            text.wrappedValue = field.stringValue
        }

        @objc func searched(_ sender: NSSearchField) {
            if text.wrappedValue != sender.stringValue { text.wrappedValue = sender.stringValue }
        }
    }
}

/// The View menu's "Show Processes as Tree" (SPEC 4.2: flat list and tree view, toggle) and the Edit menu's
/// "Find", which focuses the search field. It replaces the standard text-editing items, whose own Find… also
/// takes ⌘F and, coming first in the menu, would get the key instead.
struct ViewCommands: Commands {
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Toggle("Show Processes as Tree", isOn: Binding(get: { mode == .tree }, set: { mode = $0 ? .tree : .flat }))
                .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find") { focusSearchField() }
                .keyboardShortcut("f")
        }
    }

    @MainActor private func focusSearchField() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let content = window.contentView else { return }
        func find(_ view: NSView) -> NSSearchField? {
            if let field = view as? NSSearchField { return field }
            for sub in view.subviews { if let field = find(sub) { return field } }
            return nil
        }
        if let field = find(content) { window.makeFirstResponder(field) }
    }
}

extension ProcessListMode {
    static let defaultsKey = "processes.mode"
}
