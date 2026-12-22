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
        }
    }

    var lines: [GraphLine] {
        switch self {
        case .cpu: [GraphLine(name: "Utilisation", value: \.cpuPercent)]
        case .memory: [GraphLine(name: "Memory used", value: \.memoryPercent)]
        case .disk:
            [
                GraphLine(name: "Read", value: \.diskReadBytesPerSecond),
                GraphLine(name: "Write", value: \.diskWriteBytesPerSecond, dashed: true),
            ]
        case .network:
            [
                GraphLine(name: "Receive", value: \.networkReceivedBytesPerSecond),
                GraphLine(name: "Send", value: \.networkSentBytesPerSecond, dashed: true),
            ]
        }
    }

    /// The value at the top of the graph: 100 % for shares, and for throughput a round number above the busiest moment
    /// on the graph.
    func top(_ history: PerformanceHistory, _ motion: GraphMotion) -> Double {
        switch self {
        case .cpu, .memory: return 100
        case .disk, .network:
            let peak = lines.compactMap { highest($0, history, motion) }.max()
            return PerformanceHistory.scale(peak: peak ?? 0)
        }
    }

    func highest(_ line: GraphLine, _ history: PerformanceHistory, _ motion: GraphMotion) -> Double? {
        history.visible(delayNanos: motion.delayNanos ?? 0).compactMap(line.value).max()
    }
}

/// How a graph moves.
struct GraphMotion: Equatable {
    /// The graph runs this far behind the clock, so the newest point is already known when it scrolls in and the line
    /// moves smoothly from one sample to the next (SPEC 4.3). Nil holds the graph at its newest point.
    var delayNanos: UInt64?

    /// Holds still while Paused or out of sight, and steps once per sample when the user asked macOS to reduce motion.
    @MainActor
    init(model: LiveModel, reduceMotion: Bool) {
        guard model.visible, !reduceMotion, let interval = model.speed.interval else { return }
        delayNanos = model.history.delayNanos(updateInterval: interval)
    }
}

/// The last 60 seconds of one resource, scrolling to the left.
struct HistoryGraph: View {
    let resource: PerformanceResource
    let history: PerformanceHistory
    let motion: GraphMotion
    /// The large graph has grid lines.
    var isLarge = false

    var body: some View {
        GraphLines(
            lines: resource.lines, color: NSColor(resource.color), top: resource.top(history, motion), history: history,
            motion: motion, width: isLarge ? 2 : 1
        )
        .background { if isLarge { GridLines().stroke(.primary.opacity(0.1), lineWidth: 1) } }
        .background(resource.color.opacity(0.06))
        .overlay { Rectangle().strokeBorder(resource.color.opacity(0.5), lineWidth: 1) }
        .accessibilityElement()
        .accessibilityLabel("\(resource.title) graph, last 60 seconds")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        guard let last = history.points.last else { return "No data yet" }
        return resource.lines.map { line in
            let now = line.value(last) ?? 0
            let highest = resource.highest(line, history, motion) ?? 0
            return "\(line.name) \(resource.format(now)), highest \(resource.format(highest))"
        }.joined(separator: "; ")
    }
}

/// Quarters of the graph's height.
private struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 1..<4 {
            let y = (rect.height * CGFloat(i) / 4).rounded()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return path
    }
}

extension PerformanceResource {
    /// A value on the graph's scale.
    func format(_ value: Double) -> String {
        switch self {
        case .cpu, .memory: PerformanceFigures.percent(value)
        case .disk, .network: ProcessFormat.rate(value)
        }
    }
}
