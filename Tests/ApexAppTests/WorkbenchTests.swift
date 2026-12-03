import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class WorkbenchTests: XCTestCase {
    func testDemoUsesAdvertisedMetricsAndFreshMeasurementTimes() async throws {
        let folder = temporaryArchive()
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: folder))
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertTrue(store.readings.isEmpty)

        store.selectedMetric = .referenceTorque
        let sparkProfile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first { $0.make == "Porsche" && $0.model.contains("911") })
        store.selectDemoVehicle(sparkProfile)
        XCTAssertEqual(store.status, .demo)
        XCTAssertEqual(store.selectedMetric, .rpm)
        XCTAssertTrue(store.vehicle.isDemo)
        XCTAssertEqual(store.vehicle.ecuAddresses, ["7E8"])
        XCTAssertEqual(Set(store.supportedMetrics.map(\.pid)), Set(store.rawReadings.map { $0.definition.id }))
        XCTAssertEqual(store.rawReadings.count, 20)
        XCTAssertEqual(store.lastUpdated, store.rawReadings.map(\.timestamp).max())
        XCTAssertGreaterThanOrEqual(store.history[.rpm]?.count ?? 0, 600)
        let first = try XCTUnwrap(store.history[.rpm]?.first?.timestamp)
        let last = try XCTUnwrap(store.history[.rpm]?.last?.timestamp)
        XCTAssertGreaterThan(last.timeIntervalSince(first), 299)

        let prior = store.lastUpdated
        try await waitUntil { store.lastUpdated != prior }
        XCTAssertEqual(store.lastUpdated, store.rawReadings.map(\.timestamp).max())
        let points = try XCTUnwrap(store.history[.rpm])
        XCTAssertEqual(Set(points.map(\.timestamp)).count, points.count)
        XCTAssertLessThanOrEqual(points.count, 4096)
        let latest = try XCTUnwrap(store.lastUpdated)
        XCTAssertTrue(points.allSatisfy { $0.timestamp >= latest.addingTimeInterval(-300) })
    }

    func testPauseResumeAndDisconnectCancelAcquisition() async throws {
        let folder = temporaryArchive()
        let store = Workbench(startInDemo: true, recordingArchive: RecordingArchive(directory: folder))
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        store.togglePause()
        let heldTimestamp = store.lastUpdated
        let heldReadings = store.readings
        try await Task.sleep(for: .milliseconds(650))
        XCTAssertEqual(store.lastUpdated, heldTimestamp)
        XCTAssertEqual(store.readings, heldReadings)
        XCTAssertEqual(store.sampleRate, 0)

        store.togglePause()
        try await waitUntil { store.lastUpdated != heldTimestamp }
        store.scanDiagnostics()
        XCTAssertTrue(store.isScanning)
        store.disconnect()
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.rawReadings.isEmpty)
        XCTAssertTrue(store.supportedMetrics.isEmpty)
        XCTAssertTrue(store.readiness.isEmpty)
        XCTAssertTrue(store.faults.isEmpty)
        XCTAssertNil(store.milOn)
        XCTAssertNil(store.lastUpdated)
        XCTAssertFalse(store.diagnosticsChecked)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertFalse(store.isScanning)
        XCTAssertNil(store.notification)
    }

    func testRecordingFlushAndReloadPreserveECUAndSourceTimestamps() async throws {
        let folder = temporaryArchive()
        let archive = RecordingArchive(directory: folder)
        let store = Workbench(startInDemo: false, recordingArchive: archive)
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        let sparkProfile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first { $0.make == "Porsche" && $0.model.contains("911") })
        store.selectDemoVehicle(sparkProfile)
        let initialTime = store.lastUpdated
        store.toggleRecording()
        try await waitUntil { store.lastUpdated != initialTime }
        store.toggleRecording()
        await store.flushRecordings()
        XCTAssertFalse(store.isRecording)
        XCTAssertEqual(store.unsavedSessionCount, 0)
        let session = try XCTUnwrap(store.sessions.first)
        XCTAssertTrue(session.isDemo)
        XCTAssertGreaterThanOrEqual(session.sampleCount, 2)
        let loaded = try await archive.load(filename: XCTUnwrap(session.filename))
        XCTAssertEqual(loaded.frames.count, session.sampleCount)
        XCTAssertTrue(loaded.frames.allSatisfy { $0.measurements?.count == 20 })
        let measurements = loaded.frames.flatMap { $0.measurements ?? [] }
        XCTAssertTrue(measurements.allSatisfy { $0.ecu == "7E8" })
        let firstSourceTime = try XCTUnwrap(loaded.frames.first?.measurements?.first?.timestamp)
        let lastSourceTime = try XCTUnwrap(loaded.frames.last?.measurements?.first?.timestamp)
        XCTAssertEqual(firstSourceTime.timeIntervalSince(try XCTUnwrap(initialTime)), 0, accuracy: 0.000001)
        XCTAssertEqual(lastSourceTime.timeIntervalSince(try XCTUnwrap(store.lastUpdated)), 0, accuracy: 0.000001)

        let reloaded = Workbench(startInDemo: false, recordingArchive: archive)
        defer { reloaded.shutdown() }
        try await waitUntil { reloaded.sessions.contains { $0.id == session.id } }
        XCTAssertEqual(reloaded.sessions.first?.sampleCount, session.sampleCount)
        XCTAssertTrue(reloaded.readings.isEmpty)
        XCTAssertEqual(reloaded.status, .disconnected)
    }

    func testCustomSensorRecordsItsIdentityAndActualFreshSamples() async throws {
        let folder = temporaryArchive()
        let suite = "VectorCustomSensorTests-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let archive = RecordingArchive(directory: folder)
        let store = Workbench(startInDemo: true, recordingArchive: archive, telemetryPreferences: preferences)
        defer {
            store.shutdown()
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        let sensor = try CustomSensorDefinition(name: "Speed in mph", pid: 0x0D, scale: 0.6213711922, unit: "mph")
        try store.addCustomSensor(sensor)
        try await waitUntil { !store.customSensorReadings.isEmpty }
        let first = try XCTUnwrap(store.customSensorReadings.first)
        store.toggleRecording()
        try await waitUntil { store.customSensorReadings.first?.timestamp != first.timestamp }
        store.toggleRecording()
        await store.flushRecordings()
        let session = try XCTUnwrap(store.sessions.first)
        let recording = try await archive.load(filename: XCTUnwrap(session.filename))
        let samples = recording.frames.flatMap { $0.measurements ?? [] }
        let custom = samples.filter { $0.customSensorID == sensor.id }
        XCTAssertGreaterThanOrEqual(custom.count, 2)
        XCTAssertTrue(custom.allSatisfy { $0.pid == 0x0D && $0.ecu == "7E8" && $0.unit == "mph" })
        XCTAssertEqual(Set(custom.map(\.timestamp)).count, custom.count)
        XCTAssertTrue(samples.contains { $0.pid == 0x0D && $0.customSensorID == nil && $0.unit == "km/h" })
        XCTAssertEqual(store.customSensorHistory[first.id]?.last?.timestamp, store.customSensorReadings.first?.timestamp)
    }

    func testDemoMonitorQueriesUseDiscoveredIDsAndResetOnDisconnect() throws {
        let folder = temporaryArchive()
        let store = Workbench(startInDemo: true, recordingArchive: RecordingArchive(directory: folder))
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        store.openMonitorTests()
        XCTAssertTrue(store.showMonitorTests)
        XCTAssertEqual(store.monitorDiscovery?.state, .available)
        let mid = try XCTUnwrap(store.selectedMonitorID)
        XCTAssertTrue(store.monitorDiscovery?.monitorIDs.contains(mid) == true)
        store.readMonitorTests(mid: mid)
        XCTAssertFalse(store.monitorResults.isEmpty)
        XCTAssertTrue(store.monitorResults.allSatisfy { $0.mid == mid && $0.ecu == "7E8" })
        XCTAssertNil(store.monitorError)
        store.disconnect()
        XCTAssertNil(store.monitorDiscovery)
        XCTAssertNil(store.selectedMonitorID)
        XCTAssertTrue(store.monitorResults.isEmpty)
        XCTAssertFalse(store.monitorLoading)
    }

    func testInvalidConnectionKeepsDemoUsableAndReportsFieldError() {
        let folder = temporaryArchive()
        let store = Workbench(startInDemo: true, recordingArchive: RecordingArchive(directory: folder))
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        }
        XCTAssertEqual(store.baudRate, 0)
        store.connectionMethod = .wifi
        store.tcpPort = "70000"
        store.connect()
        XCTAssertEqual(store.status, .demo)
        XCTAssertNotNil(store.connectionError)
        XCTAssertFalse(store.readings.isEmpty)
        store.disconnect()
        XCTAssertNil(store.connectionError)
    }

    private func temporaryArchive() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("VectorWorkbenchTests-\(UUID().uuidString)/Sessions", isDirectory: true)
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The app model did not reach the expected state within the deadline.", file: file, line: line)
    }
}
