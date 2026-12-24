// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// A graph's lines, as Core Animation shapes that change once per sample.
///
/// Not a `Canvas`: with the page's graphs in canvases the app's footprint was 146 MB, against 29 MB with these
/// (2026-12-22, budget P4).
struct GraphLines: NSViewRepresentable {
    let lines: [GraphLine]
    let color: NSColor
    let top: Double
    let history: PerformanceHistory
    let width: CGFloat

    func makeNSView(context: Context) -> GraphLinesView { GraphLinesView() }
    func updateNSView(_ view: GraphLinesView, context: Context) { view.graph = self }
}

final class GraphLinesView: NSView {
    var graph: GraphLines? { didSet { draw() } }
    private let plot = CALayer()
    /// The length of the line for a single sample.
    private static let lone: CGFloat = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(plot)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Clicks go to the SwiftUI view around it, which has the menu.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        draw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        draw()
    }

    private func draw() {
        guard let graph, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        defer { CATransaction.commit() }
        CATransaction.setDisableActions(true)

        effectiveAppearance.performAsCurrentDrawingAppearance { setLines(graph) }
    }

    private func setLines(_ graph: GraphLines) {
        // The newest point is at the right edge.
        let edge = graph.history.points.last?.timeNanos ?? 0
        let runs = graph.history.runs()
        while plot.sublayers?.count ?? 0 < graph.lines.count * 2 { plot.addSublayer(CAShapeLayer()) }
        let layers = plot.sublayers as? [CAShapeLayer] ?? []
        for layer in layers[(graph.lines.count * 2)...] { layer.path = nil }

        for (index, line) in graph.lines.enumerated() {
            let area = CGMutablePath()
            let stroke = CGMutablePath()
            for run in runs { add(run, line, graph, edge: edge, area: area, stroke: stroke) }
            let areaLayer = layers[index * 2]
            areaLayer.path = area
            areaLayer.fillColor = graph.color.withAlphaComponent(0.15).cgColor
            areaLayer.strokeColor = nil
            let strokeLayer = layers[index * 2 + 1]
            strokeLayer.path = stroke
            strokeLayer.fillColor = nil
            strokeLayer.strokeColor = graph.color.cgColor
            strokeLayer.lineWidth = graph.width
            strokeLayer.lineJoin = .round
            strokeLayer.lineDashPattern = line.dashed ? [4, 3] : nil
        }
    }

    private func add(
        _ run: [PerformancePoint], _ line: GraphLine, _ graph: GraphLines, edge: UInt64, area: CGMutablePath,
        stroke: CGMutablePath
    ) {
        let size = bounds.size
        var points: [(time: UInt64, at: CGPoint)] = []
        for p in run {
            // Not there at the time, such as an unplugged network adapter: a gap, not a line across it.
            guard let value = line.value(p) else {
                add(points, dashed: line.dashed, area: area, stroke: stroke)
                points = []
                continue
            }
            let age = Double(edge - min(edge, p.timeNanos)) / Double(PerformanceHistory.spanNanos)
            let share = min(1, max(0, value / graph.top))
            // Half the line's width inside, so 0 and 100 % are not cut off.
            points.append(
                (
                    p.timeNanos,
                    CGPoint(x: size.width * (1 - age), y: graph.width / 2 + (size.height - graph.width) * share)
                ))
        }
        add(points, dashed: line.dashed, area: area, stroke: stroke)
    }

    private func add(_ points: [(time: UInt64, at: CGPoint)], dashed: Bool, area: CGMutablePath, stroke: CGMutablePath)
    {
        var points = points
        // A sample on its own, such as Refresh Now while Paused: a short level line, or it would not show at all.
        if points.count == 1 {
            points.insert((points[0].time, CGPoint(x: points[0].at.x - Self.lone, y: points[0].at.y)), at: 0)
        }
        guard let first = points.first, let last = points.last else { return }
        stroke.move(to: first.at)
        for (before, point) in zip(points, points.dropFirst()) {
            // Dashes start over at fixed moments. Counted from the oldest point, they would all jump along the line
            // each time that point leaves the graph.
            if dashed, PerformanceHistory.dashPart(before.time) != PerformanceHistory.dashPart(point.time) {
                stroke.move(to: before.at)
            }
            stroke.addLine(to: point.at)
        }
        guard !dashed else { return }
        area.move(to: CGPoint(x: first.at.x, y: 0))
        for point in points { area.addLine(to: point.at) }
        area.addLine(to: CGPoint(x: last.at.x, y: 0))
        area.closeSubpath()
    }
}
