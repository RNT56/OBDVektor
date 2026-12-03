import XCTest
@testable import ApexCore

/// An adapter on a 29-bit bus with one module at 0x10. `stn` makes it identify as an OBDLink.
private actor ExtendedAdapter: ELMTransport {
  private(set) var commands: [String] = []
  private var header = "DB33F1"
  private let protocolReply: String
  private let stn: Bool
  private var pendingReads = 0

  init(protocolReply: String = "7", stn: Bool = false, pendingReads: Int = 0) {
    self.protocolReply = protocolReply
    self.stn = stn
    self.pendingReads = pendingReads
  }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    commands.append(command)
    let compact = command.uppercased().replacingOccurrences(of: " ", with: "")
    if compact == "ATDPN" { return protocolReply }
    if compact == "STI" { return stn ? "STN1110 v4.2.0" : "?" }
    if compact.hasPrefix("STPX") {
      guard stn, let request = AdapterCommandPolicy.stnRequest(command) else { return "?" }
      if request.data.hasPrefix("2E") { return "\(request.header == "7E0" ? "7E8" : "18DAF110") 03 6E F1 90" }
      return request.header.hasSuffix("10F1") ? "18DAF110 03 7F 22 78\r18DAF110 04 62 F1 87 41" : "NO DATA"
    }
    if compact.hasPrefix("ATSH") {
      header = String(compact.dropFirst(4))
      return "OK"
    }
    if compact.hasPrefix("AT") { return "OK" }
    guard header == "DA10F1" || header == "7E0" else { return "NO DATA" }
    let ecu = header == "7E0" ? "7E8" : "18DAF110"
    if compact.count > 14 { return "?" }
    switch compact {
    case "22F186": return "\(ecu) 04 62 F1 86 01"
    case "22F187":
      if pendingReads > 0 {
        pendingReads -= 1
        return "\(ecu) 03 7F 22 78"
      }
      return "\(ecu) 04 62 F1 87 41"
    case "19020D": return "\(ecu) 07 59 02 FF 01 71 00 09"
    default: return "\(ecu) 03 7F \(compact.prefix(2)) 31"
    }
  }
}

final class ExtendedAddressingSessionTests: XCTestCase {
  func testScanSweepsA29BitBusAndRestoresFunctionalAddressing() async throws {
    let adapter = ExtendedAdapter()
    let result = try await ELM327Session(transport: adapter).scanModules()
    XCTAssertEqual(result.modules.map(\.requestID), [0x10])
    XCTAssertEqual(result.modules[0].transport, .can29)
    XCTAssertEqual(result.modules[0].responseID, "10")
    XCTAssertEqual(result.modules[0].codes, [.init(raw: 0x017100, status: 0x09)])
    XCTAssertEqual(result.totalAddresses, 255)
    XCTAssertTrue(result.isComplete)
    let commands = await adapter.commands
    XCTAssertTrue(commands.contains("ATSHDA10F1"))
    XCTAssertTrue(commands.contains("ATFCSH18DA10F1"))
    XCTAssertFalse(commands.contains("ATSHDAF1F1"), "the tester does not probe its own address")
    XCTAssertFalse(commands.contains("ATCF700"))
    // The sweep shortens the adapter timeout and the reads lengthen it again.
    XCTAssertEqual(commands.filter { $0 == "ATST19" }.count, 1)
    XCTAssertEqual(Array(commands.suffix(3)), ["ATAR", "ATSHDB33F1", "ATST32"])
  }

  func testAnElevenBitAddressIsRefusedOnA29BitBus() async throws {
    let session = ELM327Session(transport: ExtendedAdapter())
    do {
      try await session.withModuleLink { link in
        _ = try await link.transact([0x22, 0xF1, 0x86], to: .init(request: 0x7E0, response: 0x7E8), timeout: .seconds(1))
      }
      XCTFail("Expected a refusal")
    } catch let error as ModuleScanError {
      guard case .unsupportedTransport(.can11) = error else { return XCTFail("\(error)") }
    }
  }

