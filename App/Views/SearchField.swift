// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// An `NSSearchField` that filters as you type; ⌘F focuses it (`focusSearchField`) and Escape clears it.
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

/// Edit → Find (⌘F): focuses the window's search field.
@MainActor func focusSearchField() {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow, let content = window.contentView else { return }
    func find(_ view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField { return field }
        for sub in view.subviews { if let field = find(sub) { return field } }
        return nil
    }
    if let field = find(content) { window.makeFirstResponder(field) }
}
