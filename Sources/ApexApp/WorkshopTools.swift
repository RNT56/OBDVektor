import ApexCore
import SwiftUI

enum ToolsCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "WorkshopTools") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

/// The tools that bring their own interface: module scans over transports an OBD adapter cannot
/// carry, the heavy-duty bus monitor, the oscilloscope and session sharing.
@MainActor
final class WorkshopToolsController: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case scan, heavyDuty, scope, share
        var id: String { rawValue }
        var title: String {
            switch self {
            case .scan: ToolsCopy.text("Older and extended buses")
            case .heavyDuty: ToolsCopy.text("Trucks (J1939)")
            case .scope: ToolsCopy.text("Oscilloscope")
            case .share: ToolsCopy.text("Share session")
            }
        }
    }

    /// The buses the scan reaches, each with the cars it is known from.
    enum Target: String, CaseIterable, Identifiable {
        case tp20, kline, bmw, toyota, can29
        var id: String { rawValue }
        var transport: ModuleTransport {
            switch self {
            case .tp20: .tp20
            case .kline: .kline
            case .bmw: .bmwExtended
            case .toyota: .extendedAddress
            case .can29: .can29
            }
        }
        var title: String {
            switch self {
            case .tp20: ToolsCopy.text("VW TP 2.0")
            case .kline: ToolsCopy.text("K-line")
            case .bmw: ToolsCopy.text("BMW")
            case .toyota: ToolsCopy.text("Toyota body")
            case .can29: ToolsCopy.text("29-bit CAN")
            }
        }
        var help: String {
            switch self {
            case .tp20: ToolsCopy.text("VW, Audi, Seat and Skoda cars on CAN from before UDS, such as the Phaeton, Touareg and Golf V. Needs a CAN interface.")
            case .kline: ToolsCopy.text("Modules on the K-line of older cars, with KWP2000 or the VW protocol KWP1281. Needs a KKL serial cable, not an OBD adapter.")
            case .bmw: ToolsCopy.text("BMW modules, which share one request identifier and are selected by an address byte. Needs a CAN interface.")
            case .toyota: ToolsCopy.text("Toyota and Lexus body modules behind the main body ECU. Needs a CAN interface.")
            case .can29: ToolsCopy.text("Modules on 29-bit identifiers, as Honda, some Fiat and Renault cars and many commercial vehicles use. Needs a CAN interface.")
            }
        }
    }

    @Published var tool: Tool = .scan
    @Published var target: Target = .tp20
    @Published var bitrate: CANBitrate = .kbit500
    @Published var klineInit: KLineInitMode = .automatic
    @Published private(set) var canDevices: [CANInterfaceDevice] = []
    @Published var canDeviceID: String?
    @Published private(set) var serialDevices: [SerialDevice] = []
    @Published var serialPath = ""
    @Published private(set) var progress: ModuleScanProgress?
    @Published private(set) var result: ModuleScanResult?
    @Published private(set) var resultTarget: Target?
    @Published private(set) var message: String?
    @Published private(set) var isScanning = false
    @Published private(set) var heavyDutyRunning = false

    let scope: ScopeController
    let j1939 = J1939Controller()
    let share = SessionShareController()
    private var scanTask: Task<Void, Never>?
    private var shareTask: Task<Void, Never>?

    init(directory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        scope = ScopeController(directory: directory ?? base.appendingPathComponent("Vector/Oscilloscope", isDirectory: true))
    }

    var selectedCANDevice: CANInterfaceDevice? { canDevices.first { $0.id == canDeviceID } }

    func refreshDevices() {
        canDevices = CANInterfaceDiscovery.devices()
        if selectedCANDevice == nil { canDeviceID = (canDevices.first { $0.kind != .slcan } ?? canDevices.first)?.id }
        serialDevices = SerialDiscovery.devices()
        if !serialDevices.contains(where: { $0.path == serialPath }) { serialPath = serialDevices.first?.path ?? "" }
    }

    var canStartScan: Bool {
        !isScanning && !heavyDutyRunning && (target == .kline ? !serialPath.isEmpty : selectedCANDevice != nil)
    }

    func startScan(authorization: AccessAuthorization) {
        guard canStartScan else { return }
        isScanning = true
        message = nil
        result = nil
        progress = nil
        let target = target, bitrate = bitrate, device = selectedCANDevice, path = serialPath, initMode = klineInit
        let report: @Sendable (ModuleScanProgress) async -> Bool = { [weak self] progress in
            await MainActor.run { self?.progress = progress }
            return !Task.isCancelled
        }
        scanTask = Task { [weak self] in
            do {
                let scanned = try await Self.scan(
                    target, device: device, bitrate: bitrate, serialPath: path, initMode: initMode,
                    authorization: authorization, report: report)
                self?.finish(scanned, target: target)
            } catch {
                self?.finish(nil, target: target, error: error)
            }
        }
    }

    func stopScan() { scanTask?.cancel() }

    private func finish(_ scanned: ModuleScanResult?, target: Target, error: (any Error)? = nil) {
        isScanning = false
        progress = nil
        scanTask = nil
        if let scanned {
            result = scanned
            resultTarget = target
            message = scanned.modules.isEmpty ? ToolsCopy.text("No module answered. Check the ignition, the interface and the bus speed.") : nil
        } else if let error, !(error is CancellationError) {
            message = L10n.error(error)
        }
    }

    /// Opens the interface, sweeps the bus with read requests and closes the interface again.
    private nonisolated static func scan(
        _ target: Target, device: CANInterfaceDevice?, bitrate: CANBitrate, serialPath: String, initMode: KLineInitMode,
        authorization: AccessAuthorization, report: @escaping @Sendable (ModuleScanProgress) async -> Bool
    ) async throws -> ModuleScanResult {
        let scanned: ModuleScanResult
        if target == .kline {
            var configuration = KLineConfiguration()
            configuration.initMode = initMode
            let link = KLineLink(path: serialPath, authorization: authorization, configuration: configuration)
            try await link.open()
            let started = Date()
            do {
                let readings = try await KLineScanner.sweep(link: link) { probed, total in
                    _ = await report(.init(phase: .discovering, completed: probed, total: total, found: 0))
                }
                await link.close()
                let total = VWKLineModule.standard.count
                scanned = .init(
                    modules: readings.map(\.module), startedAt: started, completedAt: Date(), probedAddresses: total,
                    totalAddresses: total, isComplete: true, flowControlConfigured: true)
            } catch {
                await link.close()
                throw error
            }
        } else {
            guard let device else { throw TransportError.notConnected }
            let bus = try CANInterfaceDiscovery.makeBus(device, bitrate: bitrate)
            try await bus.open()
            do {
                if target == .tp20 {
                    let link = TP20Link(bus: bus, authorization: authorization)
                    let found = try await link.scanModules(onProgress: report)
                    await link.close()
                    scanned = found
                } else {
                    let link = CANDiagnosticLink(bus: bus, authorization: authorization)
                    scanned = try await LinkModuleScan.scan(
                        link: link, candidates: LinkModuleScan.candidates(target.transport), onProgress: report)
                }
                await bus.close()
            } catch {
                await bus.close()
                throw error
            }
        }
        // Every module carries the transport it was found on, so no view mistakes its address for a CAN identifier.
        let modules = scanned.modules.map { module -> ScannedModule in
            var module = module
            module.transport = module.transport ?? target.transport
            return module
        }
        return .init(
            modules: modules, startedAt: scanned.startedAt, completedAt: scanned.completedAt,
            probedAddresses: scanned.probedAddresses, totalAddresses: scanned.totalAddresses,
            isComplete: scanned.isComplete, flowControlConfigured: scanned.flowControlConfigured)
    }

    func name(of module: ScannedModule) -> String {
        let address = UInt8(truncatingIfNeeded: module.requestID)
        switch module.transport {
        case .tp20?: if let name = VAGModuleDirectory.name(of: address) { return name }
        case .kline?: if let name = VWKLineModule.standard.first(where: { $0.address == address })?.name { return name }
        default: break
        }
        return module.record(0xF197)?.text ?? ToolsCopy.format("Module %@", module.requestAddress)
    }

    // MARK: Heavy duty

    func startHeavyDuty(authorization: AccessAuthorization) {
        guard !heavyDutyRunning, !isScanning, let device = selectedCANDevice else { return }
        do {
            let bus = try CANInterfaceDiscovery.makeBus(device, bitrate: bitrate)
            j1939.start(bus: bus, authorization: authorization)
            heavyDutyRunning = true
            message = nil
        } catch { message = L10n.error(error) }
    }

    func stopHeavyDuty() {
        j1939.stop()
        heavyDutyRunning = false
    }

    // MARK: Sharing

    /// Publishes what the workbench shows to the viewers of a shared session, once a second while sharing.
    func attach(_ workbench: Workbench) {
        guard shareTask == nil else { return }
        shareTask = Task { [weak self, weak workbench] in
            while !Task.isCancelled {
                guard let self, let workbench else { return }
                if self.share.isSharing { self.share.update(Self.snapshot(of: workbench)) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    static func snapshot(of workbench: Workbench) -> SharedSessionSnapshot {
        let values = workbench.readings.keys.sorted { $0.pid < $1.pid }.map { metric in
            SharedSessionSnapshot.LiveValue(
                id: String(format: "%02X", metric.pid), name: metric.name, value: workbench.displayValue(metric),
                unit: workbench.unit(metric))
        }
        let modules = (workbench.moduleScan?.modules ?? []).map { module in
            SharedSessionSnapshot.Module(
                name: module.record(0xF197)?.text ?? ToolsCopy.format("Module %@", module.requestAddress),
                address: module.requestAddress, faultCount: module.codes.count, codes: module.codes.map(\.display))
        }
        return .init(
            status: workbench.status.displayName, isConnected: workbench.status.reachesModules,
            vehicle: workbench.vehicle.localizedName, vin: workbench.vehicle.vin ?? "",
            protocolName: workbench.vehicle.protocolName, liveValues: values,
            faultCodes: workbench.faults.map { .init(code: $0.code, description: $0.localizedTitle, state: $0.localizedStatus) },
            modules: modules)
    }
}

struct WorkshopToolsPage: View {
    @EnvironmentObject private var store: Workbench
    @ObservedObject var tools: WorkshopToolsController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                WorkspaceHeading(title: AppPage.tools.navigationTitle, subtitle: DeskCopy.text("tools.subtitle"), page: .tools)
                VectorSegments(ToolsCopy.text("Tool"), selection: $tools.tool,
                               options: WorkshopToolsController.Tool.allCases.map { VectorOption($0, $0.title) })
                    .controlSize(.large)
            }
            .padding(.horizontal, 26).padding(.top, 21).padding(.bottom, 16)
            Divider()
            Group {
                switch tools.tool {
                case .scan: ScrollView {
                    LegacyScanPanel(tools: tools).padding(22).instrumentPanel()
                        .frame(maxWidth: 960, alignment: .leading).padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }
                case .heavyDuty:
                    if tools.heavyDutyRunning { HeavyDutyPanel(tools: tools) }
                    else { ScrollView { HeavyDutyPanel(tools: tools).padding(24) } }
                case .scope: ScopeView(controller: tools.scope)
                case .share: ScrollView { SessionSharePanel(controller: tools.share).padding(24) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Palette.bg)
        .onAppear {
            tools.attach(store)
            tools.refreshDevices()
        }
    }
}

/// The interface choice shared by the tools that open a CAN interface themselves.
private struct CANInterfaceChooser: View {
    @EnvironmentObject private var store: Workbench
    @ObservedObject var tools: WorkshopToolsController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentCaption(ToolsCopy.text("CAN interface"))
                Spacer()
                Button { tools.refreshDevices() } label: { Label(ToolsCopy.text("Refresh"), systemImage: "arrow.clockwise") }
                    .buttonStyle(ControlSurface())
            }
            if tools.canDevices.isEmpty {
                Text(ToolsCopy.text("No CAN interface found. Plug in a gs_usb, PCAN or SLCAN interface."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            ForEach(tools.canDevices) { device in
                ChoiceRow(title: device.name, detail: device.kind.title, selected: tools.canDeviceID == device.id) {
                    tools.canDeviceID = device.id
                }
            }
            VectorSegments(
                ToolsCopy.text("Bus speed"), selection: $tools.bitrate,
                options: CANBitrate.allCases.map { VectorOption($0, ToolsCopy.format("%d kbit/s", $0.rawValue)) })
            if store.status != .disconnected, store.status != .demo, store.status != .failed {
                Label(ToolsCopy.text("The main connection is open. If it uses the same interface, disconnect it first."), systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(Palette.amber)
            }
        }
    }
}

private struct ChoiceRow: View {
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Palette.accent : Palette.muted)
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
                Spacer()
                Text(detail).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LegacyScanPanel: View {
    @EnvironmentObject private var store: Workbench
    @ObservedObject var tools: WorkshopToolsController

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(ToolsCopy.text("Module scan on older and extended buses")).font(.system(size: 18, weight: .semibold))
                Text(ToolsCopy.text("Reads identification and fault memory with read requests only. Nothing on these buses has been verified on a real car."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            VectorSegments(
                ToolsCopy.text("Bus"), selection: $tools.target,
                options: WorkshopToolsController.Target.allCases.map { VectorOption($0, $0.title) })
            Text(tools.target.help).font(.system(size: 12)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if tools.target == .kline { klineChooser } else { CANInterfaceChooser(tools: tools) }
            HStack(spacing: 12) {
                if tools.isScanning {
                    Button(ToolsCopy.text("Stop")) { tools.stopScan() }.buttonStyle(ControlSurface())
                    if let progress = tools.progress {
                        ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                            .frame(width: 180).accessibilityLabel(ToolsCopy.text("Scan progress"))
                        Text(ToolsCopy.format("%d of %d addresses", progress.completed, progress.total))
                            .font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                } else {
                    Button(ToolsCopy.text("Scan modules")) { tools.startScan(authorization: store.accessAuthorization) }
                        .buttonStyle(ControlSurface()).disabled(!tools.canStartScan)
                }
            }
            if let message = tools.message {
                Text(message).font(.system(size: 12)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let result = tools.result, !result.modules.isEmpty {
                InstrumentCaption(ToolsCopy.format("%d modules answered", result.modules.count))
                ForEach(result.modules) { module in LegacyModuleRow(module: module, name: tools.name(of: module)) }
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
    }

    private var klineChooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                InstrumentCaption(ToolsCopy.text("KKL cable"))
                Spacer()
                Button { tools.refreshDevices() } label: { Label(ToolsCopy.text("Refresh"), systemImage: "arrow.clockwise") }
                    .buttonStyle(ControlSurface())
            }
            if tools.serialDevices.isEmpty {
                Text(ToolsCopy.text("No serial port found. Plug in the KKL cable.")).font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            ForEach(tools.serialDevices) { device in
                ChoiceRow(title: device.name, detail: device.path, selected: tools.serialPath == device.path) {
                    tools.serialPath = device.path
                }
            }
            VectorSegments(
                ToolsCopy.text("Wake-up"), selection: $tools.klineInit,
                options: [
                    VectorOption(KLineInitMode.automatic, ToolsCopy.text("Automatic")),
                    VectorOption(KLineInitMode.fiveBaud, ToolsCopy.text("5 baud (VW)")),
                    VectorOption(KLineInitMode.fast, ToolsCopy.text("Fast")),
                ])
            Text(ToolsCopy.text("A full sweep takes several minutes, because each address is woken at 5 baud."))
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
        }
    }
}

private struct LegacyModuleRow: View {
    let module: ScannedModule
    let name: String

    private var usesVAGNumbers: Bool { module.transport?.usesKWP2000 == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(module.requestAddress).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                Spacer()
                Text(faultSummary).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(module.codes.isEmpty && module.faultMemory == .read ? Palette.accent : Palette.amber)
            }
            ForEach(module.identification) { record in
                if record.did == 0xF190 {
                    VehicleVINDisplay(vin: record.text ?? record.hex, fontSize: 11)
                        .foregroundStyle(Palette.muted)
                } else if let text = record.text {
                    Text(text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted).textSelection(.enabled)
                }
            }
            ForEach(module.codes) { code in
                HStack(spacing: 10) {
                    Text(usesVAGNumbers ? TP20ModuleReader.vagNumber(of: code) : code.display)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    Text(state(of: code)).font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }

    private var faultSummary: String {
        switch module.faultMemory {
        case .read: module.codes.isEmpty ? ToolsCopy.text("No faults stored") : (module.codes.count == 1 ? ToolsCopy.text("1 fault") : ToolsCopy.format("%d faults", module.codes.count))
        case .unsupported: ToolsCopy.text("Fault memory not supported")
        case .refused: ToolsCopy.text("Fault memory refused")
        case .noResponse: ToolsCopy.text("Fault memory not read")
        }
    }

    private func state(of code: ModuleDiagnosticCode) -> String {
        var parts: [String] = []
        if code.testFailed { parts.append(ToolsCopy.text("present")) }
        if code.isConfirmed { parts.append(ToolsCopy.text("stored")) }
        if code.isPending { parts.append(ToolsCopy.text("intermittent")) }
        if code.warningIndicatorRequested { parts.append(ToolsCopy.text("warning lamp")) }
        return parts.joined(separator: " · ")
    }
}

private struct HeavyDutyPanel: View {
    @EnvironmentObject private var store: Workbench
    @ObservedObject var tools: WorkshopToolsController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                if !tools.heavyDutyRunning {
                    Text(ToolsCopy.text("Listens to a J1939 bus of a truck, bus or machine: live values, lamps and active faults. OBDVektor stays silent until you request stored faults or identification."))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    CANInterfaceChooser(tools: tools)
                }
                HStack(spacing: 12) {
                    if tools.heavyDutyRunning {
                        Button(ToolsCopy.text("Stop listening")) { tools.stopHeavyDuty() }.buttonStyle(ControlSurface())
                    } else {
                        Button(ToolsCopy.text("Start listening")) { tools.startHeavyDuty(authorization: store.accessAuthorization) }
                            .buttonStyle(ControlSurface()).disabled(tools.selectedCANDevice == nil || tools.isScanning)
                    }
                    if let message = tools.message {
                        Text(message).font(.system(size: 12)).foregroundStyle(Palette.amber)
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .instrumentPanel()
            if tools.heavyDutyRunning { J1939View(controller: tools.j1939) }
        }
    }
}
