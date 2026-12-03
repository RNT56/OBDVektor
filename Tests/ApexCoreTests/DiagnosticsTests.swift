import XCTest

@testable import ApexCore

final class DiagnosticsTests: XCTestCase {
  func testPhysicalScalingAndTruncatedWords() {
    XCTAssertEqual(OBDDecoder.value(pid: 0x0C, data: [0x1A, 0xF8]), 1726)
    XCTAssertEqual(OBDDecoder.value(pid: 0x05, data: [130]), 90)
    XCTAssertEqual(OBDDecoder.value(pid: 0x06, data: [128]), 0)
    XCTAssertEqual(OBDDecoder.value(pid: 0x42, data: [0x36, 0xB0]), 14)
    XCTAssertNil(OBDDecoder.value(pid: 0x0C, data: [0xFF]))
  }
  func testCANSingleFrameKeepsDistinctECUs() {
    let messages = OBDDecoder.messages(
      "010C\rSEARCHING...\r7E8 04 41 0C 1A F8 00 00 00\r7E9 04 41 0C 0C 80 00 00 00\r>")
    XCTAssertEqual(messages.map(\.ecu), ["7E8", "7E9"])
    XCTAssertEqual(messages.map(\.bytes), [[0x41, 0x0C, 0x1A, 0xF8], [0x41, 0x0C, 0x0C, 0x80]])
  }
  func testVINReassemblesInterleavedISOFrames() {
    let text =
      "7E8 10 14 49 02 01 31 44 34\r7E9 03 41 0D 00\r7E8 21 47 50 30 30 52 35 35\r7E8 22 42 31 32 33 34 35 36\r>"
    XCTAssertEqual(OBDDecoder.vin(OBDDecoder.messages(text)), "1D4GP00R55B123456")
    XCTAssertNil(
      OBDDecoder.vin(OBDDecoder.messages(text.replacingOccurrences(of: "7E8 21", with: "7E8 23"))))
  }
  func testELMFormattedVIN() {
    XCTAssertEqual(
      OBDDecoder.vin(
        OBDDecoder.messages(
          "014\r0: 49 02 01 31 44 34\r1: 47 50 30 30 52 35 35\r2: 42 31 32 33 34 35 36\r>")),
      "1D4GP00R55B123456")
  }
  func testLegacyHeadersAndChecksum() {
    let messages = OBDDecoder.messages(
      "48 6B 10 41 00 BE 3E B8 11 FA\r48 6B 18 41 00 80 10 80 00 C0\r>")
    XCTAssertEqual(messages.map(\.ecu), ["10", "18"])
    let supported = OBDDecoder.supportedPIDs(messages, base: 0)
    XCTAssertTrue(supported.contains(1))
    XCTAssertTrue(supported.contains(0x20))
    XCTAssertFalse(supported.contains(2))
  }
  func testDTCPairsAndCANCount() {
    let legacy = OBDDecoder.messages("43 01 71 03 00 00 00\r>")
    XCTAssertEqual(OBDDecoder.codes(legacy, status: .stored).map(\.code), ["P0171", "P0300"])
    let can = OBDDecoder.messages("7E8 06 43 02 01 71 03 00 00\r>")
    XCTAssertEqual(OBDDecoder.codes(can, status: .stored).map(\.code), ["P0171", "P0300"])
    XCTAssertTrue(OBDDecoder.codes(OBDDecoder.messages("7E8 02 43 00\r>"), status: .stored).isEmpty)
    XCTAssertTrue(
      OBDDecoder.codes(OBDDecoder.messages("7E8 04 43 02 01 71\r>"), status: .stored).isEmpty)
  }
  func testReadinessOnlyIncludesSupportedMonitors() throws {
    let result = try XCTUnwrap(
      OBDDecoder.readiness(.init(ecu: "7E8", bytes: [0x41, 0x01, 0x82, 0x37, 0xA1, 0x20])))
    XCTAssertTrue(result.mil)
    XCTAssertEqual(result.count, 2)
    XCTAssertEqual(result.monitors.count, 6)
    XCTAssertEqual(result.monitors.first { $0.name == "Misfire" }?.complete, false)
    XCTAssertEqual(result.monitors.first { $0.name == "Oxygen sensor" }?.complete, false)
    XCTAssertEqual(result.monitors.first { $0.name == "Catalyst" }?.complete, true)
    XCTAssertNil(result.monitors.first { $0.name == "Evaporative system" })
  }
  func testMalformedFramesCannotInventReadings() {
    for response in [
      "NO DATA\r>", "CAN ERROR\r>", "7E8 06 41 0C 1A\r>", "7E8 10 14 49 02 01\r7E8 22 31 32 33\r>",
    ] {
      XCTAssertTrue(OBDDecoder.messages(response).isEmpty)
    }
  }
}

