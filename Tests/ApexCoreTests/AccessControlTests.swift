import XCTest
@testable import ApexCore

final class AccessControlTests: XCTestCase {
  func testEveryRequestHasOneTierAndReadCallersStayReadOnly() {
    let expected: [(String, AccessTier?)] = [
      ("0100", .read), ("03", .read), ("22F190", .read), ("19020D", .read), ("ATSH714", .read),
      ("04", .clear), ("14FFFFFF", .clear), ("14 FF FF FF", .clear),
      ("1003", .actuate), ("1001", .actuate), ("3E00", .actuate), ("3E80", .actuate),
      ("2F12340301", .actuate), ("2F123400", .actuate), ("3101FF00", .actuate), ("3103FF00", .actuate),
      ("2701", .code), ("2702AABBCCDD", .code), ("2EF19000", .code), ("1101", .code), ("1103", .code),
      // Partial clears, the programming session, flashing, memory access and bus control.
      ("0400", nil), ("14FFFF", nil), ("14000000", nil), ("14FFFFFF00", nil), ("1002", nil),
      ("1102", nil), ("3104FF00", nil), ("2F1234", nil), ("2E1234", nil), ("27", nil),
      ("3400", nil), ("3601AA", nil), ("37", nil), ("3D", nil), ("23", nil), ("2800", nil),
      ("8501", nil), ("8502", nil), ("3E01", nil), ("040", nil), ("ATMA", nil), ("04\r04", nil),
    ]
    for (command, tier) in expected {
      XCTAssertEqual(AdapterCommandPolicy.tier(for: command), tier, command)
      XCTAssertEqual(AdapterCommandPolicy.allows(command), tier == .read, command)
    }
  }

  func testGrantNeedsAWritingTierAndOnlyOneIsActive() async throws {
    let authorization = AccessAuthorization()
    do {
      try await authorization.grant(.read, operation: "test")
      XCTFail("Granted the read tier")
    } catch { XCTAssertEqual(error as? AccessGrantError, .tierUnavailable(.read)) }
    try await authorization.grant(.clear, operation: "first")
    do {
      try await authorization.grant(.clear, operation: "second")
      XCTFail("A second grant replaced the first")
    } catch { XCTAssertEqual(error as? AccessGrantError, .grantActive) }
    let active = await authorization.activeGrant
    XCTAssertEqual(active?.operation, "first")
    await authorization.revoke()
    let revoked = await authorization.activeGrant
    XCTAssertNil(revoked)
    try await authorization.grant(.clear, operation: "second")
  }

  func testBoundaryPermitsOnlyGrantedTierAndRecordsEveryDecision() async throws {
    let clock = TestClock()
    let authorization = AccessAuthorization(now: { clock.now })

    // Reads need no authorization and leave no trail.
    try await AdapterCommandPolicy.authorize("0100", with: nil)
    try await AdapterCommandPolicy.authorize("0100", with: authorization)
    await assertDenied("04", with: nil, as: .accessDenied(.clear))
    await assertDenied("04", with: authorization, as: .accessDenied(.clear))
    await assertDenied("3400", with: authorization, as: .prohibitedCommand)

    try await authorization.grant(.clear, operation: "obd.clearFaultMemory", duration: 30)
    try await AdapterCommandPolicy.authorize("04", with: authorization)
    try await AdapterCommandPolicy.authorize("14 ff ff ff", with: authorization)
    // A clear grant never reaches the tiers above it.
    await assertDenied("2F12340301", with: authorization, as: .accessDenied(.actuate))
    await assertDenied("2EF19000", with: authorization, as: .accessDenied(.code))

    clock.advance(31)
    await assertDenied("04", with: authorization, as: .accessDenied(.clear))
    let expired = await authorization.activeGrant
    XCTAssertNil(expired)

    let trail = await authorization.trail
    XCTAssertEqual(trail.map(\.command), ["04", "04", "14FFFFFF", "2F12340301", "2EF19000", "04"])
    XCTAssertEqual(
      trail.map(\.decision),
      [.deniedNoGrant, .permitted, .permitted, .deniedTier, .deniedTier, .deniedExpired])
    XCTAssertEqual(trail[1].operation, "obd.clearFaultMemory")
    XCTAssertNil(trail[0].operation)
  }

  func testGrantDurationIsBounded() async throws {
    let clock = TestClock()
    let authorization = AccessAuthorization(now: { clock.now })
    try await authorization.grant(.clear, operation: "long", duration: 86_400)
    clock.advance(AccessAuthorization.maximumDuration + 1)
    await assertDenied("04", with: authorization, as: .accessDenied(.clear))
  }

