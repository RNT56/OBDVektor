import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AssistantContextTests: XCTestCase {
    func testDemoSnapshotRetainsMeasurementUnitsTimesAndBoundedHistories() throws {
        let store = Workbench(startInDemo: true)
        defer { store.shutdown() }
        let snapshot = try AssistantContextBuilder.capture(store, includeVIN: false)
        let root = try object(snapshot)
        let measurements = try XCTUnwrap(root["current_measurements"] as? [[String: Any]])
        XCTAssertEqual(measurements.count, store.rawReadings.count)
        XCTAssertEqual(snapshot.measurementCount, store.rawReadings.count)
        for reading in store.rawReadings {
            let record = try XCTUnwrap(measurements.first { ($0["pid"] as? String) == String(format: "%02X", reading.definition.id) && ($0["ecu"] as? String) == reading.ecu })
            XCTAssertEqual(record["value"] as? Double, reading.value)
            XCTAssertEqual(record["unit"] as? String, reading.definition.unit)
            XCTAssertNotNil(record["measured_at"] as? String)
        }
        let histories = try XCTUnwrap(root["history"] as? [[String: Any]])
        XCTAssertEqual(histories.count, store.history.count)
        let rpm = try XCTUnwrap(histories.first { ($0["pid"] as? String) == "0C" })
        XCTAssertEqual(rpm["sample_count"] as? Int, store.history[.rpm]?.count)
        XCTAssertLessThanOrEqual((rpm["recent_samples"] as? [[String: Any]])?.count ?? 0, AssistantContextBuilder.historyPointLimit)
        XCTAssertGreaterThan(rpm["omitted_older_sample_count"] as? Int ?? 0, 0)
        XCTAssertLessThan(snapshot.json.utf8.count, AssistantController.contextByteLimit)
    }

    func testIdentifiersAreOptInAndDeviceConnectionDetailsStayLocal() async throws {
        let store = Workbench(startInDemo: false)
        defer { store.shutdown() }
        store.connect(using: AssistantVINFixture(), replay: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while store.status != .live && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.status, .live)
        store.selectedSerialPath = "/dev/cu.secret-serial-1234"
        store.tcpHost = "private-adapter.example"
        let vin = try XCTUnwrap(store.vehicle.vin)
        let redacted = try AssistantContextBuilder.capture(store, includeVIN: false)
        let payload = try object(redacted)
        XCTAssertEqual((payload["vehicle"] as? [String: Any])?["source"] as? String, "adapter_replay")
        XCTAssertEqual(payload["adapter_replay"] as? Bool, true)
        XCTAssertFalse(redacted.json.contains(vin))
        XCTAssertFalse(redacted.json.contains(store.selectedSerialPath))
        XCTAssertFalse(redacted.json.contains(store.tcpHost))
        XCTAssertFalse(redacted.includesVIN)
        let included = try AssistantContextBuilder.capture(store, includeVIN: true)
        XCTAssertTrue(included.json.contains(vin))
        XCTAssertTrue(included.includesVIN)
        XCTAssertFalse(included.json.contains(store.selectedSerialPath))
    }

    func testUnrequestedDataRemainsDistinctFromReadEmptyResults() throws {
        let store = Workbench(startInDemo: true)
        defer { store.shutdown() }
        let initial = try object(AssistantContextBuilder.capture(store, includeVIN: false))
        XCTAssertEqual((initial["freeze_frame"] as? [String: Any])?["state"] as? String, "not_requested")
        XCTAssertNil((initial["diagnostics"] as? [String: Any])?["reference_guidance"])
        XCTAssertEqual((initial["onboard_monitor_tests"] as? [String: Any])?["discovery"] as? String, "not_requested")
        store.readFreezeFrame()
        store.openMonitorTests()
        store.readMonitorTests(mid: try XCTUnwrap(store.selectedMonitorID))
        store.inspectSignal(0x0C)
        let inspected = try object(AssistantContextBuilder.capture(store, includeVIN: false))
        XCTAssertEqual((inspected["freeze_frame"] as? [String: Any])?["state"] as? String, "empty")
        XCTAssertEqual((inspected["onboard_monitor_tests"] as? [String: Any])?["discovery"] as? String, "available")
        XCTAssertFalse(((inspected["onboard_monitor_tests"] as? [String: Any])?["results"] as? [[String: Any]])?.isEmpty ?? true)
        XCTAssertEqual((inspected["raw_parameter"] as? [String: Any])?["simulated"] as? Bool, true)
        store.disconnect()
        let disconnected = try object(AssistantContextBuilder.capture(store, includeVIN: false))
        XCTAssertEqual(disconnected["connection_state"] as? String, "disconnected")
        XCTAssertTrue((disconnected["current_measurements"] as? [[String: Any]])?.isEmpty ?? false)
    }

    func testStoredFreezeFrameSeparatesRetrievalFromUnknownOccurrenceTime() async throws {
        let store = Workbench(startInDemo: false)
        defer { store.shutdown() }
        store.connect(using: AssistantVINFixture(), replay: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while store.status != .live && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.status, .live)
        store.readFreezeFrame()
        while store.freezeFrame == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let result = try XCTUnwrap(store.freezeFrame)
        XCTAssertEqual(result.state, .captured)
        let payload = try object(AssistantContextBuilder.capture(store, includeVIN: false))
        let freeze = try XCTUnwrap(payload["freeze_frame"] as? [String: Any])
        XCTAssertTrue(freeze["occurred_at"] is NSNull)
        XCTAssertNotNil(freeze["retrieved_at"] as? String)
        let frames = try XCTUnwrap(freeze["frames"] as? [[String: Any]])
        let readings = try XCTUnwrap(frames.first?["readings"] as? [[String: Any]])
        let reading = try XCTUnwrap(readings.first)
        XCTAssertEqual(reading["pid"] as? String, "0C")
        XCTAssertEqual(reading["value"] as? Double, 1726)
        XCTAssertTrue(reading["measured_at"] is NSNull)
        XCTAssertTrue(reading["age_seconds"] is NSNull)
        XCTAssertNotNil(reading["retrieved_at"] as? String)
        XCTAssertEqual(reading["timestamp_basis"] as? String, "retrieval_of_stored_ecu_data")
        let current = try XCTUnwrap(payload["current_measurements"] as? [[String: Any]])
        XCTAssertNotNil(current.first?["measured_at"] as? String)
        XCTAssertNotNil(current.first?["age_seconds"] as? Double)
        XCTAssertEqual((payload["vehicle"] as? [String: Any])?["source"] as? String, "adapter_replay")
        let diagnostics = try XCTUnwrap(payload["diagnostics"] as? [String: Any])
        let guidance = try XCTUnwrap(diagnostics["reference_guidance"] as? [String: Any])
        XCTAssertEqual(guidance["code"] as? String, "P0171")
        XCTAssertEqual(guidance["kind"] as? String, "reference_data")
        XCTAssertEqual(guidance["source_urls"] as? [String], LeanGuideReference.p0171.sources.map(\.absoluteString))
        let scopes = try XCTUnwrap(guidance["per_ecu"] as? [[String: Any]])
        XCTAssertEqual(scopes.first?["scope"] as? String, "unconfirmed")
        XCTAssertNil(scopes.first?["steps"])
    }

    func testP0171GuidanceUsesReportingECUIgnitionAndOmitsUnconfirmedProcedures() throws {
        let now = Date()
        let readiness = [
            ECUReadinessStatus(ecu: "7E8", state: .success, lastAttemptAt: now, ignitionType: .compression),
            ECUReadinessStatus(ecu: "7E9", state: .success, lastAttemptAt: now, ignitionType: .spark)
        ]
        let compression = AssistantContextBuilder.referenceGuidance(reportingECUs: ["7E8"], readiness: readiness)
        let compressionScopes = try XCTUnwrap(compression["per_ecu"] as? [[String: Any]])
        XCTAssertEqual(compressionScopes.count, 1)
        XCTAssertEqual(compressionScopes[0]["ecu"] as? String, "7E8")
        XCTAssertEqual(compressionScopes[0]["scope"] as? String, "compression")
        XCTAssertNil(compressionScopes[0]["steps"])
        let unknown = AssistantContextBuilder.referenceGuidance(reportingECUs: ["7EA"], readiness: readiness)
        let unknownScopes = try XCTUnwrap(unknown["per_ecu"] as? [[String: Any]])
        XCTAssertEqual(unknownScopes[0]["scope"] as? String, "unconfirmed")
        XCTAssertNil(unknownScopes[0]["steps"])
        let spark = AssistantContextBuilder.referenceGuidance(reportingECUs: ["7E9"], readiness: readiness)
        let sparkScopes = try XCTUnwrap(spark["per_ecu"] as? [[String: Any]])
        XCTAssertEqual(sparkScopes[0]["scope"] as? String, "spark")
        XCTAssertEqual(sparkScopes[0]["steps"] as? [String], LeanGuideReference.p0171.steps)
    }

    private func object(_ snapshot: AssistantContextSnapshot) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(snapshot.json.utf8)) as? [String: Any])
    }
}

private actor AssistantVINFixture: ELMTransport {
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        switch command {
        case "ATZ": return "ELM327"
        case "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0": return "OK"
        case "0100": return "7E8 06 41 00 00 10 00 00"
        case "010C": return "7E8 04 41 0C 1A F8"
        case "020000": return "7E8 07 42 00 00 00 10 00 00"
        case "020200": return "7E8 05 42 02 00 01 71"
        case "020C00": return "7E8 05 42 0C 00 1A F8"
        case "ATDP": return "ISO 15765-4 CAN"
        case "0902": return "7E8 10 14 49 02 01 31 48 47\r7E8 21 43 4D 38 32 36 33 33\r7E8 22 41 30 30 34 33 35 32"
        default: return "NO DATA"
        }
    }
}
