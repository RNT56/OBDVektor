import Foundation
import XCTest

@testable import ApexCore

private final class CoverageTestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var timestamp = Date(timeIntervalSince1970: 1000)
  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return timestamp
  }
  func advance(_ seconds: TimeInterval) {
    lock.lock()
    defer { lock.unlock() }
    timestamp.addTimeInterval(seconds)
  }
}

private actor CoverageFixtureTransport: ELMTransport {
  var partial = false
  var throwStored = false
  var cancelStored = false
  let includeUnsupportedECU: Bool
  let permanentNRC: UInt8
  private var commands: [String] = []

  init(includeUnsupportedECU: Bool = false, permanentNRC: UInt8 = 0x11) {
    self.includeUnsupportedECU = includeUnsupportedECU
    self.permanentNRC = permanentNRC
  }
  func setPartial() { partial = true }
  func failStored(cancel: Bool = false) {
    throwStored = !cancel
    cancelStored = cancel
  }
  func sentCommands() -> [String] { commands }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    commands.append(command)
    switch command {
    case "ATZ": return "ELM327 v2.3\r>"
    case "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0": return "OK\r>"
    case "ATDP": return "ISO 15765-4 CAN\r>"
    case "0100":
      return "7E8 06 41 00 80 10 00 00\r7E9 06 41 00 80 00 00 00\r"
        + (includeUnsupportedECU ? "7EA 06 41 00 00 10 00 00\r" : "") + ">"
    case "0101":
      return partial ? "NO DATA\r>" : "7E8 06 41 01 81 07 21 20\r7E9 06 41 01 00 04 00 00\r>"
    case "010C": return "7E8 04 41 0C 0C 80\r>"
    case "03":
      if cancelStored { throw CancellationError() }
      if throwStored { throw TransportError.timedOut }
      return partial ? "7E9 02 43 00\r>" : "7E8 04 43 01 01 71\r7E9 02 43 00\r>"
    case "07": return partial ? "NO DATA\r>" : "7E8 02 47 00\r>"
    case "0A":
      return partial
        ? "7E8 02 4A 00\r>" : String(format: "7E8 03 7F 0A %02X\r7E9 02 4A 00\r>", permanentNRC)
    default: return "NO DATA\r>"
    }
  }
}

final class DiagnosticCoverageTests: XCTestCase {
  func testMultiECUScanDistinguishesEmptySuccessMissingResponseAndExplicitUnsupported() async throws
  {
    let transport = CoverageFixtureTransport(includeUnsupportedECU: true)
    let clock = CoverageTestClock()
    let session = ELM327Session(transport: transport, clock: { clock.now() })
    let result = try await session.initialize()
    XCTAssertEqual(result.diagnosticsScannedAt, clock.now())
    XCTAssertEqual(result.diagnosticCoverage.count, 12)
    XCTAssertEqual(coverage(result, "7E8", .stored)?.state, .success)
    XCTAssertEqual(coverage(result, "7E9", .stored)?.state, .success)
    XCTAssertEqual(result.codes.map(\.code), ["P0171"])
    XCTAssertEqual(coverage(result, "7E9", .pending)?.state, .noResponse)
    XCTAssertEqual(coverage(result, "7E8", .permanent)?.state, .unsupported)
    XCTAssertEqual(coverage(result, "7E8", .permanent)?.negativeResponseCode, 0x11)
    XCTAssertEqual(coverage(result, "7EA", .readiness)?.state, .unsupported)
    XCTAssertEqual(coverage(result, "7EA", .readiness)?.unsupportedByPIDBitmap, true)
    XCTAssertEqual(coverage(result, "7EA", .stored)?.state, .noResponse)
    let readiness = try XCTUnwrap(result.readinessCoverage.first { $0.ecu == "7E8" })
    XCTAssertEqual(readiness.milOn, true)
    XCTAssertEqual(readiness.reportedDTCCount, 1)
    XCTAssertEqual(readiness.monitors.first { $0.name == "Oxygen sensor" }?.complete, false)
    XCTAssertTrue(readiness.unsupportedMonitors.contains("Heated catalyst"))
    XCTAssertFalse(readiness.unsupportedMonitors.contains("Oxygen sensor"))
  }

