import AppKit
import ApexAgentCore
import ApexCore
import Combine
import Foundation
import UniformTypeIdentifiers

// Presentation state stays on the main actor. Only the transport and protocol actors touch hardware.
enum AppPage: String, CaseIterable, Identifiable {
    case overview, signals, diagnostics, profiles, vehicle, sessions, assistant, library, cases, tools
    var id: String { rawValue }
}

enum ConnectionState: String {
    /// `ethernet` is a DoIP connection: module diagnostics without an OBD-II session.
    case disconnected, connecting, live, demo, failed, ethernet
    var isConnected: Bool { self == .live || self == .demo }
    /// True when control modules can be addressed.
    var reachesModules: Bool { isConnected || self == .ethernet }
    var isDemo: Bool { self == .demo }
    var displayName: String {
        switch self {
        case .disconnected: L10n.text("Disconnected")
        case .connecting: L10n.text("Connecting")
        case .live: L10n.text("Connected")
        case .demo: L10n.text("Demo drive")
        case .failed: L10n.text("Connection interrupted")
        case .ethernet: L10n.text("Connected · Ethernet")
        }
    }
}

enum ConnectionMethod: String, CaseIterable, Identifiable {
    case serial, wifi, bluetooth
    var id: String { rawValue }
    var title: String {
        switch self {
        case .serial: L10n.text("USB / serial")
        case .wifi: L10n.text("Wi-Fi")
        case .bluetooth: L10n.text("Bluetooth LE")
        }
    }
}

struct TelemetrySample: Identifiable, Codable {
    var id = UUID()
    var timestamp: Date
    var value: Double
}

struct VehicleProfile {
    var name = "Your vehicle"
    var subtitle = "Connect an OBD-II adapter to begin"
    var vin: String?
    var protocolName = "—"
    var adapterName = "—"
    var ecuAddresses: [String] = []
    var information: [VehicleInformationRecord] = []
    var isDemo = false
}

struct VehicleFault: Identifiable {
    var id: String
    var code: String
    var title: String
    var status: String
    var ecu: String
    var detail: String
}

struct ReadinessItem: Identifiable {
    var id: String
    var name: String
    var complete: Bool
    var ecu: String
}

struct DriveSession: Codable, Identifiable, Sendable {
    var id: UUID
    var startedAt: Date
    var endedAt: Date
    var vehicleName: String
    var isDemo: Bool
    var sampleCount: Int
    var peakRPM: Double
    var peakSpeed: Double
    var filename: String?
    var isReplay: Bool? = nil
    var duration: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }
}

@MainActor
final class Workbench: ObservableObject {
    @Published var selectedPage: AppPage = .overview {
        didSet {
            if hideAI, selectedPage == .assistant { selectedPage = .overview; return }
            guard selectedPage != oldValue, !restoringNavigation else { return }
            backPages = Array((backPages + [oldValue]).suffix(24))
            forwardPages.removeAll()
        }
    }
    @Published private(set) var backPages: [AppPage] = []
    @Published private(set) var forwardPages: [AppPage] = []
    private var restoringNavigation = false
    @Published var focusMode: Bool {
        didSet {
            telemetryPreferences.set(focusMode, forKey: "vector.focusMode")
            if focusMode != oldValue {
                benchConnectionHeld = false
                benchLastAttempt = nil
            }
        }
    }
    @Published var benchPage: BenchPage = .instruments
    @Published private(set) var benchConnectionHeld = false
    private var benchLastAttempt: Date?
    private var benchMetricPriorities: [TelemetryMetric] = []
    @Published var showQuickFind = false
    @Published var overviewSection: OverviewSection = .instruments
    @Published var selectedModule: String?
    @Published var librarySearchQuery = ""
    @Published var libraryRouteID = UUID()
    @Published var initialSessionID: UUID?
    @Published var sessionRouteID = UUID()
    @Published var initialFaultID: String?
    @Published var diagnosticRouteID = UUID()
    @Published var diagnosticCases: [DiagnosticCase] = []
    @Published var assistantSavedVisit: AssistantSavedVisitScope?
    @Published var selectedCaseID: UUID?
    @Published var caseCaptureInProgress = false
    @Published var caseStatusMessage: String?
    @Published var caseLibraryWarnings: [String] = []
    let caseArchive: DiagnosticCaseArchive
    var pendingCaseScanID: UUID?
    var caseAcquisition: CaseVisitAcquisition?
    var caseLibraryRevision = 0
    var caseConnectionID: UUID { generation }
    var caseRecordingID: UUID? { activeRecording?.id }

    func traverseNavigation(backward: Bool) {
        let target = backward ? backPages.popLast() : forwardPages.popLast()
        guard let target else { return }
        if backward { forwardPages.append(selectedPage) } else { backPages.append(selectedPage) }
        restoringNavigation = true
        selectedPage = target
        restoringNavigation = false
    }
    @Published var localeLanguage = L10n.language {
        didSet { L10n.language = localeLanguage }
    }
    @Published var hideVINByDefault = true {
        didSet { telemetryPreferences.set(hideVINByDefault, forKey: "vector.hideVINByDefault") }
    }
    /// The highest tier the user has enabled. Each action above read still needs its own confirmation.
    @Published var accessCeiling: AccessTier = .read {
        didSet {
            telemetryPreferences.set(accessCeiling.rawValue, forKey: "vector.accessTier")
            if accessCeiling < .clear { agentEmissionAccess = nil }
        }
    }
    @Published var selectedMetric: TelemetryMetric = .rpm
    @Published private(set) var trackedMetrics: [TelemetryMetric] = [.rpm, .speed, .coolant, .voltage]
    @Published private(set) var hiddenMetrics: Set<TelemetryMetric> = []
    @Published private(set) var pausedMetrics: Set<TelemetryMetric> = []
    @Published private(set) var signalHistory: [String: [TelemetrySample]] = [:]
    @Published private(set) var customSensors: [CustomSensorDefinition] = []
    @Published private(set) var customSensorReadings: [CustomSensorReading] = []
    @Published private(set) var customSensorHistory: [String: [TelemetrySample]] = [:]
    @Published var selectedProtocol: DiagnosticProtocol = .automatic
    @Published private(set) var readings: [TelemetryMetric: Double] = [:]
    @Published private(set) var history: [TelemetryMetric: [TelemetrySample]] = [:]
    @Published private(set) var vehicle = VehicleProfile()
    @Published private(set) var selectedCatalogVehicle: CatalogVehicle?
    @Published private(set) var selectedProfileOrigin: VehicleProfileOrigin?
    @Published private(set) var vinIdentification: VINIdentification?
    @Published private(set) var faults: [VehicleFault] = []
    @Published private(set) var readiness: [ReadinessItem] = []
    @Published private(set) var sessions: [DriveSession] = []
    @Published private(set) var unreadableRecordingCount = 0
    @Published private(set) var loadingSessions = true
    private var sessionsRevision = 0
    private var latestSessionRefresh = UUID()
    @Published private(set) var status: ConnectionState = .disconnected {
        didSet { if status != .live { agentEmissionAccess = nil } }
    }
    @Published var agentEmissionAccess: AgentEmissionAccess?
    @Published private(set) var isReplay = false
    let adapterJournal = AdapterJournal()
    let agentAccess: AgentAccessController
    @Published private var statusContent: LocalizedMessage = "Choose an adapter to connect."
    @Published private(set) var isRecording = false
    @Published private(set) var isScanning = false
    @Published private(set) var isPaused = false
    @Published var unitOverrides: [String: String] = [:] {
        didSet { telemetryPreferences.set(unitOverrides, forKey: "display.unitOverrides"); unitsRevision += 1 }
    }
    private(set) var unitsRevision = 0
    @Published var metricUnits = true {
        didSet {
            telemetryPreferences.set(metricUnits, forKey: "metricUnits")
            if metricUnits != oldValue { unitOverrides = [:] }
        }
    }
    @Published var muteNotifications = false {
        didSet { telemetryPreferences.set(muteNotifications, forKey: "display.muteNotifications") }
    }
    @Published var hideAI = false {
        didSet {
            telemetryPreferences.set(hideAI, forKey: "display.hideAI")
            if hideAI {
                installedFindingInProgress = nil
                AssistantController.shared.cancel()
                agentAccess.setEnabled(false)
                if selectedPage == .assistant { selectedPage = .overview }
                settingsTab = .general
            }
        }
    }
    @Published var showConnection = false
    @Published var showSettings = false
    @Published var settingsTab: SettingsTab = .general
    let traceSelection = TraceSelection()
    @Published private(set) var serialDevices: [SerialDevice] = []
    @Published var selectedSerialPath = ""
    @Published var selectedBluetoothID: UUID?
    @Published var tcpHost = "192.168.0.10"
    @Published var tcpPort = "35000"
    @Published var baudRate = 0
    @Published var connectionMethod: ConnectionMethod = .serial
    /// With USB: an ELM327 adapter or an SLCAN CAN interface. With Wi-Fi: an ELM327 adapter or the vehicle's Ethernet (DoIP).
    @Published var directInterface = false
    @Published var canBitrate: CANBitrate = .kbit500
    /// A USB CAN interface (gs_usb or PCAN) for the direct connection. Nil uses the selected serial port with SLCAN.
    @Published var canInterfaceID: String?
    @Published private(set) var canInterfaces: [CANInterfaceDevice] = []
    /// The CAN FD data-phase speed, or nil for a classic CAN bus.
    @Published var canFDDataBitrate: CANFDDataBitrate?
    lazy var workshopTools = WorkshopToolsController()
    /// Logical DoIP addresses to probe, as hexadecimal text separated by commas or spaces.
    @Published var doipAddresses = ""
    @Published private(set) var lastSuccessfulConnection: SavedAdapterConnection?
    @Published private var connectionContent: LocalizedMessage?
    var sampleRate: Double { isPaused ? 0 : acquisitionStatistics.rate() }
    @Published private(set) var connectionStartedAt: Date?
    @Published private(set) var supportedPIDs: Set<UInt8> = []
    @Published private(set) var ecuSupportedPIDs: [String: Set<UInt8>] = [:]
    @Published private(set) var milOn: Bool?
    @Published private(set) var reportedDTCCount: Int?
    @Published private(set) var diagnosticsChecked = false
    @Published private(set) var diagnosticsScannedAt: Date?
    @Published private(set) var diagnosticCoverage: [ECUDiagnosticCoverage] = []
    @Published private(set) var readinessCoverage: [ECUReadinessStatus] = []
    @Published private(set) var diagnosticServices: [String: Bool] = [:]
    @Published private(set) var rawReadings: [MetricReading] = []
    private(set) var justUpdatedReadings: [MetricReading] = []
    @Published private(set) var metricLastUpdated: [TelemetryMetric: Date] = [:]
    private(set) var acquisitionBreaks: [Date] = []
    private var signalBreaks: [TelemetryMetric: [Date]] = [:]

    func traceBreaks(for metric: TelemetryMetric) -> [Date] {
        let local = signalBreaks[metric] ?? []
        return local.isEmpty ? acquisitionBreaks : (acquisitionBreaks + local).sorted()
    }

    /// Keep a paused display at the moment acquisition stopped. Age labels still use wall-clock time.
    func chartEnd(at time: Date, for metric: TelemetryMetric? = nil) -> Date {
        let sessionEnd = isPaused ? acquisitionBreaks.last ?? time : time
        guard let metric, pausedMetrics.contains(metric), let signalEnd = signalBreaks[metric]?.last else {
            return min(time, sessionEnd)
        }
        return min(time, sessionEnd, signalEnd)
    }

