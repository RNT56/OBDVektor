import ApexCore
import CryptoKit
import Foundation

struct FindingExplanation: Codable, Equatable {
    let summary: String
    let severity: String
    let drivingAdvice: String
    let possibleCauses: [String]
    let nextChecks: [String]
    var vehicleNotes: String? = nil
    var confidence: String? = nil

    @MainActor static func parse(_ output: String, vin: String?) -> Self? {
        guard output.utf8.count <= 24_000 else { return nil }
        var body = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("\u{60}\u{60}\u{60}"), body.hasSuffix("\u{60}\u{60}\u{60}"), let line = body.firstIndex(of: "\n") {
            body = String(body[body.index(after: line)...].dropLast(3))
        }
        let safe = AssistantPrivacy.redact(body, knownVINs: Set([vin].compactMap { $0 }))
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(safe.utf8)),
              !value.summary.isEmpty, !value.severity.isEmpty, !value.drivingAdvice.isEmpty,
              value.nextChecks.count <= 12, value.possibleCauses.count <= 12,
              value.lines.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 2000 }) else { return nil }
        return value
    }

    var lines: [String] { [summary, severity, drivingAdvice] + possibleCauses + nextChecks + [vehicleNotes, confidence].compactMap { $0 } }
}

struct SavedFindingExplanation: Codable {
    let explanation: FindingExplanation
    let model: String
    let date: Date

    var export: [String: Any] {
        ["summary": explanation.summary, "severity": explanation.severity, "drivingAdvice": explanation.drivingAdvice,
         "possibleCauses": explanation.possibleCauses, "nextChecks": explanation.nextChecks,
         "vehicleNotes": explanation.vehicleNotes as Any? ?? NSNull(), "confidence": explanation.confidence as Any? ?? NSNull(),
         "from": model, "savedAt": date.ISO8601Format()]
    }
}

enum FindingExplanationKey {
    static func make(identity: String, fault: VehicleFault, language: AppLanguage) -> String {
        let bytes = Data([identity, fault.ecu, fault.code, language.rawValue].joined(separator: "|").utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}