  func testFailedRereadClearsCurrentClaimsAndPreservesPerServiceSuccessTime() async throws {
    let transport = CoverageFixtureTransport()
    let clock = CoverageTestClock()
    let session = ELM327Session(transport: transport, clock: { clock.now() })
    let initial = try await session.initialize()
    let priorScan = try XCTUnwrap(initial.diagnosticsScannedAt)
    clock.advance(60)
    await transport.setPartial()
    let partial = try await session.refreshDiagnostics()
    XCTAssertTrue(partial.codes.isEmpty)
    XCTAssertTrue(partial.monitors.isEmpty)
    XCTAssertNil(partial.milOn)
    XCTAssertNil(partial.reportedDTCCount)
    XCTAssertTrue(
      partial.readinessCoverage.allSatisfy {
        $0.state == .noResponse && $0.monitors.isEmpty && $0.unsupportedMonitors.isEmpty
      })
    XCTAssertEqual(coverage(partial, "7E8", .stored)?.state, .noResponse)
    XCTAssertEqual(coverage(partial, "7E8", .stored)?.lastSuccessAt, priorScan)
    XCTAssertEqual(coverage(partial, "7E9", .stored)?.lastSuccessAt, clock.now())
    XCTAssertEqual(coverage(partial, "7E8", .permanent)?.state, .success)
    XCTAssertEqual(coverage(partial, "7E9", .permanent)?.state, .noResponse)
    XCTAssertEqual(coverage(partial, "7E9", .permanent)?.lastSuccessAt, priorScan)
    XCTAssertEqual(partial.diagnosticsScannedAt, clock.now())
    let scannedAt = partial.diagnosticsScannedAt
    clock.advance(10)
    let polled = try await session.poll()
    XCTAssertEqual(polled.timestamp, clock.now())
    XCTAssertEqual(polled.diagnosticsScannedAt, scannedAt)
  }

  func testTransportFailureAndCancellationPropagateWithoutReusingOldFaults() async throws {
    let transport = CoverageFixtureTransport()
    let clock = CoverageTestClock()
    let session = ELM327Session(transport: transport, clock: { clock.now() })
    _ = try await session.initialize()
    clock.advance(20)
    await transport.failStored()
    do {
      _ = try await session.refreshDiagnostics()
      XCTFail("The original transport error must propagate")
    } catch TransportError.timedOut {}
    let commands = await transport.sentCommands()
    XCTAssertEqual(commands.last, "03")
    let failed = try await session.poll()
    XCTAssertTrue(failed.codes.isEmpty)
    XCTAssertEqual(coverage(failed, "7E8", .stored)?.state, .noResponse)
    XCTAssertEqual(
      coverage(failed, "7E8", .stored)?.lastSuccessAt, Date(timeIntervalSince1970: 1000))
    XCTAssertNil(coverage(failed, "7E8", .pending))
    await transport.failStored(cancel: true)
    do {
      _ = try await session.refreshDiagnostics()
      XCTFail("Cancellation must propagate")
    } catch is CancellationError {}
  }

  func testOtherNegativeResponseCodesDoNotProveUnsupported() async throws {
    let transport = CoverageFixtureTransport(permanentNRC: 0x12)
    let session = ELM327Session(transport: transport)
    let result = try await session.initialize()
    XCTAssertEqual(coverage(result, "7E8", .permanent)?.state, .noResponse)
    XCTAssertEqual(coverage(result, "7E8", .permanent)?.negativeResponseCode, 0x12)
    let legacy = OBDDecoder.messages("48 6B 10 7F 03 11 AA\r>")
    XCTAssertEqual(legacy.first?.ecu, "10")
    XCTAssertEqual(legacy.first?.bytes, [0x7F, 0x03, 0x11])
  }

  func testDieselReadinessUsesCompressionIgnitionMonitorFamily() throws {
    let status = try XCTUnwrap(
      OBDDecoder.readinessCoverage(.init(ecu: "7E8", bytes: [0x41, 0x01, 0, 0x0F, 0xEB, 0x40])))
    XCTAssertEqual(status.ignitionType, .compression)
    XCTAssertEqual(status.monitors.count, 9)
    XCTAssertTrue(status.unsupportedMonitors.isEmpty)
    XCTAssertEqual(status.monitors.first { $0.name == "Particulate filter" }?.complete, false)
    XCTAssertFalse(status.monitors.contains { $0.name == "Evaporative system" })
  }

  func testOlderSnapshotsDecodeWithUnknownDiagnosticCoverage() throws {
    let encoded = try JSONEncoder().encode(VehicleSnapshot())
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    for field in ["diagnosticCoverage", "readinessCoverage", "diagnosticsScannedAt"] {
      object.removeValue(forKey: field)
    }
    let decoded = try JSONDecoder().decode(
      VehicleSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    XCTAssertNil(decoded.diagnosticsScannedAt)
    XCTAssertTrue(decoded.diagnosticCoverage.isEmpty)
    XCTAssertTrue(decoded.readinessCoverage.isEmpty)
  }

  private func coverage(_ snapshot: VehicleSnapshot, _ ecu: String, _ service: DiagnosticService)
    -> ECUDiagnosticCoverage?
  {
    snapshot.diagnosticCoverage.first { $0.ecu == ecu && $0.service == service }
  }
}
