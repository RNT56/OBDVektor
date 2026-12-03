import ApexCore
import SwiftUI

extension TPMSRelearnType {
    var title: String {
        switch self {
        case .automatic: tpmsText("Automatic relearn while driving")
        case .stationary: tpmsText("Stationary relearn with an activation tool")
        case .obdWrite: tpmsText("Writing sensor IDs over the diagnostic socket")
        }
    }
    var symbol: String {
        switch self {
        case .automatic: "road.lanes"
        case .stationary: "dot.radiowaves.left.and.right"
        case .obdWrite: "square.and.pencil"
        }
    }
    /// How this kind of relearn works in general. Never a vehicle's exact procedure.
    var explanation: String {
        switch self {
        case .automatic:
            tpmsText("The module learns new sensors by itself. Typically the car has to stand for a while so the sensors fall asleep, and is then driven steadily for several minutes until the module has matched each sensor to its wheel. No tool writes anything.")
        case .stationary:
            tpmsText("The module is put into a learn mode, through a routine, a menu or a key sequence. Each sensor is then woken in a fixed wheel order with an activation tool or by changing the tyre pressure, and the car confirms every wheel, often with the horn or the indicators.")
        case .obdWrite:
            tpmsText("The module does not learn by itself. The ID printed on each sensor is read, or scanned with an activation tool, and the diagnostic tool writes the IDs into the module wheel by wheel.")
        }
    }
}

extension TPMSRotation {
    var title: String {
        switch self {
        case .frontToRear: tpmsText("Front ↔ rear on each side")
        case .sideToSide: tpmsText("Left ↔ right on each axle")
        case .cross: tpmsText("Diagonal swap")
        case .forwardCross: tpmsText("Fronts straight back, rears crossed to the front")
        case .rearwardCross: tpmsText("Rears straight forward, fronts crossed to the rear")
        }
    }
}

/// The three ways vehicles learn sensors, for when no definition describes this car.
struct TPMSGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tpmsText("No loaded definition describes this car's tyre pressure monitoring. The exact procedure is specific to the vehicle, so OBDVektor cannot read, write or relearn its sensors and does not guess. The three general kinds of relearn are explained below; the owner's manual or the workshop documentation says which one applies and how it is done."),
                  systemImage: "info.circle")
                .font(.system(size: 12)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
            ForEach(TPMSRelearnType.allCases, id: \.self) { type in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: type.symbol).font(.system(size: 15)).foregroundStyle(Palette.accent).frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(type.title).font(.system(size: 13, weight: .medium))
                        Text(type.explanation).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel(10)
            }
            Text(tpmsText("A definition file can describe a vehicle's sensors under Settings → General → Definitions."))
                .font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A car seen from above. The wheels are coloured by what is known about their sensors.
private struct TPMSCarOutline: View {
    let tints: [WheelPosition: Color]

    var body: some View {
        Canvas { context, size in
            let body = CGRect(x: size.width * 0.2, y: 4, width: size.width * 0.6, height: size.height - 8)
            context.stroke(Path(roundedRect: body, cornerRadius: size.width * 0.2), with: .color(Palette.line), lineWidth: 1.5)
            let cabin = body.insetBy(dx: body.width * 0.14, dy: body.height * 0.27).offsetBy(dx: 0, dy: body.height * 0.04)
            context.stroke(Path(roundedRect: cabin, cornerRadius: 9), with: .color(Palette.line.opacity(0.8)), lineWidth: 1)
            let wheel = CGSize(width: size.width * 0.13, height: size.height * 0.17)
            let places: [(WheelPosition, CGFloat, CGFloat)] = [
                (.frontLeft, body.minX - wheel.width * 0.6, body.minY + body.height * 0.13),
                (.frontRight, body.maxX - wheel.width * 0.4, body.minY + body.height * 0.13),
                (.rearLeft, body.minX - wheel.width * 0.6, body.maxY - body.height * 0.13 - wheel.height),
                (.rearRight, body.maxX - wheel.width * 0.4, body.maxY - body.height * 0.13 - wheel.height)
            ]
            for (position, x, y) in places {
                let path = Path(roundedRect: CGRect(origin: .init(x: x, y: y), size: wheel), cornerRadius: 4)
                context.fill(path, with: .color(tints[position] ?? Palette.line))
            }
        }
        .frame(width: 120, height: 210)
        .accessibilityHidden(true)
    }
}

