// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import TaskManKit

/// The Performance page (SPEC 4.3), laid out as in Windows: the resources with a small graph each, and the selected
/// one's large graph with its figures below.
struct PerformancePage: View {
    let model: LiveModel
    let window: WindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = GraphMotion(model: model, reduceMotion: reduceMotion)
        HStack(spacing: 0) {
            List(
                selection: Binding<PerformanceResource?>(
                    get: { window.resource }, set: { if let resource = $0 { window.resource = resource } })
            ) {
                ForEach(PerformanceResource.allCases) { resource in
                    ResourceRow(resource: resource, model: model, motion: motion).tag(resource)
                }
            }
            .listStyle(.inset)
            .frame(width: 240)
            Divider()
            ResourceDetail(resource: window.resource, model: model, motion: motion)
        }
    }
}

private struct ResourceRow: View {
    let resource: PerformanceResource
    let model: LiveModel
    let motion: GraphMotion

    var body: some View {
        HStack(spacing: 10) {
            HistoryGraph(resource: resource, history: model.history, motion: motion)
                .frame(width: 64, height: 44)
                .accessibilityHidden(true)  // the large graph and the text beside it say the same
            VStack(alignment: .leading, spacing: 2) {
                Text(resource.title).font(.headline)
                Text(model.snapshot.map { PerformanceFigures.summary(resource, $0) } ?? " ")
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct ResourceDetail: View {
    let resource: PerformanceResource
    let model: LiveModel
    let motion: GraphMotion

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

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(resource.title).font(.title2.bold())
                Spacer()
                if resource.lines.count > 1 { legend }
            }
            VStack(spacing: 4) {
                caption(axisName, resource.format(resource.top(model.history, motion)))
                HistoryGraph(resource: resource, history: model.history, motion: motion, isLarge: true)
                    .frame(minHeight: 120)
                caption("60 seconds", "0")
            }
            if let snapshot = model.snapshot { figures(snapshot) }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var axisName: String {
        switch resource {
        case .cpu: "% Utilisation"
        case .memory: "% Memory used"
        case .disk, .network: "Throughput"
        }
    }

    private func caption(_ left: String, _ right: String) -> some View {
        HStack {
            Text(left)
            Spacer()
            Text(right).monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityHidden(true)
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
        let now = Int(Date.now.timeIntervalSince1970)
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 120), alignment: .topLeading)], alignment: .leading, spacing: 12
        ) {
            ForEach(PerformanceFigures.figures(resource, snapshot, now: now)) { figure in
                FigureView(label: figure.label) { Text(figure.value).monospacedDigit() }
            }
            if resource == .memory, let pressure = snapshot.system.memory?.pressure {
                FigureView(label: "Memory pressure") {
                    Label(pressure.title, systemImage: pressure.symbol)
                        .labelStyle(.titleAndIcon)
                        .symbolRenderingMode(.palette).foregroundStyle(.primary, pressure.color)
                }
            }
        }
        if resource == .network { addresses(snapshot.system.addresses) }
    }

    @ViewBuilder private func addresses(_ all: [String: InterfaceAddresses]) -> some View {
        ForEach(all.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }, id: \.key) {
            name, address in
            HStack(alignment: .top, spacing: 24) {
                FigureView(label: "Interface") { Text(InterfaceNames.shared.title(name)) }
                if !address.ipv4.isEmpty {
                    FigureView(label: "IPv4 address") { Text(address.ipv4.joined(separator: "\n")) }
                }
                if !address.ipv6.isEmpty {
                    FigureView(label: "IPv6 address") { Text(address.ipv6.joined(separator: "\n")) }
                }
            }
            .textSelection(.enabled)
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
    fileprivate var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }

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
