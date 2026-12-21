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

/// The page shown beside the sidebar. It also tells the sampler what the page needs and whether the window can
/// be seen.
struct PageView: View {
    let model: LiveModel
    let window: WindowModel
    /// Whether the Details page's Threads column is shown; thread counts cost the sampler a call per process.
    @State private var threadsShown = true

    var body: some View {
        page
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
            ProcessesPage(model: model, window: window)
        case .details:
            DetailsPage(
                model: model, window: window,
                threadsShown: { shown in
                    threadsShown = shown
                    model.show(.details, threadCounts: shown)
                })
        case .performance, .startupApps:
            ContentUnavailableView(
                window.page.title, systemImage: window.page.symbol, description: Text("Not built yet.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The Processes page (SPEC 4.1).
struct ProcessesPage: View {
    let model: LiveModel
    let window: WindowModel

    var body: some View {
        GroupTable(
            snapshot: model.snapshot, apps: model.apps, query: window.query, goToDetails: { window.goToDetails($0) })
    }
}

/// The Details page (SPEC 4.2).
struct DetailsPage: View {
    let model: LiveModel
    let window: WindowModel
    let threadsShown: (Bool) -> Void
    @AppStorage(ProcessListMode.defaultsKey) private var mode: ProcessListMode = .flat

    var body: some View {
        ProcessTable(
            snapshot: model.snapshot, mode: mode, query: window.query, select: window.detailsSelection,
            selected: { window.detailsSelection = nil }, hiddenBySearch: { window.query = "" },
            threadsShown: threadsShown)
    }
}
