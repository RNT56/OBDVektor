import ApexCore
import Foundation

enum DiagnosticCaseOrigin: String, Codable, Sendable, CaseIterable {
    case vehicle, simulation, replay
}

struct DiagnosticCaseNote: Codable, Identifiable, Sendable {
    var id = UUID()
    var createdAt = Date()
    var text: String
}

struct DiagnosticCaseMarker: Codable, Identifiable, Sendable {
    var id = UUID()
    var timestamp: Date
    var label: String
}

struct DiagnosticCaseFaultReference: Codable, Identifiable, Sendable {
    var id: String { code }
    var code: String
    var titleEN: String
    var titleDE: String
    var sources: [URL]

    func title(language: AppLanguage = L10n.language) -> String {
        language == .german ? titleDE : titleEN
    }
}

/// A visit is the evidence as received. Later scans append another visit.
struct DiagnosticCaseVisit: Codable, Identifiable, Sendable {
    var id = UUID()
    var capturedAt = Date()
    var label = ""
    var origin: DiagnosticCaseOrigin
    var vehicleName: String
    var identityOrigin: String
    var snapshot: VehicleSnapshot
    var freezeFrame: FreezeFrameResult? = nil
    var monitorDiscovery: MonitorTestDiscovery? = nil
    var monitorResults: [OnboardMonitorResult] = []
    var monitorDiscoveryReadAt: Date? = nil
    var monitorResultsReadAt: Date? = nil
    /// The all-module scan that was on screen when the visit was captured, when there was one.
    var moduleScan: ModuleScanResult? = nil
    var trace: [RecordedMeasurement] = []
    var errors: [String] = []
    var markers: [DiagnosticCaseMarker] = []
    var connectionID: UUID? = nil
    var recordingID: UUID? = nil
    var leanWindows: [CaseLeanGuideWindow] = []
    var sameVehicleConfirmed = false
    var freezeFrameAttempted = false
    var freezeFramePending = false
    var freezeFrameError: String? = nil
    var faultReferences: [DiagnosticCaseFaultReference] = []
    var decoderVersion = "vector-obd-decoder-1"
    var contentVersion: String? = nil
    var guidanceVersion = "p0171-observation-1"

    var hasDiagnosticResponse: Bool {
        snapshot.diagnosticCoverage.contains { $0.state == .success }
    }

    mutating func captureReferences() {
        contentVersion = FaultReference.shared.contentRevision
        faultReferences = Set(snapshot.codes.map(\.code)).sorted().compactMap { code in
            guard let english = FaultReference.shared.entry(code: code, language: .english),
                  let german = FaultReference.shared.entry(code: code, language: .german) else { return nil }
            return DiagnosticCaseFaultReference(code: code, titleEN: english.title, titleDE: german.title,
                sources: Array(Set(english.sources + german.sources)).sorted { $0.absoluteString < $1.absoluteString })
        }
    }

    func faultTitle(code: String, language: AppLanguage = L10n.language) -> String {
        faultReferences.first { $0.code == code }?.title(language: language) ?? code
    }
}

struct DiagnosticCase: Codable, Identifiable, Sendable {
    var schemaVersion = 1
    var id = UUID()
    var title: String
    var symptom: String
    var createdAt = Date()
    var updatedAt = Date()
    var revision = 0
    var visits: [DiagnosticCaseVisit] = []
    var notes: [DiagnosticCaseNote] = []
    var outcome = ""
    var exampleVersion: Int? = nil

    func matchesSearch(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if [title, symptom, outcome].contains(where: { $0.localizedStandardContains(query) }) { return true }
        if notes.contains(where: { $0.text.localizedStandardContains(query) }) { return true }
        return visits.contains { visit in
            visit.vehicleName.localizedStandardContains(query)
                || visit.label.localizedStandardContains(query)
                || visit.snapshot.codes.contains { $0.code.localizedStandardContains(query) }
        }
    }

    /// The local archive retains identity. Shared copies require explicit identifier opt-in.
    @MainActor
    func redactedForExport(includeIdentifiers: Bool = false) throws -> DiagnosticCase {
        guard !includeIdentifiers else { return self }
        var copy = self
        for index in copy.visits.indices {
            copy.visits[index].snapshot.identity.vin = nil
            copy.visits[index].snapshot.identity.information.removeAll { $0.kind != .ecuName }
            // Module records are stored as bytes, which the text scrubbing below cannot see:
            // the VIN (F190) and serial number (F18C) are removed from the saved scan here.
            if let scan = copy.visits[index].moduleScan {
                let modules = scan.modules.map { module -> ScannedModule in
                    var stripped = module
                    stripped.identification.removeAll { $0.did == 0xF190 || $0.did == 0xF18C }
                    return stripped
                }
                copy.visits[index].moduleScan = ModuleScanResult(
                    modules: modules, startedAt: scan.startedAt, completedAt: scan.completedAt, probedAddresses: scan.probedAddresses,
                    totalAddresses: scan.totalAddresses, isComplete: scan.isComplete, flowControlConfigured: scan.flowControlConfigured)
            }
        }
        let knownVINs = Set(visits.compactMap { $0.snapshot.identity.vin })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let text = String(decoding: try encoder.encode(copy), as: UTF8.self)
        let scrubbed = try AssistantPrivacy.redactJSON(text, knownVINs: knownVINs)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(DiagnosticCase.self, from: Data(scrubbed.utf8))
    }
}