/// Sensors of one TPMS module: read, edit, rotate, write and relearn, all through the workbench's
/// module operations so the access level, the confirmation and the action log apply.
struct TPMSPanel: View {
    @EnvironmentObject private var store: Workbench
    let workspace: ModuleWorkspace
    let tpms: ModuleCapabilities.Sourced<TPMSDefinition>
    @State private var drafts: [WheelPosition: String] = [:]
    @State private var format = TPMSIDFormat.hex
    @State private var readRequested = false

    private var state: TPMSWorkspaceState? { workspace.tpms }
    private var current: [WheelPosition: TPMSSensorID] { state?.snapshot.ids ?? [:] }
    private var writable: Bool { tpms.item.writable == true }

    private func text(_ position: WheelPosition) -> String { drafts[position] ?? current[position]?.text(format) ?? "" }

    /// The typed identifiers that differ from the module's, or the first reason they cannot be written.
    private var edit: Result<[WheelPosition: TPMSSensorID], any Error> {
        var pending: [WheelPosition: TPMSSensorID] = [:]
        for wheel in tpms.item.wheels {
            guard let typed = drafts[wheel.position] else { continue }
            do {
                let id = try TPMSSensorID.parse(typed, length: wheel.length, format: format)
                if id != current[wheel.position] { pending[wheel.position] = id }
            } catch { return .failure(error) }
        }
        var seen = Set<TPMSSensorID>()
        for id in current.merging(pending, uniquingKeysWith: { _, new in new }).values where !id.isPlaceholder {
            if !seen.insert(id).inserted { return .failure(TPMSError.duplicateID(id.hex)) }
        }
        return .success(pending)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                InstrumentCaption(tpmsText("Tyre pressure sensors"), tint: Palette.accent)
                if !tpms.verified { WorkspaceTag(text: accessText("tag.unverified"), color: Palette.amber) }
                if tpms.item.isAIDrafted { WorkspaceTag(text: accessText("tag.aiDraft"), color: Palette.amber) }
                Spacer()
                VectorSegments(tpmsText("ID format"), selection: $format, options: [
                    VectorOption(TPMSIDFormat.hex, tpmsText("Hex")), VectorOption(TPMSIDFormat.decimal, tpmsText("Decimal"))
                ])
                .frame(maxWidth: 170)
                Button(tpmsText("Read sensors")) {
                    drafts = [:]
                    store.requestModuleOperation(.readTPMS(tpms))
                }
                .buttonStyle(ControlSurface()).disabled(store.moduleBusy)
            }
            if let note = tpms.item.note?.text {
                Text(note).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let state {
                wheels(state)
                if writable { editing(state) }
                if !state.backups.values.allSatisfy(\.isEmpty), writable { backups(state) }
            } else {
                Text(tpmsText(store.moduleBusy ? "Reading the sensors…" : "The sensors have not been read yet."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            procedure
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
        .onAppear(perform: readOnce)
        .onChange(of: store.moduleBusy) { _, _ in readOnce() }
        .onChange(of: state?.snapshot.timestamp) { _, _ in
            // A failed write keeps what was typed so it can be corrected.
            if workspace.message == nil { drafts = [:] }
        }
        .onChange(of: format) { old, new in
            for wheel in tpms.item.wheels {
                guard let typed = drafts[wheel.position],
                      let id = try? TPMSSensorID.parse(typed, length: wheel.length, format: old)
                else { continue }
                drafts[wheel.position] = id.text(new)
            }
        }
    }

    /// The first read happens by itself, once, as soon as the module is free.
    private func readOnce() {
        guard !readRequested, workspace.tpms == nil, !store.moduleBusy else { return }
        readRequested = true
        store.requestModuleOperation(.readTPMS(tpms))
    }

    private func tint(_ wheel: TPMSWheelReading?) -> Color {
        guard let wheel, wheel.sensorID != nil, wheel.sensorID?.isPlaceholder == false else { return Palette.amber }
        if drafts[wheel.position] != nil, text(wheel.position) != wheel.sensorID?.text(format) { return Palette.amber }
        return Palette.accent
    }

    private func wheels(_ state: TPMSWorkspaceState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(spacing: 14) { card(.frontLeft, state); card(.rearLeft, state) }
                TPMSCarOutline(tints: Dictionary(uniqueKeysWithValues: WheelPosition.road.map { ($0, tint(state.snapshot.wheel($0))) }))
                VStack(spacing: 14) { card(.frontRight, state); card(.rearRight, state) }
            }
            if tpms.item.wheel(.spare) != nil { card(.spare, state) }
        }
    }

    private func display(_ reading: ParameterReading?) -> String {
        guard let reading else { return "—" }
        if let label = reading.enumLabel { return label }
        guard let value = reading.value else { return reading.text ?? "—" }
        let number = L10n.number(value, decimals: reading.definition.decimals ?? 0)
        return reading.definition.unit.map { number + " " + $0 } ?? number
    }

    @ViewBuilder private func card(_ position: WheelPosition, _ state: TPMSWorkspaceState) -> some View {
        if let definition = tpms.item.wheel(position) {
            let wheel = state.snapshot.wheel(position)
            VStack(alignment: .leading, spacing: 7) {
                InstrumentCaption(position.name)
                if writable, wheel?.declined == nil {
                    TextField(tpmsText("Sensor ID"), text: Binding(get: { text(position) }, set: { drafts[position] = $0 }))
                        .textFieldStyle(.plain).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 8).frame(height: 28)
                        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel(tpmsFormat("Sensor ID %@", position.name))
                        .disabled(store.moduleBusy)
                } else {
                    Text(wheel?.sensorID?.text(format) ?? (wheel.map { HexBytes($0.raw).text } ?? "—"))
                        .font(.system(size: 13, weight: .medium, design: .monospaced)).textSelection(.enabled)
                }
                if let code = wheel?.declined {
                    Text(tpmsFormat("The module declined this record (code %02X).", Int(code))).font(.system(size: 10)).foregroundStyle(Palette.amber)
                        .fixedSize(horizontal: false, vertical: true)
                } else if wheel?.sensorID == nil {
                    Text(tpmsFormat("The record is not %d bytes long.", definition.length)).font(.system(size: 10)).foregroundStyle(Palette.amber)
                } else if wheel?.sensorID?.isPlaceholder == true {
                    Text(tpmsText("No sensor learned.")).font(.system(size: 10)).foregroundStyle(Palette.amber)
                }
                HStack(spacing: 12) {
                    if definition.pressure != nil { value("gauge.with.dots.needle.33percent", tpmsText("Pressure"), display(wheel?.pressure)) }
                    if definition.temperature != nil { value("thermometer.medium", tpmsText("Temperature"), display(wheel?.temperature)) }
                    if definition.battery != nil { value("battery.50", tpmsText("Sensor battery"), display(wheel?.battery)) }
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.bg.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.7)) }
        }
    }

    private func value(_ symbol: String, _ label: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(Palette.muted).accessibilityHidden(true)
            Text(text).font(.system(size: 11, design: .monospaced))
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(label + " " + text).help(label)
    }

    private func editing(_ state: TPMSWorkspaceState) -> some View {
        let pending = (try? edit.get()) ?? [:]
        let problem: String? = { if case .failure(let error) = edit { return L10n.error(error) } else { return nil } }()
        let write = ModuleOperation.writeTPMS(tpms, pending)
        let blocker = store.blocker(for: write)
        let complete = WheelPosition.road.allSatisfy { current[$0] != nil }
        return HStack(spacing: 8) {
            Text(blocker.map(accessText) ?? problem ?? (pending.isEmpty
                ? tpmsText("Type the ID printed on a sensor, or move the IDs with the wheels.")
                : tpmsFormat("%d sensor IDs differ from the module.", pending.count)))
                .font(.system(size: 11)).foregroundStyle(problem != nil && blocker == nil ? Palette.amber : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            VectorActionMenu(tpmsText("Rotate wheels"), icon: "arrow.triangle.2.circlepath", items: TPMSRotation.allCases.map { rotation in
                VectorMenuAction(rotation.title, enabled: complete && problem == nil) { rotate(rotation, pending: pending) }
            })
            .disabled(store.moduleBusy)
            Button(tpmsText("Discard changes")) { drafts = [:] }
                .buttonStyle(ControlSurface(appearance: .quiet)).disabled(store.moduleBusy || drafts.isEmpty)
            Button(tpmsText("Write sensor IDs")) { store.requestModuleOperation(write) }
                .buttonStyle(ControlSurface()).disabled(store.moduleBusy || pending.isEmpty || problem != nil || blocker != nil)
        }
    }

    private func rotate(_ rotation: TPMSRotation, pending: [WheelPosition: TPMSSensorID]) {
        let rotated = TPMS.rotate(current.merging(pending, uniquingKeysWith: { _, new in new }), rotation)
        for position in WheelPosition.road {
            drafts[position] = rotated[position].flatMap { $0 == current[position] ? nil : $0.text(format) }
        }
    }

    private func backups(_ state: TPMSWorkspaceState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentCaption(accessText("coding.backups"))
            ForEach(tpms.item.wheels.map(\.position).sorted()) { position in
                if let backup = state.backups[position]?.first {
                    let restore = ModuleOperation.restoreTPMS(tpms, position, backup)
                    HStack(spacing: 10) {
                        Text(position.name).font(.system(size: 11)).frame(width: 96, alignment: .leading)
                        Text(L10n.date(backup.createdAt, timeStyle: .standard)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        Text(TPMSSensorID(bytes: backup.bytes).text(format)).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Spacer(minLength: 8)
                        Button(accessText("coding.restore")) { store.requestModuleOperation(restore) }
                            .buttonStyle(ControlSurface(appearance: .quiet))
                            .disabled(store.moduleBusy || backup.bytes == current[position]?.bytes || store.blocker(for: restore) != nil)
                    }
                }
            }
        }
    }

    private var procedure: some View {
        VStack(alignment: .leading, spacing: 9) {
            InstrumentCaption(tpmsText("Relearn procedure")).padding(.top, 2)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: tpms.item.type.symbol).font(.system(size: 14)).foregroundStyle(Palette.accent).frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tpms.item.type.title).font(.system(size: 13, weight: .medium))
                    Text(tpms.item.type.explanation).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let steps = tpms.item.steps, !steps.isEmpty {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.accent)
                            .frame(width: 22, alignment: .trailing)
                        Text(step.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text(tpmsText("The loaded definition lists no steps for this vehicle. The description above is general; follow the vehicle's own documentation."))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let routine = tpms.item.relearn {
                let relearn = ModuleOperation.relearnTPMS(tpms)
                let blocker = store.blocker(for: relearn)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(routine.name.text).font(.system(size: 13, weight: .medium))
                        Text(blocker.map(accessText) ?? routine.note?.text ?? accessText("workspace.routine.detail"))
                            .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(tpmsText("Start relearn")) { store.requestModuleOperation(relearn) }
                        .buttonStyle(ControlSurface()).disabled(store.moduleBusy || blocker != nil)
                }
                .padding(.top, 2)
            }
        }
    }
}

