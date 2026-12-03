import ApexCore
import Foundation

enum CaseLeanCondition: String, Codable, CaseIterable, Sendable {
    case idle
    case steadyLoad

    var title: String { LeanGuideCopy.text("condition." + rawValue) }
}

enum CaseLeanApplicability: String, Equatable, Sendable {
    case spark
    case compression
    case unconfirmed
    case notReported

    var explanation: String { LeanGuideCopy.text("applicability." + rawValue) }
}

struct LeanGuideReferenceContent: Sendable {
    let applicability: String
    let prerequisites: [String]
    let steps: [String]
    let sources: [URL]
}

enum LeanGuideReference {
    static var p0171: LeanGuideReferenceContent {
        LeanGuideReferenceContent(
            applicability: LeanGuideCopy.text("applicability"),
            prerequisites: [LeanGuideCopy.text("prerequisite.saved"),
                            LeanGuideCopy.text("prerequisite.control"),
                            LeanGuideCopy.text("prerequisite.capture")],
            steps: [LeanGuideCopy.text("step.idle"), LeanGuideCopy.text("step.load"),
                    LeanGuideCopy.text("step.compare"), LeanGuideCopy.text("step.followup")],
            sources: FaultReference.shared.entry(code: "P0171")?.sources ?? [])
    }
}

enum LeanGuideCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "LeanGuide") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

/// A user marks the operating condition of an observed interval. The label does not infer engine state.
struct CaseLeanGuideWindow: Identifiable, Codable, Sendable {
    static let captureDuration: TimeInterval = 20
    static let supportedPIDs: Set<UInt8> = [0x04, 0x05, 0x06, 0x07, 0x0C, 0x0D]

    var id: UUID
    var condition: CaseLeanCondition
    var ecu: String
    var startedAt: Date
    var endedAt: Date
    var capturedAt: Date
    var measurements: [RecordedMeasurement]
    var prerequisitesConfirmed: Bool
    var engineApplicabilityConfirmed: Bool

    init(id: UUID = UUID(), condition: CaseLeanCondition, ecu: String,
         startedAt: Date, endedAt: Date, capturedAt: Date = Date(),
         measurements: [RecordedMeasurement], prerequisitesConfirmed: Bool = false,
         engineApplicabilityConfirmed: Bool = false) {
        self.id = id
        self.condition = condition
        self.ecu = ecu.uppercased()
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.capturedAt = capturedAt
        self.measurements = measurements
        self.prerequisitesConfirmed = prerequisitesConfirmed
        self.engineApplicabilityConfirmed = engineApplicabilityConfirmed
    }

    private enum CodingKeys: String, CodingKey {
        case id, condition, ecu, startedAt, endedAt, capturedAt, measurements
        case prerequisitesConfirmed, engineApplicabilityConfirmed
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        condition = try values.decode(CaseLeanCondition.self, forKey: .condition)
        ecu = try values.decode(String.self, forKey: .ecu)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        endedAt = try values.decode(Date.self, forKey: .endedAt)
        capturedAt = try values.decode(Date.self, forKey: .capturedAt)
        measurements = try values.decode([RecordedMeasurement].self, forKey: .measurements)
        prerequisitesConfirmed = try values.decodeIfPresent(Bool.self, forKey: .prerequisitesConfirmed) ?? false
        engineApplicabilityConfirmed = try values.decodeIfPresent(Bool.self, forKey: .engineApplicabilityConfirmed) ?? false
    }

    static func reportingECUs(snapshot: VehicleSnapshot, freezeFrame: FreezeFrameResult?) -> [String] {
        let codes = snapshot.codes.filter { $0.code.uppercased() == "P0171" }.map(\.ecu)
        let frames = freezeFrame?.frames.filter { $0.triggerCode.uppercased() == "P0171" }.map(\.ecu) ?? []
        return Array(Set((codes + frames).map { $0.uppercased() })).sorted()
    }

    static func applicability(readiness: [ECUReadinessStatus], ecu: String, reportsP0171: Bool) -> CaseLeanApplicability {
        guard reportsP0171 else { return .notReported }
        let matchingReadiness = readiness.filter { $0.ecu.uppercased() == ecu.uppercased() }
        if matchingReadiness.contains(where: { $0.ignitionType == .compression }) { return .compression }
        return matchingReadiness.contains(where: { $0.state == .success && $0.ignitionType == .spark }) ? .spark : .unconfirmed
    }

    static func applicability(snapshot: VehicleSnapshot, freezeFrame: FreezeFrameResult?, ecu: String) -> CaseLeanApplicability {
        applicability(readiness: snapshot.readinessCoverage, ecu: ecu,
                      reportsP0171: reportingECUs(snapshot: snapshot, freezeFrame: freezeFrame).contains(ecu.uppercased()))
    }

    static func applicability(visit: DiagnosticCaseVisit, ecu: String) -> CaseLeanApplicability {
        applicability(snapshot: visit.snapshot, freezeFrame: visit.freezeFrame, ecu: ecu)
    }

    static func isApplicable(visit: DiagnosticCaseVisit, ecu: String, engineApplicabilityConfirmed: Bool = false) -> Bool {
        switch applicability(visit: visit, ecu: ecu) {
        case .spark: true
        case .unconfirmed: engineApplicabilityConfirmed
        case .compression, .notReported: false
        }
    }

    /// Validate saved samples again on inspection so imported evidence cannot mix channels or intervals.
    func samples(pid: UInt8) -> [RecordedMeasurement] {
        guard Self.supportedPIDs.contains(pid), startedAt <= endedAt,
              let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else { return [] }
        var timestamps = Set<Date>()
        return measurements.filter {
            $0.customSensorID == nil && $0.pid == pid && $0.ecu.uppercased() == ecu.uppercased()
                && $0.unit == definition.unit && $0.value.isFinite
                && $0.timestamp >= startedAt && $0.timestamp <= endedAt
        }.sorted { $0.timestamp < $1.timestamp }.filter { timestamps.insert($0.timestamp).inserted }
    }

    func summary(pid: UInt8) -> SessionWindowStatistics {
        SessionWindowStatistics(samples(pid: pid)[...])
    }

    var hasBankOneTrims: Bool { !samples(pid: 0x06).isEmpty && !samples(pid: 0x07).isEmpty }
}

struct CaseLeanGuideComparison: Sendable {
    let idle: CaseLeanGuideWindow
    let load: CaseLeanGuideWindow

    /// Windows come from one visit. Each must preserve an independently marked period from the same ECU.
    init?(idle: CaseLeanGuideWindow, load: CaseLeanGuideWindow, visit: DiagnosticCaseVisit) {
        guard idle.condition == .idle, load.condition == .steadyLoad,
              idle.ecu.uppercased() == load.ecu.uppercased(),
              idle.prerequisitesConfirmed, load.prerequisitesConfirmed,
              CaseLeanGuideWindow.isApplicable(visit: visit, ecu: idle.ecu,
                  engineApplicabilityConfirmed: idle.engineApplicabilityConfirmed),
              CaseLeanGuideWindow.isApplicable(visit: visit, ecu: load.ecu,
                  engineApplicabilityConfirmed: load.engineApplicabilityConfirmed),
              idle.hasBankOneTrims, load.hasBankOneTrims,
              idle.endedAt < load.startedAt || load.endedAt < idle.startedAt else { return nil }
        self.idle = idle
        self.load = load
    }

    func meanChange(pid: UInt8) -> Double? {
        guard let before = idle.summary(pid: pid).mean, let after = load.summary(pid: pid).mean else { return nil }
        return after - before
    }
}
