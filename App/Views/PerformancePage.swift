// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import TaskManKit

/// The Performance page (SPEC 4.3), laid out as in Windows: the processor, the memory, each disk, each network and the GPU
/// with a small graph, and the selected one's large graph with its figures below.
struct PerformancePage: View {
    let model: LiveModel
    let window: WindowModel

    var body: some View {
        let snapshot = model.snapshot
        let shown = window.shownResource(in: snapshot)
        HStack(spacing: 0) {
            List(
                selection: Binding<PerformanceResource?>(
                    get: { shown }, set: { if let resource = $0 { window.resource = resource } })
            ) {
                ForEach(PerformanceResource.all(in: snapshot?.system)) { resource in
                    ResourceRow(
                        resource: resource, title: Self.title(resource, snapshot, inList: true), snapshot: snapshot,
                        history: model.history
                    ).tag(resource)
                }
            }
            .listStyle(.inset)
            // The primary action is a double click, as in Windows.
            .contextMenu(forSelectionType: PerformanceResource.self) { _ in
                Toggle("Summary View", isOn: Binding(get: { window.summaryView }, set: { _ in toggleSummary() }))
                    .disabled(window.isFullScreen)
            } primaryAction: { _ in
                toggleSummary()
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if !window.isFullScreen { summaryButton } }
            .frame(width: window.summaryView ? nil : Self.listWidth)
            if !window.summaryView {
                Divider()
                ResourceDetail(
                    resource: shown, title: Self.title(shown, snapshot), model: model, window: window)
            }
        }
    }

    /// Below the list, and in the same place in Summary View: a double click alone is not something people find.
    private var summaryButton: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: toggleSummary) {
                Label(
                    window.summaryView ? "Full View" : "Summary View",
                    systemImage: window.summaryView
                        ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
            }
            .buttonStyle(.borderless)
            .help(window.summaryView ? "Bring back the full window" : "Shrink the window to these graphs")
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: Self.buttonHeight)
        .background(.background)
    }

    private static let listWidth: CGFloat = 240
    private static let buttonHeight: CGFloat = 36

    /// The size of the list and its button, for Summary View.
    static func summarySize(_ snapshot: Snapshot?) -> CGSize {
        CGSize(
            width: listWidth,
            height: CGFloat(PerformanceResource.all(in: snapshot?.system).count) * 60 + 20 + buttonHeight)
    }

    /// Once the click is over: the list must not change under the table that is still handling it.
    private func toggleSummary() {
        DispatchQueue.main.async { window.toggleSummaryView() }
    }

    static func title(_ resource: PerformanceResource, _ snapshot: Snapshot?, inList: Bool = false) -> String {
        PerformanceFigures.title(resource, snapshot, networkName: networkName(resource), inList: inList)
    }

    private static func networkName(_ resource: PerformanceResource) -> String? {
        guard case .network(let interface) = resource else { return nil }
        return InterfaceNames.shared.name(interface)
    }

    /// Copy, in the Edit menu and the graph's (SPEC 4.3).
    static func copyFigures(model: LiveModel, window: WindowModel) {
        guard let snapshot = model.snapshot else { return }
        let resource = window.shownResource(in: snapshot)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            PerformanceFigures.text(
                resource, snapshot, now: Int(Date.now.timeIntervalSince1970), networkName: networkName(resource)),
            forType: .string)
    }
}

private struct ResourceRow: View {
    let resource: PerformanceResource
    let title: String
    let snapshot: Snapshot?
    let history: PerformanceHistory

