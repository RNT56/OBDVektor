import SwiftUI
import ApexCore

struct FreezeFrameSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                WorkspaceHeading(title: L10n.text("Freeze frame"), subtitle: L10n.text("The vehicle’s saved signal values when a fault was detected."),
                                 page: .diagnostics, symbol: "waveform.path.ecg.rectangle")
                Spacer()
                SheetCloseButton(title: L10n.text("Close freeze frame")) { dismiss() }
            }

            HStack(spacing: 10) {
                Text(diagnosticText(store.isReplay ? "origin.replay" : (store.status.isDemo ? "origin.simulation" : "origin.vehicle")))
                if !store.status.isConnected && store.freezeFrame != nil {
                    Text(diagnosticText("finding.previous"))
                }
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Palette.muted)

            if store.freezeFrameLoading {
                stateView(L10n.text("Reading saved fault context"), detail: L10n.text("Requesting frame 00 from the vehicle."), symbol: "snowflake", loading: true)
            } else if let error = store.freezeFrameError {
                stateView(L10n.text("Read interrupted"), detail: error, symbol: "exclamationmark.circle")
            } else if let result = store.freezeFrame {
                switch result.state {
                case .empty:
                    stateView(L10n.text("No saved freeze frame"), detail: L10n.text("The responding ECU reports no triggering fault for frame 00."), symbol: "checkmark.circle")
                case .unavailable:
                    stateView(L10n.text("Freeze frame unavailable"), detail: L10n.text("The vehicle did not return a readable frame 00."), symbol: "tray")
                case .captured where result.frames.isEmpty:
                    stateView(L10n.text("Freeze frame unavailable"), detail: L10n.text("The vehicle did not return a readable frame 00."), symbol: "tray")
                case .captured:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            ForEach(result.frames) { frame in frameView(frame) }
                        }
                    }.frame(maxHeight: 420)
                    Text(L10n.format("Retrieved %@ · OBD service 02 · frame 00", L10n.date(result.timestamp, timeStyle: .standard)))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                }
            } else {
                stateView(diagnosticText("freeze.notRead"), detail: diagnosticText("freeze.notRead.detail"), symbol: "snowflake")
            }
            HStack {
                Button(action: store.readFreezeFrame) {
                    Label(diagnosticText("action.readContext"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(ControlSurface())
                .disabled(!store.status.isConnected || store.isScanning || store.freezeFrameLoading)
                Spacer()
                Button(L10n.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(ControlSurface(appearance: .solid))
            }
        }
        .padding(28)
        .frame(width: 610)
        .background(Palette.bg)
        .foregroundStyle(Palette.text)
    }

    private func stateView(_ title: String, detail: String, symbol: String, loading: Bool = false) -> some View {
        VStack(spacing: 13) {
            if loading { ProgressView().controlSize(.small).tint(Palette.accent) }
            else { Image(systemName: symbol).font(.system(size: 29, weight: .light)).foregroundStyle(Palette.accent) }
            Text(title).font(.system(size: 16, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, minHeight: 180)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
    }

    private func frameView(_ frame: FreezeFrameSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(frame.triggerCode).font(.system(size: 20, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.accent).textSelection(.enabled)
                Spacer()
                Text(L10n.format("ECU %@", frame.ecu)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            ForEach(frame.fuelSystems) { system in
                Text(diagnosticFormat("fuel.system", system.system) + " · " + system.description())
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            if frame.readings.isEmpty && frame.fuelSystems.isEmpty {
                Text(L10n.text("The ECU returned the fault code with no readable signal values."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else {
                ForEach(frame.readings) { reading in
                    HStack {
                        Text(reading.definition.localizedName).font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Spacer()
                        Text(displayValue(reading))
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                        Text(displayUnit(reading)).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(20)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
    }

    private func displayValue(_ reading: MetricReading) -> String {
        let metric = TelemetryMetric.allCases.first { $0.pid == reading.definition.id }
        let value = metric.map { store.displayNumber(reading.value, for: $0) } ?? reading.value
        return L10n.number(value, decimals: reading.definition.decimals)
    }

    private func displayUnit(_ reading: MetricReading) -> String {
        let metric = TelemetryMetric.allCases.first { $0.pid == reading.definition.id }
        return metric.map { store.unit($0) } ?? L10n.text(reading.definition.unit)
    }
}
