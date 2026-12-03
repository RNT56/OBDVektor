import ApexCore
import SwiftUI

struct MetricStrip: View {
    var twoColumns = false
    @EnvironmentObject private var store: Workbench
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cache = ChartSeriesCache()
    private var metrics: [TelemetryMetric] {
        let preferred = store.trackedMetrics
        let available = store.visibleMetrics
        guard !available.isEmpty else { return store.status.isConnected ? [] : Array(preferred.prefix(4)) }
        return Array((preferred.filter(available.contains) + available.filter { !preferred.contains($0) }).prefix(4))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let now = max(timeline.date, Date())
            if twoColumns {
                grid(now: now)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ForEach(metrics) { metric in metricCard(metric, now: now).frame(minWidth: 170) }
                    }
                    grid(now: now)
                }
            }
        }
    }

    private func grid(now: Date) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            ForEach(metrics) { metric in metricCard(metric, now: now) }
        }
    }

    private func metricCard(_ metric: TelemetryMetric, now: Date) -> some View {
        let selected = store.selectedMetric == metric
        let ink = Palette.signal(metric)
        let end = store.chartEnd(at: now, for: metric)
        let series = cache.series(key: metric.rawValue, samples: store.history[metric] ?? [], start: end.addingTimeInterval(-35), end: end,
                                  metricUnits: store.metricUnits, unitRevision: store.unitsRevision, breaks: store.traceBreaks(for: metric)) { store.displayNumber($0, for: metric) }
        let freshness = ChartFreshness(connected: store.status.isConnected, paused: store.isPaused || store.pausedMetrics.contains(metric),
            latest: series.latest?.timestamp, hasCurrentMeasurement: store.readings[metric] != nil && store.metricLastUpdated[metric] == series.latest?.timestamp,
            now: now, cadence: series.cadence)
        let number = series.latest.map { L10n.number($0.value, decimals: metric.decimals) } ?? "—"
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { store.selectedMetric = metric }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: metric.symbol)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
                        .frame(width: 24, height: 24)
                        .background(colorScheme == .dark ? .clear : ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                    Text(metric.shortName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(ink)
                            .accessibilityHidden(true)
                    }
                    Text(String(format: "%02X", metric.pid)).font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(number)
                        .font(.system(size: 33, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: series.latest?.value)
                        .foregroundStyle(series.latest == nil ? Palette.muted : Palette.text)
                    Text(store.unit(metric)).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                }
                ChartFreshnessLabel(freshness: freshness, timestamp: series.latest?.timestamp, now: now, tint: ink)
                Sparkline(samples: Array(series.points.suffix(70)), color: ink, filled: true, end: end, breaks: store.traceBreaks(for: metric))
                    .frame(height: 28).accessibilityHidden(true)
            }
            .padding(13)
            .background {
                Palette.panel
                if colorScheme == .light {
                    LinearGradient(colors: [ink.opacity(selected ? 0.095 : 0.041), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay {
                RoundedRectangle(cornerRadius: 15)
                    .strokeBorder(selected ? (colorScheme == .dark ? Palette.muted : ink) : Palette.line, lineWidth: selected ? 1.5 : 0.75)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(TelemetryPressStyle())
        .disabled(!store.status.isConnected || !store.supportedMetrics.contains(metric))
        .accessibilityLabel("\(metric.name), \(number) \(store.unit(metric))")
        .accessibilityValue("\(freshness.title), \(ChartStudio.age(series.latest?.timestamp, now: now))")
        .accessibilityHint(ChartStudio.text("select.signal"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct TelemetryCard: View {
    @EnvironmentObject private var store: Workbench
    @State private var window: TimeInterval = 60
    @State private var inspection = ChartInspection()
    @State private var cache = ChartSeriesCache()
    @FocusState private var chartFocused: Bool
    private var metric: TelemetryMetric { store.selectedMetric }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            content(now: max(timeline.date, Date()))
        }
        .padding(18)
        .instrumentPanel()
        .onChange(of: metric) { _, _ in inspection.clear() }
        .onChange(of: window) { _, _ in inspection.clear() }
        .onChange(of: store.status) { _, _ in inspection.clear() }
        .onChange(of: store.unitsRevision) { _, _ in inspection.clear() }
    }

    private func content(now: Date) -> some View {
        let end = inspection.frozenEnd ?? store.chartEnd(at: now, for: metric)
        let series = cache.series(key: metric.rawValue, samples: store.history[metric] ?? [], start: end.addingTimeInterval(-window), end: end,
                                  metricUnits: store.metricUnits, unitRevision: store.unitsRevision, frozen: inspection.frozenEnd != nil, breaks: store.traceBreaks(for: metric)) { store.displayNumber($0, for: metric) }
        let selected = inspection.cursor.flatMap { series.sample(at: $0) }
        let observed = inspection.cursor == nil ? series.latest : selected
        let freshness = ChartFreshness(connected: store.status.isConnected, paused: store.isPaused || store.pausedMetrics.contains(metric),
            latest: series.latest?.timestamp, hasCurrentMeasurement: store.readings[metric] != nil && store.metricLastUpdated[metric] == series.latest?.timestamp,
            now: now, cadence: series.cadence)
        let ink = Palette.signal(metric)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(ChartStudio.text("telemetry.title")).font(.system(size: 17, weight: .semibold)).foregroundStyle(Palette.text)
                    if inspection.cursor != nil {
                        Text(selected.map { ChartStudio.format("sample.at", ChartStudio.time($0.timestamp, precision: true)) } ?? ChartStudio.text("inspection.gap"))
                            .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                    } else {
                        ChartFreshnessLabel(freshness: freshness, timestamp: series.latest?.timestamp, now: now, tint: ink)
                    }
                }
                Spacer(minLength: 4)
                VectorSegments(
                    ChartStudio.text("window"), selection: $window,
                    options: [
                        VectorOption(30.0, "30 s"),
                        VectorOption(60.0, "1 min"),
                        VectorOption(300.0, "5 min")
                    ]
                )
                Button { setReference(series: series, end: end) } label: {
                    Image(systemName: inspection.reference == nil ? "pin" : "pin.slash").frame(width: 32, height: 32)
                }
                .buttonStyle(TelemetryPressStyle())
                .disabled(inspection.reference == nil && series.points.isEmpty)
                .foregroundStyle(inspection.reference == nil ? Palette.muted : ink)
                .help(ChartStudio.text(inspection.reference == nil ? "reference.set" : "inspection.clear"))
                .accessibilityLabel(ChartStudio.text(inspection.reference == nil ? "reference.set" : "inspection.clear"))
                Button { store.togglePause() } label: {
                    Image(systemName: store.isPaused ? "play.fill" : "pause.fill").font(.system(size: 11)).frame(width: 32, height: 32)
                }
                .buttonStyle(TelemetryPressStyle()).foregroundStyle(Palette.muted)
                .disabled(!store.status.isConnected)
                .help(ChartStudio.text(store.isPaused ? "acquisition.resume" : "acquisition.pause"))
                .accessibilityLabel(ChartStudio.text(store.isPaused ? "acquisition.resume" : "acquisition.pause"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    Circle().fill(ink).frame(width: 6, height: 6)
                    metricSelector.frame(minWidth: 140, idealWidth: 210, maxWidth: 260)
                    measurementOrigin
                    Spacer(minLength: 0)
                    followInspectionButton
                    measurementReadout(observed, freshness: freshness)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Circle().fill(ink).frame(width: 6, height: 6)
                        metricSelector.frame(maxWidth: .infinity)
                        measurementOrigin
                    }
                    HStack(spacing: 8) {
                        measurementReadout(observed, freshness: freshness)
                        Spacer(minLength: 0)
                        followInspectionButton
                    }
                }
            }
            InstrumentTracePlot(series: series, cursor: inspection.cursor, reference: inspection.reference, tint: ink, decimals: metric.decimals, filled: true,
                onInspect: { inspection.inspect($0, end: end) }, onLeave: { inspection.leave() }, onReference: {
                    inspection.setReference(at: $0, end: end); chartFocused = true
                })
                .frame(height: 156)
                .focusable().focused($chartFocused).focusEffectDisabled()
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(chartFocused ? ink.opacity(0.28) : .clear))
                .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end, .space, .escape]) { press in
                    handleKey(press.key, series: series, end: end)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ChartStudio.format("chart.label", metric.name, store.unit(metric)))
                .accessibilityValue(accessibilityValue(series: series, observed: observed, freshness: freshness))
                .accessibilityHint(ChartStudio.text("inspection.keyboard"))
                .accessibilityAdjustableAction { direction in
                    inspection.step(direction == .increment ? 1 : -1, timestamps: series.points.map(\.timestamp), end: end)
                }
            footer(series: series)
        }
    }

    private var metricSelector: some View {
        let metrics = store.supportedMetrics.contains(metric)
            ? store.supportedMetrics : store.supportedMetrics + [metric]
        return VectorSelect(
            ChartStudio.text("signal"), selection: $store.selectedMetric,
            options: metrics.map {
                VectorOption($0, $0.name, icon: $0.symbol, detail: String(format: "PID %02X", $0.pid))
            },
            expands: true
        )
    }

    @ViewBuilder private var measurementOrigin: some View {
        if store.status == .demo || store.isReplay {
            Text(ChartStudio.text(store.isReplay ? "mode.replay" : "mode.demo"))
                .font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Palette.muted)
        }
    }

    @ViewBuilder private var followInspectionButton: some View {
        if inspection.frozenEnd != nil {
            Button(ChartStudio.text("inspection.follow")) { inspection.clear() }
                .frame(minHeight: 32)
                .font(.system(size: 10, weight: .medium)).buttonStyle(.plain)
                .foregroundStyle(Palette.signal(metric))
        }
    }

    private func measurementReadout(_ observation: PlotSample?, freshness: ChartFreshness) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(observation.map { L10n.number($0.value, decimals: metric.decimals) } ?? "—")
                .font(.system(size: 23, weight: .medium, design: .rounded)).monospacedDigit()
                .foregroundStyle(inspection.cursor != nil || freshness == .receiving ? Palette.text : Palette.muted)
            Text(store.unit(metric)).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
        }
    }

    private func footer(series: TraceSeries) -> some View {
        HStack(spacing: 14) {
            if let reference = inspection.reference, let cursor = inspection.cursor {
                let delta = series.delta(from: reference, to: cursor)
                Text("Δ \(delta.map { L10n.number($0.value, decimals: metric.decimals) } ?? "—") \(store.unit(metric))")
                    .foregroundStyle(Palette.signal(metric))
                Text(delta.map { ChartStudio.format("delta.time", L10n.number($0.duration, decimals: 3)) } ?? ChartStudio.text("inspection.unpaired"))
                    .foregroundStyle(Palette.muted)
            } else {
                stat(ChartStudio.text("stat.min"), value: series.minimum)
                stat(ChartStudio.text("stat.mean"), value: series.mean)
                stat(ChartStudio.text("stat.max"), value: series.maximum)
            }
            Spacer(minLength: 0)
            Text(ChartStudio.text("inspection.shortcut"))
                .foregroundStyle(Palette.muted)
                .help(ChartStudio.text("inspection.keyboard"))
        }.font(.system(size: 9, weight: .medium, design: .monospaced)).monospacedDigit()
    }
    private func stat(_ label: String, value: Double?) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(Palette.muted)
            Text(value.map { L10n.number($0, decimals: metric.decimals) } ?? "—").foregroundStyle(Palette.text.opacity(0.8))
        }
    }
    private func setReference(series: TraceSeries, end: Date) {
        if inspection.reference != nil { inspection.clear(); return }
        guard let sample = inspection.cursor.flatMap({ series.sample(at: $0) }) ?? series.points.last else { return }
        inspection.setReference(at: sample.timestamp, end: end)
        chartFocused = true
    }
    private func handleKey(_ key: KeyEquivalent, series: TraceSeries, end: Date) -> KeyPress.Result {
        switch key {
        case .leftArrow: inspection.step(-1, timestamps: series.points.map(\.timestamp), end: end)
        case .rightArrow: inspection.step(1, timestamps: series.points.map(\.timestamp), end: end)
        case .home, .end:
            inspection.jump(to: key == .home ? series.points.first?.timestamp : series.points.last?.timestamp, end: end)
        case .space: setReference(series: series, end: end)
        case .escape: inspection.clear()
        default: return .ignored
        }
        return .handled
    }
    private func accessibilityValue(series: TraceSeries, observed: PlotSample?, freshness: ChartFreshness) -> String {
        guard let observed else { return inspection.cursor == nil ? freshness.title : ChartStudio.text("inspection.gap") }
        return ChartStudio.format("chart.observation", L10n.number(observed.value, decimals: metric.decimals), store.unit(metric), ChartStudio.time(observed.timestamp, precision: true))
    }
}

