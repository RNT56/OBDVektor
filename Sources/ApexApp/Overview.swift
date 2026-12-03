import ApexCore
import AppKit
import SwiftUI

struct OverviewPage: View {
    @EnvironmentObject private var store: Workbench
    @State private var showsReference = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 965
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.status.isConnected {
                        WorkspaceHeaderLayout {
                            heading
                            sectionPicker
                        }
                    }

                    if store.status == .ethernet {
                        OverviewEthernetCard()
                    } else if !store.status.isConnected {
                        AdapterLanding(artWidth: min(358, proxy.size.width * 0.35))
                        offlineLibrary(width: proxy.size.width)
                    } else {
                        ResolvedVehicleHero(showDetails: true, compact: true)
                        switch store.overviewSection {
                        case .instruments:
                            if wide {
                                HStack(alignment: .top, spacing: 14) {
                                    MetricStrip(twoColumns: true).frame(width: min(475, (proxy.size.width - 64) * 0.41))
                                    TelemetryCard()
                                }
                                HStack(alignment: .top, spacing: 14) {
                                    BusOverviewCard().frame(height: 193)
                                    DiagnosticSummary()
                                }
                            } else {
                                MetricStrip()
                                TelemetryCard()
                                compactBus
                                DiagnosticSummary()
                            }
                        case .modules:
                            ModuleInspector()
                        }
                    }

                    if store.status.isConnected || store.status == .ethernet {
                        ProfileConnectBanner()
                        CaseOverviewEntry()
                    }
                }
                .padding(.horizontal, wide ? 25 : 20).padding(.top, 21).padding(.bottom, 24)
                .frame(maxWidth: 1680).frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: store.overviewSection)
            }
        }
        .sheet(isPresented: $showsReference) { FaultReferenceSheet(initialCode: nil) }
    }

    private func offlineLibrary(width: CGFloat) -> some View {
        let count = width >= 1480 ? 4 : (width >= 630 ? 2 : 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text(DeskCopy.text("landing.offline")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: count), alignment: .leading, spacing: 12) {
                WorkspaceRoute(title: AppPage.library.navigationTitle, detail: DeskCopy.text("route.catalog"),
                               symbol: AppPage.library.symbolName, tint: AppPage.library.tint) {
                    WorkbenchDestination.catalog("").open(in: store)
                }
                WorkspaceRoute(title: Cockpit.text("faultGuide"), detail: DeskCopy.text("route.codes"),
                               symbol: "book.pages", tint: AppPage.diagnostics.tint) { showsReference = true }
                WorkspaceRoute(title: AppPage.sessions.navigationTitle, detail: DeskCopy.text("route.sessions"),
                               symbol: AppPage.sessions.symbolName, tint: AppPage.sessions.tint) { store.selectedPage = .sessions }
                WorkspaceRoute(title: AppPage.cases.navigationTitle, detail: DeskCopy.text("route.cases"),
                               symbol: AppPage.cases.symbolName, tint: AppPage.cases.tint) { store.selectedPage = .cases }
            }
        }
    }

    private var heading: some View {
        WorkspaceHeading(title: L10n.text("Vehicle overview"), subtitle: [
            store.isReplay ? Cockpit.text("replay") : (store.status == .demo ? L10n.text("Simulated drive") : ""),
            streamLabel,
            store.status.isConnected ? L10n.plural(store.supportedMetrics.count, one: "1 signal", other: "%d signals") : ""
        ].filter { !$0.isEmpty }.joined(separator: " · "), page: .overview)
    }

    private var compactBus: some View {
        Button { store.overviewSection = .modules } label: {
            HStack(spacing: 10) {
                Label(DeskCopy.text("overview.bus"), systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.headline)
                Spacer()
                Text(DeskCopy.format("overview.busCounts", store.vehicle.ecuAddresses.count, store.supportedPIDs.count))
                    .font(.callout).monospacedDigit().foregroundStyle(Palette.muted)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 17).padding(.vertical, 11).instrumentPanel(13)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var sectionPicker: some View {
        if store.status.isConnected {
            VectorSegments(DeskCopy.text("overview.view"), selection: $store.overviewSection,
                options: OverviewSection.allCases.map { VectorOption($0, $0.title) })
        }
    }

    private var streamLabel: String {
        if store.status.isConnected {
            if store.isPaused { return L10n.text("Acquisition paused") }
            return store.readings.isEmpty ? L10n.text("Waiting for telemetry") : L10n.text("Streaming telemetry")
        }
        return store.status.displayName
    }
}

private struct AdapterLanding: View {
    @EnvironmentObject private var store: Workbench

    let artWidth: CGFloat
    private let phosphor = Color(red: 0.79, green: 0.96, blue: 0.45)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 7) {
                        if store.status == .connecting {
                            ProgressView().controlSize(.small).tint(phosphor)
                        } else {
                            Image(systemName: store.status == .failed ? "exclamationmark.triangle.fill" : "cable.connector")
                                .accessibilityHidden(true)
                        }
                        Text(store.status.displayName)
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(phosphor)
                    Text(store.status == .connecting ? L10n.text("Connecting…") : DeskCopy.text(store.status == .failed ? "landing.failed.title" : "landing.title"))
                        .font(.system(size: 38, weight: .semibold)).tracking(-1.25)
                        .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(store.status == .failed ? (store.connectionError ?? store.statusMessage) :
                            DeskCopy.text(store.status == .connecting ? "landing.connecting.detail" : "landing.how"))
                        .font(.body).foregroundStyle(Color(white: 0.86))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .frame(maxWidth: 410, alignment: .leading)
                }.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                AdapterArtwork().frame(width: artWidth)
                    .padding(.trailing, 6)
            }
            .padding(.horizontal, 29).padding(.vertical, 22)
            .frame(maxWidth: .infinity, minHeight: 185, alignment: .leading)
            .background {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.10), Color(white: 0.17)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing)
                    Canvas { context, size in
                        var dots = Path()
                        for x in stride(from: size.width * 0.54, to: size.width, by: 13) {
                            for y in stride(from: CGFloat(7), to: size.height, by: 13) {
                                dots.addEllipse(in: CGRect(x: x, y: y, width: 1.25, height: 1.25))
                            }
                        }
                        context.fill(dots, with: .linearGradient(Gradient(colors: [.clear, .white.opacity(0.28)]),
                            startPoint: CGPoint(x: size.width * 0.54, y: 0), endPoint: CGPoint(x: size.width, y: 0)))
                    }.accessibilityHidden(true)
                }
            }

            VehicleFilterLayout(minimumWidth: 175, spacing: 8) {
                ForEach(ConnectionMethod.allCases) { method in
                    Button {
                        store.connectionMethod = method
                        store.showConnection = true
                    } label: {
                        HStack(spacing: 10) {
                            WorkspaceSymbol(symbol: method.symbol, tint: Palette.accent, size: 31)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(method.title).font(.body.weight(.semibold))
                                Text(DeskCopy.text("landing." + method.rawValue + ".detail")).font(.callout).foregroundStyle(Palette.muted)
                            }.fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 3)
                            Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted)
                        }
                        .padding(11).frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 11))
                    }.buttonStyle(OverviewCardPressStyle())
                    .accessibilityLabel(method.title)
                    .accessibilityHint(DeskCopy.text("landing." + method.rawValue + ".detail"))
                }
            }.disabled(store.status == .connecting).padding(10)
            if store.status == .connecting {
                Button(L10n.text("Cancel connection")) { store.disconnect() }
                    .buttonStyle(ControlSurface()).padding(.bottom, 12)
            }
        }
        .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .instrumentPanel(20)
    }
}

