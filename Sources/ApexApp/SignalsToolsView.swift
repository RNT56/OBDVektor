import ApexCore
import SwiftUI

struct ProtocolSelectionRow: View {
    @EnvironmentObject private var store: Workbench
    var body: some View {
        HStack {
            Text(L10n.text("protocol.label", table: "Telemetry"))
            Spacer()
            VectorSelect(
                L10n.text("protocol.label", table: "Telemetry"),
                selection: $store.selectedProtocol,
                options: DiagnosticProtocol.allCases.map { VectorOption($0, $0.name) },
                expands: true
            )
            .frame(minWidth: 180, idealWidth: 250, maxWidth: 280)
        }
        .font(.system(size: 12))
        .help(L10n.text("protocol.help", table: "Telemetry"))
    }
}

struct SignalsToolsPanel: View {
    enum Content { case all, collection, custom }
    var content = Content.all
    @EnvironmentObject private var store: Workbench
    @Environment(\.locale) private var locale
    @State private var showEditor = false
    @State private var showAll = false
    private var displayedMetrics: [TelemetryMetric] {
        showAll ? store.supportedMetrics : store.supportedMetrics.filter { store.trackedMetrics.contains($0) }
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 22) {
            if content != .custom {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(L10n.text("tracking.title", table: "Telemetry")).font(.system(size: 16, weight: .medium))
                        Spacer()
                        Toggle(L10n.text("tracking.showAll", table: "Telemetry"), isOn: $showAll)
                            .toggleStyle(.switch).controlSize(.small).font(.system(size: 11))
                    }
                    Text(L10n.text("tracking.help", table: "Telemetry"))
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    if displayedMetrics.isEmpty {
                        Text(L10n.text("tracking.empty", table: "Telemetry")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(displayedMetrics) { metric in trackingRow(metric) }
                            }
                        }
                        .frame(maxHeight: 230)
                    }
                }
            }
            if content == .all { Divider().overlay(Palette.line) }
            if content != .collection {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text(L10n.text("sensor.title", table: "Telemetry")).font(.system(size: 16, weight: .medium))
                        Spacer()
                        Button { showEditor = true } label: {
                            Label(L10n.text("sensor.add", table: "Telemetry"), systemImage: "plus")
                        }
                        .buttonStyle(ControlSurface())
                        .disabled(!store.status.isConnected || store.customSensors.count >= 64)
                    }
                    if store.availableSensorDefinitions.isEmpty {
                        Text(L10n.text("sensor.empty", table: "Telemetry"))
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    } else {
                        ForEach(store.availableSensorDefinitions) { definition in
                            HStack(alignment: .top, spacing: 18) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(definition.name).draggable(TraceSignal.custom(definition).tag).font(.system(size: 12, weight: .medium))
                                    Text(definition.request + " · " + (definition.equation ?? String(format: "%d + %d", definition.byteOffset, definition.byteWidth)))
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                                }
                                Spacer()
                                let readings = store.customSensorReadings.filter { $0.definition.id == definition.id }
                                if readings.isEmpty {
                                    Text(L10n.text(definition.available(on: store.supportedPIDs) ? "sensor.waiting" : "sensor.unsupported", table: "Telemetry"))
                                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                                } else {
                                    VStack(alignment: .trailing, spacing: 4) {
                                        ForEach(readings) { reading in
                                            customReadout(reading)
                                        }
                                    }
                                }
                                if store.customSensors.contains(where: { $0.id == definition.id }) {
                                Button { store.removeCustomSensor(definition) } label: {
                                    Image(systemName: "trash").foregroundStyle(Palette.muted)
                                    .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.text("sensor.remove", table: "Telemetry") + " " + definition.name)
                                }
                            }
                            .padding(.vertical, 7)
                        }
                    }
                }
            }
        }
        .padding(22)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
        .foregroundStyle(Palette.text)
        .sheet(isPresented: $showEditor) { CustomSensorEditor().environmentObject(store) }
    }

    private func customReadout(_ reading: CustomSensorReading) -> some View {
        let history = store.customSensorHistory[reading.id] ?? []
        let samples = history.map { PlotSample(timestamp: $0.timestamp, value: $0.value) }
        let minimum = history.map(\.value).min() ?? reading.value
        let maximum = history.map(\.value).max() ?? reading.value
        return HStack(spacing: 18) {
            Sparkline(samples: samples, color: Palette.accent)
                .frame(width: 130, height: 28).accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 5) {
                Text("\(reading.ecu) · \(L10n.number(reading.value, decimals: 3)) \(reading.definition.unit)")
                    .font(.system(size: 12, design: .monospaced))
                Text(L10n.format("sensor.windowRange", table: "Telemetry", L10n.number(minimum, decimals: 3), L10n.number(maximum, decimals: 3), reading.definition.unit))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func trackingRow(_ metric: TelemetryMetric) -> some View {
        HStack(spacing: 12) {
            Button { store.toggleTrack(metric) } label: {
                Image(systemName: store.trackedMetrics.contains(metric) ? "star.fill" : "star")
                    .foregroundStyle(store.trackedMetrics.contains(metric) ? Palette.accent : Palette.muted)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(!store.trackedMetrics.contains(metric) && store.trackedMetrics.count >= 8)
            .accessibilityLabel(L10n.text("tracking.track", table: "Telemetry") + " " + metric.name)
            Text(metric.name).font(.system(size: 12))
            Spacer()
            Text(store.displayValue(metric) + " " + store.unit(metric))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            Button { store.toggleSignalPause(metric) } label: {
                Image(systemName: store.pausedMetrics.contains(metric) ? "play.fill" : "pause.fill")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .help(L10n.text(store.pausedMetrics.contains(metric) ? "tracking.resume" : "tracking.pause", table: "Telemetry"))
            .accessibilityLabel(L10n.text(store.pausedMetrics.contains(metric) ? "tracking.resume" : "tracking.pause", table: "Telemetry") + " " + metric.name)
            Button { store.toggleHidden(metric) } label: {
                Image(systemName: store.hiddenMetrics.contains(metric) ? "eye.slash" : "eye")
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.hiddenMetrics.contains(metric) ? Palette.muted : Palette.text)
            .help(L10n.text(store.hiddenMetrics.contains(metric) ? "tracking.show" : "tracking.hide", table: "Telemetry"))
            .accessibilityLabel(L10n.text(store.hiddenMetrics.contains(metric) ? "tracking.show" : "tracking.hide", table: "Telemetry") + " " + metric.name)
        }
        .padding(.vertical, 3)
    }
}

struct CustomSensorEditor: View {
    var initialPID: UInt8? = nil
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var name = ""
    @State private var selectedPID: UInt8?
    @State private var byteOffset = 0
    @State private var byteWidth = 1
    @State private var equation = ""
    @State private var extended = ""
    @State private var byteOrder: SensorByteOrder = .bigEndian
    @State private var signed = false
    @State private var scale = "1"
    @State private var bias = "0"
    @State private var unit = ""
    @State private var error: (any Error)?

    init(initialPID: UInt8? = nil) { self.initialPID = initialPID }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 22) {
            Text(L10n.text("sensor.add", table: "Telemetry")).font(.system(size: 22, weight: .medium))
            Form {
                VectorActionMenu(L10n.text("sensor.oilPresets", table: "Telemetry"), items: ManufacturerOilPreset.allCases.map { preset in
                    VectorMenuAction(preset.title) {
                        name = preset.title
                        extended = preset.command
                        equation = preset.equation
                        unit = preset.unit
                    }
                })
                if ManufacturerOilPreset.allCases.contains(where: { $0.command == extended }) {
                    Text(L10n.text("sensor.oilApplicability", table: "Telemetry")).font(.caption)
                }
                TextField(L10n.text("sensor.name", table: "Telemetry"), text: $name)
                VectorSelect(
                    L10n.text("sensor.pid", table: "Telemetry"), selection: $selectedPID,
                    options: store.supportedPIDs.sorted().map { pid in
                        VectorOption(Optional(pid), String(format: "%02X", pid) + " · "
                            + (MetricDefinition.catalog.first { $0.id == pid }?.localizedName
                               ?? L10n.text("sensor.raw", table: "Telemetry")))
                    },
                    showsLabel: true, expands: true
                )
                TextField(L10n.text("sensor.extended", table: "Telemetry"), text: $extended)
                TextField(L10n.text("sensor.equation", table: "Telemetry"), text: $equation)
                Stepper(L10n.text("sensor.byteOffset", table: "Telemetry") + " · \(byteOffset)", value: $byteOffset, in: 0...(32 - byteWidth))
                VectorSelect(
                    L10n.text("sensor.byteWidth", table: "Telemetry"), selection: $byteWidth,
                    options: (1...4).map { VectorOption($0, L10n.integer($0)) },
                    showsLabel: true, expands: true
                )
                VectorSelect(
                    L10n.text("sensor.byteOrder", table: "Telemetry"), selection: $byteOrder,
                    options: [
                        VectorOption(SensorByteOrder.bigEndian, L10n.text("sensor.bigEndian", table: "Telemetry")),
                        VectorOption(SensorByteOrder.littleEndian, L10n.text("sensor.littleEndian", table: "Telemetry"))
                    ],
                    showsLabel: true, expands: true
                )
                Toggle(L10n.text("sensor.signed", table: "Telemetry"), isOn: $signed)
                TextField(L10n.text("sensor.scale", table: "Telemetry"), text: $scale)
                TextField(L10n.text("sensor.bias", table: "Telemetry"), text: $bias)
                TextField(L10n.text("sensor.unit", table: "Telemetry"), text: $unit)
            }
            .formStyle(.grouped).frame(height: 390)
            Text(L10n.text("sensor.formula", table: "Telemetry"))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            if let error { Text(L10n.error(error)).font(.system(size: 12)).foregroundStyle(Palette.amber) }
            HStack {
                Spacer()
                Button(L10n.text("sensor.cancel", table: "Telemetry")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("sensor.save", table: "Telemetry"), action: save)
                    .keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (selectedPID == nil && extended.isEmpty))
            }
        }
        .padding(26).frame(width: 540)
        .onAppear {
            selectedPID = initialPID.flatMap { store.supportedPIDs.contains($0) ? $0 : nil }
                ?? store.supportedPIDs.sorted().first
        }
        .onChange(of: byteWidth) { _, width in byteOffset = min(byteOffset, 32 - width) }
    }

    private func save() {
        do {
            let command = extended.uppercased().replacingOccurrences(of: " ", with: "")
            guard let selectedPID = command.isEmpty ? selectedPID : UInt8(command.suffix(2), radix: 16),
                  let multiplier = L10n.decimalInput(scale),
                  let addition = L10n.decimalInput(bias) else { throw CustomSensorError.invalidScale }
            let definition = try CustomSensorDefinition(name: name, pid: selectedPID, byteOffset: byteOffset,
                byteWidth: byteWidth, byteOrder: byteOrder, signed: signed, scale: multiplier, offset: addition, unit: unit, equation: equation.isEmpty ? nil : equation, extendedRequest: command.isEmpty ? nil : command)
            try store.addCustomSensor(definition)
            dismiss()
        } catch { self.error = error }
    }
}
