import XCTest
import ApexCore
@testable import ApexApp

@MainActor
final class WorkshopDisplayUpgradeTests: XCTestCase {
    func testReportsPrivacyAndStructuredAnswers() throws {
        let vin = "1HGCM82633A004352"
        let result = VehicleCatalog.shared.identify(vin: vin)
        let redacted = try DiagnosticExports.vinData(result, hideVIN: true)
        XCTAssertFalse(String(decoding: redacted, as: UTF8.self).contains(vin))
        let identified = try DiagnosticExports.vinData(result, hideVIN: false)
        XCTAssertTrue(String(decoding: identified, as: UTF8.self).contains(vin))
        let report = DiagnosticExports.readinessRows([.init(ecu: "7E9", state: .noResponse, lastAttemptAt: Date())])
        let loaded = try XCTUnwrap(try JSONSerialization.jsonObject(with: DiagnosticExports.json(report)) as? [[String: Any]])
        XCTAssertTrue(loaded[0]["complete"] is NSNull)
        XCTAssertEqual(loaded[0]["coverage"] as? String, "noResponse")
        XCTAssertEqual(FaultClassification("B1200")?.generic, false)
        XCTAssertEqual(FaultClassification("P3400")?.generic, true)
        XCTAssertEqual(FaultClassification("P0301")?.area, "ignition system or misfire")
        XCTAssertNil(FaultClassification("B1200")?.area)
        let body = #"{"summary":"Check VIN 1HGCM82633A004352","severity":"uncertain","drivingAdvice":"Inspect","possibleCauses":["Sensor"],"nextChecks":["Check source"]}"#
        let answer = try XCTUnwrap(FindingExplanation.parse(body, vin: vin))
        XCTAssertFalse(answer.summary.contains(vin))
        XCTAssertNil(FindingExplanation.parse("Incomplete response", vin: nil))
    }

    func testIndependentDisplayUnitsAndFourChannelCustomSelection() throws {
        XCTAssertEqual(DisplayQuantity.convert(100, from: "kPa", to: "psi"), 14.5038, accuracy: 0.0001)
        XCTAssertEqual(DisplayQuantity.convert(1, from: "km", to: "ft"), 3280.84, accuracy: 0.01)
        XCTAssertEqual(DisplayQuantity.convert(212, from: "°F", to: "°C"), 100, accuracy: 0.001)
        let selection = TraceSelection()
        let custom = try CustomSensorDefinition(name: "Custom", pid: 0x14, byteWidth: 2)
        selection.reconcile(available: [.speed, .rpm, .coolant], preferred: [.speed, .rpm], custom: [custom])
        selection.toggle(.coolant)
        selection.toggle(signal: .custom(custom))
        XCTAssertEqual(selection.channels.count, 4)
        XCTAssertEqual(selection.channels.last?.signal, .custom(custom))
        selection.reconcile(available: [.rpm], preferred: [], custom: [custom])
        XCTAssertTrue(selection.channels.contains { $0.signal == .custom(custom) })
    }

    func testDemoThroughWorkbenchAndDirectFaultExport() async throws {
        let name = "OBDVektor.UpgradeTests." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences)
        defer { store.shutdown(); preferences.removePersistentDomain(forName: name) }
        store.openWorkshopDemo()
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        while !store.diagnosticsChecked && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(store.isReplay)
        XCTAssertTrue(store.canExportFaultRows)
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: DiagnosticExports.json(DiagnosticExports.faultRows(store))) as? [[String: Any]])
        XCTAssertEqual(rows.count, 8)
        XCTAssertEqual(Set(rows.compactMap { $0["ecu"] as? String }), ["7E8","7E9"])
        XCTAssertTrue(String(decoding: DiagnosticExports.faultText(store), as: UTF8.self).contains("P0301"))
    }
}
