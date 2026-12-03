import ApexCore
import SwiftUI

struct ModuleMeasurement: Identifiable {
    let metric: TelemetryMetric
    let sample: TelemetrySample
    let history: [TelemetrySample]
    var id: UInt8 { metric.pid }
}

struct ModuleSnapshot {
    let ecu: String
    let name: String?
    let advertised: [UInt8]
    let measurements: [ModuleMeasurement]

    init(ecu: String, names: [VehicleInformationRecord], capabilities: [String: Set<UInt8>],
         current: [MetricReading], history: [String: [TelemetrySample]]) {
        self.ecu = ecu
        name = names.first { $0.ecu == ecu && $0.kind == .ecuName && !$0.value.isEmpty }?.value
        advertised = capabilities[ecu, default: []].sorted()
        let currentReadings = Dictionary(current.filter { $0.ecu == ecu }.map { ($0.definition.id, $0) },
                                         uniquingKeysWith: { $0.timestamp > $1.timestamp ? $0 : $1 })
        measurements = TelemetryMetric.allCases.compactMap { metric in
            let series = history["\(ecu):\(metric.pid)"] ?? []
            let reading = currentReadings[metric.pid]
            let observed: TelemetrySample?
            if let reading, reading.value.isFinite, series.last.map({ $0.timestamp < reading.timestamp }) ?? true {
                observed = TelemetrySample(timestamp: reading.timestamp, value: reading.value)
            } else { observed = series.last(where: { $0.value.isFinite }) }
            guard let observed else { return nil }
            return ModuleMeasurement(metric: metric, sample: observed, history: series)
        }
    }
}

struct ModuleInspector: View {
    @EnvironmentObject private var store: Workbench
    @State private var showParameters = false

    private var addresses: [String] {
        Set(store.vehicle.ecuAddresses).union(store.ecuSupportedPIDs.keys).union(store.rawReadings.map(\.ecu)).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let ecu = store.selectedModule.flatMap({ addresses.contains($0) ? $0 : nil }) ?? addresses.first {
                let snapshot = ModuleSnapshot(ecu: ecu, names: store.vehicle.information,
                                              capabilities: store.ecuSupportedPIDs, current: store.rawReadings, history: store.signalHistory)
                HStack(spacing: 10) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(Palette.accent)
                    Text(DeskCopy.text("network.title")).font(.system(size: 18, weight: .semibold))
                    Spacer()
                    VectorSelect(
                        DeskCopy.text("network.select"),
                        selection: Binding(get: { ecu }, set: { store.selectedModule = $0 }),
                        options: addresses.map { VectorOption($0, "ECU " + $0, icon: "cpu") },
                        icon: "cpu", expands: true
                    )
                    .frame(minWidth: 110, idealWidth: 145, maxWidth: 190)
                }
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 11) {
                        Image(systemName: "cpu").font(.system(size: 19, weight: .medium)).foregroundStyle(Palette.accent)
                            .frame(width: 40, height: 40)
                            .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(snapshot.name.map { "\($0) · ECU \(ecu)" } ?? "ECU " + ecu)
                                .font(.system(size: 16, weight: .semibold)).textSelection(.enabled)
                            Text(DeskCopy.format("network.counts", snapshot.measurements.count, snapshot.advertised.count))
                                .font(.caption).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        Text(store.vehicle.protocolName).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Palette.muted).lineLimit(2)
                    }
                    Divider()
                    HStack {
                        InstrumentCaption(DeskCopy.text("network.signal"))
                        Spacer()
                        InstrumentCaption(DeskCopy.text("network.value")).frame(width: 112, alignment: .trailing)
                        InstrumentCaption(DeskCopy.text("network.time")).frame(width: 94, alignment: .trailing)
                        Color.clear.frame(width: 24, height: 1)
                    }
                    if snapshot.measurements.isEmpty {
                        Text(DeskCopy.text("network.noSamples")).font(.callout).foregroundStyle(Palette.muted)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(snapshot.measurements) { measurement in
                            measurementRow(measurement, ecu: ecu)
                        }
                    }
                    Divider()
                    DisclosureGroup(isExpanded: $showParameters) {
                        if snapshot.advertised.isEmpty {
                            Text(DeskCopy.text("network.noneAdvertised")).font(.caption).foregroundStyle(Palette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)], spacing: 8) {
                                ForEach(snapshot.advertised, id: \.self) { pid in
                                    HStack(spacing: 8) {
                                        Text(String(format: "%02X", pid)).font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.accent)
                                        Text(TelemetryMetric(pid: pid)?.name ?? DeskCopy.text("network.rawParameter"))
                                            .font(.caption).lineLimit(1)
                                    }
                                }
                            }.padding(.top, 9)
                        }
                    } label: { Text(DeskCopy.text("network.raw")).font(.callout.weight(.medium)) }
                }.padding(17).background(Palette.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
            } else {
                Image(systemName: "cpu").font(.title2).foregroundStyle(Palette.muted)
                Text(DeskCopy.text("network.noECU")).font(.title3.weight(.semibold))
                Text(DeskCopy.text("network.noECUCopy")).font(.callout).foregroundStyle(Palette.muted)
                Button(L10n.text("Connection")) { store.showConnection = true }.buttonStyle(ControlSurface())
            }
        }.padding(19).instrumentPanel()
        .onChange(of: store.selectedModule) { _,_ in showParameters = false }
    }

    private func measurementRow(_ item: ModuleMeasurement, ecu: String) -> some View {
        let metric = item.metric
        let selectable = store.supportedPIDs.contains(metric.pid)
        return Button {
            WorkbenchDestination.signal(metric, ecu).open(in: store)
        } label: {
            HStack(spacing: 8) {
                Text(String(format: "%02X", metric.pid)).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.muted).frame(width: 24)
                Text(metric.name).font(.system(size: 12, weight: .medium)).lineLimit(2)
                if store.pausedMetrics.contains(metric) || store.isPaused {
                    Image(systemName: "pause.circle").foregroundStyle(Palette.amber).accessibilityLabel(Cockpit.text("paused"))
                }
                Spacer(minLength: 4)
                Sparkline(samples: item.history.suffix(36).map { PlotSample(timestamp: $0.timestamp, value: $0.value) },
                          color: Palette.signal(metric)).frame(width: 70, height: 18).accessibilityHidden(true)
                Text(L10n.number(store.displayNumber(item.sample.value, for: metric), decimals: metric.decimals) + " " + store.unit(metric))
                    .monospacedDigit().font(.system(size: 12, weight: .semibold)).frame(width: 112, alignment: .trailing)
                Text(item.sample.timestamp, format: .dateTime.hour().minute().second()).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.muted).frame(width: 94, alignment: .trailing)
                Image(systemName: "chart.xyaxis.line").font(.caption).frame(width: 24).foregroundStyle(selectable ? Palette.accent : Palette.muted)
            }.padding(.vertical, 3).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!selectable)
        .help(DeskCopy.text(selectable ? "network.openChart" : "overview.noResponse"))
    }
}
