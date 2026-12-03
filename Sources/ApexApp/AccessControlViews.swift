import SwiftUI
import ApexCore

func accessText(_ key: String) -> String { L10n.text(key, table: "AccessControl") }
func accessFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: accessText(key), locale: L10n.locale, arguments: arguments)
}

extension AccessTier {
    var title: String {
        switch self {
        case .read: accessText("tier.read")
        case .clear: accessText("tier.clear")
        case .actuate: accessText("tier.actuate")
        case .code: accessText("tier.code")
        }
    }
}

/// One erase the user can ask for. Each case maps to exactly one vehicle request.
enum FaultClearRequest: Identifiable, Equatable {
    case emission
    case module(requestID: UInt16, responseID: String, name: String)

    var id: String {
        switch self {
        case .emission: "emission"
        case .module(let requestID, _, _): String(format: "module-%03X", requestID)
        }
    }
    var operation: String {
        switch self {
        case .emission: "obd.clearFaultMemory"
        case .module: "uds.clearFaultMemory"
        }
    }
    var command: String {
        switch self {
        case .emission: "04"
        case .module: "14FFFFFF"
        }
    }
    var isEmission: Bool { self == .emission }
}

struct FaultClearReport {
    let request: FaultClearRequest
    let results: [FaultClearResult]
    /// Set when the request could not be sent or the adapter failed.
    let failure: String?
    var logFailure: String?

    var outcome: WriteAuditRecord.Outcome {
        if failure != nil { return .failed }
        if results.isEmpty || results.allSatisfy({ $0.outcome == .noResponse }) { return .noResponse }
        if results.contains(where: { $0.outcome == .declined }) { return .declined }
        return results.allSatisfy({ $0.outcome == .cleared }) ? .completed : .unconfirmed
    }

    var summaryKey: String {
        switch outcome {
        case .completed: "Fault memory cleared"
        case .declined: "The vehicle declined to clear fault memory"
        case .unconfirmed: "Clearing was not confirmed by every control unit"
        case .noResponse, .failed: "No control unit answered the clear request"
        }
    }

    func auditRecord(vin: String?, requester: String? = nil) -> WriteAuditRecord {
        let target: String
        switch request {
        case .emission: target = results.isEmpty ? "OBD" : results.map(\.ecu).joined(separator: ", ")
        case .module(let requestID, let responseID, _): target = String(format: "%03X", requestID) + " → " + responseID
        }
        let perECU = results.map { result in
            result.ecu + " " + result.outcome.rawValue + (result.negativeResponseCode.map { String(format: " 0x%02X", $0) } ?? "")
        }.joined(separator: "; ")
        let detail = [requester.map { "MCP · " + $0 }, failure ?? (perECU.isEmpty ? nil : perECU)].compactMap { $0 }.joined(separator: " · ")
        return WriteAuditRecord(
            tier: .clear, operation: request.operation, target: target, vin: vin, commands: [request.command],
            outcome: outcome, detail: detail.isEmpty ? nil : detail)
    }
}

extension FaultClearResult {
    var explanation: String {
        switch outcome {
        case .cleared: accessText("result.cleared")
        case .declined: accessFormat("result.declined", String(format: "0x%02X", negativeResponseCode ?? 0))
        case .unconfirmed: accessText("result.unconfirmed")
        case .noResponse: accessText("result.noResponse")
        }
    }
}

/// The confirmation for one erase. The page confirms emission clears and the module sheet
/// confirms module clears, so one request never raises two dialogs.
struct FaultClearConfirmation: ViewModifier {
    @EnvironmentObject private var store: Workbench
    let emission: Bool

    private var request: FaultClearRequest? {
        store.pendingClearRequest.flatMap { $0.isEmission == emission ? $0 : nil }
    }
    private var title: String {
        switch request {
        case .module(let requestID, _, let name)?: accessFormat("confirm.module.title", name, String(format: "%03X", requestID))
        default: accessText("confirm.emission.title")
        }
    }

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(get: { request != nil }, set: { if !$0 { store.cancelFaultClear() } })
        ) {
            Button(accessText("confirm.action"), role: .destructive) { store.confirmFaultClear() }
            Button(accessText("action.cancel"), role: .cancel) { store.cancelFaultClear() }
        } message: {
            Text(accessText(emission ? "confirm.emission.message" : "confirm.module.message"))
        }
    }
}

struct AccessSettingsSection: View {
    @EnvironmentObject private var store: Workbench
    @State private var showExperimentalDisclaimer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(accessText("settings.title")).font(.system(size: 16, weight: .medium))
            VectorSegments(accessText("settings.label"), selection: $store.accessCeiling,
                           options: AccessTier.allCases.filter { $0 <= AccessTier.highestGrantable }.map { VectorOption($0, $0.title) })
            Text(accessText("settings." + String(describing: store.accessCeiling)))
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Toggle(accessText("settings.unverified"), isOn: $store.allowUnverifiedDefinitions)
                .toggleStyle(.switch).font(.system(size: 12))
            Text(accessText("settings.unverified.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(accessText("settings.aiWrites"), isOn: $store.allowAIWriteDrafts)
                .toggleStyle(.switch).font(.system(size: 12))
            Text(accessText("settings.aiWrites.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle(
                accessText("settings.experimentalWrites"),
                isOn: Binding(
                    get: { store.allowExperimentalWriteDiscovery },
                    set: { next in
                        if next { showExperimentalDisclaimer = true }
                        else { store.allowExperimentalWriteDiscovery = false }
                    }
                )
            )
            .toggleStyle(.switch).font(.system(size: 12))
            Text(accessText("settings.experimentalWrites.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                InstrumentCaption(accessText("packs.title"))
                Spacer()
                Button(accessText("packs.reload")) { store.reloadDefinitions() }.buttonStyle(ControlSurface(appearance: .quiet))
                Button(accessText("packs.folder")) { store.revealDefinitionsFolder() }.buttonStyle(ControlSurface(appearance: .quiet))
            }
            .padding(.top, 6)
            DefinitionPackList()
            ForEach(store.packProblems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Palette.amber)
            }
            HStack {
                InstrumentCaption(accessText("log.title"))
                Spacer()
                if !store.auditRecords.isEmpty {
                    Button(accessText("log.reveal")) { store.revealAuditLog() }.buttonStyle(ControlSurface(appearance: .quiet))
                }
            }
            .padding(.top, 6)
            if store.auditRecords.isEmpty {
                Text(accessText("log.empty")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.auditRecords.prefix(4)) { record in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(L10n.date(record.timestamp)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                            Text(accessText("operation." + record.operation)).font(.system(size: 12))
                            Text(record.target).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(accessText("outcome." + record.outcome.rawValue)).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(record.outcome == .completed ? Palette.accent : Palette.amber)
                        }
                    }
                }
            }
        }
        .alert(accessText("disclaimer.experimental.title"), isPresented: $showExperimentalDisclaimer) {
            Button(accessText("disclaimer.experimental.accept"), role: .destructive) {
                store.allowExperimentalWriteDiscovery = true
            }
            Button(accessText("action.cancel"), role: .cancel) {
                store.allowExperimentalWriteDiscovery = false
            }
        } message: {
            Text(accessText("disclaimer.experimental.message"))
        }
    }
}