    private func appendingBreak(to previous: [Date], now: Date = Date()) -> [Date] {
        // The extra margin preserves the gap at the left edge of a five-minute plot.
        let cutoff = now.addingTimeInterval(-310)
        return Array(previous.lazy.filter { $0 >= cutoff }.suffix(511)) + [now]
    }
    @Published private(set) var freezeFrame: FreezeFrameResult?
    @Published private(set) var freezeFrameLoading = false
    @Published private var freezeFrameContent: LocalizedMessage?
    @Published var showFreezeFrame = false
    @Published private(set) var monitorDiscovery: MonitorTestDiscovery? {
        didSet { monitorDiscoveryReadAt = monitorDiscovery == nil ? nil : Date() }
    }
    @Published private(set) var monitorResults: [OnboardMonitorResult] = [] {
        didSet { monitorResultsReadAt = monitorResults.isEmpty ? nil : Date() }
    }
    private(set) var monitorDiscoveryReadAt: Date?
    private(set) var monitorResultsReadAt: Date?
    @Published private(set) var monitorLoading = false
    @Published private var monitorContent: LocalizedMessage?
    @Published var showMonitorTests = false
    @Published var selectedMonitorID: UInt8?
    @Published private(set) var moduleScan: ModuleScanResult?
    /// A scan kept as the picture before work on the vehicle, for the pre/post report.
    @Published var baselineModuleScan: ModuleScanResult?
    @Published private(set) var moduleScanProgress: ModuleScanProgress?
    @Published private(set) var moduleScanLoading = false
    @Published private var moduleScanContent: LocalizedMessage?
    @Published var showModuleScan = false
    @Published var allowUnverifiedDefinitions = false {
        didSet { telemetryPreferences.set(allowUnverifiedDefinitions, forKey: "vector.allowUnverifiedDefinitions") }
    }
    /// Separate opt-in gate for AI-drafted actuators, routines, codings and security access (defaults off).
    @Published var allowAIWriteDrafts = false {
        didSet { telemetryPreferences.set(allowAIWriteDrafts, forKey: "vector.allowAIWriteDrafts") }
    }
    /// Opt-in gate (properly disclaimed, defaults off) for unsourced write drafts and experimental write-capability probes.
    @Published var allowExperimentalWriteDiscovery = false {
        didSet { telemetryPreferences.set(allowExperimentalWriteDiscovery, forKey: "vector.allowExperimentalWriteDiscovery") }
    }
    let profileBuilder: ProfileBuilderController
    private var profileBuilderCancellable: AnyCancellable?
    @Published private(set) var packLibrary = BrandPackLibrary(packs: [])
    @Published private(set) var packProblems: [String] = []
    /// The user's choices where they differ from a pack's default.
    @Published private(set) var packOverrides: [String: Bool] = [:]
    @Published var moduleWorkspace: ModuleWorkspace?
    /// A module action above the read tier that waits for confirmation.
    @Published var pendingModuleAction: ModuleOperation?
    @Published private(set) var moduleBusy = false
    @Published private(set) var moduleProgress: Int?
    /// A clear the user has asked for and not yet confirmed.
    @Published var pendingClearRequest: FaultClearRequest?
    @Published private(set) var clearInProgress = false
    @Published private(set) var moduleClearResults: [UInt16: FaultClearResult] = [:]
    @Published private(set) var auditRecords: [WriteAuditRecord] = []
    @Published private(set) var rawSignalResult: RawSignalResult?
    @Published private(set) var rawSignalLoading = false
    @Published private var rawSignalContent: LocalizedMessage?
    @Published private(set) var lastUpdated: Date?
    @Published private var notificationContent: LocalizedMessage?
    @Published var reviewSession: DriveSession?
    @Published private(set) var unsavedSessionCount = 0

    func presentDiagnosticError(_ error: any Error) { notificationContent = .failure(error) }

    var statusMessage: String { statusContent.text }
    var connectionError: String? { connectionContent?.text }
    var freezeFrameError: String? { freezeFrameContent?.text }
    var monitorError: String? { monitorContent?.text }
    var moduleScanError: String? { moduleScanContent?.text }
    var rawSignalError: String? { rawSignalContent?.text }
    var notification: String? {
        get { muteNotifications ? nil : notificationContent?.text }
        set { notificationContent = newValue.map(LocalizedMessage.key) }
    }

    struct ConsoleEntry: Identifiable {
        let id = UUID()
        let date = Date()
        let command: String
        let response: String
    }
    @Published private(set) var consoleEntries: [ConsoleEntry] = []
    @Published private(set) var consoleBusy = false
    let agentDiagnosticQueue = AgentDiagnosticQueue()
    private var pendingConsoleRead: String?
    func requestConsoleRead(_ input: String) {
        guard status == .live, !consoleBusy, let command = ELM327Session.consoleRead(input) else { return }
        consoleBusy = true
        pendingConsoleRead = command
    }
    private var connectionTask: Task<Void, Never>?
    private var transport: (any ELMTransport)?
    private var generation = UUID()
    private var demoStart = Date()
    private var activeRecording: DriveSession?
    private var recordedFrames: [RecordedFrame] = []
    private let maximumRecordingFrames = 36_000
    private var persistedRecordingCount = 0
    private var recordingSaveTask: Task<Void, Never>?
    private var recordingSaveQueue: [UUID: RecordingSaveRequest] = [:]
    private var recordingSaveOrder: [UUID] = []
    private var failedRecordingSaves: [UUID: RecordingSaveRequest] = [:]
    private var pendingDiagnostics = false
    private var pendingFreezeFrame = false
    private var pendingRawPID: UInt8?
    private var pendingMonitorDiscovery = false
    private var pendingMonitorID: UInt8?
    private var pendingModuleScan = false
    private var confirmedClear: FaultClearRequest?
    private var queuedModuleOperation: ModuleOperation?
    /// Profile-builder work waiting for the adapter. Each entry is run with the module link, or
    /// failed with the reason the link could not be opened, exactly once.
    private struct QueuedLinkWork {
        let run: @Sendable (any DiagnosticLink) async -> Void
        let fail: @Sendable (any Error) -> Void
    }
    private var queuedProfileWork: [QueuedLinkWork] = []
    private var moduleStopRequested = false
    private var doipLink: DoIPLink?
    private var demoLink: SimulatedModuleLink?
    private let codingStore: CodingBackupStore
    let accessAuthorization = AccessAuthorization()
    private let auditLog: WriteAuditLog
    private let definitionsDirectory: URL?
    private var moduleScanStopRequested = false
    private var readingTimestamps: [String: Date] = [:]
    private let acquisitionStatistics = AcquisitionStatistics()
    private var graphMetricPriorities: [TelemetryMetric] = []
    private var resolvedVIN: String?
#if DEBUG
    private var demoDynamics = DemoVehicleDynamics(profile: nil)
#endif

    private var customReadingTimestamps: [String: Date] = [:]
    private var justUpdatedCustomReadings: [CustomSensorReading] = []
    var justUpdatedCustomSensorReadings: [CustomSensorReading] { justUpdatedCustomReadings }

    private let recordingArchive: RecordingArchive
    var recordingsDirectory: URL { recordingArchive.directory }
    private let telemetryPreferences: UserDefaults