  func testHardwareTransportsRefuseUngrantedWritesBeforeOpening() async throws {
    let transports: [any ELMTransport] = [
      TCPELMTransport(host: "127.0.0.1", port: 9), SerialELMTransport(path: "/dev/cu.none"),
      TCPELMTransport(host: "127.0.0.1", port: 9, authorization: AccessAuthorization()),
      BluetoothLETransport(adapterID: UUID(), authorization: AccessAuthorization()),
    ]
    for transport in transports {
      for (command, error) in [("04", TransportError.accessDenied(.clear)), ("14FFFFFF", .accessDenied(.clear)), ("3400", .prohibitedCommand)] {
        do {
          _ = try await transport.exchange(command, timeout: .seconds(1))
          XCTFail("Accepted \(command)")
        } catch let thrown as TransportError { XCTAssertEqual(thrown, error, command) }
      }
    }
  }

  func testGrantedClearReachesTheAdapterAndCapturesKeepReadsOnly() async throws {
    let authorization = AccessAuthorization()
    let base = GuardedFake(authorization: authorization)
    let journal = AdapterJournal()
    await journal.start()
    let transport = JournaledELMTransport(base: base, journal: journal)
    _ = try await transport.exchange("0100", timeout: .seconds(1))
    do {
      _ = try await transport.exchange("04", timeout: .seconds(1))
      XCTFail("Ungranted clear passed")
    } catch { XCTAssertEqual(error as? TransportError, .accessDenied(.clear)) }
    try await authorization.grant(.clear, operation: "obd.clearFaultMemory")
    let response = try await transport.exchange("04", timeout: .seconds(1))
    XCTAssertEqual(response, "7E8 01 44")
    let sent = await base.sent
    XCTAssertEqual(sent, ["0100", "04"])
    let summary = await journal.summary()
    XCTAssertEqual(summary.count, 1)
    // A replay built from any capture has no authorization and can never repeat a write.
    let document = try AdapterCaptureDocument(entries: [
      .init(request: "0100", response: "7E8 06 41 00 80 00 00 00"), .init(request: "04", response: "7E8 01 44"),
    ])
    let replay = try ReplayELMTransport(document: document, mode: .looping)
    try await replay.open()
    do {
      _ = try await replay.exchange("04", timeout: .seconds(1))
      XCTFail("Replay accepted a write")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
  }

  func testClearDecoderSeparatesClearedDeclinedPendingAndSilentECUs() {
    let messages = OBDDecoder.messages("7E8 01 44\r7E9 03 7F 04 22\r7EA 03 7F 04 78")
    let results = FaultClearDecoder.results(messages, service: 0x04, expected: ["7E8", "7E9", "7EB"])
    XCTAssertEqual(results.map(\.ecu), ["7E8", "7E9", "7EA", "7EB"])
    XCTAssertEqual(results.map(\.outcome), [.cleared, .declined, .unconfirmed, .noResponse])
    XCTAssertEqual(results[1].negativeResponseCode, 0x22)
    // A pending frame followed by the final answer is a completed clear.
    let late = FaultClearDecoder.results(
      OBDDecoder.messages("77E 03 7F 14 78\r77E 01 54"), service: 0x14, expected: ["77E"])
    XCTAssertEqual(late, [.init(ecu: "77E", outcome: .cleared)])
    // Another service's rejection is not an answer to the clear.
    let other = FaultClearDecoder.results(
      OBDDecoder.messages("77E 03 7F 22 31"), service: 0x14, expected: ["77E"])
    XCTAssertEqual(other, [.init(ecu: "77E", outcome: .noResponse)])
  }

  func testEmissionClearSendsOneRequestAndReportsEachECU() async throws {
    let adapter = ScriptedAdapter(functional: [
      "0100": "7E8 06 41 00 80 00 00 00\r7E9 06 41 00 80 00 00 00", "04": "7E8 01 44\r7E9 03 7F 04 22",
    ])
    let session = ELM327Session(transport: adapter)
    _ = try await session.initializeConnection()
    let before = await adapter.commands.count
    let results = try await session.clearEmissionFaults()
    XCTAssertEqual(results, [
      .init(ecu: "7E8", outcome: .cleared), .init(ecu: "7E9", outcome: .declined, negativeResponseCode: 0x22),
    ])
    let commands = await adapter.commands
    XCTAssertEqual(Array(commands.dropFirst(before)), ["04"])
  }

  func testModuleClearAddressesOneModuleAndRestoresAddressing() async throws {
    let adapter = ScriptedAdapter(functional: [:], physical: [0x714: ["14FFFFFF": "77E 03 7F 14 78\r77E 01 54"]])
    let result = try await ELM327Session(transport: adapter).clearModuleFaults(requestID: 0x714, responseID: "77E")
    XCTAssertEqual(result, .init(ecu: "77E", outcome: .cleared))
    let commands = await adapter.commands
    XCTAssertEqual(commands, [
      "ATDPN", "ATCF700", "ATCM700", "ATSTFF", "ATSH714", "14FFFFFF", "ATFCSM0", "ATAR", "ATSH7DF", "ATST32",
    ])
    XCTAssertTrue(commands.allSatisfy { AdapterCommandPolicy.tier(for: $0) != nil })
    XCTAssertEqual(commands.filter { !AdapterCommandPolicy.allows($0) }, ["14FFFFFF"])
  }

  func testModuleClearRefusesOtherBusesAndAddressesWithoutSendingTheClear() async throws {
    let legacy = ScriptedAdapter(functional: [:], protocolReply: "A3")
    do {
      _ = try await ELM327Session(transport: legacy).clearModuleFaults(requestID: 0x714, responseID: "77E")
      XCTFail("Cleared on a non-CAN bus")
    } catch { XCTAssertTrue(error is ModuleScanError) }
    let outside = ScriptedAdapter(functional: [:])
    do {
      _ = try await ELM327Session(transport: outside).clearModuleFaults(requestID: 0x123, responseID: "12B")
      XCTFail("Cleared outside the diagnostic range")
    } catch { XCTAssertTrue(error is DiagnosticError) }
    let silent = ScriptedAdapter(functional: [:])
    let result = try await ELM327Session(transport: silent).clearModuleFaults(requestID: 0x714, responseID: "77E")
    XCTAssertEqual(result.outcome, .noResponse)
    for adapter in [legacy, outside] {
      let commands = await adapter.commands
      XCTAssertFalse(commands.contains("14FFFFFF"))
    }
  }

  func testAuditLogAppendsRecordsAndReturnsNewestFirst() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-audit-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = WriteAuditLog(directory: directory)
    let empty = await log.recent()
    XCTAssertTrue(empty.isEmpty)
    let first = WriteAuditRecord(
      timestamp: Date(timeIntervalSince1970: 1_800_000_000), tier: .clear, operation: "obd.clearFaultMemory",
      target: "7E8, 7E9", vin: "WVWZZZ3DZ88001234", commands: ["04"], outcome: .completed)
    let second = WriteAuditRecord(
      timestamp: Date(timeIntervalSince1970: 1_800_000_060), tier: .clear, operation: "uds.clearFaultMemory",
      target: "714", vin: nil, commands: ["14FFFFFF"], outcome: .declined, detail: "0x22")
    try await log.append(first)
    try await log.append(second)
    // A damaged line is skipped and never hides the records around it.
    let handle = try FileHandle(forWritingTo: log.fileURL)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data("{broken\n".utf8))
    try handle.close()
    try await WriteAuditLog(directory: directory).append(first)
    let recent = await log.recent()
    XCTAssertEqual(recent.map(\.id), [first.id, second.id, first.id])
    XCTAssertEqual(recent[1], second)
    let limited = await log.recent(limit: 1)
    XCTAssertEqual(limited.count, 1)
    let permissions = try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.posixPermissions] as? Int
    XCTAssertEqual(permissions, 0o600)
  }

  private func assertDenied(
    _ command: String, with authorization: AccessAuthorization?, as expected: TransportError,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      try await AdapterCommandPolicy.authorize(command, with: authorization)
      XCTFail("Permitted \(command)", file: file, line: line)
    } catch { XCTAssertEqual(error as? TransportError, expected, command, file: file, line: line) }
  }
}

private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date { lock.withLock { value } }
  func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}

/// Stands in for a hardware transport: it applies the same boundary check before "sending".
private actor GuardedFake: ELMTransport {
  private let authorization: AccessAuthorization
  var sent: [String] = []
  init(authorization: AccessAuthorization) { self.authorization = authorization }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    try await AdapterCommandPolicy.authorize(command, with: authorization)
    sent.append(command)
    return command == "04" ? "7E8 01 44" : "7E8 06 41 00 80 00 00 00"
  }
}

private actor ScriptedAdapter: ELMTransport {
  private let functional: [String: String]
  private let physical: [UInt16: [String: String]]
  private let protocolReply: String
  private var header: UInt16 = 0x7DF
  var commands: [String] = []

  init(functional: [String: String], physical: [UInt16: [String: String]] = [:], protocolReply: String = "A6") {
    self.functional = functional
    self.physical = physical
    self.protocolReply = protocolReply
  }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    commands.append(command)
    if command == "ATDPN" { return protocolReply }
    if command == "ATZ" { return "ELM327 v1.5" }
    if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
    if command.hasPrefix("AT") { return "OK" }
    return (header == 0x7DF ? functional[command] : physical[header]?[command]) ?? "NO DATA"
  }
}
