import ApexCore
import Foundation
import XCTest
@testable import ApexApp

final class CaseLeanGuideTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_000)

    func testMarkedWindowKeepsOnlyMatchingObservedSamples() {
        let valid = sample(pid: 0x06, value: 12, second: 5)
        var wrongUnit = sample(pid: 0x06, value: 30, second: 6)
        wrongUnit.unit = "kPa"
        let measurements = [valid, valid,
                            sample(pid: 0x06, value: 90, second: 5, ecu: "7E9"),
                            sample(pid: 0x06, value: 99, second: -1),
                            sample(pid: 0x06, value: 99, second: 21),
                            sample(pid: 0x06, value: .nan, second: 8),
                            sample(pid: 0x06, value: 50, second: 9, customSensorID: UUID()),
                            wrongUnit, sample(pid: 0x07, value: 18, second: 5)]
        let window = window(condition: .idle, start: 0, end: 20, measurements: measurements)
        XCTAssertEqual(window.samples(pid: 0x06).count, 1)
        XCTAssertEqual(window.summary(pid: 0x06).mean, 12)
        XCTAssertTrue(window.hasBankOneTrims)
        XCTAssertEqual(window.samples(pid: 0x42).count, 0)
    }

    func testComparisonPreservesPerECUObservedChanges() throws {
        let idle = window(condition: .idle, start: 0, end: 20,
                          measurements: [sample(pid: 0x06, value: 12, second: 5),
                                         sample(pid: 0x06, value: 16, second: 15),
                                         sample(pid: 0x07, value: 20, second: 5)])
        let load = window(condition: .steadyLoad, start: 30, end: 50,
                          measurements: [sample(pid: 0x06, value: 5, second: 35),
                                         sample(pid: 0x07, value: 19, second: 35)])
        let comparison = try XCTUnwrap(CaseLeanGuideComparison(idle: idle, load: load, visit: visit()))
        XCTAssertEqual(comparison.meanChange(pid: 0x06), -9)
        XCTAssertEqual(comparison.meanChange(pid: 0x07), -1)
        XCTAssertNil(comparison.meanChange(pid: 0x05))

        var otherECU = load
        otherECU.ecu = "7E9"
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: otherECU, visit: visit()))
        var unconfirmed = load
        unconfirmed.prerequisitesConfirmed = false
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: unconfirmed, visit: visit()))
        var overlapping = load
        overlapping.startedAt = origin.addingTimeInterval(15)
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: overlapping, visit: visit()))
        var missingTrim = load
        missingTrim.measurements.removeAll { $0.pid == 0x07 }
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: missingTrim, visit: visit()))
    }

    func testCompressionIgnitionCannotBeApprovedByOperatorFlags() {
        let compression = visit(ignition: .compression)
        XCTAssertEqual(CaseLeanGuideWindow.applicability(visit: compression, ecu: "7E8"), .compression)
        XCTAssertFalse(CaseLeanGuideWindow.isApplicable(visit: compression, ecu: "7E8",
                                                       engineApplicabilityConfirmed: true))
        var idle = window(condition: .idle, start: 0, end: 20,
                          measurements: [sample(pid: 0x06, value: 12, second: 5), sample(pid: 0x07, value: 18, second: 5)])
        var load = window(condition: .steadyLoad, start: 30, end: 50,
                          measurements: [sample(pid: 0x06, value: 5, second: 35), sample(pid: 0x07, value: 16, second: 35)])
        idle.engineApplicabilityConfirmed = true
        load.engineApplicabilityConfirmed = true
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: load, visit: compression))
    }

    func testUnknownEngineRequiresSeparateConfirmationForEachPeriod() throws {
        let unknown = visit(ignition: nil)
        XCTAssertEqual(CaseLeanGuideWindow.applicability(visit: unknown, ecu: "7E8"), .unconfirmed)
        XCTAssertFalse(CaseLeanGuideWindow.isApplicable(visit: unknown, ecu: "7E8"))
        XCTAssertTrue(CaseLeanGuideWindow.isApplicable(visit: unknown, ecu: "7E8", engineApplicabilityConfirmed: true))
        var idle = window(condition: .idle, start: 0, end: 20,
                          measurements: [sample(pid: 0x06, value: 12, second: 5), sample(pid: 0x07, value: 18, second: 5)])
        var load = window(condition: .steadyLoad, start: 30, end: 50,
                          measurements: [sample(pid: 0x06, value: 5, second: 35), sample(pid: 0x07, value: 16, second: 35)])
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: load, visit: unknown))
        idle.engineApplicabilityConfirmed = true
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: load, visit: unknown))
        load.engineApplicabilityConfirmed = true
        XCTAssertNotNil(CaseLeanGuideComparison(idle: idle, load: load, visit: unknown))
        load.prerequisitesConfirmed = false
        XCTAssertNil(CaseLeanGuideComparison(idle: idle, load: load, visit: unknown))
    }

    func testApplicabilityPreservesFaultAndReadinessECUAttribution() {
        let spark = visit()
        XCTAssertTrue(CaseLeanGuideWindow.isApplicable(visit: spark, ecu: "7e8"))
        XCTAssertEqual(CaseLeanGuideWindow.applicability(visit: spark, ecu: "7E9"), .notReported)
        XCTAssertFalse(CaseLeanGuideWindow.isApplicable(visit: spark, ecu: "7E9", engineApplicabilityConfirmed: true))
        let failedReadiness = visit(ignition: .spark, readinessState: .noResponse)
        XCTAssertEqual(CaseLeanGuideWindow.applicability(visit: failedReadiness, ecu: "7E8"), .unconfirmed)
    }

    func testOlderWindowDoesNotInheritEngineConfirmationFromOtherPrerequisites() throws {
        var original = window(condition: .idle, start: 0, end: 20, measurements: [])
        original.engineApplicabilityConfirmed = true
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "engineApplicabilityConfirmed")
        let olderData = try JSONSerialization.data(withJSONObject: object)
        let restored = try JSONDecoder().decode(CaseLeanGuideWindow.self, from: olderData)
        XCTAssertTrue(restored.prerequisitesConfirmed)
        XCTAssertFalse(restored.engineApplicabilityConfirmed)
    }

    func testWindowRoundTripRetainsMarkedConditionAndEvidence() throws {
        let original = window(condition: .steadyLoad, start: 30, end: 50,
                              measurements: [sample(pid: 0x06, value: 5, second: 35)])
        let restored = try JSONDecoder().decode(CaseLeanGuideWindow.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored.id, original.id)
        XCTAssertEqual(restored.condition, .steadyLoad)
        XCTAssertEqual(restored.ecu, "7E8")
        XCTAssertEqual(restored.startedAt, original.startedAt)
        XCTAssertEqual(restored.endedAt, original.endedAt)
        XCTAssertTrue(restored.prerequisitesConfirmed)
        XCTAssertEqual(restored.summary(pid: 0x06).mean, 5)
        XCTAssertFalse(restored.hasBankOneTrims)
    }

    private func window(condition: CaseLeanCondition, start: TimeInterval, end: TimeInterval,
                        measurements: [RecordedMeasurement]) -> CaseLeanGuideWindow {
        CaseLeanGuideWindow(condition: condition, ecu: "7e8", startedAt: origin.addingTimeInterval(start),
                            endedAt: origin.addingTimeInterval(end), measurements: measurements,
                            prerequisitesConfirmed: true)
    }

    private func visit(ignition: OBDIgnitionType? = .spark,
                       readinessState: DiagnosticAvailabilityState = .success) -> DiagnosticCaseVisit {
        let readiness = ECUReadinessStatus(ecu: "7E8", state: readinessState, lastAttemptAt: origin,
                                           ignitionType: ignition)
        let snapshot = VehicleSnapshot(codes: [DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8")],
                                       readinessCoverage: [readiness])
        return DiagnosticCaseVisit(origin: .vehicle, vehicleName: "Test", identityOrigin: "test", snapshot: snapshot)
    }

    private func sample(pid: UInt8, value: Double, second: TimeInterval, ecu: String = "7E8",
                        customSensorID: UUID? = nil) -> RecordedMeasurement {
        RecordedMeasurement(pid: pid, name: "Captured", value: value, unit: "%", ecu: ecu,
                            timestamp: origin.addingTimeInterval(second), customSensorID: customSensorID)
    }
}
