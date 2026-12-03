import ApexCore
import Charts
import Foundation
import SwiftUI

private struct SessionRenderedPoint: Identifiable {
    let source: String
    let point: SessionChartPoint
    let value: Double
    var id: String { "\(source):\(point.index)" }
    var series: String { "\(source):\(point.segment)" }
}

private struct SessionRenderedGap: Identifiable {
    let source: String
    let gap: SessionDataGap
    var id: String { "\(source):\(gap.start.timeIntervalSince1970)" }
}

@MainActor
struct RecordingReviewSheet: View {
    let store: Workbench
    @Environment(\.focusChartHeight) private var focusHeight
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let session: DriveSession
    @State private var analysis: SessionRecordingAnalysis?
    @State private var error: (any Error)?
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var selectedSignalID: RecordingSignalID?
    @State private var selectedECU = "*"
    @State private var span: TimeInterval = 0
    @State private var playback = SessionPlaybackState(duration: 0)
    @State private var playbackTask: Task<Void, Never>?

    private func text(_ key: String) -> String { L10n.text(key, table: "SessionReview") }
    private var channel: SessionChannelAnalysis? { analysis?.channels.first { $0.id == selectedSignalID } }
    private var sources: [SessionSourceAnalysis] { channel?.sources.filter { selectedECU == "*" || $0.ecu == selectedECU } ?? [] }
    private var cursor: Date { (analysis?.start ?? session.startedAt).addingTimeInterval(playback.position) }
    private var domain: ClosedRange<Date> {
        analysis?.window(at: playback.position, span: span == 0 ? nil : span) ?? session.startedAt...session.startedAt.addingTimeInterval(1)
    }
    private var metric: TelemetryMetric? {
        guard let signal = channel?.signal, let metric = signal.standardMetric,
              signal.unit == metric.definition.unit else { return nil }
        return metric
    }
    private var unit: String { metric.map { store.unit($0) } ?? channel?.signal.unit ?? "" }
    private var visibleChannels: [SessionChannelAnalysis] {
        guard let channels = analysis?.channels else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return channels }
        return channels.filter {
            $0.signal.displayName.localizedCaseInsensitiveContains(query)
                || String(format: "%02X", $0.signal.pid).localizedCaseInsensitiveContains(query)
                || $0.id.rawValue.localizedCaseInsensitiveContains(query)
        }
    }
    private var points: [SessionRenderedPoint] {
        sources.flatMap { source in
            source.chartPoints(in: domain).compactMap { point in
                guard let value = convert(point.value) else { return nil }
                return SessionRenderedPoint(source: source.ecu, point: point, value: value)
            }
        }
    }
    private var gaps: [SessionRenderedGap] {
        sources.flatMap { source in
            source.gaps.filter { $0.end > domain.lowerBound && $0.start < domain.upperBound }
                .map { SessionRenderedGap(source: source.ecu, gap: $0) }
        }
    }
    private static let colors: [Color] = Palette.traces + [
        Palette.adaptive(light: 0xA42877, dark: 0xEF8ACF), Palette.adaptive(light: 0x796000, dark: 0xE9D976),
        Palette.adaptive(light: 0x345EAE, dark: 0x86ABFF), Palette.adaptive(light: 0x007364, dark: 0x72D2B9)
    ]

    var body: some View {
        VStack(spacing: 0) {
            header.padding(24)
            Divider().overlay(Palette.line)
            if let error {
                ContentUnavailableView(text("openError"), systemImage: "exclamationmark.triangle", description: Text(L10n.error(error)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let analysis {
                if analysis.channels.isEmpty {
                    ContentUnavailableView(text("empty"), systemImage: "waveform.path", description: Text(L10n.format("emptyDescription", table: "SessionReview", analysis.review.recording.frames.count)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        if focusHeight == nil {
                            sidebar.frame(width: 220)
                            Divider().overlay(Palette.line)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                selectionHeader
                                telemetryChart
                                sourceReadouts
                                channelDetails
                            }
                            .padding(22)
                        }
                    }
                    Divider().overlay(Palette.line)
                    playbackControls.padding(.horizontal, 24).padding(.vertical, 16)
                }
            } else {
                ProgressView(text("opening")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, idealWidth: 1100, minHeight: 620, idealHeight: 760)
        .foregroundStyle(Palette.text).background(Palette.bg)
        .task {
            do {
                let loaded = try await store.loadRecordingReview(session)
                let result = await Task.detached(priority: .userInitiated) { SessionRecordingAnalysis(loaded) }.value
                guard !Task.isCancelled else { return }
                analysis = result
                playback = SessionPlaybackState(duration: result.duration)
                selectedSignalID = (result.channels.first { $0.signal.customSensorID == nil && $0.signal.pid == 0x0C } ?? result.channels.first)?.id
            } catch { if !Task.isCancelled { self.error = error } }
        }
        .onDisappear(perform: pausePlayback)
        .onChange(of: selectedSignalID) { _, _ in selectedECU = "*" }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 18) {
            WorkspaceHeading(title: session.localizedVehicleName, subtitle: L10n.date(session.startedAt, timeStyle: .standard), page: .sessions)
            if session.isReplay == true || session.isDemo {
                WorkspaceTag(text: session.isReplay == true ? text("replay") : text("demo"), color: AppPage.sessions.tint)
            }
            Spacer()
            WorkbenchFocusButton(isOn: Binding(get: { store.focusMode }, set: { store.focusMode = $0 }))
                .buttonStyle(ControlSurface(iconOnly: true))
            Button { store.exportSession(session) } label: { Label(text("export"), systemImage: "square.and.arrow.up") }
                .buttonStyle(ControlSurface()).disabled(analysis == nil)
            SheetCloseButton(title: text("close")) { dismiss() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField(text("search"), text: $search).textFieldStyle(.plain).font(.body).focused($searching)
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }
                        .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear search"))
                }
            }
            .searchFieldSurface(focused: searching).padding(.horizontal, 14).padding(.top, 18)
            if visibleChannels.isEmpty {
                Text(text("noChannels")).font(.system(size: 12)).foregroundStyle(Palette.muted).padding(18)
                Spacer()
            } else {
                List(selection: $selectedSignalID) {
                    ForEach(visibleChannels) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.signal.displayName).font(.system(size: 12, weight: .medium)).lineLimit(2)
                            HStack(spacing: 7) {
                                Text(String(format: "%02X", item.signal.pid)).font(.system(size: 9, design: .monospaced))
                                Text(item.id.displayUnit(in: L10n.language)).font(.system(size: 9))
                                if item.signal.customSensorID != nil { Image(systemName: "slider.horizontal.3").font(.system(size: 9)) }
                            }.foregroundStyle(Palette.muted)
                        }
                        .padding(.vertical, 5).tag(item.id)
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
            }
            if let analysis {
                Text(L10n.format("inventory", table: "SessionReview", analysis.channels.count, analysis.review.sampleCount))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                    .padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }

    private var selectionHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    channelHeading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 12)
                    sourceSelection.frame(width: 210)
                }
                VStack(alignment: .leading, spacing: 12) {
                    channelHeading
                    sourceSelection.frame(maxWidth: 260)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    cursorLabel
                    Spacer(minLength: 10)
                    windowSelection
                }
                VStack(alignment: .leading, spacing: 10) {
                    cursorLabel
                    windowSelection
                }
            }
        }
    }

    private var channelHeading: some View {
        VStack(alignment: .leading, spacing: 6) {
            if focusHeight != nil, let analysis {
                VectorSelect(text("selectChannel"), selection: $selectedSignalID,
                    options: analysis.channels.map { VectorOption(Optional($0.id), $0.signal.displayName,
                        detail: String(format: "PID %02X", $0.signal.pid)) })
            } else {
                Text(channel?.signal.displayName ?? text("selectChannel"))
                    .font(.system(size: 18, weight: .medium)).lineLimit(2)
            }
            if let signal = channel?.signal {
                Text(String(format: "PID %02X", signal.pid) + (signal.customSensorID == nil ? "" : " · " + text("custom")))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
        }
    }

    private var sourceSelection: some View {
        VectorSelect(text("source"), selection: $selectedECU,
            options: [VectorOption("*", text("allSources"))] + (channel?.sources ?? []).map {
                VectorOption($0.ecu, sourceName($0.ecu))
            }, icon: "cpu", expands: true)
    }

    private var cursorLabel: some View {
        Text(timestamp(cursor)).font(.system(size: 12, weight: .medium, design: .monospaced)).monospacedDigit()
    }

    private var windowSelection: some View {
        VectorSegments(text("window"), selection: $span, options: [
            VectorOption(0.0, text("full")), VectorOption(30.0, text("window30")),
            VectorOption(60.0, text("window60")), VectorOption(300.0, text("window300"))
        ])
    }

    private var sourceReadouts: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(sources) { source in sourceCard(source) }
            }
            .padding(.bottom, 2)
        }
    }

    private func sourceCard(_ source: SessionSourceAnalysis) -> some View {
        let reading = source.reading(at: cursor)
        let statistics = source.statistics(in: domain)
        let missing = reading.state == .gap || reading.state == .afterLast || reading.state == .beforeFirst
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(color(source.ecu)).frame(width: 5, height: 5)
                Text(sourceName(source.ecu)).font(.system(size: 10, weight: .medium, design: .monospaced))
                Spacer()
                Text(text(reading.state.rawValue)).font(.system(size: 9))
                    .foregroundStyle(reading.state == .gap ? Palette.amber : Palette.muted)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(missing ? "—" : (reading.sample.map { displayValue($0.value) } ?? "—"))
                    .font(.system(size: 27, weight: .medium, design: .rounded)).monospacedDigit().textSelection(.enabled)
                Text(unit).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(reading.sample.map { timestamp($0.timestamp) } ?? text("noEarlierSample"))
                if missing, let sample = reading.sample {
                    Text(L10n.format("lastValue", table: "SessionReview", displayValue(sample.value), unit))
                }
                if reading.state == .beforeFirst, let next = reading.next {
                    Text(L10n.format("nextAt", table: "SessionReview", timestamp(next.timestamp)))
                }
                if let age = reading.age, age > 0.000001 {
                    Text(L10n.format("age", table: "SessionReview", L10n.number(age, decimals: 3)))
                }
                if source.isLegacy { Text(text("legacyTime")) }
            }
            .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
            Divider().overlay(Palette.line)
            Text(L10n.format("windowCount", table: "SessionReview", statistics.count))
                .font(.system(size: 9)).foregroundStyle(Palette.muted)
            HStack(spacing: 16) {
                statistic("min", value: statistics.minimum)
                statistic("max", value: statistics.maximum)
                statistic("mean", value: statistics.mean)
            }
            if let first = statistics.first, let last = statistics.last {
                Text(L10n.format("observedWindow", table: "SessionReview", timestamp(first.timestamp), timestamp(last.timestamp)))
                    .font(.system(size: 8, design: .monospaced)).foregroundStyle(Palette.muted)
            }
        }
        .padding(14).frame(minWidth: 280, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
    }

    private func statistic(_ label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text(label)).font(.system(size: 9)).foregroundStyle(Palette.muted)
            Text(value.map { displayValue($0) } ?? "—").font(.system(size: 11, weight: .medium, design: .monospaced)).monospacedDigit()
        }
    }

    private var telemetryChart: some View {
        let renderedPoints = points
        let isolatedPoints = Dictionary(grouping: renderedPoints, by: \.series).values.compactMap { $0.count == 1 ? $0.first : nil }
        let visibleGaps = gaps
        return VStack(alignment: .leading, spacing: 12) {
            ZStack {
                Chart {
                    ForEach(renderedPoints) { rendered in
                        LineMark(x: .value(text("time"), rendered.point.timestamp), y: .value(unit, rendered.value), series: .value(text("segment"), rendered.series))
                            .foregroundStyle(by: .value(text("source"), sourceName(rendered.source)))
                            .lineStyle(by: .value(text("source"), sourceName(rendered.source)))
                            .interpolationMethod(.linear)
                    }
                    ForEach(isolatedPoints) { rendered in
                        PointMark(x: .value(text("time"), rendered.point.timestamp), y: .value(unit, rendered.value))
                            .foregroundStyle(color(rendered.source)).symbolSize(22)
                    }
                    ForEach(sources) { source in
                        if let sample = source.reading(at: cursor).sample, domain.contains(sample.timestamp), let value = convert(sample.value) {
                            PointMark(x: .value(text("time"), sample.timestamp), y: .value(unit, value))
                                .foregroundStyle(color(source.ecu)).symbolSize(34)
                        }
                    }
                    RuleMark(x: .value(text("cursor"), cursor)).foregroundStyle(Palette.text.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
                .chartForegroundStyleScale(domain: sources.map { sourceName($0.ecu) }, range: sources.map { color($0.ecu) })
                .chartLineStyleScale(domain: sources.map { sourceName($0.ecu) }, range: sources.map {
                    InstrumentTraceStroke.style(channel: sourceIndex($0.ecu), differentiate: differentiate, width: 1.7)
                })
                .chartLegend(sources.count > 1 ? .visible : .hidden)
                .chartXScale(domain: domain).chartPlotStyle { $0.clipped() }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 5])).foregroundStyle(Palette.line)
                        AxisValueLabel(format: .dateTime.hour().minute().second().locale(L10n.locale)).foregroundStyle(Palette.muted)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .trailing) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 5])).foregroundStyle(Palette.line)
                        AxisValueLabel().foregroundStyle(Palette.muted)
                    }
                }
                .chartBackground { proxy in
                    GeometryReader { geometry in
                        if let anchor = proxy.plotFrame {
                            let plot = geometry[anchor]
                            ZStack(alignment: .topLeading) {
                                ForEach(Array(visibleGaps.prefix(200))) { item in
                                    if let lower = proxy.position(forX: max(domain.lowerBound, item.gap.start)),
                                       let upper = proxy.position(forX: min(domain.upperBound, item.gap.end)) {
                                        Rectangle().fill(Palette.amber.opacity(0.055))
                                            .frame(width: max(1, upper - lower), height: plot.height)
                                            .offset(x: plot.minX + lower, y: plot.minY)
                                    }
                                }
                            }
                        }
                    }.allowsHitTesting(false)
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                                guard let frame = proxy.plotFrame else { return }
                                let x = value.location.x - geometry[frame].minX
                                if let date = proxy.value(atX: x, as: Date.self) { seek(date) }
                            })
                    }
                }
                .frame(height: focusHeight.map { max(320, $0) } ?? 265)
                .overlay {
                    if renderedPoints.isEmpty {
                        Text(text("noWindowSamples")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                }
                .accessibilityHidden(true)
                RecordingChartAccessibility(
                    label: text("chart") + " " + (channel?.signal.displayName ?? ""),
                    valueDescription: accessiblePlotValue,
                    position: playback.position,
                    duration: playback.duration,
                    previous: channel?.sampleTime(relativeTo: cursor, forward: false, ecu: selectedECU == "*" ? nil : selectedECU),
                    next: channel?.sampleTime(relativeTo: cursor, forward: true, ecu: selectedECU == "*" ? nil : selectedECU),
                    seek: seek
                )
            }
            .frame(height: focusHeight.map { max(320, $0) } ?? 265)
            HStack {
                Text(timestamp(domain.lowerBound)).font(.system(size: 9, design: .monospaced))
                Spacer()
                if !visibleGaps.isEmpty {
                    Label(L10n.format("gapCount", table: "SessionReview", visibleGaps.count), systemImage: "pause.rectangle")
                        .font(.system(size: 9)).foregroundStyle(Palette.amber)
                }
                Spacer()
                Text(timestamp(domain.upperBound)).font(.system(size: 9, design: .monospaced))
            }.foregroundStyle(Palette.muted)
        }
        .padding(16).background(Palette.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line))
    }

    private var accessiblePlotValue: String {
        let values = sources.map { source in
            let reading = source.reading(at: cursor)
            var parts = [sourceName(source.ecu), text(reading.state.rawValue)]
            if let sample = reading.sample {
                parts.append(L10n.format("lastValue", table: "SessionReview", displayValue(sample.value), unit))
                parts.append(timestamp(sample.timestamp))
            } else {
                parts.append(text("noEarlierSample"))
            }
            return parts.joined(separator: ", ")
        }
        return ([timestamp(cursor)] + values).joined(separator: ". ")
    }

    private var channelDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            if analysis?.includesEarlierMeasurements == true {
                Text(text("earlierSamples")).font(.system(size: 10)).foregroundStyle(Palette.muted)
            }
            if let signal = channel?.signal {
                DisclosureGroup(text("details")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(signal.id.rawValue).textSelection(.enabled)
                        Text(L10n.format("sourceCount", table: "SessionReview", channel?.sources.count ?? 0, signal.sampleCount))
                    }.font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted).padding(.top, 7)
                }.font(.system(size: 11)).tint(Palette.muted)
            }
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 14) {
            Button { step(forward: false) } label: { Image(systemName: "backward.end.fill").frame(width: 24, height: 26) }
                .accessibilityLabel(text("previousSample")).help(text("previousSample"))
                .disabled(channel?.sampleTime(relativeTo: cursor, forward: false, ecu: selectedECU == "*" ? nil : selectedECU) == nil)
            Button(action: togglePlayback) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 28, height: 28)
            }
            .foregroundStyle(Palette.accent)
            .accessibilityLabel(text(playback.isPlaying ? "pause" : "play"))
            .disabled(playback.duration == 0)
            Button { step(forward: true) } label: { Image(systemName: "forward.end.fill").frame(width: 24, height: 26) }
                .accessibilityLabel(text("nextSample")).help(text("nextSample"))
                .disabled(channel?.sampleTime(relativeTo: cursor, forward: true, ecu: selectedECU == "*" ? nil : selectedECU) == nil)
            Text(elapsed(playback.position)).font(.system(size: 11, design: .monospaced)).monospacedDigit().frame(minWidth: 70)
            Slider(value: Binding(get: { playback.position }, set: { pausePlayback(); playback.seek(to: $0) }), in: 0...max(0.001, playback.duration))
                .tint(Palette.accent).disabled(playback.duration == 0).accessibilityLabel(text("cursor"))
            Text(elapsed(playback.duration)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted).frame(minWidth: 70)
            VectorSelect(text("speed"), selection: $playback.speed, options: [
                VectorOption(0.25, L10n.number(0.25, decimals: 2) + "×"),
                VectorOption(1.0, "1×"), VectorOption(2.0, "2×"),
                VectorOption(5.0, "5×"), VectorOption(20.0, "20×")
            ], expands: true).frame(width: 88)
        }
        .buttonStyle(.plain)
    }

    private func sourceName(_ ecu: String) -> String {
        if ecu == "Primary" { return text("legacySource") }
        if ecu == "ECU" { return text("unaddressedSource") }
        return "ECU " + ecu
    }
    private func color(_ ecu: String) -> Color {
        Self.colors[sourceIndex(ecu) % Self.colors.count]
    }
    private func sourceIndex(_ ecu: String) -> Int { channel?.sources.firstIndex { $0.ecu == ecu } ?? 0 }
    private func convert(_ value: Double) -> Double? {
        let result = metric.map { store.displayNumber(value, for: $0) } ?? value
        return result.isFinite ? result : nil
    }
    private func displayValue(_ value: Double) -> String {
        guard let result = convert(value) else { return text("outOfRange") }
        if let metric { return L10n.number(result, decimals: metric.decimals) }
        return result.formatted(.number.precision(.significantDigits(1...8)).locale(L10n.locale))
    }
    private func timestamp(_ date: Date) -> String {
        let style = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits).secondFraction(.fractional(3))
        if let analysis, !Calendar.current.isDate(analysis.start, inSameDayAs: analysis.end) {
            return date.formatted(style.year().month(.twoDigits).day(.twoDigits).locale(L10n.locale))
        }
        return date.formatted(style.locale(L10n.locale))
    }
    private func elapsed(_ seconds: TimeInterval) -> String {
        let milliseconds = Int((max(0, seconds) * 1000).rounded())
        let hours = milliseconds / 3_600_000
        let minutes = (milliseconds / 60_000) % 60
        let seconds = (milliseconds / 1000) % 60
        return hours > 0 ? String(format: "%d:%02d:%02d.%03d", hours, minutes, seconds, milliseconds % 1000)
            : String(format: "%02d:%02d.%03d", minutes, seconds, milliseconds % 1000)
    }
    private func seek(_ date: Date) {
        pausePlayback()
        playback.seek(to: date.timeIntervalSince(analysis?.start ?? session.startedAt))
    }
    private func step(forward: Bool) {
        guard let date = channel?.sampleTime(relativeTo: cursor, forward: forward, ecu: selectedECU == "*" ? nil : selectedECU) else { return }
        seek(date)
    }
    private func pausePlayback() {
        playback.pause()
        playbackTask?.cancel()
        playbackTask = nil
    }
    private func togglePlayback() {
        if playback.isPlaying { pausePlayback(); return }
        playback.play()
        guard playback.isPlaying else { return }
        playbackTask?.cancel()
        playbackTask = Task {
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled, playback.isPlaying {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard !Task.isCancelled else { return }
                let now = clock.now
                let elapsed = previous.duration(to: now).components
                playback.advance(elapsed: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                previous = now
            }
        }
    }
}
