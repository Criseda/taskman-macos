// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import TaskManKit

/// A graph's lines, drawn once per sample and moved by Core Animation in between.
///
/// Not a `Canvas` in a `TimelineView`: redrawn once per pixel of movement it took about 19 % CPU with the page's five
/// graphs, and even without movement the app's footprint was 146 MB (2026-12-22, budgets P3 and P4).
struct GraphLines: NSViewRepresentable {
    let lines: [GraphLine]
    let color: NSColor
    let top: Double
    let history: PerformanceHistory
    let motion: GraphMotion
    let width: CGFloat

    func makeNSView(context: Context) -> GraphLinesView { GraphLinesView() }
    func updateNSView(_ view: GraphLinesView, context: Context) { view.graph = self }
}

final class GraphLinesView: NSView {
    var graph: GraphLines? { didSet { draw() } }
    /// Holds the lines, and is what moves.
    private let plot = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(plot)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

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

        // The graph's right edge in time, now and as it moves on.
        let start = CACurrentMediaTime()
        let edge = graph.motion.delayNanos.map { BenchClock.now() - $0 } ?? graph.history.points.last?.timeNanos ?? 0
        effectiveAppearance.performAsCurrentDrawingAppearance { setLines(graph, edge: edge) }

        plot.removeAnimation(forKey: "scroll")
        guard let delay = graph.motion.delayNanos else { return }
        // Longer than until the next sample, which starts a new movement from where this one is by then.
        let duration = 3 * Double(delay) / 1e9
        let scroll = CABasicAnimation(keyPath: "position.x")
        scroll.fromValue = 0
        scroll.toValue = -bounds.width * duration / Self.span
        scroll.beginTime = start
        scroll.duration = duration
        scroll.timingFunction = CAMediaTimingFunction(name: .linear)
        scroll.fillMode = .forwards
        scroll.isRemovedOnCompletion = false
        // The line moves about 20 pixels a second; more frames than this show no difference.
        scroll.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        plot.add(scroll, forKey: "scroll")
    }

    private static let span = Double(PerformanceHistory.spanNanos) / 1e9

    private func setLines(_ graph: GraphLines, edge: UInt64) {
        // Every point known by now, the ones still to scroll in included.
        let newest = graph.history.points.last?.timeNanos ?? edge
        let runs = graph.history.runs(from: edge, to: max(edge, newest))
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
        let points = run.compactMap { p -> (time: UInt64, at: CGPoint)? in
            guard let value = line.value(p) else { return nil }
            let age = (Double(edge) - Double(p.timeNanos)) / Double(PerformanceHistory.spanNanos)
            let share = min(1, max(0, value / graph.top))
            // Half the line's width inside, so 0 and 100 % are not cut off.
            return (
                p.timeNanos,
                CGPoint(x: size.width * (1 - age), y: graph.width / 2 + (size.height - graph.width) * share)
            )
        }
        guard let first = points.first, let last = points.last, points.count > 1 else { return }
        stroke.move(to: first.at)
        for (before, point) in zip(points, points.dropFirst()) {
            // Dashes start over at fixed moments. Counted from the oldest point, they would all jump along the line
            // each time that point leaves the graph.
            if line.dashed, PerformanceHistory.dashPart(before.time) != PerformanceHistory.dashPart(point.time) {
                stroke.move(to: before.at)
            }
            stroke.addLine(to: point.at)
        }
        guard !line.dashed else { return }
        area.move(to: CGPoint(x: first.at.x, y: 0))
        for point in points { area.addLine(to: point.at) }
        area.addLine(to: CGPoint(x: last.at.x, y: 0))
        area.closeSubpath()
    }
}
