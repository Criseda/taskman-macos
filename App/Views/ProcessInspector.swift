// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// Everything about the selected process, beside the lists: what you look up about one process, where the columns are for
/// what you compare between them. Most of it is read for this process alone (`Sampler.inspect`).
struct ProcessInspector: View {
    let model: LiveModel
    let window: WindowModel
    /// The last answer, which may be about the process selected before.
    @State private var read: ProcessSample?

    var body: some View {
        let selection = window.selection
        if !window.isInspectorOpen {
            Color.clear
        } else if selection.pids.count == 1,
            let process = model.snapshot?.processes.first(where: { $0.pid == selection.pids[0] })
        {
            // The numbers of this snapshot, with the details of the last reading.
            let shown = read.flatMap { $0.pid == process.pid ? merged($0, into: process) : nil } ?? process
            ProcessFacts(
                process: shown, group: selection.group, parent: parent(of: process), wasRead: read?.pid == process.pid
            )
            .task(id: Reading(pid: process.pid, time: model.snapshot?.timeNanos)) {
                let answer = await model.inspect(process)
                if !Task.isCancelled { read = answer }
            }
        } else {
            ContentUnavailableView(
                selection.pids.isEmpty ? "No Selection" : "\(selection.pids.count) Selected",
                systemImage: "info.circle",
                description: Text(
                    selection.pids.isEmpty
                        ? "Select a process to see more about it." : "Select one to see more about it."))
        }
    }

    private struct Reading: Hashable {
        let pid: pid_t
        let time: UInt64?
    }

    private func merged(_ details: ProcessSample, into process: ProcessSample) -> ProcessSample {
        var sample = process
        sample.state = details.state
        sample.commandLine = details.commandLine
        sample.isTranslated = details.isTranslated
        sample.preventsSleep = details.preventsSleep
        sample.usage?.threadCount = details.usage?.threadCount
        return sample
    }

    private func parent(of process: ProcessSample) -> String? {
        guard process.ppid > 0 else { return nil }
        let name = model.snapshot?.processes.first { $0.pid == process.ppid }?.name
        return name.map { "\($0) (\(process.ppid))" } ?? String(process.ppid)
    }
}

/// First what the list cannot show well, then the short facts. CPU, memory and disk are in the row beside it.
private struct ProcessFacts: View {
    let process: ProcessSample
    let group: String?
    let parent: String?
    let wasRead: Bool
    /// Counts answers of the background lookups, so that they show when they arrive.
    @State private var answers = Answers()

    var body: some View {
        let _ = answers.count
        Form {
            Section { title }
            // Without arguments it is the program's path, which is below.
            if process.usage == nil || process.commandLine == nil || process.hasArguments {
                Section {
                    if process.usage == nil {
                        Text(ProcessFormat.unavailable).help(ProcessFormat.unavailableHelp)
                    } else {
                        LongText(text: process.commandLine ?? (wasRead ? "Not available" : " ")).id(process.pid)
                    }
                } header: {
                    Text("Command line")
                }
            }
            if let path = process.path {
                Section {
                    LongText(text: path)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                } header: {
                    Text("Program")
                }
            }
            Section {
                fact(.status)
                fact(.pid)
                if let parent { LabeledContent("Started by", value: parent) }
                fact(.user)
                fact(.kind)
                fact(.cpuTime)
                fact(.threads)
                LabeledContent("Preventing sleep", value: process.preventsSleep.map { $0 ? "Yes" : "No" } ?? "")
            }
        }
        .formStyle(.grouped)
        .onAppear { answers.follow() }
    }

    private var title: some View {
        HStack(spacing: 10) {
            if let icon = ProcessIcons.shared.icon(forPID: process.pid) {
                Image(nsImage: icon).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(process.name).font(.headline).textSelection(.enabled)
                Group {
                    Text(text(.publisher))
                    if let group { Text("Main process of \(group)") }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func text(_ column: ProcessColumn) -> String {
        ProcessFormat.text(
            column, of: process, userName: { UserNames.shared.known($0) ?? "" },
            publisher: { $0.path.flatMap(Publishers.names.known) ?? "" },
            cores: ProcessInfo.processInfo.activeProcessorCount)
    }

    private func fact(_ column: ProcessColumn) -> some View {
        let text = text(column)
        return LabeledContent(column.title) {
            Text(text).monospacedDigit()
                .help(text == ProcessFormat.unavailable ? ProcessFormat.unavailableHelp : "")
        }
    }

    @MainActor @Observable
    final class Answers {
        private(set) var count = 0

        func follow() {
            UserNames.shared.lookup.observe(self) { [weak self] in self?.count += 1 }
            ProcessIcons.shared.observe(self) { [weak self] in self?.count += 1 }
            Publishers.names.observe(self) { [weak self] in self?.count += 1 }
        }
    }
}

/// Text that can be selected; a very long one shows its beginning until asked for all of it.
private struct LongText: View {
    let text: String
    @State private var showsAll = false

    private static let limit = 240

    var body: some View {
        let isLong = text.count > Self.limit
        Text(isLong && !showsAll ? text.prefix(Self.limit) + "…" : text[...])
            .font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        if isLong { Button(showsAll ? "Show Less" : "Show All") { showsAll.toggle() } }
    }
}