  func testAnOBDLinkSendsALongRequestInOneCommand() async throws {
    let request: [UInt8] = [0x2E, 0xF1, 0x90] + Array("WVWZZZ3DZ68001234".utf8)
    let hex = request.map { String(format: "%02X", $0) }.joined()
    for (protocolReply, address, header) in [
      ("6", ModuleAddress(request: 0x7E0, response: 0x7E8), "7E0"), ("7", ModuleAddress.can29(0x10), "18DA10F1"),
    ] {
      let adapter = ExtendedAdapter(protocolReply: protocolReply, stn: true)
      let answer = try await ELM327Session(transport: adapter).withModuleLink { link in
        try await link.transact(request, to: address, timeout: .seconds(2))
      }
      XCTAssertEqual(answer, [0x6E, 0xF1, 0x90])
      let commands = await adapter.commands
      XCTAssertTrue(commands.contains("STPX H:\(header), D:\(hex), R:1"), header)
    }
    // A plain ELM327 cannot send it, and says so.
    let plain = ExtendedAdapter(protocolReply: "6")
    do {
      _ = try await ELM327Session(transport: plain).withModuleLink { link in
        try await link.transact(request, to: .init(request: 0x7E0, response: 0x7E8), timeout: .seconds(2))
      }
      XCTFail("Expected the request to be too long")
    } catch let error as UDSError {
      XCTAssertEqual(error, .requestTooLong(request.count))
    }
  }

  func testAnOBDLinkWaitsForTheAnswerAfterResponsePending() async throws {
    let adapter = ExtendedAdapter(stn: true, pendingReads: 1)
    let answer = try await ELM327Session(transport: adapter).withModuleLink { link in
      try await link.transact([0x22, 0xF1, 0x87], to: .can29(0x10), timeout: .seconds(2))
    }
    XCTAssertEqual(answer, [0x62, 0xF1, 0x87, 0x41])
    let commands = await adapter.commands
    XCTAssertTrue(commands.contains("STPX H:18DA10F1, D:22F187, T:5000, R:2"))
  }

  func testPolicyAdmitsOnlyWellFormedExtendedCommands() {
    let admitted: [(String, AccessTier)] = [
      ("ATSHDA10F1", .read), ("ATFCSH18DA10F1", .read), ("ATCP18", .read), ("ATSHDB33F1", .read), ("STI", .read),
      ("1802FF00", .read), ("1802FFFF", .read), ("14FF00", .clear), ("1089", .actuate),
      ("STPX H:7E0, D:22F190, R:1", .read), ("STPX H:18DA10F1, D:2EF19041, R:1", .code),
      ("STPX H:7E0, D:22F190, T:5000, R:2", .read),
    ]
    for (command, tier) in admitted { XCTAssertEqual(AdapterCommandPolicy.tier(for: command), tier, command) }
    for command in [
      "ATSHDA10F2", "ATSHDB10F1", "ATFCSH18DB10F1", "ATCP19", "1802FF01", "1804FF00", "14FF01", "1085",
      "STPX H:123, D:22F190, R:1", "STPX H:7E0, D:3400, R:1", "STPX H:7E0, D:1002, R:1", "STPX H:7E0, D:22F190",
      "STPX H:7E0, D:22F190, R:3", "STPX H:7E0, D:22F190, R:1, X:1", "STPX H:7E0, H:7E1, D:22F190, R:1",
      "STPX H:18DA10F2, D:22F190, R:1", "STPX H:7E0, D:22F19, R:1", "STPXH:7E0;D:22F190,R:1",
    ] { XCTAssertNil(AdapterCommandPolicy.tier(for: command), command) }
  }

  func testBridgeFindsA29BitVehicleAndAnswersInItsIdentifiers() async throws {
    let bus = ExtendedOBDBus()
    let bridge = CANELMBridge(bus: bus)
    try await bridge.open()
    let before = try await bridge.exchange("ATDPN", timeout: .seconds(1))
    XCTAssertEqual(before, "6")
    let answer = try await bridge.exchange("0100", timeout: .seconds(2))
    XCTAssertEqual(answer, "18DAF110 06 41 00 BE 3F A8 13 00")
    let after = try await bridge.exchange("ATDPN", timeout: .seconds(1))
    XCTAssertEqual(after, "7")
    let messages = OBDDecoder.messages(answer)
    XCTAssertEqual(messages.first?.ecu, "18DAF110")
    let sent = await bus.sent
    XCTAssertEqual(sent.map(\.id), [0x7DF, 0x18DB_33F1])
  }
}

/// A vehicle that answers OBD requests on 29-bit identifiers only.
private actor ExtendedOBDBus: CANBus {
  private var queue: [CANFrame] = []
  private(set) var sent: [CANFrame] = []
  func open() async throws {}
  func close() async {}
  func send(_ frame: CANFrame) async throws {
    sent.append(frame)
    if frame.isExtended, frame.id == 0x18DB_33F1, frame.data.prefix(3) == [0x02, 0x01, 0x00] {
      queue.append(.init(id: 0x18DA_F110, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13, 0x00], extended: true))
    }
  }
  func receive(timeout: Duration) async throws -> CANFrame? {
    if queue.isEmpty, timeout > .zero { try await Task.sleep(for: min(timeout, .milliseconds(2))) }
    return queue.isEmpty ? nil : queue.removeFirst()
  }
}
