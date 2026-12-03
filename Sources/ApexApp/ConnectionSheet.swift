import SwiftUI
import ApexCore

struct ConnectionSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @StateObject private var bluetooth = BluetoothLEDiscovery()
    @State private var advanced = false
    @State private var probeTask: Task<Void, Never>?
    @State private var identifiedPorts: [String: String] = [:]
    @State private var gatewaySearch: GatewaySearch = .idle
    @State private var gatewaySearchTask: Task<Void, Never>?
    @State private var gatewaySearchID: UUID?
    @State private var selectionEdited = false
    @FocusState private var focusedField: Field?

    private enum Field { case host, port }
    private var connecting: Bool { store.status == .connecting }
    private var selection: SavedAdapterConnection? { try? store.connectionSelection() }
    private var canConnect: Bool {
        guard !connecting, probeTask == nil else { return false }
        // A USB CAN interface needs no serial port.
        if store.connectionMethod == .serial, store.directInterface, let interfaceID = store.canInterfaceID {
            return store.canInterfaces.contains { $0.id == interfaceID }
        }
        guard selection != nil else { return false }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24).padding(.vertical, 19)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let target = store.lastSuccessfulConnection, store.status != .live || store.isReplay {
                        lastConnection(target)
                    }
                    methodPicker
                    VStack(alignment: .leading, spacing: 16) {
                        routeInstructions
                        switch store.connectionMethod {
                        case .serial: serialControls
                        case .bluetooth: bluetoothControls
                        case .wifi: wifiControls
                        }
                    }
                    .padding(18)
                    .instrumentPanel()
                    .disabled(connecting)
                    Button { store.openWorkshopDemo() } label: {
                        Label(ConnectionStudio.text("demo.open"), systemImage: "play.circle")
                    }.buttonStyle(ControlSurface()).disabled(connecting || store.status.reachesModules)
                    Button(ConnectionStudio.text("portable.open")) { store.openPortableWorkspace() }
                        .buttonStyle(ControlSurface()).disabled(connecting)
                    advancedControls.disabled(connecting)
                    connectionFeedback
                }
                .padding(24)
            }
            .background(Palette.bg)
            Divider()
            footer.padding(.horizontal, 22).padding(.vertical, 14)
        }
        .frame(minWidth: 540, idealWidth: 600, maxWidth: 640,
               minHeight: 520, idealHeight: 660, maxHeight: 720)
        .foregroundStyle(Palette.text)
        .interactiveDismissDisabled(connecting)
        .onAppear { store.refreshDevices() }
        .onDisappear {
            probeTask?.cancel()
            bluetooth.stop()
            cancelGatewaySearch()
            if connecting { store.disconnect() }
        }
        .onChange(of: store.connectionMethod) { _, _ in
            probeTask?.cancel()
            bluetooth.stop()
            cancelGatewaySearch()
            editedSelection()
            focusedField = nil
        }
        .onChange(of: store.directInterface) { _, _ in
            cancelGatewaySearch()
            editedSelection()
        }
        .onChange(of: store.canInterfaceID) { _, _ in editedSelection() }
        .onChange(of: store.canBitrate) { _, _ in editedSelection() }
        .onChange(of: store.canFDDataBitrate) { _, _ in editedSelection() }
        .onChange(of: store.selectedSerialPath) { _, _ in editedSelection() }
        .onChange(of: store.selectedBluetoothID) { _, _ in editedSelection() }
        .onChange(of: store.tcpHost) { _, _ in
            cancelGatewaySearch()
            editedSelection()
        }
        .onChange(of: store.tcpPort) { _, _ in editedSelection() }
        .onChange(of: store.baudRate) { _, _ in editedSelection() }
        .onChange(of: store.selectedProtocol) { _, _ in editedSelection() }
        .onChange(of: store.status) { _, status in
            if status == .live || status == .ethernet { dismiss() }
            if status == .failed { selectionEdited = false }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(ConnectionStudio.text("title")).font(.title.weight(.semibold)).tracking(-0.55)
                    .accessibilityAddTraits(.isHeader)
                Text(ConnectionStudio.text("preparation")).font(.body).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            AdapterArtwork().frame(width: 92).accessibilityHidden(true).workbenchArtwork()
            SheetCloseButton(title: ConnectionStudio.text(connecting ? "cancelClose" : "close"), action: close)
        }
    }

    private func lastConnection(_ target: SavedAdapterConnection) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "arrow.clockwise.circle").font(.system(size: 24)).foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(ConnectionStudio.text("last.title")).font(.system(size: 12, weight: .semibold))
                Text(target.displayName).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(2)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button(ConnectionStudio.text("last.reconnect")) {
                bluetooth.stop()
                cancelGatewaySearch()
                selectionEdited = false
                store.reconnectLastAdapter()
            }.buttonStyle(ControlSurface()).disabled(connecting)
            VectorActionMenu(ConnectionStudio.text("last.options"), icon: "ellipsis", iconOnly: true, items: [
                VectorMenuAction(ConnectionStudio.text("last.forget"), icon: "trash", enabled: !connecting, action: store.forgetLastAdapter)
            ])
                .disabled(connecting)
        }
        .padding(15)
        .background(Palette.accent.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.accent.opacity(0.17)) }
    }

    private var methodPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentCaption(ConnectionStudio.text("method.title"))
            VectorSegments(ConnectionStudio.text("method.title"), selection: $store.connectionMethod,
                           options: [ConnectionMethod.serial, .bluetooth, .wifi].map { method in
                               VectorOption(method, ConnectionStudio.text("method." + method.rawValue), icon: method.symbol)
                           })
                .disabled(connecting)
        }
    }

    private var routeInstructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ConnectionStudio.text("help." + store.connectionMethod.rawValue))
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            Button(action: ConnectionStudio.openSystemSettings) {
                Label(ConnectionStudio.text("settings"), systemImage: "arrow.up.forward.app")
            }.buttonStyle(.link).font(.callout)
        }
    }

    private var serialControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VectorSegments(accessText("interface.title"), selection: $store.directInterface, options: [
                VectorOption(false, accessText("interface.elm")), VectorOption(true, accessText("interface.slcan"))
            ])
            if store.directInterface {
                VectorSegments(accessText("interface.bitrate"), selection: $store.canBitrate,
                               options: CANBitrate.allCases.map { VectorOption($0, accessFormat("interface.kbit", $0.rawValue)) })
                VectorSegments(ToolsCopy.text("CAN FD"), selection: $store.canFDDataBitrate, options: [
                    VectorOption(CANFDDataBitrate?.none, ToolsCopy.text("Off")),
                    VectorOption(CANFDDataBitrate?.some(.mbit2), ToolsCopy.text("2 Mbit/s")),
                    VectorOption(CANFDDataBitrate?.some(.mbit5), ToolsCopy.text("5 Mbit/s"))
                ])
                if !store.canInterfaces.isEmpty {
                    VectorSegments(ToolsCopy.text("CAN interface"), selection: $store.canInterfaceID,
                                   options: [VectorOption(String?.none, ToolsCopy.text("Serial port (SLCAN)"))]
                                       + store.canInterfaces.map { VectorOption(String?.some($0.id), $0.name, detail: $0.kind.title) })
                }
                Text(accessText("interface.slcan.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(ConnectionStudio.text("serial.ports")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    store.refreshDevices()
                    editedSelection()
                } label: { Label(ConnectionStudio.text("refresh"), systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                    .accessibilityLabel(ConnectionStudio.text("serial.refresh"))
            }
            if store.serialDevices.isEmpty {
                emptyState(symbol: "usb.port", title: "serial.empty", detail: "serial.empty.help")
            } else {
                VectorSelect(ConnectionStudio.text("serial.device"), selection: $store.selectedSerialPath,
                             options: store.serialDevices.map { VectorOption($0.path, $0.name, detail: identifiedPorts[$0.path]) },
                             icon: "cable.connector", expands: true)
            }
            if !store.directInterface, !store.serialDevices.isEmpty, !store.status.reachesModules {
                Button(ConnectionStudio.text(probeTask == nil ? "serial.identify" : "serial.cancelProbe")) {
                    if let probeTask { probeTask.cancel() } else { identifyPorts() }
                }.buttonStyle(ControlSurface())
            }
            TextField(ConnectionStudio.text("serial.path"), text: $store.selectedSerialPath)
                .textFieldStyle(.roundedBorder).accessibilityLabel(ConnectionStudio.text("serial.path"))
        }
    }

    private func identifyPorts() {
        let devices = store.serialDevices
        identifiedPorts = [:]
        probeTask = Task {
            defer { probeTask = nil }
            for device in devices {
                guard !Task.isCancelled else { break }
                let adapter = AutomaticSerialELMTransport(path: device.path)
                do {
                    try await adapter.open()
                    let response = try await adapter.exchange("ATI", timeout: .seconds(1))
                    guard !Task.isCancelled else { await adapter.close(); break }
                    let name = response.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                        .first { !$0.isEmpty && !["ATI", "OK", "?", ">"].contains($0) }
                    if let name { identifiedPorts[device.path] = String(name.prefix(64)) }
                } catch { }
                await adapter.close()
            }
        }
    }

    private var bluetoothControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(ConnectionStudio.text("ble.nearby")).font(.system(size: 12, weight: .semibold))
                Spacer()
                if bluetooth.isScanning { ProgressView().controlSize(.small).accessibilityLabel(ConnectionStudio.text("ble.scanning")) }
                Button {
                    if bluetooth.isScanning { bluetooth.stop() }
                    else { bluetooth.scan() }
                } label: {
                    Label(ConnectionStudio.text(bluetooth.isScanning ? "ble.stop" : "ble.scan"), systemImage: bluetooth.isScanning ? "stop.fill" : "antenna.radiowaves.left.and.right")
                }
                .buttonStyle(ControlSurface()).accessibilityLabel(ConnectionStudio.text(bluetooth.isScanning ? "ble.stop" : "ble.scan"))
            }
            if bluetooth.adapters.isEmpty {
                if let id = store.selectedBluetoothID {
                    selectedBluetooth(id)
                } else {
                    emptyState(symbol: "antenna.radiowaves.left.and.right", title: "ble.empty", detail: "ble.empty.help")
                }
            } else {
                VStack(spacing: 4) {
                    if let id = store.selectedBluetoothID, !bluetooth.adapters.contains(where: { $0.id == id }) {
                        selectedBluetooth(id)
                    }
                    ForEach(bluetooth.adapters) { adapter in
                        Button {
                            store.selectedBluetoothID = adapter.id
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: store.selectedBluetoothID == adapter.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(store.selectedBluetoothID == adapter.id ? Palette.accent : Palette.muted)
                                Text(adapter.name).font(.system(size: 12)).lineLimit(1)
                                if bluetooth.adapters.filter({ $0.name == adapter.name }).count > 1 {
                                    Text(String(adapter.id.uuidString.suffix(8))).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                                }
                                Spacer()
                                if adapter.signal < 0 {
                                    Image(systemName: "wifi", variableValue: min(1, max(0, Double(adapter.signal + 100) / 60)))
                                        .foregroundStyle(Palette.muted).accessibilityLabel(ConnectionStudio.text("ble.signal"))
                                }
                            }
                            .padding(10).contentShape(Rectangle())
                            .background(store.selectedBluetoothID == adapter.id ? Palette.selectionWash.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(store.selectedBluetoothID == adapter.id ? [.isSelected] : [])
                    }
                }
            }
            Text(bluetooth.isScanning || bluetooth.status != "Looking for adapters…" ? L10n.text(bluetooth.status) : ConnectionStudio.text("ble.paused"))
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectedBluetooth(_ id: UUID) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(ConnectionStudio.text("ble.selected")).font(.system(size: 12, weight: .medium))
                Text(String(id.uuidString.suffix(8))).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            Spacer()
        }
        .padding(10)
    }

    private var wifiControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VectorSegments(accessText("interface.title"), selection: $store.directInterface, options: [
                VectorOption(false, accessText("interface.elm")), VectorOption(true, accessText("interface.doip"))
            ])
            wifiFields
            if store.directInterface {
                Text(accessText("interface.doip.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("4010, 4013", text: $store.doipAddresses).autocorrectionDisabled()
                    .accessibilityLabel(accessText("interface.addresses"))
                HStack(spacing: 10) {
                    Button(accessText("gateway.find")) { findGateway() }
                        .buttonStyle(ControlSurface()).disabled(gatewaySearch == .running)
                    if gatewaySearch == .running { ProgressView().controlSize(.small).accessibilityLabel(accessText("gateway.searching")) }
                    Text(gatewaySearch.message).font(.system(size: 11)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Asks every local network segment for a DoIP gateway and fills in the first that answers.
    private func findGateway() {
        cancelGatewaySearch()
        let searchID = UUID()
        gatewaySearchID = searchID
        gatewaySearch = .running
        gatewaySearchTask = Task { @MainActor in
            defer {
                if gatewaySearchID == searchID {
                    gatewaySearchTask = nil
                    gatewaySearchID = nil
                }
            }
            do {
                let found = try await DoIPDiscovery.find()
                try Task.checkCancellation()
                if let first = found.first {
                    store.tcpHost = first.host
                    if store.doipAddresses.isEmpty { store.doipAddresses = String(format: "%04X", first.logicalAddress) }
                    gatewaySearch = .found(first.host, found.count)
                } else {
                    gatewaySearch = .none
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                gatewaySearch = .failed(L10n.error(error))
            }
        }
    }

    private func cancelGatewaySearch() {
        guard gatewaySearchTask != nil else { return }
        gatewaySearchTask?.cancel()
        gatewaySearchTask = nil
        gatewaySearchID = nil
        gatewaySearch = .idle
    }

    private var wifiFields: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(ConnectionStudio.text("wifi.address")).font(.system(size: 12, weight: .semibold))
                TextField("192.168.0.10", text: $store.tcpHost)
                    .autocorrectionDisabled().focused($focusedField, equals: .host)
                    .accessibilityLabel(ConnectionStudio.text("wifi.address"))
                    .onSubmit { focusedField = .port }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(ConnectionStudio.text("wifi.port")).font(.system(size: 12, weight: .semibold))
                TextField("35000", text: $store.tcpPort)
                    .focused($focusedField, equals: .port).accessibilityLabel(ConnectionStudio.text("wifi.port"))
                    .onSubmit(connectSelection)
            }.frame(width: 90)
        }
        .textFieldStyle(.roundedBorder)
    }

    private var advancedControls: some View {
        DisclosureGroup(ConnectionStudio.text("advanced"), isExpanded: $advanced) {
            VStack(alignment: .leading, spacing: 14) {
                if store.connectionMethod == .serial {
                    HStack {
                        Text(ConnectionStudio.text("baud"))
                        Spacer()
                        VectorSelect(ConnectionStudio.text("baud"), selection: $store.baudRate,
                                     options: ConnectionStudio.baudRates.map { baud in
                                         VectorOption(baud, baud == 0 ? ConnectionStudio.text("automatic") : L10n.format("%d baud", table: "ConnectionStudio", baud))
                                     }, expands: true)
                            .frame(maxWidth: 240)
                    }
                }
                ProtocolSelectionRow()
                Text(ConnectionStudio.text("advanced.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }.font(.system(size: 12)).padding(.top, 12)
        }
        .font(.system(size: 12, weight: .medium))
    }

    @ViewBuilder private var connectionFeedback: some View {
        if connecting {
            feedback(symbol: nil, title: "connecting.title", detail: store.statusMessage, tint: Palette.accent)
        } else if let error = store.connectionError {
            feedback(symbol: "exclamationmark.circle", title: "error.title", detail: error, tint: Palette.amber)
        } else if store.status == .failed && !selectionEdited {
            feedback(symbol: "exclamationmark.circle", title: "failure.title", detail: store.statusMessage, tint: Palette.amber)
            Text(ConnectionStudio.text("failure.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
        } else if store.connectionMethod == .wifi && selection == nil {
            let host = store.tcpHost.trimmingCharacters(in: .whitespacesAndNewlines)
            Text(ConnectionStudio.text(ConnectionStudio.isNumericAddress(host) ? "error.port" : "error.address"))
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
    }

    private func feedback(symbol: String?, title: String, detail: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 11) {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint) }
            else { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 5) {
                Text(ConnectionStudio.text(title)).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 21)).foregroundStyle(Palette.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(ConnectionStudio.text(title)).font(.system(size: 12, weight: .medium))
                Text(ConnectionStudio.text(detail)).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 12)
    }

    private var footer: some View {
        HStack {
            if connecting {
                Text(ConnectionStudio.text("connecting.help")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                Spacer()
                Button(ConnectionStudio.text("cancel")) {
                    bluetooth.stop()
                    store.disconnect()
                    selectionEdited = true
                }.buttonStyle(ControlSurface())
            } else {
                if !store.status.reachesModules {
                    Button(ConnectionStudio.text("offline"), action: close)
                        .buttonStyle(ControlSurface())
                } else if store.status == .live || store.status == .ethernet {
                    Button(ConnectionStudio.text("disconnect")) {
                        bluetooth.stop()
                        cancelGatewaySearch()
                        store.disconnect()
                    }
                        .buttonStyle(ControlSurface())
                }
                Spacer()
                Button(action: connectSelection) {
                    Label(ConnectionStudio.text(store.status == .failed && !selectionEdited ? "retry" : "connect"), systemImage: "arrow.right")
                }
                .buttonStyle(ControlSurface(appearance: .solid)).disabled(!canConnect)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func editedSelection() {
        guard !connecting else { return }
        selectionEdited = true
        store.clearConnectionError()
    }

    private func connectSelection() {
        guard canConnect else { return }
        bluetooth.stop()
        cancelGatewaySearch()
        focusedField = nil
        selectionEdited = false
        store.connect()
    }

    private func close() {
        bluetooth.stop()
        cancelGatewaySearch()
        if connecting { store.disconnect() }
        dismiss()
    }
}

private enum GatewaySearch: Equatable {
    case idle, running, none
    case found(String, Int)
    case failed(String)

    var message: String {
        switch self {
        case .idle, .running: ""
        case .none: accessText("gateway.none")
        case .found(let host, let count): accessFormat(count == 1 ? "gateway.found" : "gateway.foundMany", host, count)
        case .failed(let reason): reason
        }
    }
}
