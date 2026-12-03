import Foundation
import XCTest
@testable import ApexCore

final class TelemetryAcquisitionTests: XCTestCase {
    func testProgressiveStartupAllowsTelemetryBeforeOptionalInformation() async throws {
        let adapter = ProgressiveAcquisitionFixture()
        let session = ELM327Session(transport: adapter)
        let initial = try await session.initializeConnection()
        XCTAssertEqual(initial.supportedPIDs, [0x0C, 0x0D])
        let bootstrapCommands = await adapter.commands
        XCTAssertFalse(bootstrapCommands.contains("ATDP"))
        XCTAssertFalse(bootstrapCommands.contains("0902"))
        XCTAssertFalse(bootstrapCommands.contains("03"))
        let first = try await session.poll()
        XCTAssertEqual(first.readings.count, 2)
        _ = try await session.refreshNextVehicleInformation()
        _ = try await session.poll()
        _ = try await session.refreshNextVehicleInformation()
        _ = try await session.refreshNextVehicleInformation()
        let finished = try await session.refreshNextVehicleInformation()
        XCTAssertNil(finished)
        let commands = await adapter.commands
        XCTAssertLessThan(try XCTUnwrap(commands.firstIndex(of: "010C")),
                          try XCTUnwrap(commands.firstIndex(of: "ATDP")))
        XCTAssertEqual(commands.filter { $0.hasPrefix("09") }, ["0902", "0900"])
        await session.close()
    }

    func testPollPublishesSuccessfulMeasurementBeforeLaterRequestFails() async throws {
        let adapter = ProgressiveAcquisitionFixture(failSpeed: true)
        let session = ELM327Session(transport: adapter)
        _ = try await session.initializeConnection()
        let updates = ProgressiveUpdates()
        do {
            _ = try await session.poll { snapshot, custom in
                await updates.append(snapshot, custom: custom)
                // Awaiting a consumer must retain ownership of the request stream.
                do {
                    _ = try await session.poll()
                    await updates.markUnexpectedConcurrentRead()
                } catch DiagnosticError.sessionBusy {
                } catch {
                    await updates.markUnexpectedConcurrentRead()
                }
            }
            XCTFail("The second request should fail")
        } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
        let published = await updates.snapshots
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(published.first?.readings.first?.definition.id, 0x0C)
        XCTAssertEqual(published.first?.readings.first?.value, 2000)
        let concurrentRead = await updates.unexpectedConcurrentRead
        XCTAssertFalse(concurrentRead)
        let commands = await adapter.commands
        XCTAssertEqual(Array(commands.suffix(2)), ["010C", "010D"])
        await session.close()
    }

    func testPriorityVINReadConsumesPendingRequestExactlyOnce() async throws {
        let adapter = ProgressiveAcquisitionFixture()
        let session = ELM327Session(transport: adapter)
        _ = try await session.initializeConnection()
        let identity = try await session.refreshVehicleVIN()
        XCTAssertNil(identity.identity.vin)
        _ = try await session.refreshVehicleVIN()
        _ = try await session.refreshNextVehicleInformation()
        _ = try await session.refreshNextVehicleInformation()
        let done = try await session.refreshNextVehicleInformation()
        XCTAssertNil(done)
        let commands = await adapter.commands
        XCTAssertEqual(commands.filter { $0 == "0902" }.count, 1)
        XCTAssertLessThan(try XCTUnwrap(commands.firstIndex(of: "0902")),
                          try XCTUnwrap(commands.firstIndex(of: "ATDP")))
        await session.close()
    }

    func testInterruptedDiagnosticAttemptRetainsStoredCodesWithFreshCoverage() async throws {
        let adapter = InterruptedDiagnosticFixture()
        let time = AcquisitionTestClock()
        let session = ELM327Session(transport: adapter, clock: { time.now() })
        _ = try await session.initializeConnection()
        time.advance(5)
        let attemptedAt = time.now()
        do {
            _ = try await session.refreshDiagnostics()
            XCTFail("The pending code request should time out")
        } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
        let partial = await session.currentSnapshot()
        XCTAssertEqual(partial.codes.map(\.code), ["P0171"])
        XCTAssertEqual(partial.codes.first?.status, .stored)
        XCTAssertEqual(partial.diagnosticsScannedAt, attemptedAt)
        XCTAssertEqual(partial.timestamp, attemptedAt)
        XCTAssertEqual(partial.diagnosticCoverage.first { $0.service == .stored }?.state, .success)
        XCTAssertEqual(partial.diagnosticCoverage.first { $0.service == .pending }?.state, .noResponse)
        XCTAssertTrue(partial.diagnosticCoverage.allSatisfy { $0.lastAttemptAt == attemptedAt })
        XCTAssertFalse(partial.diagnosticCoverage.contains { $0.service == .permanent })
        await session.close()
    }