    var body: some View {
        HStack(spacing: 10) {
            HistoryGraph(title: title, resource: resource, history: history)
                .frame(width: 60, height: 44)
                .accessibilityHidden(true)  // the large graph and the text beside it say the same
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.tail).help(title)
                ForEach(snapshot.map { PerformanceFigures.summary(resource, $0) } ?? [" "], id: \.self) { line in
                    Text(line).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct ResourceDetail: View {
    let resource: PerformanceResource
    let title: String
    let model: LiveModel
    @Bindable var window: WindowModel

    /// Scrolls when the figures do not fit, as in a small window or with many addresses; otherwise the graph takes the
    /// space that is left.
    var body: some View {
        GeometryReader { space in
            ScrollView {
                content.frame(minHeight: space.size.height, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var showsCores: Bool { resource == .cpu && window.showsCores }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Spacer(minLength: 12)
                if let hardware = model.snapshot.flatMap({ PerformanceFigures.hardware(resource, $0) }) {
                    Text(hardware).font(.title3).lineLimit(1).textSelection(.enabled)
                }
            }
            VStack(spacing: 6) {
                HStack {
                    Text(showsCores ? "% Utilisation of each core over 60 seconds" : axisName)
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Spacer()
                    if resource.lines.count > 1 { legend.padding(.trailing, labelWidth + 6) }
                }
                if showsCores, let snapshot = model.snapshot {
                    CoreGraphs(snapshot: snapshot, history: model.history).frame(minHeight: 240)
                } else {
                    largeGraph
                }
                if resource == .gpu, let memory = model.snapshot?.system.memory { memoryGraph(memory) }
            }
            .contextMenu {
                if resource == .cpu {
                    Picker("Change Graph To", selection: $window.showsCores) {
                        Text("Overall Utilisation").tag(false)
                        Text("Logical Processors").tag(true)
                    }
                    .pickerStyle(.menu)
                    Divider()
                }
                Button("Copy") { PerformancePage.copyFigures(model: model, window: window) }
            }
            if let snapshot = model.snapshot { figures(snapshot) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var largeGraph: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                HistoryGraph(title: title, resource: resource, history: model.history, isLarge: true)
                ValueLabels(resource: resource, top: resource.top(model.history)).frame(width: labelWidth)
            }
            .frame(minHeight: 160)
            TimeLabels().padding(.trailing, labelWidth + 6)
        }
    }

    /// The GPU's memory, below its load and flatter, as in Windows.
    private func memoryGraph(_ memory: MemorySample) -> some View {
        VStack(spacing: 6) {
            Text("% of the Mac's \(PerformanceFigures.gigabytes(memory.totalBytes)) memory in use by the GPU")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                HistoryGraph(
                    title: "GPU memory", resource: .gpu, history: model.history,
                    line: GraphLine(name: "Memory in use", value: \.gpuMemoryPercent))
                ValueLabels(resource: .gpu, top: 100).frame(width: labelWidth)
            }
            .frame(height: 56)
        }
        .padding(.top, 6)
    }

    private var labelWidth: CGFloat {
        switch resource {
        case .cpu, .memory, .gpu: 32
        case .disk, .network: 56
        }
    }

    private var axisName: String {
        switch resource {
        case .cpu, .gpu: "% Utilisation over 60 seconds"
        case .memory: "% Memory used over 60 seconds"
        case .disk, .network: "Throughput over 60 seconds"
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            ForEach(resource.lines, id: \.name) { line in
                HStack(spacing: 5) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 4))
                        path.addLine(to: CGPoint(x: 18, y: 4))
                    }
                    .stroke(resource.color, style: StrokeStyle(lineWidth: 2, dash: line.dashed ? [4, 3] : []))
                    .frame(width: 18, height: 8)
                    Text(line.name).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func figures(_ snapshot: Snapshot) -> some View {
        let figures = PerformanceFigures.figures(
            resource, snapshot, now: Int(Date.now.timeIntervalSince1970))
        if resource == .cpu || resource == .gpu {
            ProcessorFigures(figures: figures, table: PerformanceFigures.specifications(resource, snapshot))
        } else {
            figureGrid(figures, snapshot)
        }
    }

    @ViewBuilder private func figureGrid(_ figures: [PerformanceFigure], _ snapshot: Snapshot) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 130), alignment: .topLeading)], alignment: .leading, spacing: 12
        ) {
            ForEach(figures) { figure in
                // An IPv6 address does not fit a column: it gets a row of its own below.
                if figure.label != Self.wide {
                    FigureView(label: figure.label) { Text(figure.value).monospacedDigit() }
                }
            }
            if resource == .memory, let pressure = snapshot.system.memory?.pressure {
                FigureView(label: "Memory pressure") {
                    Label(pressure.title, systemImage: pressure.symbol)
                        .labelStyle(.titleAndIcon)
                        .symbolRenderingMode(.palette).foregroundStyle(.primary, pressure.color)
                }
            }
        }
        .textSelection(.enabled)
        if let figure = figures.first(where: { $0.label == Self.wide }) {
            FigureView(label: figure.label) { Text(figure.value).monospacedDigit() }.textSelection(.enabled)
        }
    }

    private static let wide = "IPv6 address"
}

/// The CPU's and the GPU's figures, as Windows lays them out: what changes in large type on the left, what the chip is in small type
/// on the right. In a narrow window the one goes below the other.
private struct ProcessorFigures: View {
    let figures: [PerformanceFigure]
    let table: CoreTable?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 40) {
                live(rows)
                specifications
            }
            HStack(alignment: .top, spacing: 40) {
                live(pairs)
                specifications
            }
            VStack(alignment: .leading, spacing: 16) {
                live(rows)
                specifications
            }
            VStack(alignment: .leading, spacing: 16) {
                live(pairs)
                specifications
            }
        }
        .textSelection(.enabled)
    }

    /// Three to a row, or two when there are four.
    private var rows: [[PerformanceFigure]] {
        let width = figures.count == 4 ? 2 : 3
        return stride(from: 0, to: figures.count, by: width).map {
            Array(figures[$0..<min($0 + width, figures.count)])
        }
    }

    /// Two columns, filled downwards: utilisation and speeds, then the counts.
    private var pairs: [[PerformanceFigure]] {
        let height = (figures.count + 1) / 2
        return (0..<height).map { row in
            [row, row + height].filter { $0 < figures.count }.map { figures[$0] }
        }
    }

    private func live(_ rows: [[PerformanceFigure]]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { row in
                GridRow {
                    ForEach(row.element) { figure in
                        FigureView(label: figure.label) { Text(figure.value).monospacedDigit() }
                            // As wide as the longest usual value, so the columns do not move as the numbers change.
                            .frame(minWidth: 84, alignment: .leading)
                    }
                }
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var specifications: some View {
        if let table {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                if !table.types.isEmpty {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        ForEach(table.types, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                    .accessibilityHidden(true)  // each row names the types
                }
                ForEach(table.rows) { row in
                    GridRow {
                        Text(row.label).foregroundStyle(.secondary)
                        ForEach(Array(row.values.enumerated()), id: \.offset) { Text($0.element).monospacedDigit() }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.label)
                    .accessibilityValue(
                        table.types.isEmpty
                            ? row.values.joined(separator: ", ")
                            : zip(table.types, row.values).map { "\($0) \($1)" }.joined(separator: ", "))
                }
            }
            .font(.callout)
            .fixedSize()
        }
    }
}

private struct FigureView<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            value.font(.title3)
        }
        .accessibilityElement(children: .combine)
    }
}

extension MemoryPressure {
    /// A shape for each, so the level does not depend on its colour.
    fileprivate var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }

    fileprivate var color: Color {
        switch self {
        case .normal: .green
        case .warning: .yellow
        case .critical: .red
        }
    }
}