struct Sparkline: View {
    let samples: [PlotSample]
    let color: Color
    let filled: Bool
    private let end: Date?
    private let breaks: [Date]

    init(samples: [PlotSample], color: Color, filled: Bool = false) {
        self.samples = samples; self.color = color; self.filled = filled; end = nil; breaks = []
    }
    init(samples: [PlotSample], color: Color, filled: Bool, end: Date, breaks: [Date] = []) {
        self.samples = samples; self.color = color; self.filled = filled; self.end = end; self.breaks = breaks
    }

    var body: some View {
        let latest = samples.last?.timestamp ?? Date()
        let finish = end ?? latest
        let span = end == nil ? max(latest.timeIntervalSince(samples.first?.timestamp ?? latest), 1) : max(30, latest.timeIntervalSince(samples.first?.timestamp ?? latest))
        let series = ChartSampleIndex(samples: samples).series(start: finish.addingTimeInterval(-span), end: finish, breaks: breaks)
        Canvas { context, size in
            guard !series.points.isEmpty else {
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height * 0.75))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height * 0.75))
                context.stroke(baseline, with: .color(Palette.line), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                return
            }
            var path = Path()
            var previous: Int?
            var first: CGPoint?
            var last: CGPoint?
            let range = series.bounds
            for indexed in series.plotPoints {
                let sample = indexed.sample
                let position = CGPoint(x: sample.timestamp.timeIntervalSince(series.start) / span * size.width,
                    y: size.height * 0.90 - (sample.value - range.lowerBound) / (range.upperBound - range.lowerBound) * size.height * 0.8)
                if previous != indexed.segment {
                    drawSegment(path, first: first, last: last, context: &context, height: size.height)
                    path = Path()
                    path.move(to: position)
                    first = position
                    previous = indexed.segment
                } else { path.addLine(to: position) }
                last = position
            }
            drawSegment(path, first: first, last: last, context: &context, height: size.height)
        }
    }

    private func drawSegment(_ path: Path, first: CGPoint?, last: CGPoint?, context: inout GraphicsContext, height: CGFloat) {
        guard let first, let last else { return }
        if filled, first != last {
            var area = path
            area.addLine(to: CGPoint(x: last.x, y: height))
            area.addLine(to: CGPoint(x: first.x, y: height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.15), .clear]), startPoint: .zero, endPoint: CGPoint(x: 0, y: height)))
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
        if first == last { context.fill(Path(ellipseIn: CGRect(x: first.x - 1, y: first.y - 1, width: 2, height: 2)), with: .color(color)) }
    }
}

private struct TelemetryPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.99 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
