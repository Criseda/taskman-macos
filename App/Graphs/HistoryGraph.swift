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
    /// of the last minute.
    func top(_ history: PerformanceHistory) -> Double {
        switch self {
        case .cpu, .memory: return 100
        case .disk, .network:
            let start = (history.points.last?.timeNanos ?? 0).subtractingClamped(PerformanceHistory.spanNanos)
            let recent = history.points.lazy.filter { $0.timeNanos >= start }
            return PerformanceHistory.scale(
                peak: recent.map { p in lines.compactMap { $0.value(p) }.max() ?? 0 }.max() ?? 0)
        }
    }
}

extension UInt64 {
    fileprivate func subtractingClamped(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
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
        // Beyond the interval: the time a pass takes and the tolerance of the sampler's sleep.
        delayNanos = UInt64(interval / .nanoseconds(1)) + 100_000_000
    }
}

/// The last 60 seconds of one resource, scrolling to the left.
struct HistoryGraph: View {
    let resource: PerformanceResource
    let history: PerformanceHistory
    let motion: GraphMotion
    /// The large graph has grid lines.
    var isLarge = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        let top = resource.top(history)
        GeometryReader { space in
            if let delay = motion.delayNanos {
                // Drawn once per pixel it moves: the most the eye can follow, for the least CPU (budget P3).
                let step = 60 / Double(max(60, space.size.width * scale))
                TimelineView(.animation(minimumInterval: step)) { timeline in
                    canvas(top: top, date: timeline.date, edge: BenchClock.now() - delay)
                }
            } else {
                canvas(top: top, date: .distantPast, edge: history.points.last?.timeNanos ?? 0)
            }
        }
        .background(resource.color.opacity(0.06))
        .overlay { Rectangle().strokeBorder(resource.color.opacity(0.5), lineWidth: 1) }
        .accessibilityElement()
        .accessibilityLabel("\(resource.title) graph, last 60 seconds")
        .accessibilityValue(spoken)
    }

    /// `date` changes with each frame, so the canvas is drawn again.
    private func canvas(top: Double, date: Date, edge: UInt64) -> some View {
        Canvas { context, size in
            _ = date
            if isLarge { drawGrid(context, size) }
            let runs = history.runs(endingAt: edge)
            for line in resource.lines { draw(line, runs, top: top, edge: edge, context, size) }
        }
    }

    private func drawGrid(_ context: GraphicsContext, _ size: CGSize) {
        var grid = Path()
        for i in 1..<4 {
            let y = (size.height * CGFloat(i) / 4).rounded()
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(grid, with: .color(.primary.opacity(0.1)), lineWidth: 1)
    }

    private func draw(
        _ line: GraphLine, _ runs: [[PerformancePoint]], top: Double, edge: UInt64, _ context: GraphicsContext,
        _ size: CGSize
    ) {
        let width = isLarge ? 2.0 : 1.0
        func position(_ point: PerformancePoint, _ value: Double) -> CGPoint {
            let age = (Double(edge) - Double(point.timeNanos)) / Double(PerformanceHistory.spanNanos)
            // Half the line's width inside, so 0 and 100 % are not cut off.
            let share = min(1, max(0, value / top))
            return CGPoint(x: size.width * (1 - age), y: size.height - width / 2 - (size.height - width) * share)
        }
        for run in runs {
            let points = run.compactMap { p in line.value(p).map { position(p, $0) } }
            guard let first = points.first, let last = points.last, points.count > 1 else { continue }
            var path = Path()
            path.addLines(points)
            if !line.dashed {
                var area = path
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .color(resource.color.opacity(0.15)))
            }
            context.stroke(
                path, with: .color(resource.color),
                style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: line.dashed ? [4, 3] : []))
        }
    }

    private var spoken: String {
        guard let last = history.points.last else { return "No data yet" }
        return resource.lines.map { line in
            let now = line.value(last) ?? 0
            let highest = history.points.compactMap(line.value).max() ?? 0
            return "\(line.name) \(resource.format(now)), highest \(resource.format(highest))"
        }.joined(separator: "; ")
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