private actor FixtureELMTransport: ELMTransport {
  private var commands: [String] = []
  private let rawOnly: Bool
  private var connected = true
  private var rpmResponding = true
  init(rawOnly: Bool = false) { self.rawOnly = rawOnly }
  func disconnect() { connected = false }
  func setRPMResponding(_ value: Bool) { rpmResponding = value }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    guard connected else { throw DiagnosticError.vehicleUnavailable }
    commands.append(command)
    switch command {
    case "ATZ": return "ELM327 v2.3\r>"
    case "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0": return "OK\r>"
    case "ATDP": return "ISO 15765-4 (CAN 11/500)\r>"
    case "0100": return rawOnly ? "7E8 06 41 00 00 00 40 00\r>" : "7E8 06 41 00 80 10 00 00\r>"
    case "0101": return "7E8 06 41 01 00 07 00 00\r>"
    case "010C": return rpmResponding ? "7E8 04 41 0C 0C 80\r>" : "NO DATA\r>"
    case "07": return "7E8 02 47 00\r>"
    case "0A": return "7E8 02 4A 00\r>"
    default: return "NO DATA\r>"
    }
  }
  func sentCommands() -> [String] { commands }
}

extension DiagnosticsTests {
  func testSessionAdaptsToCapabilitiesAndTracksUnavailableDiagnostics() async throws {
    let transport = FixtureELMTransport()
    let session = ELM327Session(transport: transport)
    let initial = try await session.initialize()
    XCTAssertEqual(initial.supportedPIDs, [1, 0x0C])
    XCTAssertEqual(initial.identity.ecuAddresses, ["7E8"])
    XCTAssertNil(initial.identity.vin)
    XCTAssertEqual(initial.diagnosticsAvailability[.stored], false)
    XCTAssertEqual(initial.diagnosticsAvailability[.pending], true)
    XCTAssertEqual(initial.diagnosticsAvailability[.permanent], true)
    let snapshot = try await session.poll()
    XCTAssertEqual(snapshot.readings.count, 1)
    XCTAssertEqual(snapshot.readings.first?.value, 800)
    let commands = await transport.sentCommands()
    XCTAssertFalse(commands.contains("0120"))
    XCTAssertFalse(commands.contains("0904"))
    XCTAssertFalse(commands.contains("0906"))
    XCTAssertFalse(commands.contains("090A"))
    XCTAssertEqual(commands.filter { $0 == "010C" }.count, 1)
    XCTAssertFalse(commands.contains { $0.hasPrefix("04") || $0.hasPrefix("08") })
  }
}

extension DiagnosticsTests {
  func testVehicleInformationPreservesECUAndFixedRecordWidths() {
    let calibration = Array("56028949AC".utf8) + Array(repeating: UInt8(0), count: 6)
    let messages = [
      OBDMessage(ecu: "7E8", bytes: [0x49, 0x04, 1] + calibration),
      OBDMessage(
        ecu: "7E9", bytes: [0x49, 0x04, 1] + Array("TRANS-1".utf8) + Array(repeating: 0, count: 9)),
    ]
    let ids = OBDDecoder.vehicleInformation(messages, pid: 0x04)
    XCTAssertEqual(ids.map(\.value), ["56028949AC", "TRANS-1"])
    XCTAssertEqual(ids.map(\.ecu), ["7E8", "7E9"])
    let cvns = OBDDecoder.vehicleInformation(
      [.init(ecu: "7E8", bytes: [0x49, 0x06, 2, 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04])],
      pid: 6)
    XCTAssertEqual(cvns.map(\.value), ["DEADBEEF", "01020304"])
    let name = OBDDecoder.vehicleInformation(
      [
        .init(
          ecu: "7E8",
          bytes: [0x49, 0x0A, 1] + Array("ECM-Engine".utf8) + Array(repeating: 0, count: 10))
      ], pid: 0x0A)
    XCTAssertEqual(name.first?.value, "ECM-Engine")
    XCTAssertTrue(
      OBDDecoder.vehicleInformation([.init(ecu: "7E8", bytes: [0x49, 6, 2, 1, 2, 3, 4])], pid: 6)
        .isEmpty)
  }
  func testMode09SupportedMapDoesNotUseMode01Service() {
    let messages = OBDDecoder.messages("7E8 06 49 00 14 40 00 00\r>")
    XCTAssertEqual(OBDDecoder.supportedPIDs(messages, base: 0, service: 0x49), [4, 6, 10])
    XCTAssertTrue(OBDDecoder.supportedPIDs(messages, base: 0).isEmpty)
  }
}