private struct OverviewEthernetCard: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 15) {
                Image(systemName: "network")
                    .font(.system(size: 24)).foregroundStyle(Palette.accent)
                    .frame(width: 48, height: 48)
                    .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(DeskCopy.text("overview.ethernet.title"))
                        .font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                    Text(DeskCopy.text("overview.ethernet.detail"))
                        .font(.callout).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Button { store.openModuleScan() } label: {
                Label(DeskCopy.text("overview.ethernet.action"), systemImage: "point.3.connected.trianglepath.dotted")
            }.buttonStyle(ControlSurface(appearance: .solid))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .instrumentPanel()
    }
}

enum BusCadence {
    static func bins(history: [String: [TelemetrySample]], at now: Date) -> [Int] {
        let start = now.addingTimeInterval(-10)
        var buckets = Array(repeating: 0, count: 20)
        for series in history.values {
            var previous: Date?
            for sample in series.reversed() {
                if sample.timestamp < start { break }
                guard sample.timestamp <= now, sample.timestamp != previous, sample.value.isFinite else { continue }
                previous = sample.timestamp
                let index = min(Int(sample.timestamp.timeIntervalSince(start) * 2), buckets.count - 1)
                buckets[index] += 1
            }
        }
        return buckets
    }
}

private struct BusOverviewCard: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        Button {
            store.overviewSection = .modules
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(DeskCopy.text("overview.bus"), systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Palette.muted)
                }
                Text(store.vehicle.protocolName == "—" ? DeskCopy.text("overview.noResponse") : store.vehicle.protocolName)
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 5)
                HStack(spacing: 14) {
                    count(store.vehicle.ecuAddresses.count, title: DeskCopy.text("overview.ecus"))
                    Divider().frame(height: 32)
                    count(store.supportedPIDs.count, title: DeskCopy.text("overview.reported"))
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let bins = BusCadence.bins(history: store.signalHistory, at: timeline.date)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(DeskCopy.text("overview.activity")).font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.muted)
                            Spacer()
                            Text(Duration.seconds(10).formatted(.units(allowed: [.seconds], width: .narrow).locale(L10n.locale)))
                                .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                        Canvas { context, size in
                            let width = size.width / CGFloat(bins.count)
                            let peak = Double(max(bins.max() ?? 0, 1))
                            for (position, count) in bins.enumerated() {
                                let height = max(1, size.height * Double(count) / peak)
                                let rect = CGRect(x: CGFloat(position) * width, y: size.height - height,
                                                  width: max(1, width - 2), height: height)
                                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(count > 0 ? Palette.accent.opacity(0.7) : Palette.line))
                            }
                        }.frame(height: 13)
                    }.accessibilityElement(children: .ignore)
                    .accessibilityLabel(DeskCopy.format("overview.activityCount", bins.reduce(0, +)))
                }
                Divider()
                HStack {
                    Text(DeskCopy.text("overview.measured")).font(.caption2).foregroundStyle(Palette.muted)
                    Spacer(minLength: 3)
                    if let date = store.lastUpdated {
                        Text(date, format: .dateTime.hour().minute().second()).font(.system(.caption2, design: .monospaced))
                    } else { Text("—").foregroundStyle(Palette.muted) }
                }
            }.padding(15)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .instrumentPanel()
        }.buttonStyle(.plain)
        .help(DeskCopy.text("overview.openNetwork"))
    }

    private func count(_ value: Int, title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(store.status.isConnected ? String(value) : "—")
                .font(.system(size: 27, weight: .medium, design: .rounded)).monospacedDigit()
            Text(title).font(.system(size: 10)).foregroundStyle(Palette.muted)
        }
    }
}