enum DiagnosticCaseIdentityMatch: String, Sendable {
    case sameVehicle, needsConfirmation, differentVehicle, differentSource
}

enum DiagnosticCaseFaultChangeState: String, Sendable {
    case stillReported, newlyReported, noLongerReported, notRechecked, reportedWithUnknownBaseline
}

struct DiagnosticCaseFaultChange: Identifiable, Sendable {
    var id: String { "\(ecu):\(status.rawValue):\(code)" }
    let code: String
    let ecu: String
    let status: DiagnosticStatus
    let state: DiagnosticCaseFaultChangeState
}

enum DiagnosticCaseReadinessChangeState: String, Sendable {
    case becameComplete, becameIncomplete, unchangedComplete, unchangedIncomplete, newlyObserved, notRechecked
}

struct DiagnosticCaseReadinessChange: Identifiable, Sendable {
    var id: String { "\(ecu):\(name)" }
    let ecu: String
    let name: String
    let state: DiagnosticCaseReadinessChangeState
}

struct DiagnosticCaseComparison: Sendable {
    let identity: DiagnosticCaseIdentityMatch
    let faultChanges: [DiagnosticCaseFaultChange]
    let readinessChanges: [DiagnosticCaseReadinessChange]

    init(baseline: DiagnosticCaseVisit, followUp: DiagnosticCaseVisit, confirmedSameVehicle: Bool = false) {
        if baseline.origin != followUp.origin {
            identity = .differentSource
        } else if let first = baseline.snapshot.identity.vin, let second = followUp.snapshot.identity.vin {
            identity = first.uppercased() == second.uppercased() ? .sameVehicle : .differentVehicle
        } else {
            identity = confirmedSameVehicle || followUp.sameVehicleConfirmed ? .sameVehicle : .needsConfirmation
        }
        guard identity == .sameVehicle else {
            faultChanges = []
            readinessChanges = []
            return
        }
        let before = baseline.snapshot
        let after = followUp.snapshot
        func answered(_ snapshot: VehicleSnapshot, ecu: String, status: DiagnosticStatus) -> Bool {
            snapshot.diagnosticCoverage.contains { $0.ecu == ecu && $0.service.status == status && $0.state == .success }
        }
        let allCodes = Dictionary((before.codes + after.codes).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeCodes = Set(before.codes.map(\.id))
        let afterCodes = Set(after.codes.map(\.id))
        faultChanges = allCodes.values.sorted { $0.id < $1.id }.map { code in
            let state: DiagnosticCaseFaultChangeState
            if !answered(after, ecu: code.ecu, status: code.status) {
                state = .notRechecked
            } else if afterCodes.contains(code.id) {
                if beforeCodes.contains(code.id) { state = .stillReported }
                else { state = answered(before, ecu: code.ecu, status: code.status) ? .newlyReported : .reportedWithUnknownBaseline }
            } else {
                state = .noLongerReported
            }
            return DiagnosticCaseFaultChange(code: code.code, ecu: code.ecu, status: code.status, state: state)
        }
        let previous = before.readinessCoverage.filter { $0.state == .success }.flatMap(\.monitors)
        let current = after.readinessCoverage.filter { $0.state == .success }.flatMap(\.monitors)
        let previousMap = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentMap = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let monitors = Dictionary((previous + current).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        readinessChanges = monitors.values.sorted { $0.id < $1.id }.map { monitor in
            let state: DiagnosticCaseReadinessChangeState
            if let latest = currentMap[monitor.id] {
                if let original = previousMap[monitor.id] {
                    if original.complete == latest.complete { state = latest.complete ? .unchangedComplete : .unchangedIncomplete }
                    else { state = latest.complete ? .becameComplete : .becameIncomplete }
                } else { state = .newlyObserved }
            } else { state = .notRechecked }
            return DiagnosticCaseReadinessChange(ecu: monitor.ecu, name: monitor.name, state: state)
        }
    }
}
