import ApexCore
import AppKit
import SwiftUI

enum BenchPage: String, CaseIterable, Identifiable {
    case instruments, trend, diagnostics
    var id: Self { self }
    var title: String { DeskCopy.text("bench." + rawValue) }
}

enum BenchAdapterDiscovery {
    static func unambiguousPort(in devices: [SerialDevice]) -> SerialDevice? {
        let named = devices.filter { port in
            let name = (port.name + " " + port.path).lowercased()
            return ["obdlink", "elm327", "vlinker"].contains(where: name.contains)
        }
        return named.count == 1 ? named.first : nil
    }
}

enum BenchSignals {
    static func ordered(available: [TelemetryMetric], pinned: [TelemetryMetric]) -> [TelemetryMetric] {
        let first = pinned.filter(available.contains)
        return first + available.filter { !first.contains($0) }
    }

    static func bank<T>(_ number: Int, in metrics: [T]) -> [T] {
        guard !metrics.isEmpty else { return [] }
        let start = min(max(0, number), (metrics.count - 1) / 4) * 4
        return Array(metrics.dropFirst(start).prefix(4))
    }
}

struct MechanicBenchDisplay: View {
    @EnvironmentObject private var store: Workbench
    @State private var bank = 0
    @State private var trend: BenchChannel = .primary(.rpm)
    @State private var cycling = false
    @State private var window: TimeInterval = 60
    @State private var inspection = ChartInspection()
    @State private var lastScanRequest = Date.distantPast
    @State private var cache = ChartSeriesCache()
    private var signals: [BenchChannel] {
        let metrics = BenchSignals.ordered(available: store.visibleMetrics, pinned: store.trackedMetrics)
        let addresses = store.vehicle.ecuAddresses.sorted()
        var channels = metrics.map(BenchChannel.primary)
        for definition in store.availableSensorDefinitions where definition.available(on: store.supportedPIDs) {
            for ecu in addresses where store.ecuSupportedPIDs[ecu]?.contains(definition.pid) == true ||
                store.customSensorHistory["\(definition.id.uuidString):\(ecu)"] != nil {
                channels.append(.custom(definition, ecu))
            }
        }
        for metric in metrics {
            let sources = addresses.filter { store.ecuSupportedPIDs[$0]?.contains(metric.pid) == true || store.signalHistory["\($0):\(metric.pid)"] != nil }
            if sources.count > 1 { channels.append(contentsOf: sources.map { .ecu(metric, $0) }) }
        }
        return channels
    }
    private var bankCount: Int { max(1, (signals.count + 3) / 4) }
    private var visible: [BenchChannel] { BenchSignals.bank(bank, in: signals) }
    private var priorities: [TelemetryMetric] { (store.benchPage == .trend ? [trend] : visible).compactMap(\.metric) }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 1020
            VStack(alignment: .leading, spacing: 0) {
                controls(compact: compact)
                    .padding(.horizontal, compact ? 20 : 32).padding(.vertical, compact ? 7 : 12)
                Divider()
                if !store.status.isConnected {
                    waiting.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    GeometryReader { area in
                        switch store.benchPage {
                        case .instruments:
                            instruments(size: area.size)
                        case .trend:
                            if !signals.isEmpty {
                                BenchTrend(channel: $trend, channels: signals, cache: cache, span: $window, inspection: $inspection)
                            } else { noSignals }
                        case .diagnostics:
                            BenchDiagnostics(height: area.size.height)
                        }
                    }
                }
                Divider()
                statusLine(compact: compact)
            }
        }
        .background(Palette.bg)
        .onChange(of: signals, initial: true) { _, available in
            bank = min(bank, bankCount - 1)
            if let first = available.first, !available.contains(trend) { trend = first }
        }
        .onChange(of: priorities, initial: true) { _, metrics in store.setBenchPriorities(metrics) }
        .onChange(of: store.connectionStartedAt) { _, _ in bank = 0; inspection.clear(); lastScanRequest = .distantPast }
        .onDisappear { store.setBenchPriorities([]) }
        .task {
            while !Task.isCancelled {
                let now = Date()
                store.reconnectForBench(at: now)
                if store.status == .live, !store.isReplay, !store.isPaused, !store.isScanning,
                   let last = store.diagnosticsScannedAt, now.timeIntervalSince(last) >= 60,
                   now.timeIntervalSince(lastScanRequest) >= 60 {
                    lastScanRequest = now
                    store.scanDiagnostics()
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
        .task(id: cycling && store.status.isConnected) {
            guard cycling, store.status.isConnected else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                if !store.showConnection && !store.showSettings && store.reviewSession == nil && inspection.frozenEnd == nil { advance() }
            }
        }
        .task(id: store.status.reachesModules) {
            guard store.status.reachesModules else { return }
            let activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: DeskCopy.text("bench.title"))
            defer { ProcessInfo.processInfo.endActivity(activity) }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        }
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 14) {
            ForEach(BenchPage.allCases) { page in
                Button {
                    cycling = false
                    store.benchPage = page
                } label: {
                    Text(page.title).font(.system(size: compact ? 17 : 21, weight: .semibold))
                        .foregroundStyle(store.benchPage == page ? Palette.text : Palette.muted)
                        .padding(.horizontal, compact ? 9 : 13)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if store.benchPage == page { Capsule().fill(Palette.accent).frame(height: 3) }
                        }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.benchPage == page ? .isSelected : [])
            }
            Spacer(minLength: 4)
            if store.status.isConnected {
                if store.benchPage == .instruments && bankCount > 1 {
                    BenchPager(index: $bank, count: bankCount, stopCycling: { cycling = false })
                }
                Button { store.togglePause() } label: {
                    Label(ChartStudio.text(store.isPaused ? "acquisition.resume" : "acquisition.pause"),
                          systemImage: store.isPaused ? "play.fill" : "pause.fill").labelStyle(.iconOnly)
                        .frame(minWidth: 34, minHeight: 34)
                }
                .buttonStyle(.borderless)
                .help(ChartStudio.text(store.isPaused ? "acquisition.resume" : "acquisition.pause"))
                Button { cycling.toggle() } label: {
                    Label(DeskCopy.text(cycling ? "bench.stopCycle" : "bench.cycle"), systemImage: "repeat")
                        .foregroundStyle(cycling ? Palette.accent : Palette.muted)
                        .labelStyle(.iconOnly).frame(minWidth: 34, minHeight: 34)
                }
                .buttonStyle(.borderless).help(DeskCopy.text(cycling ? "bench.stopCycle" : "bench.cycle"))
                .accessibilityAddTraits(cycling ? .isSelected : [])
            }
        }
    }

    private func advance() {
        switch store.benchPage {
        case .instruments where bank + 1 < bankCount: bank += 1
        case .instruments: store.benchPage = signals.isEmpty ? .diagnostics : .trend
        case .trend: store.benchPage = .diagnostics
        case .diagnostics: bank = 0; store.benchPage = .instruments
        }
    }

    @ViewBuilder private func instruments(size: CGSize) -> some View {
        if visible.isEmpty { noSignals }
        else {
            let columns = min(2, visible.count)
            let rows = (visible.count + columns - 1) / columns
            let width = max(1, (size.width - CGFloat(columns - 1)) / CGFloat(columns))
            let height = max(1, (size.height - CGFloat(rows - 1)) / CGFloat(rows))
            TimelineView(.periodic(from: .now, by: 0.5)) { clock in
                VStack(spacing: 0) {
                    ForEach(0..<rows, id: \.self) { row in
                        if row > 0 { Rectangle().fill(Palette.line).frame(height: 1) }
                        HStack(spacing: 0) {
                            ForEach(0..<columns, id: \.self) { column in
                                if column > 0 { Rectangle().fill(Palette.line).frame(width: 1) }
                                let index = row * columns + column
                                if visible.indices.contains(index) {
                                    instrument(visible[index], size: CGSize(width: width, height: height), now: clock.date)
                                        .frame(width: width, height: height)
                                } else { Color.clear.frame(width: width, height: height) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func instrument(_ channel: BenchChannel, size: CGSize, now: Date) -> some View {
        let end = store.chartEnd(at: now, for: channel.metric)
        let series = channel.data(in: store, cache: cache, end: end, span: 60)
        let last = series.latest
        let freshness = channel.freshness(in: store, series: series, now: now)
        let ink = channel.tint
        let value = last.map { L10n.number($0.value, decimals: channel.decimals) } ?? "—"
        let unit = channel.unit(in: store)
        let source = channel.sourceLabel(in: store, at: last?.timestamp)
        let inset = min(29, max(15, size.height * 0.09))
        return Button {
            cycling = false
            trend = channel
            inspection.clear()
            store.benchPage = .trend
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(channel.name).font(.system(size: min(27, max(18, size.height * 0.095)), weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.78)
                    Spacer(minLength: 2)
                    Text(source)
                        .font(.system(size: min(18, max(14, size.height * 0.06)), weight: .medium, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(value)
                        .font(.system(size: min(132, size.height * 0.40, size.width * 0.22), weight: .medium, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    Text(unit).font(.system(size: min(31, max(18, size.height * 0.10)), weight: .medium))
                        .foregroundStyle(Palette.muted).fixedSize()
                }
                Spacer(minLength: 0)
                Sparkline(samples: series.points, color: ink, filled: false, end: end, breaks: channel.metric.map(store.traceBreaks) ?? store.acquisitionBreaks)
                    .frame(height: min(61, max(19, size.height * 0.16))).accessibilityHidden(true)
                Text(freshness.title + " · " + ChartStudio.age(last?.timestamp, now: now))
                    .font(.system(size: min(19, max(15, size.height * 0.065)), weight: .medium)).monospacedDigit()
                    .foregroundStyle(freshness == .delayed ? Palette.amber : Palette.muted)
            }
            .padding(.horizontal, inset).padding(.vertical, min(18, inset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore).accessibilityLabel(channel.name)
        .accessibilityValue([value, unit, source, freshness.title, ChartStudio.age(last?.timestamp, now: now)].joined(separator: ", "))
        .accessibilityHint(DeskCopy.text("bench.openTrend"))
    }

    private var noSignals: some View {
        VStack(spacing: 14) {
            Text(ChartStudio.text("state.waiting")).font(.largeTitle.weight(.semibold))
            Text(DeskCopy.text("bench.noSignals")).font(.title3).foregroundStyle(Palette.muted)
            Button(BenchPage.diagnostics.title) { store.benchPage = .diagnostics }
                .buttonStyle(ControlSurface())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var waiting: some View {
        VStack(spacing: 15) {
            Text(store.status == .ethernet ? store.status.displayName : DeskCopy.text(store.status == .connecting ? "bench.connecting" : "bench.waiting"))
                .font(.system(size: 42, weight: .semibold)).multilineTextAlignment(.center)
            Text(waitingDetail).font(.title3).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 610)
            HStack(spacing: 12) {
                Button(L10n.text("Connection")) { store.showConnection = true }.buttonStyle(ControlSurface(appearance: .solid))
                if store.status == .ethernet {
                    Button(DeskCopy.text("overview.ethernet.action")) { store.focusMode = false; store.openModuleScan() }
                        .buttonStyle(ControlSurface())
                } else {
                    Button(AppPage.sessions.navigationTitle) { store.focusMode = false; store.selectedPage = .sessions }
                        .buttonStyle(ControlSurface())
                }
            }.padding(.top, 4)
        }.padding(24)
    }

    private var waitingDetail: String {
        if store.status == .failed { return store.connectionError ?? store.statusMessage }
        if store.status == .ethernet { return DeskCopy.text("overview.ethernet.detail") }
        if store.status == .connecting { return store.statusMessage }
        if store.lastSuccessfulConnection != nil && !store.benchConnectionHeld { return DeskCopy.text("bench.reconnect") }
        return DeskCopy.text("bench.firstConnection")
    }

    private func statusLine(compact: Bool) -> some View {
        let scan = store.benchScan
        return HStack(spacing: compact ? 10 : 16) {
            Label(store.isReplay ? Cockpit.text("replay") : store.status.sourceLabel,
                  systemImage: store.isReplay ? "play.rectangle" : "cable.connector")
            if store.status.isConnected {
                Text(store.isPaused ? ChartStudio.text("state.paused") : DeskCopy.format("bench.rate", L10n.number(store.sampleRate, decimals: 1)))
                if !compact { Text(DeskCopy.format(store.vehicle.ecuAddresses.count == 1 ? "bench.ecu" : "bench.ecus", String(store.vehicle.ecuAddresses.count))) }
                Spacer(minLength: 4)
                Button { cycling = false; store.benchPage = .diagnostics } label: {
                    Label(scan.title, systemImage: scan == .reported || scan == .partial ? "exclamationmark.triangle" : "stethoscope")
                        .foregroundStyle(scan == .reported || scan == .partial ? Palette.amber : Palette.text)
                }.buttonStyle(.plain)
            } else { Spacer() }
        }
        .font(.system(size: compact ? 14 : 17, weight: .medium)).monospacedDigit()
        .padding(.horizontal, compact ? 22 : 32).frame(minHeight: compact ? 43 : 54)
    }
}

extension Workbench {
    var benchScan: OverviewScanResult {
        OverviewScanResult(connected: status.isConnected, coverage: diagnosticCoverage,
                           hasFindings: !faults.isEmpty || milOn == true || (reportedDTCCount ?? 0) > 0)
    }
}

extension OverviewScanResult {
    var title: String {
        switch self {
        case .waiting: L10n.text("Awaiting scan")
        case .partial: DeskCopy.text("overview.scanPartial")
        case .reported: L10n.text("Attention needed")
        case .clear: DeskCopy.text("overview.scanNoCodes")
        }
    }
}

struct BenchPager: View {
    @Binding var index: Int
    let count: Int
    var stopCycling: () -> Void = {}

    var body: some View {
        HStack(spacing: 3) {
            Button { stopCycling(); index = (index + count - 1) % count } label: {
                Label(DeskCopy.text("bench.previous"), systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 32, height: 34)
            }
            Text("\(index + 1) / \(count)").font(.body.monospacedDigit()).fixedSize()
            Button { stopCycling(); index = (index + 1) % count } label: {
                Label(DeskCopy.text("bench.next"), systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 32, height: 34)
            }
        }
        .buttonStyle(.borderless)
    }
}
