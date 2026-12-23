// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// File → Run New Task… (SPEC 4.5): a sheet that opens an app, file or folder by name or path, as Windows' does. What
/// goes wrong is shown in the sheet, which stays open to correct it.
@MainActor
@Observable
final class RunTask {
    /// Kept while TaskMan runs, as Windows offers the last one again.
    var text = ""
    fileprivate(set) var problem: String?
    fileprivate(set) var opening = false
    @ObservationIgnored private weak var sheet: NSWindow?

    func show(in window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        problem = nil
        opening = false
        let host = NSHostingController(rootView: RunTaskSheet(task: self))
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled]
        sheet.title = "Run New Task"
        self.sheet = sheet
        // Also closed from outside, when TaskMan is hidden: a search still running must then open nothing.
        window.beginSheet(sheet) { [weak self, weak sheet] _ in
            if let self, self.sheet === sheet { self.sheet = nil }
        }
    }

    fileprivate func open() {
        guard !opening else { return }
        let text = text
        opening = true
        problem = nil
        let sheet = sheet
        Task {
            let found = await Self.find(text)
            // Cancelled during the search.
            guard let sheet, sheet === self.sheet else { return }
            var problem: String?
            switch found {
            case nil: break
            case .problem(let message): problem = message
            case .path(let path):
                do { try await Self.open(URL(fileURLWithPath: path)) } catch { problem = error.localizedDescription }
            }
            // Closed meanwhile, or opened again: this answer is no longer asked for.
            guard sheet === self.sheet else { return }
            opening = false
            self.problem = problem
            if found != nil && problem == nil { close() }
        }
    }

    fileprivate func browse() {
        guard let sheet else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.beginSheetModal(for: sheet) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            self?.text = url.path
            self?.problem = nil
        }
    }

    fileprivate func close() {
        guard let sheet else { return }
        self.sheet = nil
        sheet.sheetParent?.endSheet(sheet)
    }

    /// Reads folders, so off the main thread.
    @concurrent
    private nonisolated static func find(_ text: String) async -> RunTarget? { RunTarget.find(text) }

    private static func open(_ url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        if url.pathExtension.lowercased() == "app" {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else {
            _ = try await NSWorkspace.shared.open(url, configuration: configuration)
        }
    }
}

private struct RunTaskSheet: View {
    @Bindable var task: RunTask
    @FocusState private var focused: Bool

    private var isEmpty: Bool { task.text.allSatisfy(\.isWhitespace) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Run New Task").font(.headline)
            Text("Type the name of an app, or the path of an app, file or folder, and TaskMan opens it for you.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("Open", text: $task.text, prompt: Text("Safari or ~/Documents"))
                .labelsHidden()
                .focused($focused)
            if let problem = task.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Browse…") { task.browse() }
                Spacer()
                Button("Cancel", role: .cancel) { task.close() }.keyboardShortcut(.cancelAction)
                Button("Open") { task.open() }.keyboardShortcut(.defaultAction).disabled(isEmpty || task.opening)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { focused = true }
        .onChange(of: task.problem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }
}