    init(startInDemo: Bool? = nil, recordingArchive: RecordingArchive = .shared, telemetryPreferences: UserDefaults = .standard, caseArchive: DiagnosticCaseArchive = .shared, auditLog: WriteAuditLog = .shared, codingStore: CodingBackupStore = .shared, definitionsDirectory: URL? = BrandPackLibrary.userDirectory, profileStore: VehicleProfileStore = .shared, agentAccess: AgentAccessController = AgentAccessController()) {
        self.agentAccess = agentAccess
        self.caseArchive = caseArchive
        self.recordingArchive = recordingArchive
        self.auditLog = auditLog
        self.codingStore = codingStore
        self.definitionsDirectory = definitionsDirectory
        self.profileBuilder = ProfileBuilderController(profileStore: profileStore)
        L10n.synchronizeNativeLanguage()
        self.telemetryPreferences = telemetryPreferences
        focusMode = telemetryPreferences.bool(forKey: "vector.focusMode")
        lastSuccessfulConnection = AdapterConnectionPreferences.load(from: telemetryPreferences)
        hideVINByDefault = telemetryPreferences.object(forKey: "vector.hideVINByDefault") as? Bool ?? true
        // A stored tier above what this version can grant falls back to read-only.
        let storedTier = AccessTier(rawValue: telemetryPreferences.integer(forKey: "vector.accessTier")) ?? .read
        accessCeiling = storedTier <= AccessTier.highestGrantable ? storedTier : .read
        allowUnverifiedDefinitions = telemetryPreferences.bool(forKey: "vector.allowUnverifiedDefinitions")
        allowAIWriteDrafts = telemetryPreferences.bool(forKey: "vector.allowAIWriteDrafts")
        allowExperimentalWriteDiscovery = telemetryPreferences.bool(forKey: "vector.allowExperimentalWriteDiscovery")
        packOverrides = telemetryPreferences.dictionary(forKey: "vector.definitionPacks") as? [String: Bool] ?? [:]
        reloadDefinitions()
        refreshAuditRecords()
        profileBuilderCancellable = profileBuilder.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        agentAccess.setProvider { [weak self] includeVIN in
            guard let self else { return "{}" }
            // Local agents also receive the complete definition briefing, which is too large for chat.
            return ModuleDiagnosticsContext.agentJSON(from: try AssistantContextBuilder.capture(self, includeVIN: includeVIN).json, store: self)
        }
        agentAccess.onRevoke = { [weak self] in
            self?.agentEmissionAccess = nil
            self?.agentDiagnosticQueue.cancel()
        }
        agentAccess.setInboxHandler { [weak self] request, includeVIN in
            guard let self else {
                return AgentInboxResponse(id: request.id, ok: false, payload: .null, error: "OBDVektor workbench unavailable.")
            }
            let argsObj: [String: Any]
            if let data = try? JSONEncoder().encode(request.arguments),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                argsObj = parsed
            } else {
                argsObj = [:]
            }
            if let reply = await self.diagnosticInbox(request, arguments: argsObj) { return reply }
            let (json, isError) = await ProfileToolExecutor.execute(
                tool: request.tool,
                arguments: argsObj,
                workbench: self,
                includeVIN: includeVIN,
                source: "mcp"
            )
            if isError {
                let errMsg = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["error"] as? String ?? json
                return AgentInboxResponse(id: request.id, ok: false, payload: .null, error: errMsg)
            }
            let payload = (try? JSONDecoder().decode(AgentJSON.self, from: Data(json.utf8))) ?? .string(json)
            return AgentInboxResponse(id: request.id, ok: true, payload: payload)
        }
        autosaveFaults = telemetryPreferences.bool(forKey: "diagnostics.autosave")
        reconnectAtLaunch = telemetryPreferences.bool(forKey: "connection.reconnectAtLaunch")
        metricUnits = telemetryPreferences.object(forKey: "metricUnits") as? Bool ?? true
        unitOverrides = telemetryPreferences.dictionary(forKey: "display.unitOverrides") as? [String: String] ?? [:]
        muteNotifications = telemetryPreferences.bool(forKey: "display.muteNotifications")
        hideAI = telemetryPreferences.bool(forKey: "display.hideAI")
        if hideAI { agentAccess.setEnabled(false) }
        if let data = telemetryPreferences.data(forKey: "diagnostics.explanations.v1"), data.count <= 4_000_000,
           let saved = try? JSONDecoder().decode([String: SavedFindingExplanation].self, from: data), saved.count <= 128 { savedExplanations = saved }
        loadTelemetryPreferences()
        refreshDevices()
        Task { [weak self] in await self?.refreshSessions() }
        showConnection = startInDemo == nil && !focusMode
        if startInDemo == nil, reconnectAtLaunch, lastSuccessfulConnection != nil { reconnectLastAdapter() }
#if DEBUG
        if startInDemo == true { startDemo() }
#endif
    }

    var availableSensorDefinitions: [CustomSensorDefinition] {
        customSensors + CompanionSignals.advertised(by: supportedPIDs)
    }

    var supportedMetrics: [TelemetryMetric] {
        TelemetryMetric.allCases.filter { supportedPIDs.contains($0.pid) }
    }
    var connectionLabel: String { status.displayName }
    var recordingElapsed: String {
        guard let session = activeRecording else { return "00:00" }
        let seconds = max(0, Int(Date().timeIntervalSince(session.startedAt)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    var completedMonitorCount: Int { readiness.filter(\.complete).count }

    func displayUnit(_ original: String) -> String {
        guard let group = DisplayQuantity.forUnit(original) else { return original }
        if let configured = unitOverrides[group.rawValue], group.options.contains(configured) { return configured }
        if metricUnits { return original }
        switch group {
        case .speed: return "mph"
        case .distance: return "mi"
        case .temperature: return "°F"
        case .pressure: return "psi"
        case .torque: return "ft·lb"
        case .flow: return "gal/h"
        }
    }
    func unit(_ metric: TelemetryMetric) -> String {
        DisplayQuantity.forUnit(metric.definition.unit) == nil ? metric.unit : displayUnit(metric.definition.unit)
    }
    func displayNumber(_ value: Double, for metric: TelemetryMetric) -> Double {
        DisplayQuantity.convert(value, from: metric.definition.unit, to: displayUnit(metric.definition.unit))
    }
    private var clearedDisplayAt = Date.distantPast
    func clearLiveDisplay() {
        clearedDisplayAt = Date()
        readings.removeAll()
        rawReadings.removeAll()
        customSensorReadings.removeAll()
        history.removeAll()
        signalHistory.removeAll()
        customSensorHistory.removeAll()
        metricLastUpdated.removeAll()
    }
    func displayValue(_ metric: TelemetryMetric) -> String {
        guard let value = readings[metric] else { return "—" }
        return L10n.number(displayNumber(value, for: metric), decimals: metric.decimals)
    }

    func useCatalogProfile(_ profile: CatalogVehicle) {
#if DEBUG
        if status == .demo { selectDemoVehicle(profile); return }
#endif
        selectedCatalogVehicle = profile
        selectedProfileOrigin = .manual
        vehicle.name = profile.model
        vehicle.subtitle = "\(profile.make) · \(profile.yearLabel) · \(profile.engine) · \(profile.fuel)"
    }
#if DEBUG
    func selectDemoVehicle(_ profile: CatalogVehicle) {
        selectedCatalogVehicle = profile
        selectedProfileOrigin = .demo
        startDemo()
    }

#endif
    var visibleMetrics: [TelemetryMetric] { supportedMetrics.filter { !hiddenMetrics.contains($0) } }
    private var acquisitionPriorities: [TelemetryMetric] {
        var seen = Set<TelemetryMetric>()
        let display = focusMode ? benchMetricPriorities : graphMetricPriorities
        return (caseAcquisitionPriorities + [selectedMetric] + display + trackedMetrics).filter {
            !pausedMetrics.contains($0) && !hiddenMetrics.contains($0) && seen.insert($0).inserted
        }
    }
    func setGraphPriorities(_ metrics: [TelemetryMetric]) { graphMetricPriorities = Array(metrics.prefix(4)) }
    func toggleTrack(_ metric: TelemetryMetric) {
        if trackedMetrics.contains(metric) { trackedMetrics.removeAll { $0 == metric } }
        else if trackedMetrics.count < 8 { trackedMetrics.append(metric) }
        saveTelemetryPreferences()
    }
    func toggleHidden(_ metric: TelemetryMetric) {
        if !hiddenMetrics.insert(metric).inserted { hiddenMetrics.remove(metric) }
        saveTelemetryPreferences()
    }
    func toggleSignalPause(_ metric: TelemetryMetric) {
        if !pausedMetrics.insert(metric).inserted { pausedMetrics.remove(metric) }
        else if status.isConnected { signalBreaks[metric] = appendingBreak(to: signalBreaks[metric] ?? []) }
        saveTelemetryPreferences()
    }
    func addCustomSensor(_ definition: CustomSensorDefinition) throws {
        try definition.validate(supportedPIDs: supportedPIDs)
        guard customSensors.count < 64 || customSensors.contains(where: { $0.id == definition.id }) else { throw CustomSensorError.invalidExtraction }
        customSensors.removeAll { $0.id == definition.id }
        customSensors.append(definition)
        saveTelemetryPreferences()
    }
    func removeCustomSensor(_ definition: CustomSensorDefinition) {
        customSensors.removeAll { $0.id == definition.id }
        customSensorReadings.removeAll { $0.definition.id == definition.id }
        customSensorHistory = customSensorHistory.filter { !$0.key.hasPrefix(definition.id.uuidString) }
        saveTelemetryPreferences()
    }
    private func loadTelemetryPreferences() {
        let defaults = telemetryPreferences
        if let values = defaults.stringArray(forKey: "telemetry.tracked") { trackedMetrics = Array(values.compactMap(TelemetryMetric.init(rawValue:)).prefix(8)) }
        hiddenMetrics = Set((defaults.stringArray(forKey: "telemetry.hidden") ?? []).compactMap(TelemetryMetric.init(rawValue:)))
        pausedMetrics = Set((defaults.stringArray(forKey: "telemetry.paused") ?? []).compactMap(TelemetryMetric.init(rawValue:)))
        if let data = defaults.data(forKey: "telemetry.custom"), data.count < 100_000,
           let definitions = try? JSONDecoder().decode([CustomSensorDefinition].self, from: data), definitions.count <= 64 {
            var seen = Set<UUID>()
            customSensors = definitions.filter { seen.insert($0.id).inserted }
        }
    }
    private func saveTelemetryPreferences() {
        let defaults = telemetryPreferences
        defaults.set(trackedMetrics.map(\.rawValue), forKey: "telemetry.tracked")
        defaults.set(hiddenMetrics.map(\.rawValue).sorted(), forKey: "telemetry.hidden")
        defaults.set(pausedMetrics.map(\.rawValue).sorted(), forKey: "telemetry.paused")
        if let data = try? JSONEncoder().encode(customSensors) { defaults.set(data, forKey: "telemetry.custom") }
    }

    @Published var installedFindingInProgress: UUID?
    @Published private var savedExplanations: [String: SavedFindingExplanation] = [:]
    func explanationKey(_ fault: VehicleFault) -> String {
        let origin = isReplay ? "replay" : status.isDemo ? "demo" : "vehicle"
        let identity = vehicle.vin ?? selectedCatalogVehicle.map { "catalog." + $0.id } ?? generation.uuidString
        return FindingExplanationKey.make(identity: origin + "." + identity,
                                          fault: fault, language: localeLanguage)
    }
    func explanation(for fault: VehicleFault) -> SavedFindingExplanation? {
        hideAI ? nil : savedExplanations[explanationKey(fault)]
    }
    func saveExplanation(_ value: FindingExplanation, key: String, model: String) {
        guard !hideAI else { return }
        savedExplanations[key] = .init(explanation: value, model: model, date: Date())
        if savedExplanations.count > 128, let oldest = savedExplanations.min(by: { $0.value.date < $1.value.date })?.key {
            savedExplanations.removeValue(forKey: oldest)
        }
        if let data = try? JSONEncoder().encode(savedExplanations) { telemetryPreferences.set(data, forKey: "diagnostics.explanations.v1") }
    }
    func explainFinding(_ fault: VehicleFault) {
        guard !hideAI else { return }
        let assistant = AssistantController.shared
        guard !assistant.isSending else { return }
        guard assistant.hasKey, assistant.selectedModel != nil else { settingsTab = .providers; showSettings = true; return }
        assistantSavedVisit = nil
        assistant.synchronizeVehicle(self)
        assistant.draft = diagnosticFormat("finding.prompt", fault.code, fault.ecu, fault.status)
        selectedPage = .assistant
        assistant.send(self, language: localeLanguage == .german ? "de" : "en", finding: fault)
    }
    var canExportFaultRows: Bool {
        guard diagnosticsChecked else { return false }
        let memory = diagnosticCoverage.filter { $0.service != .readiness }
        return !faults.isEmpty || (!memory.isEmpty && memory.contains { $0.state == .success } && memory.allSatisfy { $0.state != .noResponse })
    }

    @Published var autosaveFaults = false {
        didSet { telemetryPreferences.set(autosaveFaults, forKey: "diagnostics.autosave") }
    }
    private func archiveFaultScan() {
        guard autosaveFaults, let date = diagnosticsScannedAt else { return }
        do {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("OBDVektor/Diagnostic Reports")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let name = "DTC-" + date.ISO8601Format().replacingOccurrences(of: ":", with: "-") + "-" + UUID().uuidString.prefix(8) + ".json"
            let report: [String: Any] = ["scannedAt": date.ISO8601Format(), "findings": DiagnosticExports.faultRows(self),
                "coverage": diagnosticCoverage.map { ["ecu": $0.ecu, "service": $0.service.rawValue, "state": $0.state.rawValue] }]
            try DiagnosticExports.json(report).write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch { notificationContent = .wrappedError("Export failed · %@", error) }
    }

    @Published var reconnectAtLaunch = false {
        didSet { telemetryPreferences.set(reconnectAtLaunch, forKey: "connection.reconnectAtLaunch") }
    }

    func openPortableWorkspace() {
        let embedded = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OBDVektor Portable.app")
        let development = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/OBDVektor Portable.app")
        let url = [embedded, development].first { FileManager.default.fileExists(atPath: $0.path) }
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.obdvektor.portable")
        guard let url else { notificationContent = .key("Portable diagnostics must be installed to open this workspace."); return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error { Task { @MainActor in NSApp.presentError(error) } }
        }
    }

    func openWorkshopDemo() {
        do {
            let document = try AdapterCaptureDocument.workshopDemo()
            connect(using: try ReplayELMTransport(document: document, mode: .looping), replay: true)
        } catch { connectionContent = .failure(error) }
    }

    func refreshDevices() {
        serialDevices = SerialDiscovery.devices()
        if selectedSerialPath.isEmpty {
            selectedSerialPath = serialDevices.first?.path ?? ""
        }
        canInterfaces = CANInterfaceDiscovery.devices().filter { $0.kind != .slcan }
        if !canInterfaces.contains(where: { $0.id == canInterfaceID }) { canInterfaceID = nil }
    }

    /// A raw CAN bus behind the adapter interface the session expects. VW modules from before UDS
    /// answer on TP 2.0, which shares the bus.
    private func connect(bus: any CANBus) {
        let bridge = CANELMBridge(bus: bus, bitrate: canBitrate, fd: canFDDataBitrate != nil, authorization: accessAuthorization)
        let legacy = TP20Link(bus: bus, authorization: accessAuthorization)
        Task { await bridge.attach(legacy, for: .tp20) }
        connect(using: bridge)
    }

#if DEBUG
    func startDemo() {
        let profile = selectedProfileOrigin == .demo ? selectedCatalogVehicle : DemoVehicleDynamics.defaultProfile
        endConnection()
        selectedCatalogVehicle = profile
        selectedProfileOrigin = .demo
        demoDynamics = DemoVehicleDynamics(profile: profile)
        status = .demo
        statusContent = .formatted("Simulated drive · %@", [profile.map { "\($0.make) \($0.model)" } ?? "Demo"])
        connectionStartedAt = Date()
        demoStart = Date()
        vehicle = VehicleProfile(name: profile?.model ?? "Demo vehicle",
            subtitle: profile.map { "\($0.make) · \($0.yearLabel) · \($0.engine) · \($0.fuel)" } ?? "Simulated drive",
            protocolName: "ISO 15765-4 CAN (11 bit, 500 kbaud)", adapterName: "OBDVektor simulator", ecuAddresses: ["7E8"], isDemo: true)
        supportedPIDs = Set(demoValues(at: 0).keys.map(\.pid))
        if !demoDynamics.electric { supportedPIDs.insert(1) }
        ecuSupportedPIDs = ["7E8": supportedPIDs]
        if !supportedMetrics.contains(selectedMetric), let first = supportedMetrics.first { selectedMetric = first }
        refreshDemoDiagnostics(at: Date())
        // Seed the simulated past locally so opening a demo publishes one history update.
        var seededHistory: [TelemetryMetric: [TelemetrySample]] = [:]
        for index in 0..<599 {
            let elapsed = Double(index - 600) * 0.5
            let timestamp = demoStart.addingTimeInterval(elapsed)
            for (metric, value) in demoValues(at: elapsed) {
                seededHistory[metric, default: []].append(TelemetrySample(timestamp: timestamp, value: value))
            }
        }
        history = seededHistory
        signalHistory = Dictionary(uniqueKeysWithValues: seededHistory.map { ("7E8:\($0.key.pid)", $0.value) })
        append(demoValues(at: -0.5), at: demoStart.addingTimeInterval(-0.5), record: false)
        demoLink = DemoModules.link(authorization: accessAuthorization)
        let demoScan = DemoModuleScan.result()
        let token = generation
        Task { [weak self] in
            guard let self, self.generation == token else { return }
            await self.evaluateProfileFingerprint(from: demoScan)
        }
        connectionTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.generation == token else { return }
                if !self.isPaused {
                    let elapsed = Date().timeIntervalSince(self.demoStart)
                    var values = self.demoValues(at: elapsed)
                    if let overrideRPM = self.profileBuilder.demoStimulusOverride.holdRPM {
                        values[.rpm] = overrideRPM
                    }
                    self.append(values, at: Date())
                    await self.syncDemoModuleRecords(values: values, elapsed: elapsed)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

#endif
    func connect() {
        guard status != .connecting else { return }
        connectionContent = nil
        do {
            if connectionMethod == .serial, directInterface, let device = canInterfaces.first(where: { $0.id == canInterfaceID }) {
                connect(bus: try CANInterfaceDiscovery.makeBus(device, bitrate: canBitrate, fdDataBitrate: canFDDataBitrate))
                return
            }
            let target = try connectionSelection()
            let selectedTransport: any ELMTransport
            switch target.endpoint {
            case .serial(let path, _) where directInterface:
                // An SLCAN interface carries raw CAN. The bridge gives it the adapter interface the session expects.
                connect(bus: SLCANBus(
                    stream: POSIXByteStream(endpoint: .serial(path: path, baudRate: 115200)), bitrate: canBitrate,
                    fdDataBitrate: canFDDataBitrate))
                return
            case .wifi(let host, _) where directInterface:
                connectEthernet(host: host)
                return
            case .serial(let path, let baud):
                if baud == 0 {
                    selectedTransport = AutomaticSerialELMTransport(path: path, authorization: accessAuthorization)
                } else {
                    selectedTransport = SerialELMTransport(path: path, baudRate: baud, authorization: accessAuthorization)
                }
            case .wifi(let host, let port):
                selectedTransport = TCPELMTransport(host: host, port: port, authorization: accessAuthorization)
            case .bluetooth(let id):
                selectedTransport = BluetoothLETransport(adapterID: id, authorization: accessAuthorization)
            }
            connect(using: selectedTransport, rememberedTarget: target)
        } catch { connectionContent = .failure(error) }
    }

    func connectionSelection() throws -> SavedAdapterConnection {
        let endpoint: SavedAdapterConnection.Endpoint
        switch connectionMethod {
        case .serial: endpoint = .serial(path: selectedSerialPath, baud: baudRate)
        case .wifi:
            guard let port = UInt16(tcpPort.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
                throw ConnectionSetupError.port
            }
            endpoint = .wifi(host: tcpHost.trimmingCharacters(in: .whitespacesAndNewlines), port: port)
        case .bluetooth:
            guard let id = selectedBluetoothID else { throw ConnectionSetupError.bluetoothSelection }
            endpoint = .bluetooth(id: id)
        }
        return try SavedAdapterConnection(endpoint: endpoint, protocolSelection: selectedProtocol)
    }

    func setBenchPriorities(_ metrics: [TelemetryMetric]) { benchMetricPriorities = Array(metrics.prefix(4)) }

    func reconnectForBench(at now: Date) {
        guard focusMode, !benchConnectionHeld, !showConnection, status == .disconnected || status == .failed,
              benchLastAttempt.map({ now.timeIntervalSince($0) >= 25 }) ?? true else { return }
        if let target = lastSuccessfulConnection {
            if case .serial(let path, _) = target.endpoint, !SerialDiscovery.devices().contains(where: { $0.path == path }) { return }
            benchLastAttempt = now
            reconnectLastAdapter()
        } else if let port = BenchAdapterDiscovery.unambiguousPort(in: SerialDiscovery.devices()) {
            benchLastAttempt = now
            connectionMethod = .serial
            directInterface = false
            selectedSerialPath = port.path
            baudRate = 0
            selectedProtocol = .automatic
            connect()
        }
    }

    func reconnectLastAdapter() {
        guard status != .connecting, let target = lastSuccessfulConnection else { return }
        do {
            try target.validate()
            if case .serial(let path, _) = target.endpoint {
                serialDevices = SerialDiscovery.devices()
                guard serialDevices.contains(where: { $0.path == path }) || FileManager.default.fileExists(atPath: path) else { throw ConnectionSetupError.serialMissing }
            }
            // Saved endpoints are captured after ELM initialization, including serial and Wi-Fi.
            directInterface = false
            connectionMethod = target.method
            selectedProtocol = target.protocolSelection
            switch target.endpoint {
            case .serial(let path, let baud):
                selectedSerialPath = path
                baudRate = baud
            case .wifi(let host, let port):
                tcpHost = host
                tcpPort = String(port)
            case .bluetooth(let id):
                selectedBluetoothID = id
            }
            connect()
        } catch { connectionContent = .failure(error) }
    }

    func forgetLastAdapter() {
        AdapterConnectionPreferences.forget(from: telemetryPreferences)
        lastSuccessfulConnection = nil
    }

    func clearConnectionError() { connectionContent = nil }

    func connect(using transportArgument: any ELMTransport, replay: Bool = false, rememberedTarget: SavedAdapterConnection? = nil) {
        let orderedReplay = replay ? transportArgument as? ReplayELMTransport : nil
        let progressiveStartup = !replay || orderedReplay?.mode == .ordered
        let selectedTransport: any ELMTransport = replay ? transportArgument : JournaledELMTransport(base: transportArgument, journal: adapterJournal)
        let previousTransport = transport
        endConnection()
        isReplay = replay
        transport = selectedTransport
        status = .connecting
        statusContent = "Opening adapter and discovering vehicle capabilities…"
        vehicle = VehicleProfile()
        let session = ELM327Session(transport: selectedTransport, protocolSelection: rememberedTarget?.protocolSelection ?? selectedProtocol)
        let token = generation
        connectionTask = Task { [weak self] in
            do {
                await previousTransport?.close()
                try Task.checkCancellation()
                if orderedReplay?.mode == .ordered, orderedReplay?.includesInitialization == false {
                    throw AdapterReplayError.missingInitialization
                }
                let initial: VehicleSnapshot
                if !progressiveStartup {
                    initial = try await session.initialize()
                } else {
                    initial = try await session.initializeConnection()
                }
                let advertisedByECU = await session.ecuSupportedPIDs
                guard let self, token == self.generation, !Task.isCancelled else {
                    await selectedTransport.close()
                    return
                }
                self.ecuSupportedPIDs = advertisedByECU
                self.apply(initial)
                self.connectionStartedAt = Date()
                self.status = .live
                if !replay, let rememberedTarget, (try? rememberedTarget.validate()) != nil {
                    AdapterConnectionPreferences.save(rememberedTarget, to: self.telemetryPreferences)
                    self.lastSuccessfulConnection = rememberedTarget
                    self.benchConnectionHeld = false
                }
                self.statusContent = self.supportedMetrics.isEmpty ? "Connected · capability discovery complete" : "Connected · waiting for advertised signals"
                self.showConnection = false
                var startupInformationPending = progressiveStartup
                var startupDiagnosticsNeeded = progressiveStartup
                while !Task.isCancelled, token == self.generation {
                    if let job = self.agentDiagnosticQueue.take() {
                        let response = await self.performDiagnosticJob(job, session: session)
                        self.agentDiagnosticQueue.finish(response)
                        guard token == self.generation, !Task.isCancelled else { break }
                    }
                    if let command = self.pendingConsoleRead {
                        self.pendingConsoleRead = nil
                        let output: String
                        do { output = try await session.readConsole(command) } catch { output = error.localizedDescription }
                        guard token == self.generation, !Task.isCancelled else { break }
                        self.consoleEntries.append(.init(command: command, response: String(output.prefix(4096))))
                        if self.consoleEntries.count > 40 { self.consoleEntries.removeFirst() }
                        self.consoleBusy = false
                    }
                    if self.pendingMonitorDiscovery {
                        self.pendingMonitorDiscovery = false
                        do {
                            let discovery = try await session.discoverMonitorTests()
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.monitorDiscovery = discovery
                            self.selectedMonitorID = discovery.monitorIDs.first
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.monitorContent = .failure(error)
                        }
                        self.monitorLoading = false
                    }
                    if let mid = self.pendingMonitorID {
                        self.pendingMonitorID = nil
                        do {
                            let results = try await session.readMonitorTests(mid: mid)
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.monitorResults = results
                            self.monitorContent = results.isEmpty ? .key("The selected monitor returned no readable test records.") : nil
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.monitorContent = .failure(error)
                        }
                        self.monitorLoading = false
                    }
                    if self.pendingModuleScan {
                        self.pendingModuleScan = false
                        do {
                            let result = try await session.scanModules { [weak self] progress in
                                await MainActor.run {
                                    guard let self, token == self.generation else { return false }
                                    self.moduleScanProgress = progress
                                    return !self.moduleScanStopRequested
                                }
                            }
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.moduleScan = result
                            self.moduleClearResults = [:]
                            // The scan is over once its result is published. The fingerprint check
                            // that follows must not leave it looking like it is still running.
                            self.moduleScanLoading = false
                            self.moduleScanProgress = nil
                            await self.evaluateProfileFingerprint(from: result)
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.moduleScanContent = .failure(error)
                        }
                        self.moduleScanLoading = false
                        self.moduleScanProgress = nil
                        // Live traces show the pause instead of interpolating across it.
                        self.acquisitionBreaks = self.appendingBreak(to: self.acquisitionBreaks)
                    }
                    if let request = self.confirmedClear {
                        self.confirmedClear = nil
                        let report = await self.performFaultClear(request) {
                            switch request {
                            case .emission: return try await session.clearEmissionFaults()
                            case .module(let requestID, let responseID, _):
                                return [try await session.clearModuleFaults(requestID: requestID, responseID: responseID)]
                            }
                        }
                        guard token == self.generation, !Task.isCancelled else { break }
                        self.finishFaultClear(request, report: report)
                    }
                    if let operation = self.queuedModuleOperation {
                        self.queuedModuleOperation = nil
                        do {
                            try await session.withModuleLink { link in await self.performModuleOperation(operation, link: link) }
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.finishModuleOperation(failure: error)
                        }
                        self.acquisitionBreaks = self.appendingBreak(to: self.acquisitionBreaks)
                    }
                    if !self.queuedProfileWork.isEmpty {
                        let work = self.queuedProfileWork.removeFirst()
                        let started = LinkWorkStarted()
                        do {
                            try await session.withModuleLink { link in
                                await started.mark()
                                await work.run(link)
                            }
                        } catch {
                            // The link never opened (for example the car is not on 11-bit CAN), so the
                            // waiting caller is told why instead of being left waiting.
                            if await !started.value { work.fail(error) }
                        }
                        self.acquisitionBreaks = self.appendingBreak(to: self.acquisitionBreaks)
                    }
                    if let pid = self.pendingRawPID {
                        self.pendingRawPID = nil
                        do {
                            let result = try await session.readRawSignal(pid: pid)
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.rawSignalResult = result
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.rawSignalContent = .failure(error)
                        }
                        self.rawSignalLoading = false
                    }
                    if self.pendingFreezeFrame {
                        self.pendingFreezeFrame = false
                        do {
                            let result = try await session.readFreezeFrame()
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.freezeFrame = result
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.freezeFrameContent = .failure(error)
                        }
                        self.freezeFrameLoading = false
                    }
                    if let requestID = self.pendingCaseScanID {
                        self.pendingCaseScanID = nil
                        var diagnosticRequestStarted = false
                        do {
                            let identity = try await session.refreshVehicleVIN(force: true)
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.apply(identity)
                            diagnosticRequestStarted = true
                            let snapshot = try await session.refreshDiagnostics()
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.pendingDiagnostics = false
                            startupDiagnosticsNeeded = false
                            self.apply(snapshot)
                            self.caseScanReceived(requestID, snapshot: snapshot)
                            do {
                                let freezeFrame = try await session.readFreezeFrame()
                                guard token == self.generation, !Task.isCancelled else { break }
                                self.caseFreezeReceived(requestID, result: freezeFrame)
                            } catch {
                                guard token == self.generation, !Task.isCancelled else { break }
                                self.caseFreezeFailed(requestID, error: error)
                                if error is CancellationError { throw error }
                            }
                        } catch {
                            guard token == self.generation, !Task.isCancelled else { break }
                            if diagnosticRequestStarted {
                                let partial = await session.currentSnapshot()
                                guard token == self.generation, !Task.isCancelled else { break }
                                self.apply(partial)
                                self.casePartialScanReceived(requestID, snapshot: partial, error: error)
                            } else {
                                self.abortUnverifiedCaseVisit(requestID, error: error)
                            }
                            throw error
                        }
                    }
                    if self.pendingDiagnostics {
                        self.pendingDiagnostics = false
                        self.isScanning = true
                        do {
                            let snapshot = try await session.refreshDiagnostics()
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.apply(snapshot)
                            startupDiagnosticsNeeded = false
                            self.isScanning = false
                        } catch {
                            self.isScanning = false
                            throw error
                        }
                    }
                    if !self.isPaused {
                        try await session.configureAcquisition(
                            priorityPIDs: self.acquisitionPriorities.map(\.pid),
                            pausedPIDs: Set(self.pausedMetrics.map(\.pid)), customSensors: self.customSensors)
                        _ = try await session.poll { [weak self] snapshot, customReadings in
                            await MainActor.run {
                                guard let self, token == self.generation, !Task.isCancelled else { return }
                                self.apply(snapshot, customReadings: customReadings)
                            }
                        }
                        guard token == self.generation, !Task.isCancelled else { break }
                    } else {
                        try await session.checkConnection()
                    }
                    if startupInformationPending {
                        if let snapshot = try await session.refreshNextVehicleInformation() {
                            let customReadings = await session.customReadings
                            guard token == self.generation, !Task.isCancelled else { break }
                            self.apply(snapshot, customReadings: customReadings)
                        } else {
                            startupInformationPending = false
                            if startupDiagnosticsNeeded { self.pendingDiagnostics = true }
                        }
                    }
                    try await Task.sleep(for: .milliseconds(150))
                }
            } catch DiagnosticError.vehicleUnavailable where !replay {
                guard let self, token == self.generation, !Task.isCancelled else { await selectedTransport.close(); return }
                self.finishRecording()
                self.failActiveCaseCapture(DiagnosticError.vehicleUnavailable)
                self.clearVehicleData()
                self.status = .connecting
                self.statusContent = "Waiting for the vehicle to wake up"
                do {
                    while token == self.generation {
                        try await Task.sleep(for: .seconds(3))
                        do { try await session.checkConnection() }
                        catch DiagnosticError.vehicleUnavailable { continue }
                        guard token == self.generation, !Task.isCancelled else { break }
                        // A new ignition cycle needs fresh identity, capabilities and operator grants.
                        await selectedTransport.close()
                        guard token == self.generation, !Task.isCancelled else { return }
                        self.transport = nil
                        self.connect(using: transportArgument, rememberedTarget: rememberedTarget)
                        return
                    }
                } catch {
                    if token == self.generation, !Task.isCancelled {
                        self.status = .failed
                        self.statusContent = .failure(error)
                    }
                }
            } catch let error as AdapterReplayError {
                guard let self, token == self.generation, !Task.isCancelled else {
                    await selectedTransport.close()
                    return
                }
                self.finishRecording()
                self.status = error == .completed ? .disconnected : .failed
                self.statusContent = .failure(error)
                self.failActiveCaseCapture(error)
                self.isScanning = false
                self.freezeFrameLoading = false
                self.rawSignalLoading = false
                self.monitorLoading = false
                self.moduleScanLoading = false
                self.moduleScanProgress = nil
                self.clearInProgress = false
                self.moduleBusy = false
            } catch {
                guard let self, token == self.generation, !Task.isCancelled else {
                    await selectedTransport.close()
                    return
                }
                self.finishRecording()
                self.status = .failed
                self.statusContent = .failure(error)
                self.failActiveCaseCapture(error)
                self.clearVehicleData()
                self.isScanning = false
                self.freezeFrameLoading = false
                self.rawSignalLoading = false
            }
            await selectedTransport.close()
        }
    }

    func disconnect() {
        if focusMode { benchConnectionHeld = true }
        endConnection()
        status = .disconnected
        statusContent = "Adapter disconnected"
        vehicle = VehicleProfile()
    }

    func togglePause() {
        guard status.isConnected else { return }
        isPaused.toggle()
        if isPaused { acquisitionBreaks = appendingBreak(to: acquisitionBreaks) }
        acquisitionStatistics.resetWindow()
    }

    func scanDiagnostics() {
        guard status.isConnected, !isScanning else { return }
#if DEBUG
        if status == .demo {
            isScanning = true
            let token = generation
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.status == .demo, self.generation == token else { return }
                self.refreshDemoDiagnostics(at: Date())
                self.isScanning = false
                self.notificationContent = "Demo scan complete"
            }
            return
        }
#endif
        pendingDiagnostics = true
        isScanning = true
    }

    func openMonitorTests() {
        showMonitorTests = true
        monitorContent = nil
        monitorResults = []
        guard status.isConnected else {
            monitorContent = "Connect a vehicle to read onboard monitor tests."
            return
        }
#if DEBUG
        if status == .demo {
            monitorDiscovery = DemoMonitorTests.discovery(for: demoDynamics)
            selectedMonitorID = monitorDiscovery?.monitorIDs.first
            return
        }
#endif
        guard !monitorLoading else { return }
        monitorLoading = true
        pendingMonitorDiscovery = true
    }

    func readMonitorTests(mid: UInt8) {
        guard status.isConnected, !monitorLoading else { return }
        selectedMonitorID = mid
        monitorContent = nil
        monitorResults = []
#if DEBUG
        if status == .demo {
            monitorResults = DemoMonitorTests.results(mid: mid, for: demoDynamics)
            return
        }
#endif
        monitorLoading = true
        pendingMonitorID = mid
    }

    func openModuleScan() {
        showModuleScan = true
        if !moduleScanLoading { moduleScanContent = nil }
    }

    /// The sweep holds the adapter for about a minute, so it starts only on request.
    func startModuleScan() {
        guard !moduleScanLoading else { return }
        moduleScanContent = nil
        guard status.reachesModules, !isReplay else {
            moduleScanContent = .key(isReplay ? "A capture replay cannot address other modules." : "Connect a vehicle to scan its modules.")
            return
        }
        moduleScanStopRequested = false
#if DEBUG
        if status == .demo {
            moduleScan = DemoModuleScan.result()
            return
        }
#endif
        if status == .ethernet {
            scanEthernetModules()
        } else {
            moduleScanLoading = true
            pendingModuleScan = true
        }
    }

    func stopModuleScan() {
        guard moduleScanLoading else { return }
        moduleScanStopRequested = true
    }

    /// Clearing needs a live adapter, the clear tier enabled in Settings, and no clear already running.
    var canClearFaults: Bool {
(status == .live || status == .ethernet) && !isReplay && accessCeiling >= .clear && !clearInProgress && !moduleScanLoading && !moduleBusy
    }

    /// Asks for confirmation. Nothing is sent until `confirmFaultClear()`.
    func requestFaultClear(_ request: FaultClearRequest) {
        guard canClearFaults else { return }
        pendingClearRequest = request
    }

    func confirmFaultClear() {
        guard let request = pendingClearRequest else { return }
        pendingClearRequest = nil
        guard canClearFaults else { return }
        clearInProgress = true
        if status == .ethernet, case .module(let requestID, let responseID, _) = request, let link = doipLink {
            let token = generation
            Task { [weak self] in
                guard let self else { return }
                let report = await self.performFaultClear(request) {
                    do {
                        try await UDSClient(link: link, address: .init(request: requestID, response: requestID)).clearFaults()
                        return [.init(ecu: responseID, outcome: .cleared)]
                    } catch UDSError.negative(_, let code) {
                        return [.init(ecu: responseID, outcome: .declined, negativeResponseCode: code)]
                    } catch UDSError.responsePending {
                        return [.init(ecu: responseID, outcome: .unconfirmed, negativeResponseCode: 0x78)]
                    } catch UDSError.noResponse {
                        return [.init(ecu: responseID, outcome: .noResponse)]
                    }
                }
                guard token == self.generation else { return }
                self.finishFaultClear(request, report: report)
            }
        } else {
            confirmedClear = request
        }
    }

    func cancelFaultClear() { pendingClearRequest = nil }

    func revealAuditLog() { NSWorkspace.shared.activateFileViewerSelecting([auditLog.fileURL]) }

    private func refreshAuditRecords() {
        Task { [weak self, auditLog] in
            let records = await auditLog.recent(limit: 20)
            self?.auditRecords = records
        }
    }

    /// Opens a 30-second clear grant for this one confirmed action, sends it, and closes the grant.
    private func performFaultClear(_ request: FaultClearRequest, requester: String? = nil, run: @Sendable () async throws -> [FaultClearResult]) async -> FaultClearReport {
        let vin = resolvedVIN
        var results: [FaultClearResult] = []
        var failure: (any Error)?
        var grantID: UUID?
        do {
            guard accessCeiling >= .clear else { throw TransportError.accessDenied(.clear) }
            grantID = try await accessAuthorization.grant(.clear, operation: request.operation, duration: 30)
            results = try await run()
        } catch { failure = error }
        if let grantID { await accessAuthorization.revoke(grantID) }
        var report = FaultClearReport(request: request, results: results, failure: failure.map(L10n.error))
        do {
            try await auditLog.append(report.auditRecord(vin: vin, requester: requester))
        } catch { report.logFailure = L10n.error(error) }
        return report
    }

    func performAgentEmissionClear(_ job: AgentDiagnosticQueue.Job, ticket: UUID, session: ELM327Session) async -> AgentInboxResponse {
        let id = job.request.id
        guard job.permitted(), canClearFaults, pendingClearRequest == nil,
              var permission = agentEmissionAccess, permission.ticket == ticket, !permission.running else {
            return .declined(id, "This clear is unavailable. Check vector_status for current permission.")
        }
        let connection = generation
        permission.running = true
        agentEmissionAccess = permission
        clearInProgress = true
        let client = AssistantPrivacy.redact(job.request.client, knownVINs: Set([vehicle.vin].compactMap { $0 }))
        let report = await performFaultClear(.emission, requester: client) { [weak self] in
            let authorized = await MainActor.run {
                guard let self else { return false }
                return job.permitted() && self.agentEmissionAccess?.ticket == ticket && self.accessCeiling >= .clear
            }
            guard authorized else { throw TransportError.accessDenied(.clear) }
            return try await session.clearEmissionFaults()
        }
        guard generation == connection else { return .declined(id, "The vehicle disconnected during the clear. Consult the action log.") }
        refreshAuditRecords()
        freezeFrame = nil
        let replies: [AgentJSON] = report.results.map { ecu in
            var values: [String: AgentJSON] = ["ecu": .string(ecu.ecu), "outcome": .string(ecu.outcome.rawValue)]
            if let code = ecu.negativeResponseCode { values["negative_response_code"] = .number(Double(code)) }
            return .object(values)
        }
        var result: [String: AgentJSON] = ["session": .string(connection.uuidString), "ticket": .string(ticket.uuidString),
            "outcome": .string(report.outcome.rawValue), "ecus": .array(replies), "audit_recorded": .bool(report.logFailure == nil)]
        if let failure = report.failure { result["error"] = .string(failure) }
        if let failure = report.logFailure { result["audit_error"] = .string(failure) }
        do {
            let snapshot = try await session.refreshDiagnostics()
            guard generation == connection else { return .declined(id, "Connection changed during the rescan. Consult the action log.") }
            apply(snapshot)
            let scan = try AgentInboxResponse.diagnostic(id, fields: agentScanFields(includeDescriptions: false))
            // Leave room for the ECU receipt in the bounded local inbox message.
            if try JSONEncoder().encode(scan).count <= 96 * 1024 {
                result["rescan"] = scan.payload
            } else {
                result["rescan"] = .object(["scannedAt": scan.payload["scannedAt"],
                    "finding_count": .number(Double(faults.count)), "summary_only": .bool(true),
                    "detail": .string("The complete scan exceeds the agent message limit. Open Diagnostics to inspect it.")])
            }
        } catch { result["rescan"] = .object(["error": .string(L10n.error(error))]) }
        if generation == connection {
            clearInProgress = false
            notificationContent = .key(report.summaryKey)
            if let failure = report.logFailure { notificationContent = .formatted("The action log could not be written · %@", [failure]) }
            if agentEmissionAccess?.ticket == ticket {
                agentEmissionAccess = AgentEmissionAccess(previous: .init(ticket: ticket, payload: .object(result)))
            }
        }
        return .init(id: id, ok: true, payload: .object(result))
    }

    private func finishFaultClear(_ request: FaultClearRequest, report: FaultClearReport) {
        clearInProgress = false
        refreshAuditRecords()
        switch request {
        case .emission:
            // The earlier scan no longer describes the vehicle, so it is read again.
            freezeFrame = nil
            pendingDiagnostics = true
            isScanning = true
        case .module(let requestID, let responseID, _):
            moduleClearResults[requestID] = report.results.first ?? .init(ecu: responseID, outcome: .noResponse)
        }
        if let logFailure = report.logFailure {
            notificationContent = .formatted("The action log could not be written · %@", [logFailure])
        } else if let failure = report.failure {
            notificationContent = .formatted("Fault memory was not cleared · %@", [failure])
        } else {
            notificationContent = .key(report.summaryKey)
        }
    }

    func inspectSignal(_ pid: UInt8) {
        rawSignalResult = nil
        rawSignalContent = nil
        guard status.isConnected else {
            rawSignalContent = "Connect a vehicle to inspect a signal."
            return
        }
#if DEBUG
        if status == .demo {
            let metric = TelemetryMetric.allCases.first { $0.pid == pid }
            rawSignalResult = demoRawResult(pid: pid, value: metric.flatMap { readings[$0] })
            return
        }
#endif
        guard !rawSignalLoading else { return }
        rawSignalLoading = true
        pendingRawPID = pid
    }

    func readFreezeFrame() {
        showFreezeFrame = true
        freezeFrameContent = nil
        guard status.isConnected else {
            freezeFrameContent = "Connect a vehicle to read freeze-frame data."
            return
        }
#if DEBUG
        if status == .demo {
            freezeFrame = FreezeFrameResult(state: demoDynamics.electric ? .unavailable : .empty, frames: [], timestamp: Date())
            return
        }
#endif
        freezeFrameLoading = true
        pendingFreezeFrame = true
    }

    func toggleRecording() {
        if isRecording {
            finishRecording()
            return
        }
        guard status.isConnected else { return }
        let now = Date()
        activeRecording = DriveSession(id: UUID(), startedAt: now, endedAt: now, vehicleName: vehicle.name, isDemo: status == .demo, sampleCount: 0, peakRPM: readings[.rpm] ?? 0, peakSpeed: readings[.speed] ?? 0, isReplay: isReplay)
        recordedFrames = []
        persistedRecordingCount = 0
        isRecording = true
        appendRecording(at: now)
    }

    func exportSession(_ session: DriveSession) {
        guard session.filename != nil else { return }
        let panel = NSSavePanel()
        panel.title = L10n.text("Export drive session")
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "OBDVektor-\(session.startedAt.formatted(.iso8601.year().month().day()))-\(session.id.uuidString.prefix(8)).csv"
        panel.canCreateDirectories = true
        NativeMenuLocalization.localizePanel(panel)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                try await recordingArchive.exportCSV(session, to: destination)
                notificationContent = "Session exported"
            } catch { notificationContent = .wrappedError("Export failed · %@", error) }
        }
    }

    func deleteSession(_ session: DriveSession) {
        Task {
            do {
                try await recordingArchive.delete(session)
                sessionsRevision += 1
                sessions.removeAll { $0.id == session.id }
            } catch { notificationContent = .wrappedError("Couldn’t remove session · %@", error) }
        }
    }

    func reviewRecording(_ session: DriveSession) { reviewSession = session }

#if DEBUG
    func loadExampleDriveRecording() async throws -> DriveSession {
        let session = try await recordingArchive.saveExampleDriveRecording()
        if !sessions.contains(where: { $0.id == session.id }) {
            sessionsRevision += 1
            sessions.append(session)
            sessions.sort { $0.startedAt > $1.startedAt }
        }
        reviewRecording(session)
        return session
    }
#endif

    func loadRecordingReview(_ session: DriveSession) async throws -> RecordingReviewData {
        guard let filename = session.filename else { throw CocoaError(.fileNoSuchFile) }
        return try await recordingArchive.review(filename: filename)
    }

    func retryUnsavedSessions() {
        for request in failedRecordingSaves.values { enqueueRecordingSave(request) }
        failedRecordingSaves = [:]
        unsavedSessionCount = 0
    }

    func flushRecordings() async {
        finishRecording()
        await recordingSaveTask?.value
    }

    func shutdown() {
        agentAccess.setEnabled(false)
        endConnection()
    }

    private func endConnection() {
        agentEmissionAccess = nil
        agentDiagnosticQueue.cancel()
        installedFindingInProgress = nil
        failActiveCaseCapture(TransportError.disconnected)
        finishRecording()
        generation = UUID()
        connectionTask?.cancel()
        connectionTask = nil
        if let transport { Task { await transport.close() } }
        transport = nil
        if let doipLink { Task { await doipLink.close() } }
        doipLink = nil
        demoLink = nil
        isReplay = false
        clearVehicleData()
        history = [:]
        signalHistory = [:]
        customSensorHistory = [:]
        connectionContent = nil
        notificationContent = nil
    }

    private func clearVehicleData() {
        clearedDisplayAt = .distantPast
        acquisitionBreaks.removeAll()
        signalBreaks.removeAll()
        selectedModule = nil
        initialFaultID = nil
        readings = [:]
        vehicle = VehicleProfile()
        selectedCatalogVehicle = nil
        selectedProfileOrigin = nil
        vinIdentification = nil
        resolvedVIN = nil
        supportedPIDs = []
        ecuSupportedPIDs = [:]
        faults = []
        readiness = []
        milOn = nil
        reportedDTCCount = nil
        diagnosticsChecked = false
        diagnosticsScannedAt = nil
        diagnosticCoverage = []
        readinessCoverage = []
        diagnosticServices = [:]
        rawReadings = []
        justUpdatedReadings = []
        readingTimestamps = [:]
        metricLastUpdated = [:]
        freezeFrame = nil
        freezeFrameLoading = false
        freezeFrameContent = nil
        pendingFreezeFrame = false
        pendingConsoleRead = nil
        consoleBusy = false
        consoleEntries.removeAll()
        pendingRawPID = nil
        rawSignalResult = nil
        rawSignalLoading = false
        rawSignalContent = nil
        monitorDiscovery = nil
        monitorResults = []
        monitorLoading = false
        monitorContent = nil
        selectedMonitorID = nil
        pendingMonitorDiscovery = false
        pendingMonitorID = nil
        moduleScan = nil
        baselineModuleScan = nil
        moduleClearResults = [:]
        moduleWorkspace = nil
        pendingModuleAction = nil
        queuedModuleOperation = nil
        failQueuedProfileWork(TransportError.disconnected)
        profileBuilder.reset()
        moduleBusy = false
        moduleProgress = nil
        pendingClearRequest = nil
        confirmedClear = nil
        clearInProgress = false
        moduleScanProgress = nil
        moduleScanLoading = false
        moduleScanContent = nil
        pendingModuleScan = false
        moduleScanStopRequested = false
        isScanning = false
        isPaused = false
        pendingDiagnostics = false
        acquisitionStatistics.reset()
        connectionStartedAt = nil
        lastUpdated = nil
        customSensorReadings = []
        customReadingTimestamps = [:]
        justUpdatedCustomReadings = []
    }

    func apply(_ snapshot: VehicleSnapshot, customReadings incomingCustom: [CustomSensorReading]? = nil) {
        customSensorReadings = (incomingCustom ?? customSensorReadings).filter {
            $0.value.isFinite && $0.timestamp > clearedDisplayAt && $0.timestamp.timeIntervalSince1970.isFinite && snapshot.timestamp.timeIntervalSince($0.timestamp) < 30
        }
        justUpdatedCustomReadings = customSensorReadings.filter { reading in
            if let previous = customReadingTimestamps[reading.id], reading.timestamp <= previous { return false }
            customReadingTimestamps[reading.id] = reading.timestamp
            return true
        }
        supportedPIDs = snapshot.supportedPIDs
        if !supportedMetrics.contains(selectedMetric), let first = supportedMetrics.first {
            selectedMetric = first
        }
        let newScan = snapshot.diagnosticsScannedAt != nil && snapshot.diagnosticsScannedAt != diagnosticsScannedAt
        diagnosticsChecked = snapshot.diagnosticsScannedAt != nil
        diagnosticsScannedAt = snapshot.diagnosticsScannedAt
        diagnosticCoverage = snapshot.diagnosticCoverage
        readinessCoverage = snapshot.readinessCoverage
        diagnosticServices = Dictionary(uniqueKeysWithValues: snapshot.diagnosticsAvailability.map { ($0.key.rawValue.capitalized, $0.value) })
        rawReadings = snapshot.readings.filter { $0.timestamp > clearedDisplayAt && $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }
        justUpdatedReadings = rawReadings.filter { reading in
            if let previous = readingTimestamps[reading.id], reading.timestamp <= previous { return false }
            readingTimestamps[reading.id] = reading.timestamp
            return true
        }
        let vin = snapshot.identity.vin
        if let vin, vin != resolvedVIN {
            resolvedVIN = vin
            let identification = VehicleCatalog.shared.identify(vin: vin)
            vinIdentification = identification
            if selectedProfileOrigin != .manual, identification.confidence == .exactModel, identification.candidates.count == 1 {
                selectedCatalogVehicle = identification.candidates.first
                selectedProfileOrigin = .vin
            }
        }
        vehicle = VehicleProfile(name: vin.map { "Vehicle · \($0.suffix(6))" } ?? "Connected vehicle", subtitle: "OBD-II · \(snapshot.identity.ecuAddresses.count) responding ECU\(snapshot.identity.ecuAddresses.count == 1 ? "" : "s")", vin: vin, protocolName: snapshot.identity.protocolName, adapterName: snapshot.identity.adapterName, ecuAddresses: snapshot.identity.ecuAddresses, information: snapshot.identity.information, isDemo: false)
        if let profile = selectedCatalogVehicle {
            vehicle.name = profile.model
            vehicle.subtitle = "\(profile.make) · \(profile.yearLabel) · \(profile.engine) · \(profile.fuel)"
        } else if let identification = vinIdentification, identification.confidence == .exactModel,
                  let match = identification.matches.first, let model = match.model {
            vehicle.name = model
            vehicle.subtitle = [match.make, String(match.year), match.engine, match.fuel].compactMap { $0 }.joined(separator: " · ")
        }
        faults = snapshot.codes.map {
            VehicleFault(id: "\($0.ecu)-\($0.code)-\($0.status)", code: $0.code, title: $0.title, status: String(describing: $0.status).capitalized, ecu: $0.ecu, detail: "Reported by ECU \($0.ecu)")
        }
        readiness = snapshot.monitors.map {
            ReadinessItem(id: $0.id, name: $0.name, complete: $0.complete, ecu: $0.ecu)
        }
        if newScan { archiveFaultScan() }
        milOn = snapshot.milOn
        reportedDTCCount = snapshot.reportedDTCCount
        // Presentation chooses one ECU deterministically while the protocol snapshot preserves all responses.
        var mapped: [TelemetryMetric: Double] = [:]
        var timestamps: [TelemetryMetric: Date] = [:]
        for reading in rawReadings.sorted(by: { $0.ecu < $1.ecu }) {
            guard let metric = TelemetryMetric.allCases.first(where: { $0.pid == reading.definition.id }), mapped[metric] == nil else { continue }
            guard snapshot.timestamp.timeIntervalSince(reading.timestamp) < 30 else { continue }
            mapped[metric] = reading.value
            timestamps[metric] = reading.timestamp
        }
        append(mapped, at: snapshot.timestamp, timestamps: timestamps)
    }

    private func append(_ values: [TelemetryMetric: Double], at timestamp: Date, record: Bool = true, timestamps: [TelemetryMetric: Date]? = nil) {
        readings = values.filter { $0.value.isFinite && !pausedMetrics.contains($0.key) }
#if DEBUG
        if status == .demo {
            justUpdatedReadings = readings.compactMap { metric, value in
                guard let definition = MetricDefinition.catalog.first(where: { $0.id == metric.pid }) else { return nil }
                return MetricReading(definition: definition, value: value, timestamp: timestamp, ecu: "7E8")
            }
            rawReadings = justUpdatedReadings
            customSensorReadings = customSensors.compactMap { definition in
                let value = TelemetryMetric(pid: definition.pid).flatMap { readings[$0] }
                guard let response = demoRawResult(pid: definition.pid, value: value).responses.first,
                      let decoded = definition.decode(response.data) else { return nil }
                return CustomSensorReading(definition: definition, value: decoded, ecu: response.ecu, timestamp: timestamp)
            }
            justUpdatedCustomReadings = customSensorReadings
        }
#endif
        let measurements = justUpdatedReadings.map {
            AcquisitionStatistics.Measurement(ecu: $0.ecu, pid: $0.definition.id, timestamp: $0.timestamp, value: $0.value)
        } + justUpdatedCustomReadings.map {
            AcquisitionStatistics.Measurement(ecu: $0.ecu, pid: $0.definition.pid, timestamp: $0.timestamp, value: $0.value)
        }
        let freshCount = acquisitionStatistics.observe(measurements, contributesToRate: record && !isPaused)
        if lastUpdated != acquisitionStatistics.lastMeasurementAt { lastUpdated = acquisitionStatistics.lastMeasurementAt }
        if status == .live {
            statusContent = freshCount == 0 ? "Connected · waiting for fresh measurements" : "Receiving vehicle data"
        }
        let cutoff = timestamp.addingTimeInterval(-300)
        var updatedHistory = history
        var updatedTimes = metricLastUpdated
        var hasNewSamples = false
        for (metric, value) in readings {
            let measuredAt = timestamps?[metric] ?? timestamp
            guard measuredAt.timeIntervalSince1970.isFinite else { continue }
            if let previous = updatedTimes[metric], measuredAt <= previous { continue }
            hasNewSamples = true
            updatedTimes[metric] = measuredAt
            updatedHistory[metric, default: []].append(TelemetrySample(timestamp: measuredAt, value: value))
            if let earliest = updatedHistory[metric]?.first, earliest.timestamp < cutoff {
                updatedHistory[metric]?.removeAll { $0.timestamp < cutoff }
            }
            if let count = updatedHistory[metric]?.count, count > 4096 {
                updatedHistory[metric]?.removeFirst(count - 4096)
            }
        }
        if hasNewSamples {
            history = updatedHistory
            metricLastUpdated = updatedTimes
        }
        var series = signalHistory
        for reading in justUpdatedReadings {
            series[reading.id, default: []].append(.init(timestamp: reading.timestamp, value: reading.value))
            trimSeries(&series, key: reading.id, cutoff: cutoff)
        }
        if !justUpdatedReadings.isEmpty { signalHistory = series }
        var customSeries = customSensorHistory
        for reading in justUpdatedCustomReadings {
            customSeries[reading.id, default: []].append(.init(timestamp: reading.timestamp, value: reading.value))
            trimSeries(&customSeries, key: reading.id, cutoff: cutoff)
        }
        if !justUpdatedCustomReadings.isEmpty { customSensorHistory = customSeries }
        if record { appendRecording(at: timestamp) }
    }

    private func trimSeries(_ series: inout [String: [TelemetrySample]], key: String, cutoff: Date) {
        if let first = series[key]?.first, first.timestamp < cutoff {
            series[key]?.removeAll { $0.timestamp < cutoff }
        }
        if let count = series[key]?.count, count > 4096 { series[key]?.removeFirst(count - 4096) }
    }

#if DEBUG
    private var demoReadinessBytes: [UInt8]? {
        guard !demoDynamics.electric else { return nil }
        let continuous = ["Misfire": 0, "Fuel system": 1, "Comprehensive components": 2]
        let family = demoDynamics.diesel
            ? ["NMHC catalyst": 0, "NOx / SCR": 1, "Boost pressure": 3, "Exhaust gas sensor": 5, "Particulate filter": 6, "EGR / VVT": 7]
            : ["Catalyst": 0, "Heated catalyst": 1, "Evaporative system": 2, "Secondary air": 3, "A/C refrigerant": 4, "Oxygen sensor": 5, "Oxygen sensor heater": 6, "EGR / VVT": 7]
        var b: UInt8 = demoDynamics.diesel ? 0x08 : 0
        var c: UInt8 = 0
        for name in demoDynamics.readinessNames {
            if let bit = continuous[name] { b |= 1 << bit }
            if let bit = family[name] { c |= 1 << bit }
        }
        return [0, b, c, 0]
    }

    func demoRawResult(pid: UInt8, value: Double?) -> RawSignalResult {
        if pid == 1, let bytes = demoReadinessBytes {
            return .init(pid: pid, responses: [.init(ecu: "7E8", pid: pid, data: bytes)], simulated: true)
        }
        return DemoRawSignals.result(pid: pid, value: value)
    }

    func refreshDemoDiagnostics(at timestamp: Date) {
        diagnosticsScannedAt = timestamp
        diagnosticsChecked = true
        faults = []
        diagnosticCoverage = DiagnosticService.allCases.map { service in
            let state: DiagnosticAvailabilityState = demoDynamics.electric
                ? (service == .readiness ? .unsupported : .noResponse) : .success
            return .init(ecu: "7E8", service: service, state: state, lastAttemptAt: timestamp,
                         lastSuccessAt: state == .success ? timestamp : nil,
                         unsupportedByPIDBitmap: demoDynamics.electric && service == .readiness)
        }
        if let bytes = demoReadinessBytes,
           let result = OBDDecoder.readinessCoverage(.init(ecu: "7E8", bytes: [0x41, 0x01] + bytes), at: timestamp) {
            readinessCoverage = [result]
            readiness = result.monitors.map { .init(id: $0.id, name: $0.name, complete: $0.complete, ecu: $0.ecu) }
            milOn = result.milOn
            reportedDTCCount = result.reportedDTCCount
        } else {
            readinessCoverage = [.init(ecu: "7E8", state: .unsupported, lastAttemptAt: timestamp)]
            readiness = []
            milOn = nil
            reportedDTCCount = nil
        }
        diagnosticServices = ["Stored": !demoDynamics.electric, "Pending": !demoDynamics.electric, "Permanent": !demoDynamics.electric]
    }

    private func demoValues(at t: Double) -> [TelemetryMetric: Double] { demoDynamics.values(at: t) }

#endif
    private func appendRecording(at timestamp: Date) {
        guard isRecording, var session = activeRecording else { return }
        let measurements = justUpdatedReadings.filter { $0.value.isFinite }.map(RecordedMeasurement.init)
            + justUpdatedCustomSensorReadings.filter { $0.value.isFinite }.map(RecordedMeasurement.init)
        guard !measurements.isEmpty else { return }
        guard recordedFrames.count < maximumRecordingFrames else {
            finishRecording()
            notificationContent = "Recording complete · session capacity reached"
            return
        }
        recordedFrames.append(RecordedFrame(timestamp: timestamp,
            values: Dictionary(uniqueKeysWithValues: readings.map { ($0.key.rawValue, $0.value) }),
            measurements: measurements))
        session.endedAt = timestamp
        session.sampleCount = recordedFrames.count
        session.peakRPM = max(session.peakRPM, readings[.rpm] ?? 0)
        session.peakSpeed = max(session.peakSpeed, readings[.speed] ?? 0)
        activeRecording = session
        if recordedFrames.count - persistedRecordingCount >= 20 {
            persistRecording()
            persistedRecordingCount = recordedFrames.count
        }
    }

    private func persistRecording(finished: Bool = false) {
        guard let session = activeRecording, !recordedFrames.isEmpty else { return }
        enqueueRecordingSave(RecordingSaveRequest(session: session, frames: recordedFrames, finished: finished))
    }

    private func enqueueRecordingSave(_ request: RecordingSaveRequest) {
        let id = request.session.id
        var latest = request
        if let prior = recordingSaveQueue[id] { latest.finished = latest.finished || prior.finished }
        if recordingSaveQueue[id] == nil { recordingSaveOrder.append(id) }
        recordingSaveQueue[id] = latest
        guard recordingSaveTask == nil else { return }
        recordingSaveTask = Task { [weak self] in
            guard let self else { return }
            while let next = self.recordingSaveOrder.first {
                self.recordingSaveOrder.removeFirst()
                guard let request = self.recordingSaveQueue.removeValue(forKey: next) else { continue }
                do {
                    let saved = try await self.recordingArchive.save(session: request.session, frames: request.frames)
                    self.failedRecordingSaves[next] = nil
                    if request.finished {
                        self.sessionsRevision += 1
                        self.sessions.removeAll { $0.id == saved.id }
                        self.sessions.insert(saved, at: 0)
                    }
                } catch {
                    self.failedRecordingSaves[next] = request
                    self.notificationContent = .wrappedError("Session save failed · %@ · retry in Sessions", error)
                }
                self.unsavedSessionCount = self.failedRecordingSaves.count
            }
            self.recordingSaveTask = nil
        }
    }

    private func finishRecording() {
        guard isRecording else { return }
        persistRecording(finished: true)
        isRecording = false
        activeRecording = nil
        recordedFrames = []
        persistedRecordingCount = 0
    }

    func refreshSessions() async {
        let request = UUID()
        latestSessionRefresh = request
        loadingSessions = true
        defer { if latestSessionRefresh == request { loadingSessions = false } }
        do {
            while !Task.isCancelled {
                let revision = sessionsRevision
                let inventory = try await recordingArchive.inventory()
                guard latestSessionRefresh == request, !Task.isCancelled else { return }
                // A drive can finish saving or be deleted while the directory is being read.
                guard revision == sessionsRevision else { continue }
                sessions = inventory.sessions.filter { $0.id != activeRecording?.id }
                unreadableRecordingCount = inventory.unreadableCount
                return
            }
        } catch {
            if latestSessionRefresh == request { notificationContent = .wrappedError("Couldn’t load sessions · %@", error) }
        }
    }
}

private struct RecordingSaveRequest {
    var session: DriveSession
    var frames: [RecordedFrame]
    var finished: Bool
}

// MARK: - Module workspace

extension Workbench {
    func reloadDefinitions() {
        // The hundreds of bundled vehicle packs stay on disk; only the ones switched on are read.
        let loaded = BrandPackLibrary.load(userDirectory: definitionsDirectory, onDemand: Set(packOverrides.filter(\.value).keys))
        packLibrary = loaded.library
        packProblems = loaded.problems
    }

    func revealDefinitionsFolder() {
        guard let definitionsDirectory else { return }
        try? FileManager.default.createDirectory(at: definitionsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(definitionsDirectory)
    }

    /// The simulated vehicle adds its own definitions so every action can be explored without a car.
    /// Any fingerprint-matched local vehicle profile is merged automatically and never loads on a mismatched SW version.
    var activeLibrary: BrandPackLibrary {
        var packs = packLibrary.packs.filter { isPackEnabled($0.id) }
#if DEBUG
        if status == .demo { packs = packLibrary.packs.filter { $0.id == "iso-standard" } + [DemoModules.pack] }
#endif
        if let matched = profileBuilder.activeProfilePack, !packs.contains(where: { $0.id == matched.id }) {
            packs.append(matched)
        }
        return BrandPackLibrary(packs: packs)
    }

    /// Packs for one specific vehicle start switched off, so their records are not asked of other cars.
    static let vehicleSpecificPacks: Set<String> = ["vw-eup", "hkmc-ev", "gm-bolt-ev"]
    func isPackEnabled(_ id: String) -> Bool {
        if let choice = packOverrides[id] { return choice }
        // A pack that is not loaded is an on-demand vehicle pack nobody switched on.
        guard let pack = packLibrary.packs.first(where: { $0.id == id }) else { return false }
        return !(pack.vehicleSpecific ?? false) && !Self.vehicleSpecificPacks.contains(id)
    }
    func setPack(_ id: String, enabled: Bool) {
        packOverrides[id] = enabled
        telemetryPreferences.set(packOverrides, forKey: "vector.definitionPacks")
        // Switching on a pack that is still on disk loads it.
        if enabled, !packLibrary.packs.contains(where: { $0.id == id }) { reloadDefinitions() }
    }

    func connectEthernet(host: String) {
        endConnection()
        status = .connecting
        statusContent = "Opening the vehicle's Ethernet gateway…"
        vehicle = VehicleProfile()
        let link = DoIPLink(host: host, authorization: accessAuthorization)
        let token = generation
        connectionTask = Task { [weak self] in
            do {
                try await link.open()
                guard let self, token == self.generation, !Task.isCancelled else {
                    await link.close()
                    return
                }
                self.doipLink = link
                self.status = .ethernet
                self.statusContent = "Connected over Ethernet · module diagnostics"
                self.showConnection = false
            } catch {
                await link.close()
                guard let self, token == self.generation, !Task.isCancelled else { return }
                self.status = .failed
                self.statusContent = .failure(error)
            }
        }
    }

    /// Ethernet has no address range to sweep, so the scan asks the addresses the user and the definitions name.
    private func scanEthernetModules() {
        guard let link = doipLink else { return }
        var seen = Set<UInt16>()
        let typed = doipAddresses.split(whereSeparator: { ", ;".contains($0) }).compactMap { UInt16($0, radix: 16) }
        let defined = packLibrary.packs.flatMap { packLibrary.addresses(in: $0.id, doip: true).map(\.address.request) }
        let addresses = (typed + defined).filter { seen.insert($0).inserted }
        guard !addresses.isEmpty else {
            moduleScanContent = "Enter the logical addresses of the modules to scan in the connection settings."
            return
        }
        moduleScanLoading = true
        let token = generation
        let startedAt = Date()
        Task { [weak self] in
            var modules: [ScannedModule] = []
            var probed = 0
            var failure: (any Error)?
            for address in addresses {
                guard let self, token == self.generation, !self.moduleScanStopRequested else { break }
                do {
                    if let module = try await ModuleOperations.identify(.init(request: address, response: address), link: link) { modules.append(module) }
                } catch {
                    failure = error
                    break
                }
                probed += 1
                self.moduleScanProgress = .init(phase: .reading, completed: probed, total: addresses.count, found: modules.count)
            }
            guard let self, token == self.generation else { return }
            self.moduleScanLoading = false
            self.moduleScanProgress = nil
            if let failure {
                self.moduleScanContent = .failure(failure)
            } else {
                self.moduleClearResults = [:]
                let scanResult = ModuleScanResult(
                    modules: modules, startedAt: startedAt, completedAt: Date(), probedAddresses: probed,
                    totalAddresses: addresses.count, isComplete: probed == addresses.count, flowControlConfigured: true)
                self.moduleScan = scanResult
                await self.evaluateProfileFingerprint(from: scanResult)
            }
        }
    }

    func openModule(_ module: ScannedModule) {
        guard status.reachesModules, !isReplay else { return }
        let address = ModuleAddress(request: module.requestID, response: UInt16(module.responseID, radix: 16) ?? module.requestID)
#if DEBUG
        if status == .demo, demoLink == nil { demoLink = DemoModules.link(authorization: accessAuthorization) }
#endif
        let capabilities = activeLibrary.capabilities(for: address, fingerprint: profileBuilder.fingerprint)
        moduleWorkspace = ModuleWorkspace(address: address, name: module.record(0xF197)?.text ?? capabilities.name?.text ?? module.displayName, capabilities: capabilities)
        if !capabilities.parameters.isEmpty { requestModuleOperation(.readParameters) }
    }

    func closeModule() {
        guard !moduleBusy else { return }
        moduleWorkspace = nil
        pendingModuleAction = nil
    }

    /// Why an operation cannot be offered right now, as an AccessControl key, or nil when it can.
    func blocker(for operation: ModuleOperation) -> String? {
        if accessCeiling < operation.tier { return "blocked.tier" }
        if operation.isAIDrafted {
            if !allowAIWriteDrafts { return "blocked.aiDraft" }
            if !operation.hasCitedSource, !allowExperimentalWriteDiscovery { return "blocked.aiUncited" }
        }
        if !operation.verified, !allowUnverifiedDefinitions { return "blocked.unverified" }
        return nil
    }

    /// Reads start at once. Anything above the read tier waits for `confirmModuleAction()`.
    func requestModuleOperation(_ operation: ModuleOperation) {
        guard moduleWorkspace != nil, status.reachesModules, !isReplay, !moduleBusy, !moduleScanLoading, !clearInProgress else { return }
        if operation.tier == .read {
            startModuleOperation(operation)
        } else if blocker(for: operation) == nil {
            pendingModuleAction = operation
        }
    }

    func confirmModuleAction() {
        guard let operation = pendingModuleAction else { return }
        pendingModuleAction = nil
        guard blocker(for: operation) == nil, !moduleBusy else { return }
        startModuleOperation(operation)
    }

    func cancelModuleAction() { pendingModuleAction = nil }
    func stopModuleOperation() { moduleStopRequested = true }

    private func startModuleOperation(_ operation: ModuleOperation) {
        moduleBusy = true
        moduleStopRequested = false
        moduleWorkspace?.message = nil
        moduleWorkspace?.result = nil
        let direct: (any DiagnosticLink)? = status == .demo ? demoLink : (status == .ethernet ? doipLink : nil)
        if let direct {
            Task { [weak self] in await self?.performModuleOperation(operation, link: direct) }
        } else if status == .live {
            // The adapter session owns the bus, so the connection loop runs the operation between polls.
            queuedModuleOperation = operation
        } else {
            moduleBusy = false
        }
    }

    func performModuleOperation(_ operation: ModuleOperation, link: any DiagnosticLink) async {
        guard let workspace = moduleWorkspace else {
            moduleBusy = false
            return
        }
        let token = generation
        let client = UDSClient(link: link, address: workspace.address)
        let vin = resolvedVIN
        let allow = allowUnverifiedDefinitions
        let security = workspace.capabilities.security
        var failure: (any Error)?
        var grantID: UUID?
        var update: (inout ModuleWorkspace) -> Void = { _ in }
        do {
            if operation.tier > .read {
                guard blocker(for: operation) == nil else { throw TransportError.accessDenied(operation.tier) }
                grantID = try await accessAuthorization.grant(operation.tier, operation: operation.auditOperation, duration: operation.grantSeconds)
            }
            switch operation {
            case .readParameters:
                let readings = try await ModuleOperations.read(workspace.capabilities.parameters, client: client)
                update = { $0.readings = readings }
            case .readCoding(let coding):
                let current = try await ModuleOperations.readCoding(coding.item, client: client, vin: vin)
                let backups = await codingStore.backups(for: workspace.address, did: current.did)
                update = { $0.codings[coding.key] = .init(current: current, backups: backups) }
            case .actuator(let actuator):
                let outcome = try await ModuleOperations.runActuator(
                    actuator, client: client, allowUnverified: allow,
                    allowAIDrafts: allowAIWriteDrafts, allowUnsourcedAIDrafts: allowExperimentalWriteDiscovery,
                    onSecond: { [weak self] second in
                        await MainActor.run {
                            guard let self else { return false }
                            self.moduleProgress = second
                            return !self.moduleStopRequested
                        }
                    })
                let text = accessFormat(outcome.controlReturned ? "result.actuator" : "result.actuatorStuck", actuator.item.name.text, outcome.seconds)
                update = { $0.result = text }
            case .routine(let routine):
                let record = try await ModuleOperations.runRoutine(
                    routine, client: client, security: security, allowUnverified: allow,
                    allowAIDrafts: allowAIWriteDrafts, allowUnsourcedAIDrafts: allowExperimentalWriteDiscovery)
                let text = accessFormat("result.routine", routine.item.name.text, record.isEmpty ? "—" : HexBytes(record).text)
                update = { $0.result = text }
            case .writeCoding(let coding, let bytes, let source):
                _ = try await ModuleOperations.writeCoding(
                    coding, to: bytes, restoring: source, client: client, security: security, store: codingStore, vin: vin,
                    allowUnverified: allow, allowAIDrafts: allowAIWriteDrafts, allowUnsourcedAIDrafts: allowExperimentalWriteDiscovery)
                let current = try await ModuleOperations.readCoding(coding.item, client: client, vin: vin)
                let backups = await codingStore.backups(for: workspace.address, did: current.did)
                let text = accessText("result.coding")
                update = {
                    $0.codings[coding.key] = .init(current: current, backups: backups)
                    $0.result = text
                }
            case .readTPMS, .writeTPMS, .restoreTPMS, .relearnTPMS:
                // A failed write still returns the sensor IDs the module holds now.
                let outcome = await performTPMSOperation(operation, client: client, workspace: workspace, vin: vin, store: codingStore)
                update = outcome.update
                if let failure = outcome.failure { throw failure }
            }
        } catch { failure = error }
        var logFailure: String?
        if operation.tier > .read {
            // Only the grant this action opened is closed; a refused grant belongs to another action.
            if let grantID { await accessAuthorization.revoke(grantID) }
            let outcome: WriteAuditRecord.Outcome
            if case UDSError.negative? = failure as? UDSError { outcome = .declined } else { outcome = failure == nil ? .completed : .failed }
            let record = WriteAuditRecord(
                tier: operation.tier, operation: operation.auditOperation, target: workspace.address.label, vin: vin,
                commands: [operation.auditCommand], outcome: outcome,
                detail: [operation.auditDetail(in: workspace), failure.map(L10n.error)].compactMap { $0 }.joined(separator: " · "))
            do { try await auditLog.append(record) } catch { logFailure = L10n.error(error) }
            refreshAuditRecords()
        }
        guard token == generation else { return }
        moduleBusy = false
        moduleProgress = nil
        guard var current = moduleWorkspace, current.address == workspace.address else { return }
        update(&current)
        current.message = failure.map(L10n.error)
        moduleWorkspace = current
        if let logFailure { notificationContent = .formatted("The action log could not be written · %@", [logFailure]) }
    }

    private func finishModuleOperation(failure: any Error) {
        moduleBusy = false
        moduleProgress = nil
        moduleWorkspace?.message = L10n.error(failure)
    }

    // MARK: - Profile Builder integration

    func evaluateProfileFingerprint(from scan: ModuleScanResult) async {
        var activeIDs = Set(packLibrary.packs.filter { isPackEnabled($0.id) }.map(\.id))
#if DEBUG
        if status == .demo { activeIDs = ["iso-standard", DemoModules.pack.id] }
#endif
        await profileBuilder.evaluateFingerprint(
            from: scan,
            vin: resolvedVIN ?? vehicle.vin,
            library: activeLibrary,
            activePackIDs: activeIDs
        )
    }

    func openProfileBuilder() {
#if DEBUG
        if status == .demo && profileBuilder.fingerprint == nil {
            let demoScan = DemoModuleScan.result()
            Task { await self.evaluateProfileFingerprint(from: demoScan) }
        }
#endif
        selectedPage = .profiles
    }

    /// Updates simulated OEM UDS records (0x01xx) dynamically from the running demo vehicle dynamics
    /// and any active simulated stimulus, leaving standard 0xF40C/0xF405 baseline fixtures intact.
#if DEBUG
    func syncDemoModuleRecords(values: [TelemetryMetric: Double], elapsed: Double) async {
        guard status == .demo, let demoLink else { return }
        let override = profileBuilder.demoStimulusOverride
        let rpm = override.holdRPM ?? values[.rpm] ?? 850
        let coolant = values[.coolant] ?? 84
        let speed = values[.speed] ?? 0
        let voltage = values[.voltage] ?? 14.1

        let engineAddr = ModuleAddress(request: 0x7E0, response: 0x7E8)
        let rpmRaw = UInt16(clamping: Int((rpm * 4).rounded()))
        await demoLink.updateRecord(0x0100, on: engineAddr, to: [UInt8(rpmRaw >> 8), UInt8(rpmRaw & 0xFF)])
        let coolByte = UInt8(clamping: Int((coolant + 40).rounded()))
        let oilByte = UInt8(clamping: Int((coolant + 48).rounded()))
        await demoLink.updateRecord(0x0101, on: engineAddr, to: [coolByte, oilByte])
        let boostKPa = max(95, 100 + (rpm - 750) * 0.032)
        let boostRaw = UInt16(clamping: Int((boostKPa * 10).rounded()))
        await demoLink.updateRecord(0x0102, on: engineAddr, to: [UInt8(boostRaw >> 8), UInt8(boostRaw & 0xFF)])

        var switchByte: UInt8 = 0
        if override.brakePressed { switchByte |= 0x01 }
        if override.headlightsOn { switchByte |= 0x04 }
        if override.acCompressorOn { switchByte |= 0x08 }
        await demoLink.updateRecord(0x0104, on: engineAddr, to: [switchByte])

        let gear: UInt8 = override.gearIndex ?? (speed < 2 ? 0 : (speed < 25 ? 3 : (speed < 55 ? 4 : (speed < 90 ? 5 : 6))))
        await demoLink.updateRecord(0x0105, on: engineAddr, to: [gear])

        let gwAddr = ModuleAddress(request: 0x710, response: 0x77A)
        await demoLink.updateRecord(0x0104, on: gwAddr, to: [switchByte])
        let mvRaw = UInt16(clamping: Int((voltage * 1000).rounded()))
        await demoLink.updateRecord(0x010A, on: gwAddr, to: [UInt8(mvRaw >> 8), UInt8(mvRaw & 0xFF)])

        let absAddr = ModuleAddress(request: 0x713, response: 0x77D)
        let wheelRaw = UInt16(clamping: Int((speed * 10).rounded()))
        await demoLink.updateRecord(0x0110, on: absAddr, to: [UInt8(wheelRaw >> 8), UInt8(wheelRaw & 0xFF)])
        let brakeBar: Double = override.brakePressed ? 42.5 : 0.0
        let brakeRaw = UInt16(clamping: Int((brakeBar * 10).rounded()))
        await demoLink.updateRecord(0x0111, on: absAddr, to: [UInt8(brakeRaw >> 8), UInt8(brakeRaw & 0xFF)])
        let steerDeg = sin(elapsed * 0.4) * 18.0
        let steerSigned = Int16(clamping: Int((steerDeg * 10).rounded()))
        let steerBits = UInt16(bitPattern: steerSigned)
        await demoLink.updateRecord(0x0112, on: absAddr, to: [UInt8(steerBits >> 8), UInt8(steerBits & 0xFF)])

        let tcmAddr = ModuleAddress(request: 0x7E1, response: 0x7E9)
        await demoLink.updateRecord(0x0105, on: tcmAddr, to: [gear])
    }

#endif
    /// Runs `work` with a live `DiagnosticLink` regardless of transport (Demo, DoIP Ethernet, or live ELM327 CAN).
    func withActiveDiagnosticLink<T: Sendable>(
        _ work: @escaping @Sendable (any DiagnosticLink) async throws -> T
    ) async throws -> T {
        guard status.reachesModules, !isReplay else { throw TransportError.notConnected }
#if DEBUG
        if status == .demo {
            if demoLink == nil { demoLink = DemoModules.link(authorization: accessAuthorization) }
            return try await work(demoLink!)
        }
#endif
        if status == .ethernet, let doipLink {
            return try await work(doipLink)
        }
        guard status == .live else { throw TransportError.notConnected }
        return try await withCheckedThrowingContinuation { continuation in
            queuedProfileWork.append(QueuedLinkWork(
                run: { link in
                    do {
                        let value = try await work(link)
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                },
                fail: { continuation.resume(throwing: $0) }))
        }
    }

    /// Ends every queued request with `error`, so no caller waits on a connection that is gone.
    private func failQueuedProfileWork(_ error: any Error) {
        let waiting = queuedProfileWork
        queuedProfileWork = []
        for work in waiting { work.fail(error) }
    }

    func runProfileSweep(moduleAddress: ModuleAddress, deep: Bool = false) {
        guard status.reachesModules, !isReplay, !profileBuilder.isSweeping else { return }
        let isDemo = status == .demo
        let vin = resolvedVIN ?? vehicle.vin
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.withActiveDiagnosticLink { link in
                    await self.profileBuilder.runSweep(
                        moduleAddress: moduleAddress,
                        link: link,
                        vin: vin,
                        deep: deep,
                        isDemo: isDemo
                    )
                }
                self.profileBuilder.autoCorrelateDiscovered(for: moduleAddress) { self.profileReferenceSeries(for: $0) }
            } catch {
                self.notification = L10n.error(error)
            }
        }
    }

    func runProfileBoundedSweep(
        moduleAddress: ModuleAddress,
        service: DiscoveryService,
        start: UInt16,
        end: UInt16,
        samplesPerHit: Int
    ) async throws -> [DiscoveredRecord] {
        let isDemo = status == .demo
        return try await withActiveDiagnosticLink { link in
            try await self.profileBuilder.runBoundedSweep(
                moduleAddress: moduleAddress,
                service: service,
                start: start,
                end: end,
                samplesPerHit: samplesPerHit,
                link: link,
                isDemo: isDemo
            )
        }
    }

    func startProfileStimulus() {
        guard status.reachesModules, !isReplay, profileBuilder.activeStimulus?.status == .pending else { return }
#if DEBUG
        if status == .demo {
            if demoLink == nil { demoLink = DemoModules.link(authorization: accessAuthorization) }
            profileBuilder.startActiveStimulus(link: demoLink!, isDemo: true) { self.profileReferenceSeries(for: $0) }
            return
        }
#endif
        if status == .ethernet, let doipLink {
            profileBuilder.startActiveStimulus(link: doipLink, isDemo: false) { self.profileReferenceSeries(for: $0) }
        } else {
            Task { [weak self] in
                guard let self else { return }
                _ = try? await self.withActiveDiagnosticLink { link in
                    await MainActor.run {
                        self.profileBuilder.startActiveStimulus(link: link, isDemo: false) { self.profileReferenceSeries(for: $0) }
                    }
                    // Hold the physical module link open until the stimulus capture completes or cancels.
                    while await MainActor.run(body: { self.profileBuilder.activeStimulus != nil }) {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            }
        }
    }

    func confirmExperimentalWriteProbe() {
        guard let probe = profileBuilder.pendingWriteProbe else { return }
        profileBuilder.pendingWriteProbe = nil
        let vin = resolvedVIN ?? vehicle.vin
        let allowExp = allowExperimentalWriteDiscovery
        let ceiling = accessCeiling
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.withActiveDiagnosticLink { link in
                    await self.profileBuilder.executeExperimentalProbe(
                        probe,
                        link: link,
                        authorization: self.accessAuthorization,
                        auditLog: self.auditLog,
                        vin: vin,
                        allowExperimentalWriteDiscovery: allowExp,
                        accessCeiling: ceiling
                    )
                }
                self.refreshAuditRecords()
            } catch {
                self.notification = L10n.error(error)
            }
        }
    }

    func cancelExperimentalWriteProbe() {
        profileBuilder.pendingWriteProbe = nil
    }

    /// Resolves a reference telemetry series from live OBD-II history (by hex PID like "0C" or UDS mirror "F40C")
    /// for deterministic correlation and overlay plotting in the Profile Builder.
    func profileReferenceSeries(for referencePID: String?) -> (points: [ValidationPoint], label: String?, unit: String?) {
        guard let raw = referencePID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ([], nil, nil)
        }
        let clean = raw.uppercased().replacingOccurrences(of: "0X", with: "").filter { !$0.isWhitespace }
        let pidByte: UInt8?
        if clean.count == 4, clean.hasPrefix("F4") {
            pidByte = UInt8(clean.suffix(2), radix: 16)
        } else if clean.count == 2 {
            pidByte = UInt8(clean, radix: 16)
        } else {
            pidByte = nil
        }
        guard let pidByte, let metric = TelemetryMetric(pid: pidByte) else {
            return ([], nil, nil)
        }
        let samples = (history[metric] ?? []).map { ValidationPoint(timestamp: $0.timestamp, value: $0.value) }
        return (samples, "\(metric.name) (OBD \(String(format: "%02X", pidByte)))", metric.unit)
    }
}

/// Records whether queued link work began, so a link that never opened can be reported once.
private actor LinkWorkStarted {
    private(set) var value = false
    func mark() { value = true }
}
