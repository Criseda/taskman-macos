// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import TaskManKit

/// One line of a graph.
struct GraphLine {
    let name: String
    let value: (PerformancePoint) -> Double?
    /// The second line of a graph is dashed, as in Windows, so telling the two apart does not take colour.
    var dashed = false
}

extension PerformanceResource {
    var color: Color {
        switch self {
        case .cpu: .blue
        case .memory: .purple
        case .disk: .green
        case .network: .orange
        case .gpu: .teal
        }
    }

    var lines: [GraphLine] {
        switch self {
        case .cpu: [GraphLine(name: "Utilisation", value: \.cpuPercent)]
        case .memory: [GraphLine(name: "Memory used", value: \.memoryPercent)]
        case .disk(let id):
            [
                GraphLine(name: "Read", value: { $0.disks[id]?.readBytesPerSecond }),
                GraphLine(name: "Write", value: { $0.disks[id]?.writeBytesPerSecond }, dashed: true),
            ]
        case .network(let name):
            [
                GraphLine(name: "Receive", value: { $0.interfaces[name]?.receivedBytesPerSecond }),
                GraphLine(name: "Send", value: { $0.interfaces[name]?.sentBytesPerSecond }, dashed: true),
            ]
        case .gpu: [GraphLine(name: "Utilisation", value: \.gpuPercent)]
        }
    }

    /// The value at the top of the graph: 100 % for shares, and for throughput a round number above the busiest moment
    /// on the graph.
    func top(_ history: PerformanceHistory) -> Double {
        switch self {
        case .cpu, .memory, .gpu: 100
        case .disk, .network: PerformanceHistory.scale(peak: lines.compactMap { $0.highest(history) }.max() ?? 0)
        }
    }

    /// A value on the graph's scale.
    func format(_ value: Double) -> String {
        switch self {
        case .cpu, .memory, .gpu: PerformanceFigures.percent(value)
        case .disk, .network: ProcessFormat.rate(value)
        }
    }
}

extension GraphLine {
    func highest(_ history: PerformanceHistory) -> Double? { history.visible.compactMap(value).max() }
}

/// The last 60 seconds of one resource, of one core, or of the GPU's memory. It moves on by one step with each sample, as Windows' and
/// Activity Monitor's graphs do.
struct HistoryGraph: View {
    let title: String
    let resource: PerformanceResource
    let history: PerformanceHistory
    /// Drawn instead of the resource's own lines.
    var line: GraphLine?
    /// The large graph and those with a line of their own have grid lines.
    var isLarge = false

    var body: some View {
        GraphLines(
            lines: lines, color: NSColor(resource.color), top: resource.top(history), history: history,
            width: isLarge ? 2 : 1
        )
        .background {
            if isLarge || line != nil { GridLines().stroke(.primary.opacity(isLarge ? 0.1 : 0.08), lineWidth: 1) }
        }
        .background(resource.color.opacity(0.06))
        .overlay { Rectangle().strokeBorder(resource.color.opacity(0.5), lineWidth: 1) }
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel("\(title) graph, last 60 seconds")
        .accessibilityValue(spoken)
    }

    private var lines: [GraphLine] { line.map { [$0] } ?? resource.lines }

    private var spoken: String {
        guard let last = history.points.last else { return "No data yet" }
        return lines.map { line in
            let now = line.value(last) ?? 0
            let highest = line.highest(history) ?? 0
            return "\(line.name) \(resource.format(now)), highest \(resource.format(highest))"
        }.joined(separator: "; ")
    }
}

/// The large graph's steps: tenths of its height, and every 10 seconds.
enum GraphGrid {
    static let rows = 10
    static let columns = 6
    static let secondsPerColumn = 10
}

private struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // In a small graph every second line, 20 %: closer ones would run together.
        let step = rect.height / CGFloat(GraphGrid.rows) >= 6 ? 1 : 2
        for i in stride(from: step, to: GraphGrid.rows, by: step) {
            let y = (rect.height * CGFloat(i) / CGFloat(GraphGrid.rows)).rounded()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y))
        }
        for i in 1..<GraphGrid.columns {
            let x = (rect.width * CGFloat(i) / CGFloat(GraphGrid.columns)).rounded()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: rect.height))
        }
        return path
    }
}

