import SwiftUI
import ApexCore

#if DEBUG
enum DemoMonitorTests {
    static let discovery = MonitorTestDiscovery(state: .available, monitorIDs: [0x01, 0x21, 0xA2])
    static func discovery(for dynamics: DemoVehicleDynamics) -> MonitorTestDiscovery {
        if dynamics.electric { return MonitorTestDiscovery(state: .unsupported) }
        if dynamics.diesel { return MonitorTestDiscovery(state: .available, monitorIDs: [0x21]) }
        return discovery
    }
    static func results(mid: UInt8, for dynamics: DemoVehicleDynamics) -> [OnboardMonitorResult] {
        guard discovery(for: dynamics).monitorIDs.contains(mid) else { return [] }
        return results(mid: mid)
    }
    static func results(mid: UInt8) -> [OnboardMonitorResult] {
        switch mid {
        case 0x01: return [.init(ecu: "7E8", mid: mid, testID: 0x05, scalingID: 0x10, rawValue: 72, rawMinimum: 0, rawMaximum: 100)]
        case 0x21: return [.init(ecu: "7E8", mid: mid, testID: 0x80, scalingID: 0xF0, rawValue: 0x036A, rawMinimum: 0, rawMaximum: 0x0890)]
        case 0xA2: return [.init(ecu: "7E8", mid: mid, testID: 0x0B, scalingID: 0x24, rawValue: 3, rawMinimum: 0, rawMaximum: 40)]
        default: return []
        }
    }
}

#endif
struct MonitorTestsSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss

    private var selectedResults: [OnboardMonitorResult] {
        store.monitorResults.filter { $0.mid == store.selectedMonitorID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                WorkspaceHeading(title: L10n.text("Monitor tests"), subtitle: L10n.text("Saved test results and limits reported by each ECU."),
                                 page: .diagnostics, symbol: "checklist")
                Spacer()
                if store.vehicle.isDemo || store.isReplay {
                    Text(diagnosticText(store.isReplay ? "origin.replay" : "origin.simulation").uppercased()).font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Palette.accent).padding(7)
                        .background(Palette.accent.opacity(0.08), in: Capsule())
                }
                SheetCloseButton(title: L10n.text("Close monitor tests")) { dismiss() }
            }
            if let discovery = store.monitorDiscovery, discovery.state == .available {
                selector(discovery)
            }
            if store.monitorLoading {
                emptyState(L10n.text("Reading monitor data"), detail: L10n.text("Receiving supported monitors and saved results."), loading: true)
            } else if let error = store.monitorError {
                emptyState(L10n.text("Results unavailable"), detail: error)
            } else if let discovery = store.monitorDiscovery {
                switch discovery.state {
                case .unsupported:
                    emptyState(L10n.text("Monitor tests unavailable"), detail: L10n.text("The connection supports no readable CAN monitor tests."))
                case .unavailable:
                    emptyState(L10n.text("No monitor response"), detail: L10n.text("The vehicle did not return a readable monitor support map."))
                case .available:
                    if selectedResults.isEmpty {
                        emptyState(L10n.text("Choose a monitor"), detail: L10n.text("Read results for a supported monitor above."))
                    } else {
                        ScrollView {
                            VStack(spacing: 12) {
                                ForEach(selectedResults) { result in MonitorResultCard(result: result) }
                            }
                        }.frame(maxHeight: 420)
                    }
                }
            }
            HStack {
                Text(L10n.text("SAE MODE 06 · ISO 15765 CAN"))
                    .font(.system(size: 9, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                Spacer()
                Button(L10n.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(ControlSurface(appearance: .solid))
            }
        }
        .padding(28).frame(width: 700)
        .foregroundStyle(Palette.text).background(Palette.bg)
    }

    private func selector(_ discovery: MonitorTestDiscovery) -> some View {
        HStack(spacing: 15) {
            VectorSelect(
                L10n.text("Monitor"), selection: $store.selectedMonitorID,
                options: discovery.monitorIDs.map {
                    VectorOption(Optional($0), String(format: "MID 0x%02X", $0))
                },
                showsLabel: true, expands: true, placeholder: L10n.text("Monitor")
            )
            .frame(minWidth: 150, idealWidth: 210, maxWidth: 250)
            Text(L10n.format("%d supported", discovery.monitorIDs.count))
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
            Spacer()
            Button(L10n.text("Read results")) {
                if let mid = store.selectedMonitorID { store.readMonitorTests(mid: mid) }
            }
            .buttonStyle(ControlSurface(appearance: .solid))
            .disabled(store.monitorLoading || store.selectedMonitorID == nil)
        }
        .padding(16).instrumentPanel()
    }

    private func emptyState(_ title: String, detail: String, loading: Bool = false) -> some View {
        VStack(spacing: 13) {
            if loading { ProgressView().controlSize(.small) }
            else { Image(systemName: "waveform.path.ecg").font(.system(size: 28, weight: .light)).foregroundStyle(Palette.accent) }
            Text(title).font(.system(size: 16, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        }
        .padding(32).frame(maxWidth: .infinity, minHeight: 180).instrumentPanel()
    }
}

private struct MonitorResultCard: View {
    @Environment(\.locale) private var locale
    let result: OnboardMonitorResult
    private var status: String {
        if result.isNotCompleted { return L10n.text("Not completed") }
        if let passed = result.passed { return passed ? L10n.text("Within limits") : L10n.text("Outside limits") }
        return result.scaling == nil ? L10n.text("Raw encoding") : L10n.text("Reported limits")
    }
    private var statusColor: Color { result.passed == false ? Palette.amber : (result.passed == true ? Palette.accent : Palette.muted) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(String(format: "Test 0x%02X", result.testID)).font(.system(size: 16, weight: .medium, design: .monospaced))
                Text(L10n.format("ECU %@", result.ecu)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                Spacer()
                Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(statusColor)
            }
            HStack(alignment: .top, spacing: 24) {
                measurement(L10n.text("Test value"), raw: result.rawValue)
                measurement(L10n.text("Minimum"), raw: result.rawMinimum)
                measurement(L10n.text("Maximum"), raw: result.rawMaximum)
            }
            HStack {
                Text(String(format: "MID 0x%02X · UASID 0x%02X", result.mid, result.scalingID))
                Spacer()
                if result.scaling == nil { Text(L10n.text("Units and sign unverified")) }
            }
            .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
        }
        .padding(20).instrumentPanel()
        .accessibilityElement(children: .combine)
        .environment(\.locale, locale)
    }

    private func measurement(_ title: String, raw: UInt16) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentCaption(title)
            if let scaling = result.scaling {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(L10n.number(scaling.value(raw), decimals: scaling.decimals))
                        .font(.system(size: 21, weight: .medium, design: .monospaced))
                    Text(L10n.text(scaling.unit)).font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
                Text(String(format: "0x%04X", raw)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            } else {
                Text(String(format: "0x%04X", raw)).font(.system(size: 21, weight: .medium, design: .monospaced))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
