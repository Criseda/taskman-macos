// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The sidebar of pages, in Windows 11's order, with Settings at the bottom (SPEC 4.0). Narrow, it shows the icons
/// alone, in the same places.
struct SidebarView: View {
    let window: WindowModel

    var body: some View {
        list(Page.built)
            // Settings at the bottom, as in Windows: a list of its own, so macOS draws both alike.
            .safeAreaInset(edge: .bottom, spacing: 0) { list([.settings]).frame(height: 52) }
            .animation(.easeInOut(duration: MainSplitViewController.slideDuration), value: window.sidebarShowsIcons)
    }

    private func list(_ pages: [Page]) -> some View {
        List(selection: Binding<Page?>(get: { window.page }, set: { if let page = $0 { window.page = page } })) {
            ForEach(pages) { page in
                SidebarRow(
                    title: page.title, symbol: page.symbol, iconOnly: window.sidebarShowsIcons,
                    isSelected: window.page == page
                ).tag(page)
            }
        }
        .listStyle(.sidebar)
        .scrollDisabled(true)
    }
}

/// A row of the sidebar. With `iconOnly` its name fades out and the icon stays where it is.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let iconOnly: Bool
    let isSelected: Bool

    var body: some View {
        Label {
            // The list makes the selected row bold itself, but only after a click: a page chosen with a key or a menu
            // stayed regular, and the page before it bold.
            Text(title).fontWeight(isSelected ? .semibold : .regular).lineLimit(1).fixedSize().opacity(iconOnly ? 0 : 1)
        } icon: {
            Image(systemName: symbol)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        // VoiceOver leaves out a text that is not visible, so the row names itself.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isStaticText)
        .help(iconOnly ? title : "")
    }
}

/// The page shown beside the sidebar. It also tells the sampler what the page needs and whether the window can
/// be seen.
struct PageView: View {
    let model: LiveModel
    let window: WindowModel
    let endTasks: EndTasks
    let background: BackgroundMode
    let updates: Updates
    @State private var login = LoginItem()

    var body: some View {
        VStack(spacing: 0) {
            page
            EndNotice(endTasks: endTasks)
        }
        // The sampler stops while the window cannot be seen.
        .background(WindowVisibilityReader { model.setVisible($0) })
        .onAppear {
            model.setVisible(true)
            BenchMode.contentAppeared()
        }
        .onDisappear { model.setVisible(false) }
        .onChange(of: window.page) { _, page in model.show(page) }
    }

    /// Each page is its own view, so a new snapshot re-evaluates only the page.
    @ViewBuilder private var page: some View {
        switch window.page {
        case .processes:
            ProcessesPage(model: model, window: window, endTasks: endTasks)
        case .details:
            DetailsPage(
                model: model, window: window, endTasks: endTasks)
        case .performance:
            PerformancePage(model: model, window: window)
        case .startupApps:
            StartupPage(window: window)
        case .settings:
            SettingsPage(background: background, login: login, updates: updates)
        }
    }
}

/// What could not be ended, in a bar under the list (SPEC 4.5), so the list stays in use.
struct EndNotice: View {
    let endTasks: EndTasks

    var body: some View {
        if let notice = endTasks.notice {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(notice).textSelection(.enabled)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { endTasks.notice = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

/// The Processes page (SPEC 4.1).
struct ProcessesPage: View {
    let model: LiveModel
    let window: WindowModel
    let endTasks: EndTasks

    var body: some View {
        GroupTable(
            snapshot: model.snapshot, apps: model.apps, query: window.query,
            keepFrom: window.freeze.isOn ? model.completeSince : nil,
            endTasks: endTasks,
            goToDetails: { window.goToDetails($0) },
            columnsShown: { model.show(.processes, details: $0) }, selectionChanged: { window.selection = $0 })
    }
}

/// The Details page (SPEC 4.2).
struct DetailsPage: View {
    let model: LiveModel
    let window: WindowModel
    let endTasks: EndTasks
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some View {
        ProcessTable(
            snapshot: model.snapshot, mode: mode, query: window.query,
            keepFrom: window.freeze.isOn ? model.completeSince : nil, endTasks: endTasks,
            select: window.detailsSelection,
            selected: { window.detailsSelection = nil }, hiddenBySearch: { window.query = "" },
            columnsShown: { model.show(.details, details: $0) }, selectionChanged: { window.selection = $0 })
    }
}