enum OverviewScanResult: Equatable {
    case waiting, partial, reported, clear

    init(connected: Bool, coverage: [ECUDiagnosticCoverage], hasFindings: Bool) {
        guard connected else { self = .waiting; return }
        if hasFindings { self = .reported; return }
        let snapshot = DiagnosticDeskSnapshot(faults: [], coverage: coverage, readiness: [], scannedAt: nil,
            isConnected: connected, isReading: false, origin: .vehicle)
        switch snapshot.state {
        case .notRead: self = .waiting
        case .reported: self = .clear
        default: self = .partial
        }
    }
}

private struct DiagnosticSummary: View {
    @EnvironmentObject private var store: Workbench
    private var scan: OverviewScanResult {
        OverviewScanResult(connected: store.status.isConnected, coverage: store.diagnosticCoverage,
                           hasFindings: !store.faults.isEmpty || store.milOn == true || (store.reportedDTCCount ?? 0) > 0)
    }
    private var tint: Color { scan == .reported || scan == .partial ? Palette.amber : (scan == .clear ? Palette.accent : Palette.muted) }
    private var headline: String {
        switch scan {
        case .waiting: L10n.text("Awaiting scan")
        case .partial: DeskCopy.text("overview.scanPartial")
        case .reported: L10n.text("Attention needed")
        case .clear: DeskCopy.text("overview.scanNoCodes")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("Diagnostics")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Image(systemName: "stethoscope").font(.system(size: 15)).foregroundStyle(Palette.muted)
            }
            .padding(.bottom, 19)
            HStack(spacing: 12) {
                Image(systemName: scan == .clear ? "checkmark.shield" : (scan == .reported ? "exclamationmark.triangle" : "shield"))
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 46, height: 46)
                    .background(tint.opacity(0.075), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.system(size: 14, weight: .semibold))
                    if let date = store.diagnosticsScannedAt {
                        Text(date, format: .dateTime.hour().minute().second()).font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.muted)
                    } else { Text(L10n.text("OBD-II diagnostics")).font(.caption).foregroundStyle(Palette.muted) }
                }
            }
            .padding(.bottom, 19)
            Rectangle().fill(Palette.line).frame(height: 1)
            summaryRow(L10n.text("Fault codes"), value: store.status.isConnected && (store.diagnosticCoverage.contains(where: { $0.service.status != nil && $0.state == .success }) || !store.faults.isEmpty) ? String(store.faults.count) : "—")
            summaryRow(L10n.text("Readiness"), value: store.readiness.isEmpty || !store.status.isConnected ? "—" : L10n.format("%d / %d ready", store.completedMonitorCount, store.readiness.count))
            if store.status.isConnected && !store.readiness.isEmpty {
                HStack(spacing: 3) {
                    ForEach(store.readiness) { monitor in
                        Capsule().fill(monitor.complete ? Palette.accent.opacity(0.82) : Palette.amber.opacity(0.8))
                            .frame(maxWidth: .infinity).frame(height: 4)
                            .help("\(L10n.text(monitor.name)) · \(monitor.ecu)")
                    }
                }
                .padding(.top, 6)
                .accessibilityHidden(true)
            }
            summaryRow(L10n.text("Check engine light"), value: store.status.isConnected ? (store.milOn.map { $0 ? L10n.text("On") : L10n.text("Off") } ?? "—") : "—")
            Spacer(minLength: 13)
            Button { store.selectedPage = .diagnostics } label: {
                HStack {
                    Text(L10n.text("Open diagnostics"))
                    Spacer()
                    Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
                }
            }
            .buttonStyle(ControlSurface())
        }
        .padding(19)
        .frame(minHeight: 292, alignment: .topLeading)
        .instrumentPanel()
    }

    private func summaryRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Palette.muted)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.top, 13)
    }
}

private struct OverviewCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.99 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
