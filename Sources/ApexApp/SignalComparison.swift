import ApexCore
import SwiftUI

enum TraceSignal: Hashable {
    case standard(TelemetryMetric)
    case custom(CustomSensorDefinition)

    var name: String {
        switch self { case .standard(let metric): metric.name; case .custom(let sensor): sensor.name }
    }
    var tag: String {
        switch self { case .standard(let metric): "vector.signal." + metric.rawValue; case .custom(let sensor): "vector.sensor." + sensor.id.uuidString }
    }
    var metric: TelemetryMetric? { if case .standard(let metric) = self { metric } else { nil } }
}

struct TraceChannel: Identifiable, Equatable {
    let id = UUID()
    var signal: TraceSignal
    var ecu: String?
    var metric: TelemetryMetric? { signal.metric }

    init(_ metric: TelemetryMetric) { signal = .standard(metric) }
    init(signal: TraceSignal) { self.signal = signal }
}

@MainActor
final class TraceSelection: ObservableObject {
    @Published private(set) var channels: [TraceChannel] = []
    private var initialized = false

    func reconcile(available: [TelemetryMetric], preferred: [TelemetryMetric], custom: [CustomSensorDefinition] = []) {
        guard !available.isEmpty || !custom.isEmpty else {
            if !channels.isEmpty { channels.removeAll() }
            initialized = false
            return
        }
        let permitted = Set(available.map(TraceSignal.standard) + custom.map(TraceSignal.custom))
        let retained = channels.filter { permitted.contains($0.signal) }
        if !initialized || (retained.isEmpty && !channels.isEmpty) {
            let candidates = preferred.filter(available.contains)
            channels = (candidates.isEmpty ? Array(available.prefix(2)) : Array(candidates.prefix(2))).map(TraceChannel.init)
            initialized = true
        } else if retained != channels {
            channels = retained
        }
    }

    func toggle(_ metric: TelemetryMetric) { toggle(signal: .standard(metric)) }
    func toggle(signal: TraceSignal) {
        if let existing = channels.first(where: { $0.signal == signal }) { remove(existing.id) }
        else if channels.count < 4 { channels.append(TraceChannel(signal: signal)) }
        else if let last = channels.last { replace(last.id, signal: signal) }
    }
    func replace(_ id: UUID, metric: TelemetryMetric) { replace(id, signal: .standard(metric)) }
    func replace(_ id: UUID, signal: TraceSignal) {
        guard let index = channels.firstIndex(where: { $0.id == id }) else { return }
        channels[index].signal = signal
        channels[index].ecu = nil
    }

    func setSource(_ ecu: String?, for id: UUID) {
        guard let index = channels.firstIndex(where: { $0.id == id }) else { return }
        channels[index].ecu = ecu
    }

    func remove(_ id: UUID) { channels.removeAll { $0.id == id } }
}

extension Palette {
    static let traces = [
        accent,
        cyan,
        amber,
        violet
    ]
    static func signal(_ metric: TelemetryMetric) -> Color {
        switch metric {
        case .rpm: traces[0]
        case .speed: traces[1]
        case .coolant: traces[2]
        case .voltage: traces[3]
        default: traces[Int(metric.pid) % traces.count]
        }
    }
}

struct SignalComparisonBoard: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        TraceBoardBody(selection: store.traceSelection)
    }
}