    func testSupplementalLayoutsDecodeSignedPressureOxygenAndInjectionTiming() {
        XCTAssertEqual(MetricDefinition.catalog.count, 92)
        XCTAssertEqual(Set(MetricDefinition.catalog.map(\.id)).count, 92)
        XCTAssertEqual(OBDDecoder.value(pid: 0x14, data: [200, 128]), 1)
        XCTAssertNil(OBDDecoder.value(pid: 0x14, data: [200]))
        XCTAssertEqual(OBDDecoder.value(pid: 0x24, data: [0x80, 0, 0x20, 0]), 1)
        XCTAssertNil(OBDDecoder.value(pid: 0x24, data: [0x80, 0]))
        XCTAssertEqual(OBDDecoder.value(pid: 0x32, data: [0xFF, 0xFC]), -1)
        XCTAssertEqual(OBDDecoder.value(pid: 0x3C, data: [0x03, 0xE8]), 60)
        XCTAssertEqual(OBDDecoder.value(pid: 0x54, data: [0x7F, 0xFF]), 0)
        XCTAssertEqual(OBDDecoder.value(pid: 0x55, data: [0x80, 0x80]), 0)
        XCTAssertEqual(OBDDecoder.value(pid: 0x5D, data: [0x69, 0x00]), 0)
    }

    func testFixedCustomDecoderHandlesEndianSignedAndBounds() throws {
        let signed = try CustomSensorDefinition(name: "Signed current", pid: 0x1E, byteWidth: 4, signed: true, scale: 0.1, offset: 2, unit: "A")
        XCTAssertEqual(try XCTUnwrap(signed.decode([0xFF, 0xFF, 0xFF, 0xFF])), 1.9, accuracy: 0.000001)
        XCTAssertNil(signed.decode([0xFF, 0xFF, 0xFF]))
        let little = try CustomSensorDefinition(name: "Little endian", pid: 0x1E, byteOffset: 1, byteWidth: 2, byteOrder: .littleEndian)
        XCTAssertEqual(little.decode([0, 0x34, 0x12]), 4660)
        XCTAssertThrowsError(try CustomSensorDefinition(name: "Invalid", pid: 0x1E, byteOffset: 31, byteWidth: 2))
        XCTAssertThrowsError(try CustomSensorDefinition(name: "Invalid", pid: 0x1E, byteWidth: 5))
        XCTAssertThrowsError(try CustomSensorDefinition(name: "Invalid", pid: 0))
        XCTAssertThrowsError(try CustomSensorDefinition(name: "Invalid", pid: 0x1E, scale: .infinity))
        XCTAssertThrowsError(try CustomSensorDefinition(name: "Invalid", pid: 0x1E, scale: 0))
        XCTAssertThrowsError(try signed.validate(supportedPIDs: [0x0C]))
        try signed.validate(supportedPIDs: [0x1E])
    }

    func testCustomDefinitionDecodingRevalidatesStoredFields() throws {
        let definition = try CustomSensorDefinition(name: "Sensor", pid: 0x1E)
        let data = try JSONEncoder().encode(definition)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload["byteWidth"] = 200
        let corrupt = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertThrowsError(try JSONDecoder().decode(CustomSensorDefinition.self, from: corrupt))
        XCTAssertEqual(try JSONDecoder().decode(CustomSensorDefinition.self, from: data), definition)
        XCTAssertFalse(Set(payload.keys).contains("command"))
        XCTAssertFalse(Set(payload.keys).contains("expression"))
    }

    func testPriorityPollingPreservesFairBackgroundAndPausesRequestedPID() async throws {
        let adapter = AcquisitionFixture()
        let session = ELM327Session(transport: adapter, protocolSelection: .can11_500)
        _ = try await session.initialize()
        try await session.configureAcquisition(priorityPIDs: [0x0C, 0x0D], pausedPIDs: [0x05], customSensors: [])
        let start = await adapter.commands.count
        for _ in 0..<4 {
            let before = await adapter.commands.count
            let snapshot = try await session.poll()
            let commands = Array(await adapter.commands.dropFirst(before))
            XCTAssertLessThanOrEqual(commands.count, 6)
            XCTAssertTrue(commands.contains("010C"))
            XCTAssertTrue(commands.contains("010D"))
            XCTAssertFalse(commands.contains("0105"))
            XCTAssertFalse(snapshot.readings.contains { $0.ecu == "7E9" && $0.definition.id != 0x0D })
        }
        let trace = await adapter.commands
        let polled = Set(trace.dropFirst(start))
        XCTAssertTrue(polled.contains("0104"))
        XCTAssertTrue(polled.contains("0111"))
        XCTAssertTrue(trace.contains("ATSP6"))
        XCTAssertFalse(trace.contains("ATSP0"))
        XCTAssertTrue(trace.allSatisfy(AdapterCommandPolicy.allows))
        await session.close()
    }

