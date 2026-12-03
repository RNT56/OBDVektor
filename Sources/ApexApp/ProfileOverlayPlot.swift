import ApexCore
import SwiftUI

/// Precision dual-trace Canvas overlay plot comparing a candidate definition's decoded samples
/// against its reference telemetry signal (OBD-II / F4xx) and optional marked stimulus window.
struct ProfileOverlayPlot: View {
    let overlay: ValidationOverlaySeries
    let candidateLabel: String
    let candidateUnit: String?
    let candidateDecimals: Int
    let correlation: Double?

    @State private var hoverFraction: CGFloat?

    private static let referenceTint = Palette.cyan

    private var timeBounds: (start: Date, end: Date)? {
        let candTimes = overlay.candidatePoints.map(\.timestamp)
        let refTimes = overlay.referencePoints.map(\.timestamp)
        var all = candTimes
        if !candTimes.isEmpty, let cMin = candTimes.min(), let cMax = candTimes.max() {
            // Clip reference display around candidate window (+15% margin) so the comparison stays razor-sharp.
            let pad = max(cMax.timeIntervalSince(cMin) * 0.15, 4.0)
            let clippedRef = refTimes.filter { $0 >= cMin.addingTimeInterval(-pad) && $0 <= cMax.addingTimeInterval(pad) }
            all.append(contentsOf: clippedRef)
        } else {
            all.append(contentsOf: refTimes)
        }
        if let s = overlay.stimulusStart { all.append(s) }
        if let e = overlay.stimulusEnd { all.append(e) }
        guard let minT = all.min(), let maxT = all.max() else { return nil }
        if maxT.timeIntervalSince(minT) < 0.5 {
            return (minT.addingTimeInterval(-1), maxT.addingTimeInterval(1))
        }
        return (minT, maxT)
    }

    private var visibleReferencePoints: [ValidationPoint] {
        guard let bounds = timeBounds else { return [] }
        return overlay.referencePoints.filter { $0.timestamp >= bounds.start && $0.timestamp <= bounds.end }
    }