/// The values of the grid's horizontal lines, beside the graph. Every second one, or fewer, where all do not fit.
struct ValueLabels: View {
    let resource: PerformanceResource
    let top: Double

    private func label(_ value: Double) -> String {
        switch resource {
        case .cpu, .memory, .gpu: PerformanceFigures.percent(value)
        case .disk, .network: PerformanceFigures.scaleRate(value)
        }
    }

    var body: some View {
        GeometryReader { space in
            let row = space.size.height / CGFloat(GraphGrid.rows)
            let step = [1, 2, 5].first { row * CGFloat($0) >= 13 } ?? GraphGrid.rows
            ForEach(Array(stride(from: 0, through: GraphGrid.rows, by: step)), id: \.self) { i in
                Text(label(top * Double(i) / Double(GraphGrid.rows)))
                    .lineLimit(1).fixedSize()
                    .frame(width: space.size.width, alignment: .leading)
                    .position(x: space.size.width / 2, y: space.size.height - row * CGFloat(i))
            }
        }
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

/// The times of the grid's vertical lines, below the graph.
struct TimeLabels: View {
    var body: some View {
        GeometryReader { space in
            ForEach(0...GraphGrid.columns, id: \.self) { i in
                let age = (GraphGrid.columns - i) * GraphGrid.secondsPerColumn
                Text(age == 0 ? "Now" : "\(age) s")
                    .fixedSize()
                    // The outer two stay within the graph's width.
                    .frame(width: 40, alignment: i == 0 ? .leading : i == GraphGrid.columns ? .trailing : .center)
                    .position(
                        x: space.size.width * CGFloat(i) / CGFloat(GraphGrid.columns)
                            + (i == 0 ? 20 : i == GraphGrid.columns ? -20 : 0), y: space.size.height / 2)
            }
        }
        .frame(height: 14)
        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
}

/// Change Graph To → Logical Processors: a graph for each core, labelled with its type (SPEC 4.3).
struct CoreGraphs: View {
    let snapshot: Snapshot
    let history: PerformanceHistory
    private static let spacing: CGFloat = 8
    private static let label: CGFloat = 16

    var body: some View {
        let kinds = snapshot.system.coreKinds
        let percents = snapshot.systemRates?.corePercents ?? []
        GeometryReader { space in
            let columns = Self.columns(percents.count, in: space.size)
            let rows = (percents.count + columns - 1) / columns
            let height = (space.size.height + Self.spacing) / CGFloat(max(1, rows)) - Self.spacing
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                spacing: Self.spacing
            ) {
                ForEach(percents.indices, id: \.self) { core in
                    let kind = kinds.flatMap { $0.indices.contains(core) ? $0[core] : nil }
                    VStack(spacing: 2) {
                        HStack {
                            Text("CPU \(core)" + (kind.map { " (\($0.rawValue))" } ?? ""))
                            Spacer(minLength: 0)
                            Text(PerformanceFigures.percent(percents[core])).monospacedDigit()
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .frame(height: Self.label - 2)
                        .accessibilityHidden(true)
                        HistoryGraph(
                            title: "CPU \(core)" + (kind.map { ", \($0.name.lowercased()) core" } ?? ""),
                            resource: .cpu, history: history,
                            line: GraphLine(
                                name: "Utilisation",
                                value: { $0.corePercents.indices.contains(core) ? $0.corePercents[core] : nil }))
                    }
                    .frame(height: max(Self.label + 10, height))
                }
            }
        }
    }

    /// As many columns as give the largest graphs about twice as wide as high.
    static func columns(_ count: Int, in size: CGSize) -> Int {
        func graph(_ columns: Int) -> CGFloat {
            let rows = CGFloat((count + columns - 1) / columns)
            let width = (size.width + spacing) / CGFloat(columns) - spacing
            let height = (size.height + spacing) / rows - spacing - label
            return min(width / 2, height)
        }
        return (1...max(1, count)).max { graph($0) < graph($1) } ?? 1
    }
}
