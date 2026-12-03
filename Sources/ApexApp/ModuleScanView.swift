import SwiftUI
import ApexCore

func moduleText(_ key: String) -> String { L10n.text(key, table: "ModuleScan") }
func moduleFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: moduleText(key), locale: L10n.locale, arguments: arguments)
}
func moduleCount(_ key: String, _ count: Int) -> String {
    count == 1 ? moduleText(key + ".one") : moduleFormat(key, count)
}

#if DEBUG
/// A fixed example so the workspace can be explored without a vehicle. It is always labelled as simulated.
enum DemoModuleScan {
    static func result(at date: Date = Date()) -> ModuleScanResult {
        func text(_ did: UInt16, _ value: String) -> ModuleIdentificationRecord { .init(did: did, bytes: Array(value.utf8)) }
        return ModuleScanResult(
            modules: [
                .init(requestID: 0x710, responseID: "77A",
                      identification: [text(0xF197, "Gateway"), text(0xF187, "SIM-000-710"), text(0xF189, "0142")],
                      faultMemory: .read, codes: [.init(raw: 0xC10087, status: 0x08)]),
                .init(requestID: 0x713, responseID: "77D",
                      identification: [text(0xF197, "ABS/ESP"), text(0xF187, "SIM-000-713"), text(0xF189, "0031")],
                      faultMemory: .read),
                .init(requestID: 0x715, responseID: "77F",
                      identification: [text(0xF197, "Airbag"), text(0xF187, "SIM-000-715")],
                      faultMemory: .refused, negativeResponseCode: 0x22),
                .init(requestID: 0x716, responseID: "780",
                      identification: [text(0xF197, "TPMS"), text(0xF187, "SIM-000-716"), text(0xF189, "0007")],
                      faultMemory: .read),
                .init(requestID: 0x7E0, responseID: "7E8",
                      identification: [text(0xF187, "SIM-000-7E0"), text(0xF191, "H07"), text(0xF189, "9970")],
                      faultMemory: .read, codes: [.init(raw: 0x017100, status: 0x09)]),
                .init(requestID: 0x7E1, responseID: "7E9", identification: [text(0xF187, "SIM-000-7E1")], faultMemory: .unsupported, negativeResponseCode: 0x11)
            ],
            startedAt: date.addingTimeInterval(-41), completedAt: date,
            probedAddresses: ModuleScanPlan.requestIDs.count, totalAddresses: ModuleScanPlan.requestIDs.count,
            isComplete: true, flowControlConfigured: true)
    }
}

#endif
extension ScannedModule {
    /// The module's own system name when it reports one. Only the two legislated OBD addresses have a fixed role.
    var displayName: String {
        if let name = record(0xF197)?.text { return name }
        switch requestID {
        case 0x7E0: return moduleText("name.engine")
        case 0x7E1: return moduleText("name.transmission")
        default: return moduleText("name.unknown")
        }
    }
}

struct ModuleScanSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var showsMap = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                WorkspaceHeading(title: moduleText("title"), subtitle: moduleText("subtitle"),
                                 page: .vehicle, symbol: "point.3.connected.trianglepath.dotted")
                Spacer()
                if store.vehicle.isDemo {
                    WorkspaceTag(text: diagnosticText("origin.simulation"))
                }
                SheetCloseButton(title: moduleText("close")) { dismiss() }
            }
            if let workspace = store.moduleWorkspace {
                ModuleWorkspaceView(workspace: workspace)
            } else if store.moduleScanLoading {
                progress
            } else if let error = store.moduleScanError {
                message(moduleText("error.title"), detail: error, symbol: "exclamationmark.triangle")
            } else if let result = store.moduleScan {
                summary(result)
                VehicleDefinitionSuggestion()
                ProfileConnectBanner(compact: true)
                if result.modules.isEmpty {
                    message(moduleText("empty.title"), detail: moduleText("empty.detail"), symbol: "point.3.connected.trianglepath.dotted")
                } else {
                    ModuleScanTools(showsMap: $showsMap)
                    if showsMap {
                        ModuleTopologyView(result: result)
                    } else {
                        ScrollView {
                            VStack(spacing: 12) { ForEach(result.modules) { ModuleCard(module: $0) } }
                        }.frame(maxHeight: 440)
                    }
                }
            } else {
                message(moduleText("idle.title"), detail: moduleText("idle.detail"), symbol: "point.3.connected.trianglepath.dotted")
            }
            HStack(spacing: 10) {
                Text(moduleText("footer"))
                    .font(.system(size: 9, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                Spacer()
                if store.moduleWorkspace != nil {
                    EmptyView()
                } else if store.moduleScanLoading {
                    Button(moduleText("action.stop")) { store.stopModuleScan() }.buttonStyle(ControlSurface())
                } else {
                    Button(moduleText(store.moduleScan == nil ? "action.start" : "action.again")) { store.startModuleScan() }
                        .buttonStyle(ControlSurface(appearance: store.moduleScan == nil ? .solid : .bordered))
                        .disabled(!store.status.reachesModules || store.isReplay)
                }
                Button(L10n.text("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(ControlSurface(appearance: store.moduleScan == nil && !store.moduleScanLoading ? .bordered : .solid))
            }
        }
        .padding(28).frame(width: 720)
        .foregroundStyle(Palette.text).background(Palette.bg)
        .modifier(FaultClearConfirmation(emission: false))
        .modifier(ModuleActionConfirmation())
    }

    private var progress: some View {
        let state = store.moduleScanProgress
        let fraction = state.map { $0.total == 0 ? 0 : Double($0.completed) / Double($0.total) } ?? 0
        return VStack(alignment: .leading, spacing: 13) {
            Text(moduleText(state?.phase == .reading ? "progress.reading" : "progress.discovering"))
                .font(.system(size: 16, weight: .medium))
            ProgressView(value: fraction).tint(Palette.accent)
            HStack {
                if let state {
                    Text(moduleFormat(state.phase == .reading ? "progress.modules" : "progress.addresses", state.completed, state.total))
                    Spacer()
                    Text(moduleFormat("progress.found", state.found))
                } else {
                    Text(moduleText("progress.preparing"))
                }
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            Text(moduleText("progress.paused")).font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
    }

    private func summary(_ result: ModuleScanResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 18) {
                Text(moduleCount("summary.modules", result.modules.count)).font(.system(size: 13, weight: .medium))
                Text(moduleCount("summary.codes", result.codeCount)).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(result.codeCount == 0 ? Palette.text : Palette.amber)
                Spacer()
                Text(L10n.date(result.completedAt, timeStyle: .standard))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            if !result.isComplete {
                note(moduleFormat("summary.incomplete", result.probedAddresses, result.totalAddresses))
            }
            if !result.flowControlConfigured { note(moduleText("summary.flowControl")) }
        }
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(Palette.amber)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ title: String, detail: String, symbol: String) -> some View {
        VStack(spacing: 13) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 16, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 470)
        }
        .padding(32).frame(maxWidth: .infinity, minHeight: 180).instrumentPanel()
    }
}