    private func valueRange(for points: [ValidationPoint]) -> ClosedRange<Double> {
        let values = points.map(\.value).filter(\.isFinite)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let span = hi - lo
        if span < 1e-6 {
            let pad = max(abs(lo) * 0.1, 1.0)
            return (lo - pad)...(hi + pad)
        }
        let pad = span * 0.12
        return (lo - pad)...(hi + pad)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            if overlay.candidatePoints.isEmpty && overlay.referencePoints.isEmpty {
                emptyPlot
            } else {
                plotSurface
            }
        }
        .padding(14)
        .background(Palette.bg.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line.opacity(0.75)) }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            InstrumentCaption(ProfileCopy.text("plot.title"))
            Spacer(minLength: 6)
            legendDot(color: Palette.accent, label: ProfileCopy.text("plot.candidate"))
            if !visibleReferencePoints.isEmpty {
                legendDot(color: Self.referenceTint, label: overlay.referenceLabel ?? ProfileCopy.text("plot.reference"))
            }
            if overlay.stimulusStart != nil && overlay.stimulusEnd != nil {
                legendDot(color: Palette.amber, label: ProfileCopy.text("plot.stimulusWindow"))
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
    }

    private var emptyPlot: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Palette.muted.opacity(0.7))
            Text(ProfileCopy.text("plot.empty"))
                .font(.system(size: 11))
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 156)
    }

    private var plotSurface: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                let hasRef = !visibleReferencePoints.isEmpty
                let leftGutter: CGFloat = 52
                let rightGutter: CGFloat = hasRef ? 52 : 10
                let plot = CGRect(
                    x: leftGutter,
                    y: 12,
                    width: max(geometry.size.width - leftGutter - rightGutter, 20),
                    height: max(geometry.size.height - 32, 20)
                )
                let candRange = valueRange(for: overlay.candidatePoints)
                let refRange = valueRange(for: visibleReferencePoints)

                Canvas { context, _ in
                    guard let bounds = timeBounds else { return }
                    let spanT = max(bounds.end.timeIntervalSince(bounds.start), 0.001)
                    func xPos(_ t: Date) -> CGFloat {
                        plot.minX + plot.width * CGFloat(t.timeIntervalSince(bounds.start) / spanT)
                    }
                    func yPos(_ value: Double, in range: ClosedRange<Double>) -> CGFloat {
                        let norm = (value - range.lowerBound) / max(range.upperBound - range.lowerBound, 1e-9)
                        return plot.minY + plot.height * CGFloat(1.0 - norm)
                    }

                    // Horizontal grid & axis labels
                    for i in 0...3 {
                        let frac = CGFloat(i) / 3.0
                        let y = plot.minY + plot.height * frac
                        var grid = Path()
                        grid.move(to: CGPoint(x: plot.minX, y: y))
                        grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                        context.stroke(grid, with: .color(Palette.line.opacity(0.55)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 4]))

                        let cVal = candRange.upperBound - (candRange.upperBound - candRange.lowerBound) * Double(frac)
                        let cText = Text(formatAxis(cVal, decimals: candidateDecimals))
                            .font(.system(size: 8.5, design: .monospaced))
                            .foregroundStyle(Palette.accent.opacity(0.85))
                        context.draw(cText, at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)

                        if hasRef {
                            let rVal = refRange.upperBound - (refRange.upperBound - refRange.lowerBound) * Double(frac)
                            let rText = Text(formatAxis(rVal, decimals: 1))
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundStyle(Self.referenceTint.opacity(0.85))
                            context.draw(rText, at: CGPoint(x: plot.maxX + 6, y: y), anchor: .leading)
                        }
                    }

                    // Time axis labels
                    for i in 0...2 {
                        let frac = Double(i) / 2.0
                        let x = plot.minX + plot.width * CGFloat(frac)
                        let t = bounds.start.addingTimeInterval(spanT * frac)
                        let label = Text(t.formatted(.dateTime.hour().minute().second().locale(L10n.locale)))
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                        context.draw(label, at: CGPoint(x: x, y: plot.maxY + 11), anchor: i == 0 ? .leading : (i == 2 ? .trailing : .center))
                    }

                    var clipped = context
                    clipped.clip(to: Path(plot))

                    // Shaded stimulus window
                    if let stimStart = overlay.stimulusStart, let stimEnd = overlay.stimulusEnd {
                        let x1 = max(plot.minX, xPos(stimStart))
                        let x2 = min(plot.maxX, xPos(stimEnd))
                        if x2 > x1 {
                            let rect = CGRect(x: x1, y: plot.minY, width: x2 - x1, height: plot.height)
                            clipped.fill(Path(rect), with: .color(Palette.amber.opacity(0.11)))
                            for edgeX in [x1, x2] {
                                var edge = Path()
                                edge.move(to: CGPoint(x: edgeX, y: plot.minY))
                                edge.addLine(to: CGPoint(x: edgeX, y: plot.maxY))
                                clipped.stroke(edge, with: .color(Palette.amber.opacity(0.6)), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                            }
                        }
                    }

                    // Reference trace
                    if visibleReferencePoints.count >= 2 {
                        var refPath = Path()
                        for (idx, pt) in visibleReferencePoints.enumerated() {
                            let p = CGPoint(x: xPos(pt.timestamp), y: yPos(pt.value, in: refRange))
                            if idx == 0 { refPath.move(to: p) } else { refPath.addLine(to: p) }
                        }
                        clipped.stroke(refPath, with: .color(Self.referenceTint.opacity(0.85)),
                                       style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round, dash: [4, 3]))
                    }

                    // Candidate trace + gradient fill
                    if !overlay.candidatePoints.isEmpty {
                        var candPath = Path()
                        var firstPt: CGPoint?
                        var lastPt: CGPoint?
                        for (idx, pt) in overlay.candidatePoints.enumerated() {
                            let p = CGPoint(x: xPos(pt.timestamp), y: yPos(pt.value, in: candRange))
                            if idx == 0 {
                                candPath.move(to: p)
                                firstPt = p
                            } else {
                                candPath.addLine(to: p)
                            }
                            lastPt = p
                        }
                        if let firstPt, let lastPt, overlay.candidatePoints.count >= 2 {
                            var fill = candPath
                            fill.addLine(to: CGPoint(x: lastPt.x, y: plot.maxY))
                            fill.addLine(to: CGPoint(x: firstPt.x, y: plot.maxY))
                            fill.closeSubpath()
                            clipped.fill(fill, with: .linearGradient(
                                Gradient(colors: [Palette.accent.opacity(0.16), .clear]),
                                startPoint: CGPoint(x: 0, y: plot.minY),
                                endPoint: CGPoint(x: 0, y: plot.maxY)
                            ))
                            clipped.stroke(candPath, with: .color(Palette.accent),
                                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        }
                        // Sample markers for sparse captures
                        if overlay.candidatePoints.count <= 24 {
                            for pt in overlay.candidatePoints {
                                let p = CGPoint(x: xPos(pt.timestamp), y: yPos(pt.value, in: candRange))
                                clipped.fill(Path(ellipseIn: CGRect(x: p.x - 2.3, y: p.y - 2.3, width: 4.6, height: 4.6)), with: .color(Palette.accent))
                            }
                        } else if let lastPt {
                            clipped.fill(Path(ellipseIn: CGRect(x: lastPt.x - 2.8, y: lastPt.y - 2.8, width: 5.6, height: 5.6)), with: .color(Palette.accent))
                        }
                    }

                    // Interactive hover cursor
                    if let hoverFraction {
                        let cursorX = plot.minX + plot.width * hoverFraction
                        var guide = Path()
                        guide.move(to: CGPoint(x: cursorX, y: plot.minY))
                        guide.addLine(to: CGPoint(x: cursorX, y: plot.maxY))
                        clipped.stroke(guide, with: .color(Palette.text.opacity(0.55)), style: StrokeStyle(lineWidth: 0.8, dash: [2, 2]))
                        let t = bounds.start.addingTimeInterval(spanT * Double(hoverFraction))
                        if let nearestC = nearestSample(to: t, in: overlay.candidatePoints) {
                            let p = CGPoint(x: xPos(nearestC.timestamp), y: yPos(nearestC.value, in: candRange))
                            let ring = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                            clipped.fill(ring, with: .color(Palette.panel))
                            clipped.stroke(ring, with: .color(Palette.accent), lineWidth: 1.6)
                        }
                        if let nearestR = nearestSample(to: t, in: visibleReferencePoints) {
                            let p = CGPoint(x: xPos(nearestR.timestamp), y: yPos(nearestR.value, in: refRange))
                            let ring = Path(ellipseIn: CGRect(x: p.x - 3.2, y: p.y - 3.2, width: 6.4, height: 6.4))
                            clipped.fill(ring, with: .color(Palette.panel))
                            clipped.stroke(ring, with: .color(Self.referenceTint), lineWidth: 1.4)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        guard plot.width > 0, loc.x >= plot.minX, loc.x <= plot.maxX else { hoverFraction = nil; return }
                        hoverFraction = min(max((loc.x - plot.minX) / plot.width, 0), 1)
                    case .ended:
                        hoverFraction = nil
                    }
                }
            }
            .frame(height: 162)

            cursorHUD
        }
    }

    @ViewBuilder private var cursorHUD: some View {
        if let bounds = timeBounds {
            let targetDate: Date = hoverFraction.map { frac in
                bounds.start.addingTimeInterval(bounds.end.timeIntervalSince(bounds.start) * Double(frac))
            } ?? (overlay.candidatePoints.last?.timestamp ?? bounds.end)
            let candPt = nearestSample(to: targetDate, in: overlay.candidatePoints)
            let refPt = nearestSample(to: targetDate, in: visibleReferencePoints)

            HStack(spacing: 12) {
                if let candPt {
                    HStack(spacing: 5) {
                        Circle().fill(Palette.accent).frame(width: 5, height: 5)
                        Text(formatValue(candPt.value, unit: candidateUnit, decimals: candidateDecimals))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.text)
                    }
                }
                if let refPt {
                    HStack(spacing: 5) {
                        Circle().fill(Self.referenceTint).frame(width: 5, height: 5)
                        Text(formatValue(refPt.value, unit: overlay.referenceUnit, decimals: 1))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Self.referenceTint)
                    }
                }
                Spacer(minLength: 4)
                if let r = correlation {
                    Text("r = " + L10n.number(r, decimals: 2))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(abs(r) >= 0.85 ? Palette.accent : Palette.muted)
                }
                Text(targetDate.formatted(.dateTime.hour().minute().second().locale(L10n.locale)))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Palette.panel.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func nearestSample(to date: Date, in points: [ValidationPoint]) -> ValidationPoint? {
        points.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    private func formatAxis(_ value: Double, decimals: Int) -> String {
        if abs(value) >= 10_000 { return L10n.number(value, decimals: 0) }
        return L10n.number(value, decimals: min(decimals, 2))
    }

    private func formatValue(_ value: Double, unit: String?, decimals: Int) -> String {
        let num = L10n.number(value, decimals: decimals)
        return unit.map { "\(num) \($0)" } ?? num
    }
}
