// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// The main window, laid out after Windows 11's Task Manager (SPEC 4.0): a title-bar row with the search field in
/// the middle, then the sidebar of pages and the page under its title.
///
/// The window has no toolbar and no `NavigationSplitView`, for budget P6 (launch to first data, < 300 ms): on
/// 2026-12-20, on battery, against `main` at 294 ms, a `NavigationSplitView` sidebar took 351–374 ms, an AppKit
/// toolbar with a search item 332 ms and an empty one 312 ms, while a SwiftUI `List` beside the table took 287 ms.
/// So the content extends under a transparent title bar and draws that row itself.
struct MainView: View {
    let model: LiveModel
    @Bindable var window: WindowModel
    /// Whether the Details page's Threads column is shown; thread counts cost the sampler a call per process.
    @State private var threadsShown = true

    /// The height of the title bar the content extends under, where the window's buttons are.
    static let titleBarHeight: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            HStack(spacing: 0) {
                sidebar
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    Text(window.page.title)
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                    page
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 720, minHeight: 420)
        .background(WindowStyler(alwaysOnTop: window.alwaysOnTop))
        // The sampler stops while the window cannot be seen.
        .background(WindowVisibilityReader { model.setVisible($0) })
        .onDisappear { model.setVisible(false) }
        .onAppear {
            model.setVisible(true)
            BenchMode.contentAppeared()
        }
        .onChange(of: window.page) { _, page in model.show(page, threadCounts: threadsShown) }
    }

    /// The window's buttons on the left and the search field in the middle, as Windows 11 has it.
    private var titleBar: some View {
        SearchField(text: $window.query, prompt: "Type a name, PID or bundle ID to search")
            .frame(width: 320)
            .frame(maxWidth: .infinity)
            .frame(height: Self.titleBarHeight)
            .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    /// The pages, under a ☰ button that collapses them to their icons and back, as in Windows 11: the button stays
    /// in the same place either way.
    private var sidebar: some View {
        let expanded = window.sidebarExpanded
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                window.sidebarExpanded.toggle()
            } label: {
                Image(systemName: "line.3.horizontal")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(expanded ? "Collapse Sidebar" : "Expand Sidebar")
            .padding(.leading, 14)
            .frame(height: 40)
            List(selection: Binding<Page?>(get: { window.page }, set: { if let page = $0 { window.page = page } })) {
                ForEach(Page.allCases) { page in
                    Label(page.title, systemImage: page.symbol)
                        .labelStyle(SidebarLabelStyle(expanded: expanded))
                        .help(expanded ? "" : page.title)
                        .tag(page)
                }
            }
            .listStyle(.sidebar)
        }
        .frame(width: expanded ? 190 : 56)
    }

    /// Each page is its own view, so a new snapshot re-evaluates only the page, not the sidebar and title bar.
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

/// A page's icon and title in the sidebar, or its icon alone while the sidebar is collapsed.
private struct SidebarLabelStyle: LabelStyle {
    let expanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        if expanded {
            Label(configuration)
        } else {
            configuration.icon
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

/// The window's own settings: content under a transparent title bar (see `MainView`), and Always on Top.
struct WindowStyler: NSViewRepresentable {
    let alwaysOnTop: Bool

    func makeNSView(context: Context) -> StylerView { StylerView() }

    func updateNSView(_ view: StylerView, context: Context) {
        view.alwaysOnTop = alwaysOnTop
    }

    final class StylerView: NSView {
        var alwaysOnTop = false {
            didSet { apply() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            apply()
        }

        private func apply() {
            let level: NSWindow.Level = alwaysOnTop ? .floating : .normal
            if let window, window.level != level { window.level = level }
        }
    }
}
