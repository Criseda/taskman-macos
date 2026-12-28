// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ServiceManagement
import SwiftUI
import TaskManKit

/// The Startup apps page (SPEC 4.4): a row for each app, with a switch; a click opens it and shows its items. A form as in
/// System Settings and on the Settings page, not a table.
struct StartupPage: View {
    let window: WindowModel

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { window.startup.load() }
            // The user can change it in System Settings too.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                window.startup.load()
            }
    }

    @ViewBuilder private var content: some View {
        let list = window.startup
        if let apps = list.apps {
            let found = apps.filter { $0.matches(window.query, publisher: list.publisher(of: $0)) }
            if apps.isEmpty {
                ContentUnavailableView(
                    "No Startup Apps", systemImage: Page.startupApps.symbol,
                    description: Text("No app has installed a program that macOS starts by itself."))
            } else if found.isEmpty {
                ContentUnavailableView.search(text: window.query)
            } else {
                form(found, list)
            }
        } else {
            Color.clear
        }
    }

    private func form(_ apps: [StartupApp], _ list: StartupList) -> some View {
        Form {
            Section {
                ForEach(apps) { StartupRow(app: $0, list: list) }
            } header: {
                HStack {
                    Text("Started by macOS")
                    Spacer()
                    Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                        .help("Login Items: the apps that open at login, and macOS's own switches")
                }
            } footer: {
                Text(
                    """
                    Turning something off keeps macOS from starting it next time; what is running goes on. Turning it on \
                    takes effect now. What is off in System Settings does not start at login, even if it is on here: \
                    TaskMan cannot see those switches.
                    """
                )
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: 760)
    }
}

/// An app, and its items once it is open.
private struct StartupRow: View {
    let app: StartupApp
    let list: StartupList

    private var isOpen: Bool { list.expanded.contains(app.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button(action: toggle) { summary }
                    .buttonStyle(.plain)
                    .accessibilityHint(isOpen ? "Hides its details" : "Shows its details")
                StartupControl(app: app, list: list)
            }
            if let problem = list.problems[app.id] { StartupProblem(text: problem.text) }
            if isOpen {
                ForEach(app.items) { item in
                    Divider()
                    StartupItemView(item: item, app: app, list: list)
                }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Show Program in Finder") { reveal(app.items.compactMap(\.program)) }
            Button("Show Plist in Finder") { reveal(app.items.map(\.plist)) }
        }
    }

    private var summary: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .accessibilityHidden(true)
            StartupIcon(image: list.icon(of: app))
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.stateText)
                if let usage = app.usage {
                    Text("CPU \(usage.cpuText) · Disk \(usage.diskText)")
                        .font(.callout).monospacedDigit()
                        .help("What it has used since macOS first started it")
                }
            }
            .foregroundStyle(.secondary).fixedSize()
        }
        .contentShape(.rect)
    }

    private var subtitle: String {
        let what = app.items.count == 1 ? app.items[0].status?.rawValue : "\(app.items.count) items"
        return [list.publisher(of: app), what].compactMap(\.self).joined(separator: " · ")
    }

    private func toggle() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if list.expanded.remove(app.id) == nil { list.expanded.insert(app.id) }
        }
    }
}

/// A row's switch, or the way to System Settings where only its own switch helps.
private struct StartupControl: View {
    let app: StartupApp
    let list: StartupList

    var body: some View {
        if app.switchable.isEmpty, app.items.contains(where: { $0.state == .notLoaded }) {
            Button("Settings…") { SMAppService.openSystemSettingsLoginItems() }
                .controlSize(.small)
                .help("macOS has not loaded it: it is probably off in System Settings, under Login Items")
        } else if !app.switchable.isEmpty {
            StartupToggle(
                name: app.name, id: app.id, isOn: app.isOn, needsAdmin: app.needsAdmin, list: list,
                items: { app.toSwitch($0) })
        }
    }
}

private struct StartupToggle: View {
    let name: String
    let id: String
    let isOn: Bool
    let needsAdmin: Bool
    let list: StartupList
    let items: (Bool) -> [StartupItem]

    var body: some View {
        HStack(spacing: 6) {
            if needsAdmin {
                Image(systemName: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Needs an administrator's password")
                    .accessibilityLabel("Needs an administrator's password")
            }
            Toggle(
                name,
                isOn: Binding(
                    get: { list.changing[id] ?? isOn }, set: { list.set($0, items($0), id: id, name: name) })
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!list.changing.isEmpty)
            // The row's context menu takes the switch's own press away from VoiceOver (macOS 27.3).
            .accessibilityAction { list.set(!isOn, items(!isOn), id: id, name: name) }
        }
        .fixedSize()
    }
}

/// One item of an app: when it runs, what it has used, and where it is.
private struct StartupItemView: View {
    let item: StartupItem
    let app: StartupApp
    let list: StartupList

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if app.items.count > 1 || item.label != app.name {
                HStack {
                    Text(item.label).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 8)
                    if app.items.count > 1 { control }
                }
            }
            if let problem = list.problems[item.id] { StartupProblem(text: problem.text) }
            Group {
                Text(facts)
                if let usage = item.usage {
                    Text("Used \(usage.cpuText) of CPU time and \(usage.diskText) of disk since it started")
                }
                if item.state == .notLoaded {
                    Text("Not loaded by macOS: probably off in System Settings, or installed since you logged in")
                }
                if item.state == .otherSession {
                    Text("Runs only outside your session, such as at the login window")
                }
                Text(item.program ?? "TaskMan may not read this item's plist")
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(item.program ?? "")
            }
            .font(.callout).foregroundStyle(.secondary)
            HStack {
                if let program = item.program {
                    Button("Show Program in Finder") { reveal([program]) }
                }
                Button("Show Plist in Finder") { reveal([item.plist]) }
            }
            .controlSize(.small)
            .padding(.top, 4)
        }
        .padding(.leading, 60)
    }

    @ViewBuilder private var control: some View {
        Text(item.stateText).foregroundStyle(.secondary)
        if item.canSwitch {
            StartupToggle(
                name: item.label, id: item.id, isOn: item.state == .on, needsAdmin: item.needsAdmin, list: list,
                items: { _ in [item] })
        }
    }

    private var facts: String {
        [item.status?.rawValue, item.scopeText, item.isRunning ? "Running" : "Not running"]
            .compactMap(\.self).joined(separator: " · ")
    }
}

private struct StartupIcon: View {
    let image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable() } else { Color.clear }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}

private struct StartupProblem: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
private func reveal(_ paths: [String]) {
    NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
}
