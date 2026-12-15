import AppKit
import SwiftUI

struct TrendChart: NSViewRepresentable {
    enum Metric { case cpu, pressure }

    let points: [TrendPoint]
    let metric: Metric
    var horizon: Double = 900
    var cpuScale: Double = 100

    func makeNSView(context: Context) -> Plot {
        Plot(frame: .zero)
    }

    func updateNSView(_ plot: Plot, context: Context) {
        plot.update(points: points, metric: metric, horizon: horizon, cpuScale: cpuScale)
    }

    final class Plot: NSView {
        private var points: [TrendPoint] = []
        private var metric = Metric.cpu
        private var horizon: Double = 0
        private var cpuScale: Double = 0

        override var isFlipped: Bool { true }

        func update(points: [TrendPoint], metric: Metric, horizon: Double, cpuScale: Double) {
            guard self.points != points || self.metric != metric || self.horizon != horizon ||
                    self.cpuScale != cpuScale else { return }
            self.points = points
            self.metric = metric
            self.horizon = horizon
            self.cpuScale = cpuScale
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel(metric == .cpu ? "CPU 趋势" : "内存压力趋势")
            needsDisplay = true
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.16).cgColor)
            context.setLineWidth(1)
            for fraction in [0.1, 0.5, 0.9] {
                let y = bounds.height * fraction
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: bounds.width, y: y))
            }
            context.strokePath()
            guard let end = points.last?.date, horizon > 0, cpuScale > 0 else { return }

            context.setLineWidth(1.6)
            var previous: (location: CGPoint, sample: TrendPoint)?
            for sample in points where end.timeIntervalSince(sample.date) <= horizon {
                let value = metric == .cpu ? sample.cpu.map { $0 / cpuScale } : sample.pressure.chartValue
                guard let value else {
                    if metric == .pressure || previous.map({ sample.date.timeIntervalSince($0.sample.date) > 12 }) == true {
                        previous = nil
                    }
                    continue
                }
                let point = CGPoint(x: (1 - end.timeIntervalSince(sample.date) / horizon) * bounds.width,
                                    y: (1 - min(1, max(0, value))) * bounds.height)
                let tint = metric == .cpu ? NSColor.controlAccentColor : NSColor(sample.pressure.tint)
                if let prior = previous, metric == .pressure || sample.date.timeIntervalSince(prior.sample.date) <= 15 {
                    var start = prior.location
                    if metric == .pressure {
                        let elbow = CGPoint(x: point.x, y: start.y)
                        stroke(from: start, to: elbow, color: NSColor(prior.sample.pressure.tint), in: context)
                        start = elbow
                    }
                    stroke(from: start, to: point, color: tint, in: context)
                } else {
                    context.setFillColor(tint.cgColor)
                    context.fillEllipse(in: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3))
                }
                previous = (point, sample)
            }
        }

        private func stroke(from start: CGPoint, to end: CGPoint, color: NSColor, in context: CGContext) {
            context.setStrokeColor(color.cgColor)
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
        }
    }
}
