import SwiftUI
import ApexCore

extension ModuleCapabilities.Sourced where Item: Identifiable, Item.ID == String {
    /// Unique across packs, which may reuse item identifiers.
    var key: String { packID + ":" + item.id }
}

struct ModuleWorkspace {
    struct CodingState {
        let current: CodingBackup
        let backups: [CodingBackup]
    }
    let address: ModuleAddress
    let name: String
    let capabilities: ModuleCapabilities
    var readings: [ParameterReading] = []
    var codings: [String: CodingState] = [:]
    var tpms: TPMSWorkspaceState?
    /// The outcome of the last completed action.
    var result: String?
    /// Why the last action failed.
    var message: String?
}

/// One thing the workspace can ask a module to do. Everything above the read tier is confirmed first.
enum ModuleOperation: Sendable, Identifiable {
    case readParameters
    case readCoding(ModuleCapabilities.Sourced<CodingDefinition>)
    case actuator(ModuleCapabilities.Sourced<ActuatorDefinition>)
    case routine(ModuleCapabilities.Sourced<RoutineDefinition>)
    case writeCoding(ModuleCapabilities.Sourced<CodingDefinition>, [UInt8], restoring: CodingBackup?)
    case readTPMS(ModuleCapabilities.Sourced<TPMSDefinition>)
    case writeTPMS(ModuleCapabilities.Sourced<TPMSDefinition>, [WheelPosition: TPMSSensorID])
    case restoreTPMS(ModuleCapabilities.Sourced<TPMSDefinition>, WheelPosition, CodingBackup)
    case relearnTPMS(ModuleCapabilities.Sourced<TPMSDefinition>)

    var id: String { auditOperation + ":" + title }
    var tier: AccessTier {
        switch self {
        case .readParameters, .readCoding, .readTPMS: .read
        case .actuator: .actuate
        // Security access belongs to the coding tier, so a protected routine needs it too.
        case .routine(let routine): routine.item.security == true ? .code : .actuate
        case .relearnTPMS(let tpms): tpms.item.relearn?.security == true ? .code : .actuate
        case .writeCoding, .writeTPMS, .restoreTPMS: .code
        }
    }
    var verified: Bool {
        switch self {
        case .readParameters, .readCoding, .readTPMS: true
        case .actuator(let item): item.verified
        case .routine(let item): item.verified
        case .writeCoding(let item, _, _): item.verified
        case .writeTPMS(let item, _), .restoreTPMS(let item, _, _), .relearnTPMS(let item): item.verified
        }
    }
    var isAIDrafted: Bool {
        switch self {
        case .readParameters, .readCoding, .readTPMS: false
        case .actuator(let item): item.item.isAIDrafted
        case .routine(let item): item.item.isAIDrafted
        case .writeCoding(let item, _, _): item.item.isAIDrafted
        case .writeTPMS(let item, _), .restoreTPMS(let item, _, _): item.item.isAIDrafted
        case .relearnTPMS(let item): item.item.isAIDrafted || item.item.relearn?.isAIDrafted == true
        }
    }
    /// The web address an AI draft names as its source, when it names a usable one.
    var citation: String? {
        switch self {
        case .readParameters, .readCoding, .readTPMS: nil
        case .actuator(let item): item.item.evidence?.citationURL?.absoluteString
        case .routine(let item): item.item.evidence?.citationURL?.absoluteString
        case .writeCoding(let item, _, _): item.item.evidence?.citationURL?.absoluteString
        case .writeTPMS(let item, _), .restoreTPMS(let item, _, _): item.item.evidence?.citationURL?.absoluteString
        case .relearnTPMS(let item): item.item.relearnEvidence?.citationURL?.absoluteString
        }
    }
    /// True when the action first unlocks the module with a computed security key.
    var usesSecurityAccess: Bool {
        switch self {
        case .routine(let item): item.item.security == true
        case .writeCoding(let item, _, _): item.item.security == true
        case .writeTPMS(let item, _), .restoreTPMS(let item, _, _): item.item.security == true
        case .relearnTPMS(let item): item.item.relearn?.security == true
        default: false
        }
    }
    var hasCitedSource: Bool {
        switch self {
        case .readParameters, .readCoding, .readTPMS: true
        case .actuator(let item): item.item.hasCitedSource
        case .routine(let item): item.item.hasCitedSource
        case .writeCoding(let item, _, _): item.item.hasCitedSource
        case .writeTPMS(let item, _), .restoreTPMS(let item, _, _): item.item.hasCitedSource
        case .relearnTPMS(let item): item.item.relearnEvidence?.hasCitedSource == true
        }
    }
    var title: String {
        switch self {
        case .readParameters: ""
        case .readCoding(let coding), .writeCoding(let coding, _, _): coding.item.name.text
        case .actuator(let actuator): actuator.item.name.text
        case .routine(let routine): routine.item.name.text
        case .readTPMS, .writeTPMS, .restoreTPMS, .relearnTPMS: tpmsTitle
        }
    }
    var auditOperation: String {
        switch self {
        case .readParameters, .readCoding, .readTPMS: "uds.read"
        case .actuator: "uds.actuator"
        case .routine, .relearnTPMS: "uds.routine"
        case .writeCoding(_, _, let source): source == nil ? "uds.writeCoding" : "uds.restoreCoding"
        case .writeTPMS: "uds.writeCoding"
        case .restoreTPMS: "uds.restoreCoding"
        }
    }
    /// The defining request, for the action log.
    var auditCommand: String {
        switch self {
        case .readParameters, .readCoding, .readTPMS: ""
        case .actuator(let actuator): "2F " + actuator.item.did.text + " 03 " + actuator.item.state.text
        case .routine(let routine): "31 01 " + routine.item.rid.text + (routine.item.parameters.map { " " + $0.text } ?? "")
        case .writeCoding(let coding, let bytes, _): "2E " + coding.item.did.text + " " + HexBytes(bytes).text
        case .writeTPMS, .restoreTPMS, .relearnTPMS: tpmsAuditCommand
        }
    }
    var grantSeconds: TimeInterval {
        if case .actuator(let actuator) = self { return TimeInterval(actuator.item.seconds + 20) }
        if case .relearnTPMS(let tpms) = self { return TimeInterval(tpms.item.timeoutSeconds + 15) }
        return 60
    }
    var note: String? {
        switch self {
        case .actuator(let actuator): actuator.item.note?.text
        case .routine(let routine): routine.item.note?.text
        case .relearnTPMS(let tpms): tpms.item.relearn?.note?.text
        default: nil
        }
    }
}

