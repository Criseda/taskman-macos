// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The sidebar of pages, in Windows 11's order (SPEC 4.0).
struct SidebarView: View {
    let window: WindowModel

    var body: some View {
        List(selection: Binding<Page?>(get: { window.page }, set: { if let page = $0 { window.page = page } })) {
            ForEach(Page.allCases) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
        }
        .listStyle(.sidebar)
    }
}

/// The pages' icons, at the left of the page while the sidebar is shrunk (`MainSplitViewController`).
struct IconStrip: View {
    let window: WindowModel

    var body: some View {
        List(selection: Binding<Page?>(get: { window.page }, set: { if let page = $0 { window.page = page } })) {
            ForEach(Page.allCases) { page in
                Label(page.title, systemImage: page.symbol)
                    .labelStyle(.iconOnly).imageScale(.large)
                    .frame(maxWidth: .infinity)
                    .help(page.title)
                    .tag(page)
            }
        }
        .listStyle(.sidebar)
        .scrollDisabled(true)
        // The window's own background: the sidebar's, without the window's edge around it, is a heavy grey.
        .scrollContentBackground(.hidden)
        .frame(width: 56)
        // A list that touches the title bar extends its background under it, and its edge would cut between the
        // window's buttons.
        .padding(.top, 1)
    }
}

/// The page shown beside the sidebar. It also tells the sampler what the page needs and whether the window can
/// be seen.
struct PageView: View {
    let model: LiveModel
    let window: WindowModel
    let endTasks: EndTasks
    /// Whether the Details page's Threads column is shown; thread counts cost the sampler a call per process.
    @State private var threadsShown = true

    var body: some View {
        HStack(spacing: 0) {
            if window.sidebarShowsIcons {
                IconStrip(window: window)
                Divider()
            }
            VStack(spacing: 0) {
                page
                EndNotice(endTasks: endTasks)
            }
        }
        // The sampler stops while the window cannot be seen.
        .background(WindowVisibilityReader { model.setVisible($0) })
        .onAppear {
            model.setVisible(true)
            BenchMode.contentAppeared()
        }
        .onDisappear { model.setVisible(false) }
        .onChange(of: window.page) { _, page in model.show(page, threadCounts: threadsShown) }
    }

    /// Each page is its own view, so a new snapshot re-evaluates only the page.
    @ViewBuilder private var page: some View {
        switch window.page {
        case .processes:
            ProcessesPage(model: model, window: window, endTasks: endTasks)
        case .details:
            DetailsPage(
                model: model, window: window, endTasks: endTasks,
                threadsShown: { shown in
                    threadsShown = shown
                    model.show(.details, threadCounts: shown)
                })
        case .performance:
            PerformancePage(model: model, window: window)
        case .startupApps:
            ContentUnavailableView(
                window.page.title, systemImage: window.page.symbol, description: Text("Not built yet.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            snapshot: model.snapshot, apps: model.apps, query: window.query, endTasks: endTasks,
            goToDetails: { window.goToDetails($0) })
    }
}

/// The Details page (SPEC 4.2).
struct DetailsPage: View {
    let model: LiveModel
    let window: WindowModel
    let endTasks: EndTasks
    let threadsShown: (Bool) -> Void
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some View {
        ProcessTable(
            snapshot: model.snapshot, mode: mode, query: window.query, endTasks: endTasks,
            select: window.detailsSelection,
            selected: { window.detailsSelection = nil }, hiddenBySearch: { window.query = "" },
            threadsShown: threadsShown)
    }
}
