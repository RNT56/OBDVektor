import XCTest
@testable import ApexCore

final class CANInterfaceTests: XCTestCase {
  func testSLCANConfiguresOpensAndParsesFragmentedFrames() async throws {
    let stream = ScriptedStream(replies: ["C\r": [0x0D], "S6\r": [0x0D], "O\r": [0x0D]])
    let bus = SLCANBus(stream: stream, bitrate: .kbit500)
    try await bus.open()
    try await bus.send(.init(id: 0x7DF, data: [0x02, 0x01, 0x00, 0, 0, 0, 0, 0]))
    let written = await stream.written
    XCTAssertEqual(written, ["C\r", "S6\r", "O\r", "t7DF80201000000000000\r"])
    // Acknowledgements, an extended frame and a split frame arrive in one stream.
    await stream.push(Array("z\rT18DAF11020102\rt7E87064100BE".utf8))
    await stream.push(Array("3FA813\rt7E9".utf8))
    let extended = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(extended, .init(id: 0x18DA_F110, data: [0x01, 0x02], extended: true))
    let first = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(first, .init(id: 0x7E8, data: [0x06, 0x41, 0x00, 0xBE, 0x3F, 0xA8, 0x13]))
    let none = try await bus.receive(timeout: .milliseconds(30))
    XCTAssertNil(none)
    await stream.push(Array("4037F2231\r".utf8))
    let second = try await bus.receive(timeout: .milliseconds(200))
    XCTAssertEqual(second, .init(id: 0x7E9, data: [0x03, 0x7F, 0x22, 0x31]))
    do {
      try await bus.send(.init(id: 0x800, data: []))
      XCTFail("Sent an identifier outside 11 bits")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
  }

  func testSLCANSetupRejectionFailsOpen() async throws {
    let bus = SLCANBus(stream: ScriptedStream(replies: ["C\r": [0x0D], "S6\r": [0x07]]))
    do {
      try await bus.open()
      XCTFail("Opened a rejected interface")
    } catch { XCTAssertTrue(error is TransportError) }
  }

  func testBridgeCarriesTheWholeSessionModuleScanAndClearOverCAN() async throws {
    let authorization = AccessAuthorization()
    let bus = SimulatedBus()
    let bridge = CANELMBridge(bus: bus, authorization: authorization)
    let session = ELM327Session(transport: bridge)
    let snapshot = try await session.initializeConnection()
    XCTAssertEqual(snapshot.identity.ecuAddresses, ["7E8"])
    XCTAssertEqual(snapshot.identity.adapterName, "OBDVektor CAN bridge")
    XCTAssertTrue(snapshot.supportedPIDs.contains(0x0C))

    let scan = try await session.scanModules()
    XCTAssertEqual(scan.modules.map(\.requestAddress), ["714", "7E0"])
    // The VIN needs three frames each way of flow control to arrive.
    XCTAssertEqual(scan.modules[1].record(0xF190)?.text, "WVWZZZ3DZ88001234")
    XCTAssertEqual(scan.modules[0].codes.map(\.display), ["U0100-87"])

    // Standard polling works again after the scan restored functional addressing.
    let polled = try await session.poll()
    XCTAssertEqual(polled.readings.first { $0.definition.id == 0x0C }?.value, 1726)

    do {
      _ = try await session.clearModuleFaults(requestID: 0x714, responseID: "77E")
      XCTFail("Cleared without a grant")
    } catch { XCTAssertEqual(error as? TransportError, .accessDenied(.clear)) }
    try await authorization.grant(.clear, operation: "uds.clearFaultMemory")
    let cleared = try await session.clearModuleFaults(requestID: 0x714, responseID: "77E")
    // The module answers "pending" first; the bridge waits for the final answer.
    XCTAssertEqual(cleared, .init(ecu: "77E", outcome: .cleared))
    await authorization.revoke()
  }

  func testBridgeSendsLongRequestsThatAnELM327Cannot() async throws {
    let authorization = AccessAuthorization()
    let bus = SimulatedBus()
    let session = ELM327Session(transport: CANELMBridge(bus: bus, authorization: authorization))
    _ = try await session.initializeConnection()
    try await authorization.grant(.code, operation: "coding")
    let coding: [UInt8] = Array(1...20)
    try await session.withModuleLink { link in
      let client = UDSClient(link: link, address: .init(request: 0x714, response: 0x77E))
      try await client.writeData(0x0600, coding)
      let stored = try await client.readData(0x0600)
      XCTAssertEqual(stored, coding)
    }
    let received = await bus.longRequests
    XCTAssertEqual(received, [[0x2E, 0x06, 0x00] + coding])
  }

  func testBridgeRefusesUndefinedRequestsAndReportsSilence() async throws {
    let bridge = CANELMBridge(bus: SimulatedBus())
    try await bridge.open()
    do {
      _ = try await bridge.exchange("3400", timeout: .seconds(1))
      XCTFail("Sent a download request")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
    do {
      _ = try await bridge.exchange("04", timeout: .seconds(1))
      XCTFail("Cleared without authorization")
    } catch { XCTAssertEqual(error as? TransportError, .accessDenied(.clear)) }
    let protocolNumber = try await bridge.exchange("ATDPN", timeout: .seconds(1))
    XCTAssertEqual(protocolNumber, "6")
    let silent = try await bridge.exchange("0105", timeout: .seconds(1))
    XCTAssertEqual(silent, "NO DATA")
  }
}

private actor ScriptedStream: ByteStream {
  private let replies: [String: [UInt8]]
  private var incoming: [UInt8] = []
  var written: [String] = []
  init(replies: [String: [UInt8]]) { self.replies = replies }
  func open() async throws {}
  func close() async {}
  func push(_ bytes: [UInt8]) { incoming.append(contentsOf: bytes) }
  func write(_ bytes: [UInt8]) async throws {
    let text = String(decoding: bytes, as: UTF8.self)
    written.append(text)
    if let reply = replies[text] { incoming.append(contentsOf: reply) }
  }
  func read(timeout: Duration) async throws -> [UInt8] {
    if incoming.isEmpty { try await Task.sleep(for: min(timeout, .milliseconds(5))) }
    defer { incoming = [] }
    return incoming
  }
}

/// Two ISO-TP servers on one bus: an emissions engine ECU and a body module.
private actor SimulatedBus: CANBus {
  private var queue: [CANFrame] = []
  private var assembling: [UInt32: (total: Int, bytes: [UInt8])] = [:]
  private var sending: [UInt32: [CANFrame]] = [:]
  private var coding: [UInt8] = Array(repeating: 0, count: 20)
  private var faults = true
  var longRequests: [[UInt8]] = []

  func open() async throws {}
  func close() async {}
  func receive(timeout: Duration) async throws -> CANFrame? {
    if queue.isEmpty, timeout > .zero { try await Task.sleep(for: min(timeout, .milliseconds(2))) }
    return queue.isEmpty ? nil : queue.removeFirst()
  }

  func send(_ frame: CANFrame) async throws {
    guard let pci = frame.data.first else { return }
    switch pci >> 4 {
    case 0: handle(Array(frame.data.dropFirst().prefix(Int(pci & 0x0F))), on: frame.id)
    case 1:
      assembling[frame.id] = (Int(pci & 0x0F) << 8 | Int(frame.data[1]), Array(frame.data.dropFirst(2)))
      if let response = responseID(frame.id) { queue.append(.init(id: response, data: [0x30, 0x00, 0x00, 0, 0, 0, 0, 0])) }
    case 2:
      guard var state = assembling[frame.id] else { return }
      state.bytes.append(contentsOf: frame.data.dropFirst())
      if state.bytes.count >= state.total {
        assembling[frame.id] = nil
        let request = Array(state.bytes.prefix(state.total))
        longRequests.append(request)
        handle(request, on: frame.id)
      } else { assembling[frame.id] = state }
    case 3:
      // Flow control from the tester releases the rest of a long answer.
      for (id, frames) in sending where frame.id == id &- (id >= 0x7E8 ? 8 : 0x6A) {
        queue.append(contentsOf: frames)
        sending[id] = nil
      }
    default: return
    }
  }

  private func responseID(_ request: UInt32) -> UInt32? {
    switch request {
    case 0x7E0: 0x7E8
    case 0x714: 0x77E
    default: nil
    }
  }

  private func handle(_ request: [UInt8], on id: UInt32) {
    if id == 0x7DF {
      if let answer = engine(request) { reply(answer, from: 0x7E8) }
    } else if id == 0x7E0 {
      reply(engine(request) ?? [0x7F, request[0], 0x11], from: 0x7E8)
    } else if id == 0x714 {
      if request == [0x14, 0xFF, 0xFF, 0xFF] { reply([0x7F, 0x14, 0x78], from: 0x77E) }
      reply(body(request), from: 0x77E)
    }
  }

  private func engine(_ request: [UInt8]) -> [UInt8]? {
    switch request {
    case [0x01, 0x00]: [0x41, 0x00, 0x08, 0x10, 0x00, 0x00]
    case [0x01, 0x0C]: [0x41, 0x0C, 0x1A, 0xF8]
    case [0x22, 0xF1, 0x86]: [0x62, 0xF1, 0x86, 0x01]
    case [0x22, 0xF1, 0x90]: [0x62, 0xF1, 0x90] + Array("WVWZZZ3DZ88001234".utf8)
    case [0x19, 0x02, 0x0D]: [0x59, 0x02, 0xFF]
    default: request.first == 0x22 || request.first == 0x19 ? [0x7F, request[0], 0x31] : nil
    }
  }

  private func body(_ request: [UInt8]) -> [UInt8] {
    switch request.first {
    case 0x22 where request == [0x22, 0xF1, 0x86]: return [0x62, 0xF1, 0x86, 0x01]
    case 0x22 where request == [0x22, 0x06, 0x00]: return [0x62, 0x06, 0x00] + coding
    case 0x19: return [0x59, 0x02, 0xFF] + (faults ? [0xC1, 0x00, 0x87, 0x09] : [])
    case 0x14:
      faults = false
      return [0x54]
    case 0x2E where request.count == 23:
      coding = Array(request.dropFirst(3))
      return [0x6E, 0x06, 0x00]
    default: return [0x7F, request[0], 0x31]
    }
  }

  private func reply(_ payload: [UInt8], from id: UInt32) {
    if payload.count <= 7 {
      queue.append(.init(id: id, data: [UInt8(payload.count)] + payload + Array(repeating: 0xAA, count: 7 - payload.count)))
      return
    }
    queue.append(.init(id: id, data: [0x10 | UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)] + payload.prefix(6)))
    var frames: [CANFrame] = []
    var index = 6
    var sequence: UInt8 = 1
    while index < payload.count {
      let chunk = Array(payload[index..<min(index + 7, payload.count)])
      frames.append(.init(id: id, data: [0x20 | sequence] + chunk + Array(repeating: 0xAA, count: 7 - chunk.count)))
      index += 7
      sequence = (sequence + 1) & 0x0F
    }
    sending[id] = frames
  }
}