#if DEBUG
/// Simulated modules behind the demo drive. They answer like UDS servers and exist only in memory.
enum DemoModules {
    private static let definition = #"""
    {"id":"simulation","name":"Simulated vehicle","version":1,"verified":true,"source":"Built-in simulation","modules":[
      {"id":"gateway","name":{"en":"Gateway","de":"Gateway"},"request":"0710","response":"077A",
       "actuators":[{"id":"hazard","name":{"en":"Hazard lights","de":"Warnblinker"},"did":"1234","state":"01","seconds":6,
                     "note":{"en":"Flashes the simulated hazard lights.","de":"Lässt die simulierten Warnblinker blinken."}}],
       "routines":[{"id":"service","name":{"en":"Service interval reset","de":"Serviceintervall zurücksetzen"},"rid":"0203","results":true,
                    "note":{"en":"Resets the simulated service counter.","de":"Setzt den simulierten Servicezähler zurück."}}],
       "codings":[{"id":"coding","name":{"en":"Module coding","de":"Steuergerätecodierung"},"did":"0600"}]},
      {"id":"abs","name":{"en":"ABS/ESP","de":"ABS/ESP"},"request":"0713","response":"077D",
       "routines":[{"id":"bleed","name":{"en":"Brake bleeding","de":"Bremse entlüften"},"rid":"0301","security":true,
                    "note":{"en":"Runs the simulated pump. Needs security access.","de":"Lässt die simulierte Pumpe laufen. Benötigt Sicherheitszugriff."}}],
       "security":{"level":3,"algorithm":"add","constant":"4E87"}},
      {"id":"tpms","name":{"en":"Tyre pressure monitoring (demo)","de":"Reifendruckkontrolle (Demo)"},"request":"0716","response":"0780",
       "parameters":[
         {"id":"fl-pressure","name":{"en":"Pressure front left","de":"Druck vorne links"},"did":"3011","length":2,"scale":0.01,"unit":"bar","decimals":2},
         {"id":"fl-temperature","name":{"en":"Temperature front left","de":"Temperatur vorne links"},"did":"3011","offset":2,"bias":-40,"unit":"°C"},
         {"id":"fl-battery","name":{"en":"Sensor battery front left","de":"Sensorbatterie vorne links"},"did":"3011","offset":3,"unit":"%"},
         {"id":"fr-pressure","name":{"en":"Pressure front right","de":"Druck vorne rechts"},"did":"3012","length":2,"scale":0.01,"unit":"bar","decimals":2},
         {"id":"fr-temperature","name":{"en":"Temperature front right","de":"Temperatur vorne rechts"},"did":"3012","offset":2,"bias":-40,"unit":"°C"},
         {"id":"fr-battery","name":{"en":"Sensor battery front right","de":"Sensorbatterie vorne rechts"},"did":"3012","offset":3,"unit":"%"},
         {"id":"rl-pressure","name":{"en":"Pressure rear left","de":"Druck hinten links"},"did":"3013","length":2,"scale":0.01,"unit":"bar","decimals":2},
         {"id":"rl-temperature","name":{"en":"Temperature rear left","de":"Temperatur hinten links"},"did":"3013","offset":2,"bias":-40,"unit":"°C"},
         {"id":"rl-battery","name":{"en":"Sensor battery rear left","de":"Sensorbatterie hinten links"},"did":"3013","offset":3,"unit":"%"},
         {"id":"rr-pressure","name":{"en":"Pressure rear right","de":"Druck hinten rechts"},"did":"3014","length":2,"scale":0.01,"unit":"bar","decimals":2},
         {"id":"rr-temperature","name":{"en":"Temperature rear right","de":"Temperatur hinten rechts"},"did":"3014","offset":2,"bias":-40,"unit":"°C"},
         {"id":"rr-battery","name":{"en":"Sensor battery rear right","de":"Sensorbatterie hinten rechts"},"did":"3014","offset":3,"unit":"%"}],
       "tpms":{"type":"obdWrite","writable":true,
         "note":{"en":"Invented sensors of the simulated vehicle. Records, routine and steps describe no real car.","de":"Erfundene Sensoren des simulierten Fahrzeugs. Datensätze, Routine und Schritte beschreiben kein echtes Auto."},
         "wheels":[
           {"position":"FL","did":"3001","length":4,"pressure":"fl-pressure","temperature":"fl-temperature","battery":"fl-battery"},
           {"position":"FR","did":"3002","length":4,"pressure":"fr-pressure","temperature":"fr-temperature","battery":"fr-battery"},
           {"position":"RL","did":"3003","length":4,"pressure":"rl-pressure","temperature":"rl-temperature","battery":"rl-battery"},
           {"position":"RR","did":"3004","length":4,"pressure":"rr-pressure","temperature":"rr-temperature","battery":"rr-battery"}],
         "relearn":{"id":"relearn","name":{"en":"Sensor relearn (demo)","de":"Sensoren anlernen (Demo)"},"rid":"0310","results":true,
                    "note":{"en":"Starts the simulated learn mode.","de":"Startet den simulierten Anlernmodus."}},
         "relearnComplete":"02","relearnFailed":"03","relearnTimeout":20,
         "steps":[
           {"en":"Demo step: read the ID printed on each new sensor.","de":"Demo-Schritt: Die aufgedruckte ID jedes neuen Sensors ablesen."},
           {"en":"Demo step: enter the IDs at their wheels and write them.","de":"Demo-Schritt: Die IDs an ihren Rädern eintragen und schreiben."},
           {"en":"Demo step: start the relearn and wait until the module reports it finished.","de":"Demo-Schritt: Das Anlernen starten und warten, bis das Steuergerät den Abschluss meldet."}]}}
    ]}
    """#
    static let pack: BrandPack = try! BrandPack.decode(Data(definition.utf8), trusted: true)

    static func link(authorization: AccessAuthorization) -> SimulatedModuleLink {
        func text(_ value: String) -> [UInt8] { Array(value.utf8) }
        return SimulatedModuleLink(modules: [
            .init(request: 0x710, response: 0x77A): .init(
                records: [
                    0xF186: [0x01], 0xF187: text("SIM-000-710"), 0xF189: text("0142"), 0xF191: text("H12"),
                    0xF197: text("Gateway"), 0x0600: [0x01, 0x1F, 0x00, 0xA4],
                    // OEM Gateway live values: exterior switch bitfield (0x0104) & terminal 30 voltage in mV (0x010A)
                    0x0104: [0x00], 0x010A: [0x37, 0x6E]
                ],
                writable: [0x0600], outputs: [0x1234], routines: [0x0203: [0x00]], faults: [.init(raw: 0xC10087, status: 0x08)]),
            .init(request: 0x713, response: 0x77D): .init(
                records: [
                    0xF186: [0x01], 0xF187: text("SIM-000-713"), 0xF189: text("0031"), 0xF197: text("ABS/ESP"),
                    // OEM ABS live values: wheel speed (0x0110), brake pressure bar*10 (0x0111), steering angle deg*10 signed (0x0112)
                    0x0110: [0x00, 0x00], 0x0111: [0x00, 0x00], 0x0112: [0x00, 0x00]
                ],
                routines: [0x0301: [0x01]], security: pack.modules[1].security),
            // Invented TPMS module: four sensor IDs and one record per wheel with pressure (bar × 100), temperature (+40) and battery (%).
            .init(request: 0x716, response: 0x780): .init(
                records: [
                    0xF186: [0x01], 0xF187: text("SIM-000-716"), 0xF189: text("0007"), 0xF197: text("TPMS"),
                    0x3001: [0x5A, 0x10, 0x00, 0x01], 0x3002: [0x5A, 0x10, 0x00, 0x02],
                    0x3003: [0x5A, 0x10, 0x00, 0x03], 0x3004: [0x5A, 0x10, 0x00, 0x04],
                    0x3011: [0x00, 0xF0, 0x3E, 0x5F], 0x3012: [0x00, 0xEE, 0x3F, 0x5C],
                    0x3013: [0x00, 0xE6, 0x3D, 0x58], 0x3014: [0x00, 0xE8, 0x3D, 0x12]
                ],
                writable: [0x3001, 0x3002, 0x3003, 0x3004], routines: [0x0310: [0x01]],
                routineResults: [0x0310: [[0x01], [0x01], [0x02]]]),
            .init(request: 0x715, response: 0x77F): .init(
                records: [0xF186: [0x01], 0xF187: text("SIM-000-715"), 0xF197: text("Airbag")]),
            .init(request: 0x7E0, response: 0x7E8): .init(
                records: [
                    0xF186: [0x01], 0xF187: text("SIM-000-7E0"), 0xF191: text("H07"), 0xF189: text("9970"),
                    0xF40C: [0x0C, 0x80], 0xF405: [0x7A], 0xF40D: [0x00],
                    0xF404: [0x33], 0xF40F: [0x40], 0xF411: [0x26], 0xF442: [0x37, 0x6E], 0xF446: [0x3A],
                    // Dynamic OEM engine records discovered by Profile Builder:
                    // 0x0100: RPM mirror (0.25 rpm/bit), 0x0101: Coolant + Oil temp (+40 offset),
                    // 0x0102: Boost pressure kPa (0.1 kPa/bit), 0x0104: Switch bitfield (bit0 brake, bit2 headlights, bit3 A/C),
                    // 0x0105: Gear enum (0=P, 1=R, 2=N, 3=D1..6=D4)
                    0x0100: [0x0C, 0x80], 0x0101: [0x7A, 0x82], 0x0102: [0x03, 0xF2], 0x0104: [0x00], 0x0105: [0x03]
                ],
                faults: [.init(raw: 0x017100, status: 0x09)]),
            .init(request: 0x7E1, response: 0x7E9): .init(
                records: [
                    0xF186: [0x01], 0xF187: text("SIM-000-7E1"), 0xF189: text("0084"),
                    0x0105: [0x03], 0x0106: [0x6E]
                ]),
        ], authorization: authorization)
    }
}

#endif
struct ModuleActionConfirmation: ViewModifier {
    @EnvironmentObject private var store: Workbench

    private var title: String {
        guard let action = store.pendingModuleAction, let workspace = store.moduleWorkspace else { return "" }
        let key: String
        switch action {
        case .actuator: key = "confirm.actuator.title"
        case .routine: key = "confirm.routine.title"
        case .writeCoding(_, _, let source): key = source == nil ? "confirm.coding.title" : "confirm.restore.title"
        case .writeTPMS: key = "confirm.coding.title"
        case .restoreTPMS: key = "confirm.restore.title"
        default: key = "confirm.routine.title"
        }
        return accessFormat(key, action.title, workspace.name)
    }
    private var message: String {
        guard let action = store.pendingModuleAction else { return "" }
        var parts: [String] = []
        if let note = action.note { parts.append(note) }
        switch action {
        case .actuator(let actuator): parts.append(accessFormat("confirm.actuator.message", actuator.item.seconds))
        case .routine: parts.append(accessText("confirm.routine.message"))
        case .writeCoding(_, let bytes, _): parts.append(accessFormat("confirm.coding.message", HexBytes(bytes).text))
        case .writeTPMS, .restoreTPMS, .relearnTPMS: parts.append(action.tpmsConfirmation(in: store.moduleWorkspace))
        default: break
        }
        if !action.verified { parts.append(accessText("confirm.unverified")) }
        if action.isAIDrafted {
            // The user decides with the origin in front of them, not behind a small tag.
            if let citation = action.citation {
                parts.append(accessFormat("confirm.ai.cited", citation))
            } else {
                parts.append(accessText("confirm.ai.uncited"))
            }
        }
        if action.usesSecurityAccess {
            let drafted = store.moduleWorkspace?.capabilities.security?.isAIDrafted == true
            parts.append(accessText(drafted ? "confirm.security.ai" : "confirm.security"))
        }
        parts.append(accessFormat("confirm.request", action.auditCommand))
        return parts.joined(separator: "\n\n")
    }

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { store.pendingModuleAction != nil }, set: { if !$0 { store.cancelModuleAction() } })) {
            Button(accessText("confirm.run"), role: .destructive) { store.confirmModuleAction() }
            Button(accessText("action.cancel"), role: .cancel) { store.cancelModuleAction() }
        } message: { Text(message) }
    }
}

struct ModuleWorkspaceView: View {
    @EnvironmentObject private var store: Workbench
    let workspace: ModuleWorkspace
    @State private var codingDrafts: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button { store.closeModule() } label: { Label(accessText("workspace.back"), systemImage: "chevron.left") }
                    .buttonStyle(ControlSurface(appearance: .quiet)).disabled(store.moduleBusy)
                Text(workspace.name).font(.system(size: 19, weight: .medium))
                Text(workspace.address.label).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                Spacer()
                if store.moduleBusy { ProgressView().controlSize(.small).accessibilityLabel(accessText("workspace.busy")) }
            }
            if let message = workspace.message {
                Label(message, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = workspace.result {
                Label(result, systemImage: "checkmark.circle").font(.system(size: 12)).foregroundStyle(Palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if workspace.capabilities.isEmpty {
                        Text(accessText("workspace.empty")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true).padding(18).instrumentPanel()
                    }
                    if !workspace.capabilities.parameters.isEmpty { values }
                    if !workspace.capabilities.actuators.isEmpty { actuators }
                    if !workspace.capabilities.routines.isEmpty { routines }
                    if let tpms = workspace.capabilities.tpms { TPMSPanel(workspace: workspace, tpms: tpms) }
                    ForEach(workspace.capabilities.codings, id: \.key) { coding($0) }
                }
            }
            .frame(maxHeight: 440)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder trailing: () -> some View = { EmptyView() }, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                InstrumentCaption(title, tint: Palette.accent)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
    }

    private var values: some View {
        section(accessText("workspace.values")) {
            Button(accessText("workspace.read")) { store.requestModuleOperation(.readParameters) }
                .buttonStyle(ControlSurface()).disabled(store.moduleBusy)
        } content: {
            let answered = workspace.readings.filter { $0.declined == nil }
            if workspace.readings.isEmpty {
                Text(accessText(store.moduleBusy ? "workspace.reading" : "workspace.notRead")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else if answered.isEmpty {
                Text(accessText("workspace.noneSupported")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 12) {
                    ForEach(answered) { reading in
                        VStack(alignment: .leading, spacing: 4) {
                            InstrumentCaption(reading.definition.name.text)
                            Text(display(reading)).font(.system(size: 14, weight: .medium, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
                let declined = workspace.readings.count - answered.count
                if declined > 0 {
                    Text(accessFormat("workspace.declined", declined)).font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func display(_ reading: ParameterReading) -> String {
        if let enumLabel = reading.enumLabel { return enumLabel }
        if let text = reading.text { return text }
        guard let value = reading.value else { return HexBytes(reading.raw).text }
        let number = L10n.number(value, decimals: reading.definition.decimals ?? 0)
        return reading.definition.unit.map { number + " " + $0 } ?? number
    }

    private func actionRow(_ title: String, detail: String, operation: ModuleOperation, running: Bool) -> some View {
        let blocker = store.blocker(for: operation)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if operation.isAIDrafted { WorkspaceTag(text: accessText("tag.aiDraft"), color: Palette.amber) }
                    if !operation.verified { WorkspaceTag(text: accessText("tag.unverified"), color: Palette.amber) }
                }
                Text(blocker.map(accessText) ?? detail).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if running, let seconds = store.moduleProgress {
                Text(accessFormat("workspace.seconds", seconds)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.amber)
                Button(accessText("action.stop")) { store.stopModuleOperation() }.buttonStyle(ControlSurface())
            } else {
                Button(accessText("action.run")) { store.requestModuleOperation(operation) }
                    .buttonStyle(ControlSurface()).disabled(store.moduleBusy || blocker != nil)
            }
        }
    }

    private var actuators: some View {
        section(accessText("workspace.actuators")) {
            ForEach(workspace.capabilities.actuators, id: \.key) { actuator in
                actionRow(actuator.item.name.text, detail: actuator.item.note?.text ?? accessFormat("workspace.duration", actuator.item.seconds),
                          operation: .actuator(actuator), running: store.moduleBusy)
            }
        }
    }

    private var routines: some View {
        section(accessText("workspace.routines")) {
            ForEach(workspace.capabilities.routines, id: \.key) { routine in
                actionRow(routine.item.name.text, detail: routine.item.note?.text ?? accessText("workspace.routine.detail"),
                          operation: .routine(routine), running: false)
            }
        }
    }

    private func coding(_ coding: ModuleCapabilities.Sourced<CodingDefinition>) -> some View {
        let state = workspace.codings[coding.key]
        let draft = Binding(get: { codingDrafts[coding.key] ?? state?.current.hex ?? "" }, set: { codingDrafts[coding.key] = $0 })
        let parsed = HexBytes(text: draft.wrappedValue)?.bytes
        let write = ModuleOperation.writeCoding(coding, parsed ?? [], restoring: nil)
        let changed = parsed != nil && parsed != state?.current.bytes && parsed?.count == state?.current.bytes.count
        return section(coding.item.name.text) {
            HStack(spacing: 8) {
                if !coding.verified { WorkspaceTag(text: accessText("tag.unverified"), color: Palette.amber) }
                Button(accessText("coding.read")) {
                    codingDrafts[coding.key] = nil
                    store.requestModuleOperation(.readCoding(coding))
                }
                .buttonStyle(ControlSurface()).disabled(store.moduleBusy)
            }
        } content: {
            if let state {
                TextField(accessText("coding.field"), text: draft).textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced)).padding(9)
                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityLabel(accessText("coding.field"))
                CodingBitEditor(text: draft, original: state.current.bytes)
                HStack {
                    Text(store.blocker(for: write).map(accessText) ?? accessFormat("coding.length", state.current.bytes.count))
                        .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(accessText("coding.write")) { store.requestModuleOperation(write) }
                        .buttonStyle(ControlSurface()).disabled(store.moduleBusy || !changed || store.blocker(for: write) != nil)
                }
                if !state.backups.isEmpty {
                    InstrumentCaption(accessText("coding.backups")).padding(.top, 4)
                    ForEach(state.backups.prefix(5)) { backup in
                        HStack(spacing: 10) {
                            Text(L10n.date(backup.createdAt, timeStyle: .standard)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                            Text(backup.hex).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button(accessText("coding.restore")) {
                                store.requestModuleOperation(.writeCoding(coding, backup.bytes, restoring: backup))
                            }
                            .buttonStyle(ControlSurface(appearance: .quiet))
                            .disabled(store.moduleBusy || backup.bytes == state.current.bytes || store.blocker(for: write) != nil)
                        }
                    }
                }
            } else {
                Text(accessText("coding.notRead")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
        }
    }
}
