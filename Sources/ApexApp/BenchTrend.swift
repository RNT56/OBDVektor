import ApexCore
import SwiftUI

enum BenchChannel: Hashable {
    case primary(TelemetryMetric)
    case ecu(TelemetryMetric, String)
    case custom(CustomSensorDefinition, String)

    var metric: TelemetryMetric? {
        switch self {
        case .primary(let metric), .ecu(let metric, _): metric
        case .custom: nil
        }
    }

    var name: String {
        switch self {
        case .primary(let metric), .ecu(let metric, _): metric.name
        case .custom(let definition, _): definition.name
        }
    }

    var decimals: Int { metric?.decimals ?? 2 }
    var tint: Color { metric.map(Palette.signal) ?? Palette.cyan }
    var source: String? {
        switch self { case .primary: nil; case .ecu(_, let address), .custom(_, let address): address }
    }
    var key: String {
        switch self {
        case .primary(let metric): "primary:" + metric.rawValue
        case .ecu(let metric, let address): "\(address):\(metric.pid)"
        case .custom(let definition, let address): "\(definition.id.uuidString):\(address)"
        }
    }

    @MainActor func unit(in store: Workbench) -> String {
        if case .custom(let definition, _) = self { return store.displayUnit(definition.unit) }
        return metric.map(store.unit) ?? ""
    }

    @MainActor func data(in store: Workbench, cache: ChartSeriesCache, end: Date, span: TimeInterval, frozen: Bool = false) -> TraceSeries {
        let samples: [TelemetrySample]
        switch self {
        case .primary(let metric): samples = store.history[metric] ?? []
        case .ecu: samples = store.signalHistory[key] ?? []
        case .custom: samples = store.customSensorHistory[key] ?? []
        }
        let metric = self.metric
        return cache.series(key: key, samples: samples, start: end.addingTimeInterval(-span), end: end, metricUnits: store.metricUnits, unitRevision: store.unitsRevision,
                            frozen: frozen, breaks: metric.map(store.traceBreaks) ?? store.acquisitionBreaks) { value in
            if case .custom(let definition, _) = self { return DisplayQuantity.convert(value, from: definition.unit, to: store.displayUnit(definition.unit)) }
            return metric.map { store.displayNumber(value, for: $0) } ?? value
        }
    }

    @MainActor func freshness(in store: Workbench, series: TraceSeries, now: Date) -> ChartFreshness {
        let timestamp = series.latest?.timestamp
        let current: Bool
        switch self {
        case .primary(let metric): current = store.readings[metric] != nil && store.metricLastUpdated[metric] == timestamp
        case .ecu(let metric, let address): current = store.rawReadings.contains { $0.ecu == address && $0.definition.id == metric.pid && $0.timestamp == timestamp }
        case .custom: current = store.customSensorReadings.contains { $0.id == key && $0.timestamp == timestamp }
        }
        return ChartFreshness(connected: store.status.isConnected, paused: store.isPaused || metric.map(store.pausedMetrics.contains) == true,
                              latest: timestamp, hasCurrentMeasurement: current, now: now, cadence: series.cadence)
    }

    @MainActor func sourceLabel(in store: Workbench, at timestamp: Date?) -> String {
        var address = source
        if let metric, address == nil {
            address = store.rawReadings.filter { $0.definition.id == metric.pid && $0.timestamp == timestamp }.map(\.ecu).sorted().first
        }
        if let address { return address == "ECU" ? address : "ECU " + address }
        return ChartStudio.text("source.primary")
    }
}

struct BenchTrend: View {
    @EnvironmentObject private var store: Workbench
    @Binding var channel: BenchChannel
    let channels: [BenchChannel]
    let cache: ChartSeriesCache
    @Binding var span: TimeInterval
    @Binding var inspection: ChartInspection
    @FocusState private var plotFocused: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { clock in
            let end = inspection.frozenEnd ?? store.chartEnd(at: clock.date, for: channel.metric)
            let series = channel.data(in: store, cache: cache, end: end, span: span, frozen: inspection.frozenEnd != nil)
            let sample = inspection.cursor == nil ? series.latest : inspection.cursor.flatMap(series.sample)
            let unit = channel.unit(in: store)
            let ink = channel.tint
            let value = sample.map { L10n.number($0.value, decimals: channel.decimals) } ?? "—"
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 7) {
                        VectorSelect(ChartStudio.text("signal"), selection: $channel, options: channels.map {
                            VectorOption($0, $0.name, detail: $0.source.map { "ECU " + $0 } ?? ChartStudio.text("source.primary"))
                        }).frame(maxWidth: 350, alignment: .leading)
                        if let cursor = inspection.cursor {
                            Text(sample == nil ? ChartStudio.text("inspection.gap") : ChartStudio.format("inspection.at", ChartStudio.time(cursor, precision: true)))
                                .font(.callout.monospacedDigit()).foregroundStyle(Palette.muted)
                        } else {
                            HStack {
                                Text(channel.sourceLabel(in: store, at: sample?.timestamp)).font(.callout.weight(.medium))
                                ChartFreshnessLabel(freshness: channel.freshness(in: store, series: series, now: clock.date),
                                    timestamp: series.latest?.timestamp, now: clock.date, tint: ink)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Text(value).font(.system(size: 66, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    Text(unit).font(.title2).foregroundStyle(Palette.muted)
                }
                HStack {
                    VectorSegments(ChartStudio.text("window"), selection: $span,
                        options: [VectorOption(30.0, "30 s"), VectorOption(60.0, "1 min"), VectorOption(300.0, "5 min")])
                    Spacer()
                    if inspection.frozenEnd != nil {
                        Button(ChartStudio.text("inspection.follow")) { inspection.clear() }.buttonStyle(ControlSurface())
                    }
                }
                InstrumentTracePlot(series: series, cursor: inspection.cursor, reference: inspection.reference, tint: ink, decimals: channel.decimals,
                    onInspect: { inspection.inspect($0, end: end) }, onLeave: { inspection.leave() },
                    onReference: { inspection.setReference(at: $0, end: end); plotFocused = true })
                    .frame(minHeight: 80, maxHeight: .infinity)
                    .focusable().focused($plotFocused)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end, .space, .escape]) { press in
                        switch press.key {
                        case .leftArrow: inspection.step(-1, timestamps: series.points.map(\.timestamp), end: end)
                        case .rightArrow: inspection.step(1, timestamps: series.points.map(\.timestamp), end: end)
                        case .home, .end: inspection.jump(to: press.key == .home ? series.points.first?.timestamp : series.points.last?.timestamp, end: end)
                        case .space:
                            if inspection.reference != nil { inspection.clear() }
                            else if let sample { inspection.setReference(at: sample.timestamp, end: end) }
                        case .escape: inspection.clear()
                        default: return .ignored
                        }
                        return .handled
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(ChartStudio.format("chart.label", channel.name, unit))
                    .accessibilityValue(sample.map { ChartStudio.format("chart.observation", value, unit, ChartStudio.time($0.timestamp, precision: true)) } ?? ChartStudio.text("inspection.gap"))
                    .accessibilityAdjustableAction { direction in
                        inspection.step(direction == .increment ? 1 : -1, timestamps: series.points.map(\.timestamp), end: end)
                    }
                FocusSignalInstruments(series: series, sample: sample, decimals: channel.decimals, unit: unit, tint: ink)
            }.padding(.horizontal, 28).padding(.vertical, 12)
        }
        .onChange(of: span) { _, _ in inspection.clear() }
        .onChange(of: channel) { _, _ in inspection.clear() }
        .onChange(of: store.unitsRevision) { _, _ in inspection.clear() }
    }
}