/// The tyre pressure page. With a TPMS module open it shows that module's sensors, otherwise the
/// scanned modules a definition describes, or the general guide when there is none.
struct TPMSView: View {
    @EnvironmentObject private var store: Workbench
    /// False where a `ModuleActionConfirmation` is already attached further up, so only one alert exists.
    private let confirms: Bool

    init(confirms: Bool = true) { self.confirms = confirms }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkspaceHeading(title: tpmsText("Tyre pressure sensors"),
                             subtitle: tpmsText("Sensor IDs, live sensor values and the relearn after a wheel or sensor change."))
            if let workspace = store.moduleWorkspace, let tpms = workspace.capabilities.tpms {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Button { store.closeModule() } label: { Label(accessText("workspace.back"), systemImage: "chevron.left") }
                        .buttonStyle(ControlSurface(appearance: .quiet)).disabled(store.moduleBusy)
                    Text(workspace.name).font(.system(size: 15, weight: .medium))
                    Text(workspace.address.label).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                    if store.vehicle.isDemo { WorkspaceTag(text: diagnosticText("origin.simulation")) }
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
                ScrollView { TPMSPanel(workspace: workspace, tpms: tpms) }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        let modules = store.tpmsModules
                        if !modules.isEmpty {
                            ForEach(modules) { module in
                                HStack(spacing: 10) {
                                    Image(systemName: "circle.circle").foregroundStyle(Palette.accent).accessibilityHidden(true)
                                    Text(module.displayName).font(.system(size: 13, weight: .medium))
                                    Text(String(format: "%03X", module.requestID)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                                    Spacer()
                                    Button(tpmsText("Open sensors")) { store.openModule(module) }
                                        .buttonStyle(ControlSurface(appearance: .solid))
                                        .disabled(!store.status.reachesModules || store.isReplay || store.moduleBusy)
                                }
                                .padding(14).instrumentPanel(10)
                            }
                        } else if store.moduleScan == nil {
                            Text(tpmsText("The control units have not been scanned yet. Scan them first: only then can OBDVektor tell whether a loaded definition describes this car's tyre pressure monitoring."))
                                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                            TPMSGuide()
                        } else {
                            TPMSGuide()
                        }
                    }
                }
            }
        }
        .modifier(OptionalModuleConfirmation(active: confirms))
    }
}

private struct OptionalModuleConfirmation: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.modifier(ModuleActionConfirmation()) } else { content }
    }
}