private struct TraceBoardBody: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var selection: TraceSelection
    @State private var span: TimeInterval = 60
    @State private var inspection = ChartInspection()
    @State private var cache = ChartSeriesCache()
    @State private var graphFilter = ""
    @FocusState private var focusedChannel: UUID?

    var body: some View {
        let inline = colorScheme == .dark && selection.channels.isEmpty
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let now = max(timeline.date, Date())
            let end = inspection.frozenEnd ?? store.chartEnd(at: now)
            let traces = selection.channels.filter {
                graphFilter.isEmpty || $0.signal.name.localizedStandardContains(graphFilter)
                    || ($0.ecu ?? "").localizedStandardContains(graphFilter)
            }.map { presentation($0, end: end, now: now) }
            VStack(alignment: .leading, spacing: 13) {
                if selection.channels.isEmpty {
                    HStack(spacing: 13) {
                        WorkspaceSymbol(symbol: "chart.xyaxis.line", tint: AppPage.signals.tint, size: 37)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ChartStudio.text("comparison.title")).font(.headline)
                            Text(store.visibleMetrics.isEmpty ? DeskCopy.text("signals.offlineComparison") : ChartStudio.text("comparison.empty"))
                                .font(.callout).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        if !graphSignals.isEmpty { addMenu }
                    }
                } else {
                    header
                    TextField(ChartStudio.text("comparison.filter"), text: $graphFilter)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    if traces.isEmpty {
                        Text(ChartStudio.text("comparison.noMatches")).font(.callout).foregroundStyle(Palette.muted)
                    } else {
                    ViewThatFits(in: .horizontal) {
                        traceGrid(traces, columns: min(2, traces.count), now: now)
                            .frame(minWidth: traces.count > 1 ? 612 : 0)
                        traceGrid(traces, columns: 1, now: now)
                    }
                    }
                }
            }
        }
        .padding(.horizontal, inline ? 0 : 18)
        .padding(.vertical, inline ? 12 : 18)
        .instrumentPanel(visible: !inline)
        .overlay(alignment: .bottom) { if inline { Rectangle().fill(Palette.line).frame(height: 1) } }
        .onAppear { reconcile(); prioritize() }
        .onChange(of: graphSignals) { _, _ in reconcile(); inspection.clear() }
        .onChange(of: selection.channels) { _, _ in prioritize(); inspection.clear() }
        .onChange(of: span) { _, _ in inspection.clear() }
        .onChange(of: store.unitsRevision) { _, _ in inspection.clear() }
        .onChange(of: store.connectionStartedAt) { _, _ in
            for channel in selection.channels where channel.ecu != nil { selection.setSource(nil, for: channel.id) }
            inspection.clear()
        }
        .onDisappear { store.setGraphPriorities([]) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: "chart.xyaxis.line").foregroundStyle(Palette.accent)
                Text(ChartStudio.text("comparison.title")).font(.system(size: 18, weight: .semibold))
                Text("\(selection.channels.count) / 4").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                VectorSegments(
                    ChartStudio.text("window"), selection: $span,
                    options: [
                        VectorOption(30.0, "30 s"),
                        VectorOption(60.0, "1 min"),
                        VectorOption(300.0, "5 min")
                    ]
                )
                addMenu
            }
            HStack(spacing: 8) {
                if let cursor = inspection.cursor {
                    Image(systemName: inspection.reference == nil ? "viewfinder" : "pin.fill").foregroundStyle(Palette.accent)
                    if let reference = inspection.reference {
                        Text("\(ChartStudio.time(reference, precision: true)) → \(ChartStudio.time(cursor, precision: true))")
                    } else { Text(ChartStudio.format("inspection.at", ChartStudio.time(cursor, precision: true))) }
                } else { Text(ChartStudio.text("inspection.shared")) }
                Spacer(minLength: 0)
                if inspection.frozenEnd != nil {
                    Button(ChartStudio.text("inspection.follow")) { inspection.clear() }
                        .frame(minHeight: 32)
                        .buttonStyle(.plain).foregroundStyle(Palette.accent)
                } else { Text(ChartStudio.text("inspection.shortcut")) }
            }
            .font(.system(size: 9, design: .monospaced)).monospacedDigit()
            .foregroundStyle(Palette.muted).lineLimit(1)
            .help(ChartStudio.text("inspection.keyboard"))
        }
    }

    private var graphSignals: [TraceSignal] {
        store.visibleMetrics.map(TraceSignal.standard) + store.availableSensorDefinitions.filter { $0.available(on: store.supportedPIDs) }.map(TraceSignal.custom)
    }
    private var addMenu: some View {
        VectorActionMenu(ChartStudio.text("comparison.add"), icon: "plus", items: graphSignals.filter { candidate in
            !selection.channels.contains { $0.signal == candidate }
        }.map { signal in VectorMenuAction(signal.name, icon: signal.metric?.symbol ?? "waveform") { selection.toggle(signal: signal) } })
        .fixedSize().disabled(selection.channels.count >= 4 || graphSignals.isEmpty)
    }

    private func reconcile() {
        selection.reconcile(available: store.visibleMetrics, preferred: store.trackedMetrics,
                            custom: store.availableSensorDefinitions.filter { $0.available(on: store.supportedPIDs) })
    }
    private func prioritize() { store.setGraphPriorities(selection.channels.compactMap(\.metric)) }

    private func traceGrid(_ traces: [TracePresentation], columns: Int, now: Date) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columns), spacing: 12) {
            ForEach(traces) { trace in
                traceCard(trace, allTraces: traces, now: now)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.19), value: traces.map(\.id))
    }

    private func presentation(_ channel: TraceChannel, end: Date, now: Date) -> TracePresentation {
        let signal: BenchChannel
        let ecus: [String]
        switch channel.signal {
        case .standard(let metric):
            ecus = store.vehicle.ecuAddresses.filter { ecu in
                store.signalHistory["\(ecu):\(metric.pid)"]?.isEmpty == false || store.rawReadings.contains { $0.ecu == ecu && $0.definition.id == metric.pid }
            }
            signal = channel.ecu.map { .ecu(metric, $0) } ?? .primary(metric)
        case .custom(let definition):
            ecus = store.vehicle.ecuAddresses.filter { ecu in
                store.customSensorHistory["\(definition.id.uuidString):\(ecu)"] != nil || store.ecuSupportedPIDs[ecu]?.contains(definition.pid) == true
            }.sorted()
            let newest = store.customSensorReadings.filter { $0.definition.id == definition.id }.max { $0.timestamp < $1.timestamp }
            signal = .custom(definition, channel.ecu ?? newest?.ecu ?? ecus.first ?? "")
        }
        let series = signal.data(in: store, cache: cache, end: end, span: span, frozen: inspection.frozenEnd != nil)
        return TracePresentation(channel: channel, signal: signal, series: series, freshness: signal.freshness(in: store, series: series, now: now), ecus: ecus)
    }

    private func traceCard(_ trace: TracePresentation, allTraces: [TracePresentation], now: Date) -> some View {
        let channel = trace.channel
        let metric = trace.signal
        let tint = metric.tint
        let selected = inspection.cursor.flatMap { trace.series.sample(at: $0) }
        let observed = inspection.cursor == nil ? trace.series.latest : selected
        return VStack(alignment: .leading, spacing: 7) {
            traceHeader(trace, tint: tint)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(observed.map { L10n.number($0.value, decimals: metric.decimals) } ?? "—")
                    .font(.system(size: 25, weight: .medium, design: .rounded)).monospacedDigit()
                    .foregroundStyle(inspection.cursor != nil || trace.freshness == .receiving ? Palette.text : Palette.muted)
                Text(metric.unit(in: store)).font(.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                Button { setReference(trace: trace) } label: {
                    Image(systemName: inspection.reference == nil ? "pin" : "pin.slash")
                        .font(.system(size: 10)).frame(width: 32, height: 32)
                }
                    .buttonStyle(.plain).foregroundStyle(inspection.reference == nil ? Palette.muted : tint)
                    .disabled(inspection.reference == nil && trace.series.points.isEmpty)
                    .help(ChartStudio.text(inspection.reference == nil ? "reference.set" : "inspection.clear"))
                    .accessibilityLabel(ChartStudio.text(inspection.reference == nil ? "reference.set" : "inspection.clear"))
            }
            if inspection.cursor != nil {
                Text(selected.map { ChartStudio.format("sample.at", ChartStudio.time($0.timestamp, precision: true)) } ?? ChartStudio.text("inspection.gap"))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted).monospacedDigit()
            } else {
                ChartFreshnessLabel(freshness: trace.freshness, timestamp: trace.series.latest?.timestamp, now: now, tint: tint)
            }
            InstrumentTracePlot(series: trace.series, cursor: inspection.cursor, reference: inspection.reference, tint: tint, decimals: metric.decimals,
                onInspect: { inspection.inspect($0, end: trace.series.end) }, onLeave: { inspection.leave() }, onReference: {
                    inspection.setReference(at: $0, end: trace.series.end); focusedChannel = channel.id
                })
                .frame(height: 106)
                .focusable().focused($focusedChannel, equals: channel.id).focusEffectDisabled()
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(focusedChannel == channel.id ? tint.opacity(0.28) : .clear))
                .onKeyPress(keys: [.leftArrow, .rightArrow, .home, .end, .space, .escape]) { key in
                    handleKey(key.key, trace: trace, allTraces: allTraces)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ChartStudio.format("chart.label", metric.name, metric.unit(in: store)))
                .accessibilityValue(observed.map {
                    ChartStudio.format("chart.observation", L10n.number($0.value, decimals: metric.decimals), metric.unit(in: store), ChartStudio.time($0.timestamp, precision: true))
                } ?? ChartStudio.text("inspection.gap"))
                .accessibilityHint(ChartStudio.text("inspection.keyboard"))
                .accessibilityAdjustableAction { direction in
                    inspection.step(direction == .increment ? 1 : -1, timestamps: sharedTimes(allTraces), end: trace.series.end)
                }
            traceFooter(trace, tint: tint)
        }
        .padding(12)
        .background(colorScheme == .dark ? Palette.panel : Palette.bg, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(colorScheme == .dark ? Palette.line : tint.opacity(0.20)))
        .dropDestination(for: String.self) { payloads, _ in
            guard let tag = payloads.first, let dropped = graphSignals.first(where: { $0.tag == tag }) else { return false }
            selection.replace(channel.id, signal: dropped)
            return true
        }
    }

    private func traceHeader(_ trace: TracePresentation, tint: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 6, height: 6)
                traceMetricSelector(trace.channel)
                    .frame(minWidth: 110, idealWidth: 180, maxWidth: .infinity)
                traceSourceSelector(trace)
                    .frame(minWidth: 100, idealWidth: 115, maxWidth: 145)
                removeTraceButton(trace.channel)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 6, height: 6)
                    traceMetricSelector(trace.channel).frame(maxWidth: .infinity)
                    removeTraceButton(trace.channel)
                }
                traceSourceSelector(trace).frame(maxWidth: .infinity)
            }
        }
    }

    private func traceMetricSelector(_ channel: TraceChannel) -> some View {
        let signals = graphSignals.contains(channel.signal) ? graphSignals : graphSignals + [channel.signal]
        return VectorSelect(ChartStudio.text("comparison.replace"), selection: Binding(get: { channel.signal }, set: {
            selection.replace(channel.id, signal: $0)
        }), options: signals.map { VectorOption($0, $0.name) }, icon: "waveform", expands: true)
    }

    private func traceSourceSelector(_ trace: TracePresentation) -> some View {
        var addresses = trace.ecus
        if let selected = trace.channel.ecu, !addresses.contains(selected) { addresses.append(selected) }
        return VectorSelect(
            ChartStudio.text("source.choose"),
            selection: Binding(get: { trace.channel.ecu }, set: { selection.setSource($0, for: trace.channel.id) }),
            options: [VectorOption<String?>(nil, ChartStudio.text("source.primary"))]
                + addresses.map { VectorOption(Optional($0), "ECU " + $0) },
            icon: "cpu", expands: true
        )
    }

    private func removeTraceButton(_ channel: TraceChannel) -> some View {
        Button { selection.remove(channel.id) } label: {
            Image(systemName: "xmark").font(.caption2).frame(width: 32, height: 32)
        }
        .buttonStyle(.plain).help(ChartStudio.text("comparison.remove"))
        .accessibilityLabel(ChartStudio.text("comparison.remove"))
    }

    private func traceFooter(_ trace: TracePresentation, tint: Color) -> some View {
        let metric = trace.signal
        return HStack(spacing: 10) {
            if let reference = inspection.reference, let cursor = inspection.cursor {
                let delta = trace.series.delta(from: reference, to: cursor)
                Text("Δ \(delta.map { L10n.number($0.value, decimals: metric.decimals) } ?? "—") \(metric.unit(in: store))")
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                Text(delta.map { ChartStudio.format("delta.time", L10n.number($0.duration, decimals: 3)) } ?? ChartStudio.text("inspection.unpaired"))
            } else {
                Text("\(ChartStudio.text("stat.min")) \(trace.series.minimum.map { L10n.number($0, decimals: metric.decimals) } ?? "—")")
                Spacer(minLength: 0)
                Text("\(ChartStudio.text("stat.max")) \(trace.series.maximum.map { L10n.number($0, decimals: metric.decimals) } ?? "—")")
            }
        }.font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted).monospacedDigit()
    }
    private func sharedTimes(_ traces: [TracePresentation]) -> [Date] {
        Array(Set(traces.flatMap { $0.series.points.map(\.timestamp) })).sorted()
    }
    private func setReference(trace: TracePresentation) {
        if inspection.reference != nil { inspection.clear(); return }
        guard let sample = inspection.cursor.flatMap({ trace.series.sample(at: $0) }) ?? trace.series.points.last else { return }
        inspection.setReference(at: sample.timestamp, end: trace.series.end)
        focusedChannel = trace.channel.id
    }
    private func handleKey(_ key: KeyEquivalent, trace: TracePresentation, allTraces: [TracePresentation]) -> KeyPress.Result {
        let times = sharedTimes(allTraces)
        switch key {
        case .leftArrow: inspection.step(-1, timestamps: times, end: trace.series.end)
        case .rightArrow: inspection.step(1, timestamps: times, end: trace.series.end)
        case .home, .end:
            inspection.jump(to: key == .home ? times.first : times.last, end: trace.series.end)
        case .space: setReference(trace: trace)
        case .escape: inspection.clear()
        default: return .ignored
        }
        return .handled
    }
}

private struct TracePresentation: Identifiable {
    var id: UUID { channel.id }
    let channel: TraceChannel
    let signal: BenchChannel
    let series: TraceSeries
    let freshness: ChartFreshness
    let ecus: [String]
}
