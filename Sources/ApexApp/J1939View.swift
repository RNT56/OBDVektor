import SwiftUI
import ApexCore

/// The J1939 page: control units heard on the network, their live values, lamps and faults.
struct J1939View: View {
    @ObservedObject private var controller: J1939Controller
    @EnvironmentObject private var store: Workbench

    init(controller: J1939Controller) { self.controller = controller }

    private static let stopRed = Palette.adaptive(light: 0xA42C22, dark: 0xF4776B)

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            if controller.snapshot.sources.isEmpty {
                WorkspacePanel {
                    WorkspaceEmpty(
                        symbol: "truck.box",
                        title: j1939Copy(controller.snapshot.isRunning ? "Listening" : "Not connected"),
                        description: controller.snapshot.failure ?? j1939Copy(
                            controller.snapshot.isRunning
                                ? "No J1939 traffic received yet. Check the bit rate and that the ignition is on."
                                : "Connect a CAN interface at 250 or 500 kbit/s to listen to a J1939 network."))
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    sourceList.frame(width: 240)
                    if let source = controller.selectedSource {
                        ScrollView { detail(source).padding(.bottom, 4) }
                    }
                }
            }
            footer
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Palette.text).background(Palette.bg)
        .onAppear { controller.accessCeiling = store.accessCeiling }
        .onChange(of: store.accessCeiling) { _, ceiling in controller.accessCeiling = ceiling }
        .alert(
            confirmationTitle,
            isPresented: Binding(get: { controller.pendingClear != nil }, set: { if !$0 { controller.cancelClear() } })
        ) {
            Button(accessText("confirm.action"), role: .destructive) { controller.confirmClear() }
            Button(accessText("action.cancel"), role: .cancel) { controller.cancelClear() }
        } message: {
            Text(j1939Copy(
                controller.pendingClear?.scope == .previouslyActive
                    ? "This asks this one control unit to erase its previously active fault codes (DM3). Keep the ignition on with the engine off. This cannot be undone."
                    : "This asks this one control unit to erase its active fault codes (DM11). A fault that is still present will be stored again. Keep the ignition on with the engine off. This cannot be undone."))
        }
    }

    private var confirmationTitle: String {
        guard let request = controller.pendingClear else { return "" }
        return j1939Format(
            request.scope == .active ? "Clear the active faults of %@ (address %d)?" : "Clear the previously active faults of %@ (address %d)?",
            request.name, Int(request.address))
    }

    private var addressState: String {
        switch controller.snapshot.addressState {
        case .unclaimed: j1939Copy("Tester address not claimed, listening only")
        case .claiming: j1939Copy("Claiming tester address 0xF9")
        case .claimed: j1939Copy("Tester address 0xF9 claimed")
        case .contested: j1939Copy("Tester address in use by another device, staying silent")
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
                InstrumentCaption(j1939Copy("Commercial vehicle network"), tint: Palette.accent)
                Text(verbatim: "SAE J1939").font(.system(size: 27, weight: .medium)).tracking(-0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(j1939Copy("Trucks, buses and machinery. OBDVektor listens and only transmits when you request something."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if controller.snapshot.isRunning {
                VStack(alignment: .trailing, spacing: 6) {
                    Text(j1939Format("Frames received: %@", L10n.integer(controller.snapshot.frameCount)))
                    Text(addressState)
                        .foregroundStyle(controller.snapshot.addressState == .contested ? Palette.amber : Palette.muted)
                }
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
        }
    }

    private var sourceList: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentCaption(j1939Copy("Control units"))
            ForEach(controller.snapshot.sources) { source in
                let selected = source.address == controller.selectedAddress
                let count = source.active?.codes.count ?? 0
                Button { controller.selectedAddress = source.address } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(j1939Format("Address %d", Int(source.address)))
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 4)
                        if count > 0 { WorkspaceTag(text: L10n.integer(count), color: Palette.amber) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected ? Palette.selectionWash.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Palette.selectionWash.opacity(0.5) : Palette.line) }
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue(count > 0 ? j1939Format("Active faults: %d", count) : "")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
    }

    @ViewBuilder
    private func detail(_ source: J1939SourceSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            section(j1939Copy("Lamps")) {
                if let lamps = source.active?.lamps {
                    HStack(spacing: 22) {
                        lamp(j1939Copy("Malfunction indicator"), lamps.malfunction, Palette.amber)
                        lamp(j1939Copy("Red stop"), lamps.redStop, Self.stopRed)
                        lamp(j1939Copy("Amber warning"), lamps.amberWarning, Palette.amber)
                        lamp(j1939Copy("Protect"), lamps.protect, Palette.amber)
                    }
                } else {
                    hint(j1939Copy("This control unit has not broadcast its active faults yet."))
                }
            }
            section(j1939Copy("Active faults")) {
                if let active = source.active {
                    if active.codes.isEmpty { hint(j1939Copy("No active faults reported.")) }
                    ForEach(active.codes) { faultRow($0) }
                } else {
                    hint(j1939Copy("This control unit has not broadcast its active faults yet."))
                }
                if store.accessCeiling >= .clear, source.active?.codes.isEmpty == false {
                    clearButton(.active, title: "Clear active faults")
                }
            }
            section(j1939Copy("Live values")) {
                let readings = source.readings.filter { $0.state != .notAvailable }
                if readings.isEmpty {
                    hint(j1939Copy("No decoded values from this control unit yet."))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 12) {
                        ForEach(readings) { reading in
                            VStack(alignment: .leading, spacing: 4) {
                                InstrumentCaption(reading.parameter.localizedName)
                                Text(reading.formatted ?? j1939Copy("Signal fault"))
                                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                                    .foregroundStyle(reading.formatted == nil ? Palette.amber : Palette.text)
                            }
                            .accessibilityElement(children: .combine)
                            .help(j1939Format("SPN %d", Int(reading.parameter.spn)))
                        }
                    }
                }
            }
            section(j1939Copy("Previously active faults")) {
                if let stored = source.previouslyActive {
                    if stored.codes.isEmpty { hint(j1939Copy("No previously active faults stored.")) }
                    ForEach(stored.codes) { faultRow($0) }
                } else {
                    hint(j1939Copy("Not read yet."))
                }
                HStack(spacing: 10) {
                    Spacer()
                    if store.accessCeiling >= .clear, source.previouslyActive?.codes.isEmpty == false {
                        clearButton(.previouslyActive, title: "Clear previously active faults")
                    }
                    Button(j1939Copy(controller.requestInProgress ? "Reading…" : "Read previously active faults")) {
                        controller.requestStoredFaults()
                    }
                    .buttonStyle(ControlSurface()).disabled(!controller.canRequest)
                }
            }
            section(j1939Copy("Identification")) {
                let identification = source.identification
                if identification.isEmpty {
                    hint(j1939Copy("Not read yet."))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 10) {
                        if let vin = identification.vin {
                            VStack(alignment: .leading, spacing: 4) {
                                InstrumentCaption(j1939Copy("VIN"))
                                VehicleVINDisplay(vin: vin, fontSize: 11)
                            }
                        }
                        ForEach(Array(zip(["Make", "Model", "Serial number", "Unit number"], identification.component)), id: \.0) { label, value in
                            if !value.isEmpty { field(j1939Copy(label), value) }
                        }
                        if !identification.software.isEmpty {
                            field(j1939Copy("Software"), identification.software.joined(separator: " · "))
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button(j1939Copy(controller.requestInProgress ? "Reading…" : "Read identification")) {
                        controller.requestIdentification()
                    }
                    .buttonStyle(ControlSurface()).disabled(!controller.canRequest)
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentCaption(title)
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentCaption(label)
            Text(value).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2)
        }
    }

    private func lamp(_ title: String, _ state: J1939LampState, _ color: Color) -> some View {
        let text: String
        switch state {
        case .off: text = j1939Copy("Off")
        case .on: text = j1939Copy("On")
        case .slowFlash: text = j1939Copy("Flashing slowly")
        case .fastFlash: text = j1939Copy("Flashing fast")
        case .notAvailable: text = j1939Copy("Not reported")
        }
        return HStack(spacing: 8) {
            Circle().fill(state.isLit ? color : Palette.line).frame(width: 9, height: 9).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                InstrumentCaption(title)
                Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(state.isLit ? color : Palette.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func faultRow(_ code: J1939DTC) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(j1939Format("SPN %d · FMI %d", Int(code.spn), Int(code.fmi)))
                .font(.system(size: 12, weight: .medium, design: .monospaced)).textSelection(.enabled)
            VStack(alignment: .leading, spacing: 3) {
                Text(code.parameterName ?? j1939Copy("Parameter not in OBDVektor's J1939 list")).font(.system(size: 12))
                Text(code.failureMode).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let count = code.occurrenceCount {
                WorkspaceTag(text: j1939Format("Occurrences: %d", Int(count)), color: Palette.muted)
            }
            if code.usesLegacyConversion {
                WorkspaceTag(text: j1939Copy("SPN layout uncertain"), color: Palette.amber)
                    .help(j1939Copy("This control unit uses a retired SPN layout. The SPN shown may be wrong."))
            }
        }
    }

    private func clearButton(_ scope: J1939ClearScope, title: String) -> some View {
        HStack {
            Spacer()
            Button(controller.clearInProgress ? accessText("action.clearing") : j1939Copy(title)) { controller.requestClear(scope) }
                .buttonStyle(ControlSurface()).disabled(!controller.canClear)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = controller.notice {
                Label(notice, systemImage: controller.noticeIsWarning ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.system(size: 11)).foregroundStyle(controller.noticeIsWarning ? Palette.amber : Palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(j1939Copy("Not verified on a vehicle. Decoding follows the public SAE J1939 definitions."))
                .font(.system(size: 9, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
        }
    }
}
