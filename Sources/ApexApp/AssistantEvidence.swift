import ApexCore
import Foundation

struct AssistantAnswerEvidence: Identifiable, Sendable {
    let id = UUID()
    var snapshot: AssistantContextSnapshot
    let providerName: String
    let modelName: String
    let modelID: String?
    var vinSharingEnabled: Bool
    var identifiersRemoved = false

    init(snapshot: AssistantContextSnapshot, providerName: String, modelName: String,
         modelID: String? = nil, vinSharingEnabled: Bool, identifiersRemoved: Bool = false) {
        self.snapshot = snapshot
        self.providerName = providerName
        self.modelName = modelName
        self.modelID = modelID
        self.vinSharingEnabled = vinSharingEnabled
        self.identifiersRemoved = identifiersRemoved
    }

    var sourceLabel: String {
        let key: String
        switch snapshot.source {
        case "archived_vehicle", "archived_simulation", "archived_replay": key = "context.saved"
        case "simulated": key = "context.demo"
        case "adapter_replay": key = "context.replay"
        case "live": key = "context.live"
        default: key = "context.disconnected"
        }
        return AssistantCopy.text(key)
    }

    func hasNewerMeasurements(_ currentTime: Date?) -> Bool {
        guard let currentTime else { return false }
        guard let captured = snapshot.latestMeasurementAt else { return true }
        return currentTime > captured
    }

    func hasNewerDiagnostics(_ currentTime: Date?) -> Bool {
        guard let currentTime else { return false }
        guard let captured = snapshot.diagnosticsScannedAt else { return true }
        return currentTime > captured
    }

    @MainActor
    mutating func removeVINs(knownVINs: Set<String>) throws {
        guard vinSharingEnabled else { return }
        let json = try AssistantPrivacy.redactJSON(snapshot.json, knownVINs: knownVINs)
        snapshot = AssistantContextSnapshot(json: json, capturedAt: snapshot.capturedAt,
            measurementCount: snapshot.measurementCount, historySignalCount: snapshot.historySignalCount,
            includesVIN: false, source: snapshot.source, latestMeasurementAt: snapshot.latestMeasurementAt,
            acquisitionPaused: snapshot.acquisitionPaused, diagnosticsScannedAt: snapshot.diagnosticsScannedAt)
        vinSharingEnabled = false
        identifiersRemoved = true
    }
}