    func testPausedConnectionHeartbeatIsBoundedAndDetectsLoss() async throws {
        let adapter = AcquisitionFixture()
        let time = AcquisitionTestClock()
        let session = ELM327Session(transport: adapter, clock: { time.now() })
        _ = try await session.initialize()
        let before = await adapter.commands.count
        try await session.checkConnection()
        let unchanged = await adapter.commands.count
        XCTAssertEqual(unchanged, before)
        time.advance(4)
        try await session.checkConnection()
        let heartbeat = await adapter.commands
        XCTAssertEqual(heartbeat.count, before + 1)
        XCTAssertEqual(heartbeat.last, "0100")
        time.advance(4)
        await adapter.loseConnection()
        do {
            try await session.checkConnection()
            XCTFail("A paused connection must surface adapter loss.")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
        await session.close()
    }

    func testCustomSensorQueriesOnlyAdvertisedMode01AndKeepsECUSource() async throws {
        let adapter = AcquisitionFixture()
        let session = ELM327Session(transport: adapter)
        let initial = try await session.initialize()
        let custom = try CustomSensorDefinition(name: "Auxiliary signed value", pid: 0x1E, signed: true, scale: 2, offset: 1)
        try await session.configureAcquisition(priorityPIDs: [0x1E], pausedPIDs: initial.supportedPIDs.subtracting([0x1E]), customSensors: [custom])
        let snapshot = try await session.poll()
        let readings = await session.customReadings
        XCTAssertTrue(snapshot.readings.isEmpty)
        XCTAssertEqual(readings.count, 1)
        XCTAssertEqual(readings.first?.ecu, "7E8")
        XCTAssertEqual(readings.first?.value, -1)
        let trace = await adapter.commands
        XCTAssertEqual(trace.last, "011E")
        XCTAssertTrue(trace.allSatisfy(AdapterCommandPolicy.allows))
        XCTAssertFalse(trace.contains("04"))
        await session.close()
    }
}

private actor AcquisitionFixture: ELMTransport {
    private(set) var commands: [String] = []
    private var disconnected = false
    func loseConnection() { disconnected = true }
    private let pids: Set<UInt8> = [0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x10, 0x11, 0x1E]
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        commands.append(command)
        if disconnected { throw TransportError.disconnected }
        switch command {
        case "ATZ": return "ELM327 v2.3\r>"
        case "ATDP": return "ISO 15765-4 (CAN 11/500)\r>"
        case "0100": return support(pids, ecu: "7E8") + "\r" + support([0x0D], ecu: "7E9")
        case "0902", "0900": return "NO DATA\r>"
        case "03": return "7E8 02 43 00\r>"
        case "07": return "7E8 02 47 00\r>"
        case "0A": return "7E8 02 4A 00\r>"
        default:
            if command.hasPrefix("AT") { return "OK\r>" }
            guard command.hasPrefix("01"), let pid = UInt8(command.suffix(2), radix: 16) else { throw TransportError.prohibitedCommand }
            if pid == 0x0C { return "7E8 04 41 0C 1F 40\r7E9 04 41 0C FF FF\r>" }
            if pid == 0x0D { return "7E8 03 41 0D 58\r7E9 03 41 0D 57\r>" }
            if pid == 0x10 { return "7E8 04 41 10 03 E8\r>" }
            if pid == 0x1E { return "7E8 03 41 1E FF\r7E9 03 41 1E 10\r>" }
            return String(format: "7E8 03 41 %02X 80\r>", pid)
        }
    }
    private func support(_ values: Set<UInt8>, ecu: String) -> String {
        var mask: UInt32 = 0
        for pid in values where pid > 0 && pid <= 32 { mask |= 1 << (32 - UInt32(pid)) }
        return String(format: "%@ 06 41 00 %02X %02X %02X %02X", ecu, (mask >> 24) & 255, (mask >> 16) & 255, (mask >> 8) & 255, mask & 255)
    }
}

private final class AcquisitionTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        value.addTimeInterval(seconds)
    }
}

private actor ProgressiveUpdates {
    private(set) var snapshots: [VehicleSnapshot] = []
    private(set) var unexpectedConcurrentRead = false
    func append(_ snapshot: VehicleSnapshot, custom: [CustomSensorReading]) {
        snapshots.append(snapshot)
    }
    func markUnexpectedConcurrentRead() { unexpectedConcurrentRead = true }
}

private actor ProgressiveAcquisitionFixture: ELMTransport {
    private(set) var commands: [String] = []
    private let failSpeed: Bool
    init(failSpeed: Bool = false) { self.failSpeed = failSpeed }
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        commands.append(command)
        switch command {
        case "ATZ": return "ELM327 v2.3\r>"
        case "ATDP": return "CAN\r>"
        case "0100": return "7E8 06 41 00 00 18 00 00\r>"
        case "010C": return "7E8 04 41 0C 1F 40\r>"
        case "010D":
            if failSpeed { throw TransportError.timedOut }
            return "7E8 03 41 0D 58\r>"
        case "0902", "0900": return "NO DATA\r>"
        default:
            if command.hasPrefix("AT") { return "OK\r>" }
            throw TransportError.prohibitedCommand
        }
    }
}

private actor InterruptedDiagnosticFixture: ELMTransport {
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        switch command {
        case "ATZ": return "ELM327 v2.3\r>"
        case "0100": return "7E8 06 41 00 80 10 00 00\r>"
        case "0101": return "7E8 06 41 01 81 07 00 00\r>"
        case "03": return "7E8 03 43 01 71\r>"
        case "07": throw TransportError.timedOut
        default:
            if command.hasPrefix("AT") { return "OK\r>" }
            return "NO DATA\r>"
        }
    }
}