private struct ModuleCard: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.locale) private var locale
    let module: ScannedModule
    private var clearResult: FaultClearResult? { store.moduleClearResults[module.requestID] }
    private var offersClear: Bool {
        store.accessCeiling >= .clear && !store.vehicle.isDemo && module.faultMemory == .read && !module.codes.isEmpty
    }

    private var memory: (text: String, color: Color) {
        switch module.faultMemory {
        case .read:
            return module.codes.isEmpty
                ? (moduleText("memory.empty"), Palette.accent)
                : (moduleCount("memory.codes", module.codes.count), Palette.amber)
        case .unsupported: return (moduleText("memory.unsupported"), Palette.muted)
        case .refused: return (moduleText("memory.refused"), Palette.muted)
        case .noResponse: return (moduleText("memory.noResponse"), Palette.muted)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(module.displayName).font(.system(size: 15, weight: .medium))
                Text("\(module.requestAddress) → \(module.responseID)")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                    .accessibilityLabel(moduleFormat("address.label", module.requestAddress, module.responseID))
                Spacer()
                Text(memory.text).font(.system(size: 11, weight: .medium)).foregroundStyle(memory.color)
            }
            let records = module.identification.filter { $0.did != 0xF197 }
            if !records.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(records) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            InstrumentCaption(moduleText(String(format: "did.%04X", record.did)))
                            if record.did == 0xF190 {
                                VehicleVINDisplay(vin: record.text ?? record.hex, fontSize: 11)
                            } else {
                                Text(record.text ?? record.hex).font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled).lineLimit(2)
                            }
                        }
                    }
                }
            }
            ForEach(module.codes) { code in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(code.display).font(.system(size: 12, weight: .medium, design: .monospaced))
                    Text(FaultReference.shared.title(code: code.code) ?? moduleText("code.noReference"))
                        .font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2)
                    Spacer(minLength: 8)
                    if code.testFailed { WorkspaceTag(text: moduleText("status.active"), color: Palette.amber) }
                    if code.isConfirmed { WorkspaceTag(text: moduleText("status.confirmed"), color: Palette.amber) }
                    if code.isPending { WorkspaceTag(text: moduleText("status.pending"), color: Palette.muted) }
                }
            }
            if let code = module.negativeResponseCode {
                Text(moduleFormat("memory.negative", String(format: "0x%02X", code)))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            HStack {
                Spacer()
                Button(accessText("workspace.open")) { store.openModule(module) }
                    .buttonStyle(ControlSurface()).disabled(!store.status.reachesModules || store.isReplay || store.moduleScanLoading)
            }
            if offersClear || clearResult != nil {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if let clearResult {
                        Text(clearResult.explanation).font(.system(size: 11))
                            .foregroundStyle(clearResult.outcome == .cleared ? Palette.accent : Palette.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if offersClear, clearResult?.outcome != .cleared {
                        Button(accessText(store.clearInProgress ? "action.clearing" : "action.clearModule")) {
                            store.requestFaultClear(.module(requestID: module.requestID, responseID: module.responseID, name: module.displayName))
                        }
                        .buttonStyle(ControlSurface()).disabled(!store.canClearFaults)
                    }
                }
            }
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
        .environment(\.locale, locale)
    }
}
