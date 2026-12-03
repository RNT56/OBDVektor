import ApexCore
import SwiftUI

struct InstrumentTracePlot: View {
    @Environment(\.focusChartHeight) private var focusHeight
    let series: TraceSeries
    let cursor: Date?
    let reference: Date?
    let tint: Color
    let decimals: Int
    var filled = false
    var onInspect: (Date) -> Void
    var onLeave: () -> Void
    var onReference: (Date) -> Void

    var body: some View {
        GeometryReader { geometry in
            let labels = axisLabels
            let gutter = min(max(CGFloat(labels.map(\.count).max() ?? 5) * (focusHeight == nil ? 6.4 : 7.8) + 13, 54), 116)
            let plot = CGRect(x: 0, y: 9, width: max(geometry.size.width - gutter, 1), height: max(geometry.size.height - 34, 1))
            Canvas { context, _ in
                drawGrid(context: &context, plot: plot, labels: labels)
                var traceContext = context
                traceContext.clip(to: Path(plot))
                drawTrace(context: &traceContext, plot: plot)
                if let reference { drawCursor(reference, context: &traceContext, plot: plot, isReference: true) }
                if let cursor { drawCursor(cursor, context: &traceContext, plot: plot, isReference: false) }
            }
            .overlay {
                if series.points.isEmpty {
                    Text(ChartStudio.text("plot.empty"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .frame(width: plot.width, height: plot.height)
                        .offset(y: plot.minY)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    guard plot.contains(location) else { onLeave(); return }
                    onInspect(date(at: location.x, plot: plot))
                case .ended: onLeave()
                }
            }
            .onTapGesture { location in
                guard plot.contains(location) else { return }
                let requested = date(at: location.x, plot: plot)
                if let measured = series.sample(at: requested) { onReference(measured.timestamp) }
            }
        }
    }

    private func drawGrid(context: inout GraphicsContext, plot: CGRect, labels: [String]) {
        for index in 0...3 {
            let y = plot.minY + plot.height * CGFloat(index) / 3
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(line, with: .color(Palette.line), style: StrokeStyle(lineWidth: index == 3 ? 1 : 0.75,
                                                                                 dash: index == 3 ? [] : [3, 4]))
            let label = Text(labels[index]).font(.system(size: focusHeight == nil ? 10 : 12, design: .monospaced)).foregroundStyle(Palette.muted)
            context.draw(label, at: CGPoint(x: plot.maxX + 8, y: y), anchor: .leading)
        }
        for index in 0...2 {
            let x = plot.minX + plot.width * CGFloat(index) / 2
            let timestamp = series.start.addingTimeInterval(series.end.timeIntervalSince(series.start) * Double(index) / 2)
            let label = Text(ChartStudio.time(timestamp)).font(.system(size: focusHeight == nil ? 10 : 12, design: .monospaced)).foregroundStyle(Palette.muted)
            context.draw(label, at: CGPoint(x: x, y: plot.maxY + 15), anchor: index == 0 ? .leading : index == 2 ? .trailing : .center)
        }
    }

    private func drawTrace(context: inout GraphicsContext, plot: CGRect) {
        var line = Path()
        var first: CGPoint?
        var last: CGPoint?
        var segment: Int?
        for indexed in series.plotPoints {
            let position = point(indexed.sample, plot: plot)
            if segment != indexed.segment {
                drawSegment(line, first: first, last: last, context: &context, plot: plot)
                line = Path()
                line.move(to: position)
                first = position
                segment = indexed.segment
            } else { line.addLine(to: position) }
            last = position
        }
        drawSegment(line, first: first, last: last, context: &context, plot: plot)
        if cursor == nil, let sample = series.points.last {
            let position = point(sample, plot: plot)
            context.fill(Path(ellipseIn: CGRect(x: position.x - 2, y: position.y - 2, width: 4, height: 4)), with: .color(tint))
        }
    }

    private func drawSegment(_ line: Path, first: CGPoint?, last: CGPoint?, context: inout GraphicsContext, plot: CGRect) {
        guard let first, let last else { return }
        if filled, first != last {
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: plot.maxY))
            area.addLine(to: CGPoint(x: first.x, y: plot.maxY))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.13), .clear]),
                startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
        }
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if first == last {
            context.fill(Path(ellipseIn: CGRect(x: first.x - 1.7, y: first.y - 1.7, width: 3.4, height: 3.4)), with: .color(tint))
        }
    }

    private func drawCursor(_ date: Date, context: inout GraphicsContext, plot: CGRect, isReference: Bool) {
        let x = x(date, plot: plot)
        var guide = Path()
        guide.move(to: CGPoint(x: x, y: plot.minY))
        guide.addLine(to: CGPoint(x: x, y: plot.maxY))
        context.stroke(guide, with: .color(isReference ? tint.opacity(0.4) : Palette.text.opacity(0.65)),
                       style: StrokeStyle(lineWidth: 0.8, dash: isReference ? [5, 4] : [2, 3]))
        guard let sample = series.sample(at: date) else { return }
        let position = point(sample, plot: plot)
        let marker = Path(ellipseIn: CGRect(x: position.x - 3, y: position.y - 3, width: 6, height: 6))
        context.fill(marker, with: .color(Palette.panel))
        context.stroke(marker, with: .color(tint), lineWidth: 1.4)
    }

    private func point(_ sample: PlotSample, plot: CGRect) -> CGPoint {
        let range = series.bounds
        return CGPoint(x: x(sample.timestamp, plot: plot),
                       y: plot.minY + plot.height * (1 - (sample.value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }
    private func x(_ date: Date, plot: CGRect) -> CGFloat {
        plot.minX + plot.width * date.timeIntervalSince(series.start) / max(series.end.timeIntervalSince(series.start), 0.001)
    }
    private func date(at x: CGFloat, plot: CGRect) -> Date {
        let fraction = min(max((x - plot.minX) / plot.width, 0), 1)
        return series.start.addingTimeInterval(series.end.timeIntervalSince(series.start) * fraction)
    }
    private var axisLabels: [String] {
        let range = series.bounds
        let spread = range.upperBound - range.lowerBound
        let places = min(8, max(decimals, Int(ceil(-log10(max(spread / 3, 0.000_000_000_001))))))
        return (0...3).map { index in
            let value = range.upperBound - spread * Double(index) / 3
            if abs(value) >= 100_000 || abs(value) > 0 && abs(value) < 0.0001 {
                return value.formatted(.number.precision(.significantDigits(3)).notation(.scientific).locale(L10n.locale))
            }
            return L10n.number(value, decimals: places)
        }
    }

}

struct ChartFreshnessLabel: View {
    @Environment(\.focusChartHeight) private var focusHeight
    let freshness: ChartFreshness
    let timestamp: Date?
    let now: Date
    let tint: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text(freshness.title)
            if timestamp != nil { Text("·"); Text(ChartStudio.age(timestamp, now: now)) }
        }
        .font(.system(size: focusHeight == nil ? 10 : 12, design: .monospaced))
        .foregroundStyle(color)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .help(timestamp.map { ChartStudio.format("received.at", ChartStudio.time($0, precision: true)) } ?? freshness.title)
    }
    private var color: Color {
        switch freshness {
        case .receiving: tint
        case .delayed: Palette.amber
        case .paused, .waiting, .disconnected: Palette.muted
        }
    }
}