extension DiagnosticsTests {
  func testPreviouslySavedIdentityDecodesWithEmptyCalibrationInformation() throws {
    let json = Data(#"{"protocolName":"CAN","adapterName":"ELM327","ecuAddresses":["7E8"]}"#.utf8)
    let identity = try JSONDecoder().decode(VehicleIdentity.self, from: json)
    XCTAssertTrue(identity.information.isEmpty)
    XCTAssertNil(identity.vin)
  }
}

private final class DiagnosticTestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var date = Date(timeIntervalSince1970: 1_000)
  func now() -> Date {
    lock.lock()
    defer { lock.unlock() }
    return date
  }
  func advance(_ seconds: TimeInterval) {
    lock.lock()
    defer { lock.unlock() }
    date = date.addingTimeInterval(seconds)
  }
}

extension DiagnosticsTests {
  func testSpaced29BitHeadersAndISOReassembly() {
    let single = OBDDecoder.messages("18 DA F1 10 04 41 0C 1A F8\r18 DA F1 18 03 41 0D 40\r>")
    XCTAssertEqual(single.map(\.ecu), ["18DAF110", "18DAF118"])
    XCTAssertEqual(single.first?.bytes, [0x41, 0x0C, 0x1A, 0xF8])
    let vin =
      "18 DA F1 10 10 14 49 02 01 31 44 34\r18 DA F1 10 21 47 50 30 30 52 35 35\r18 DA F1 10 22 42 31 32 33 34 35 36\r>"
    XCTAssertEqual(OBDDecoder.vin(OBDDecoder.messages(vin)), "1D4GP00R55B123456")
    XCTAssertEqual(OBDDecoder.messages(vin).first?.ecu, "18DAF110")
    XCTAssertTrue(OBDDecoder.messages("18 DA F1 10 04 41 0C 1A\r>").isEmpty)
    XCTAssertTrue(OBDDecoder.messages("7E8 08 41 00 FF FF FF FF FF FF\r>").isEmpty)
  }
  func testJ1850PWMHeaderAndLegacyChecksumStripping() {
    let messages = OBDDecoder.messages("41 6B 10 41 0C 1A F8 C0\r>")
    XCTAssertEqual(messages.first?.ecu, "10")
    XCTAssertEqual(messages.first?.bytes, [0x41, 0x0C, 0x1A, 0xF8])
    XCTAssertTrue(OBDDecoder.messages("41 6B 10 NO DATA\r>").isEmpty)
  }
  func testRawOnlyVehicleHeartbeatIsBoundedAndDetectsDisconnect() async throws {
    let transport = FixtureELMTransport(rawOnly: true)
    let clock = DiagnosticTestClock()
    let session = ELM327Session(transport: transport, clock: { clock.now() })
    _ = try await session.initialize()
    let before = await transport.sentCommands().count
    _ = try await session.poll()
    _ = try await session.poll()
    let after = await transport.sentCommands().count
    XCTAssertEqual(before, after)
    clock.advance(3)
    _ = try await session.poll()
    let heartbeatCommands = await transport.sentCommands()
    XCTAssertEqual(heartbeatCommands.last, "0100")
    await transport.disconnect()
    clock.advance(3)
    do {
      _ = try await session.poll()
      XCTFail("A disconnected raw-only vehicle must fail its next heartbeat")
    } catch DiagnosticError.vehicleUnavailable {
    }
  }
  func testMissingPIDIsRetriedAfterCooldown() async throws {
    let transport = FixtureELMTransport()
    let clock = DiagnosticTestClock()
    let session = ELM327Session(transport: transport, clock: { clock.now() })
    _ = try await session.initialize()
    await transport.setRPMResponding(false)
    for _ in 0..<3 { _ = try await session.poll() }
    let misses = await transport.sentCommands().filter { $0 == "010C" }.count
    XCTAssertEqual(misses, 3)
    _ = try await session.poll()
    let suppressed = await transport.sentCommands().filter { $0 == "010C" }.count
    XCTAssertEqual(suppressed, 3)
    clock.advance(21)
    await transport.setRPMResponding(true)
    let recovered = try await session.poll()
    XCTAssertEqual(recovered.readings.first?.value, 800)
    let retries = await transport.sentCommands().filter { $0 == "010C" }.count
    XCTAssertEqual(retries, 4)
  }
}
