import XCTest
@testable import ApexCore

final class DoIPTests: XCTestCase {
  private let engine = ModuleAddress(request: 0x4010, response: 0x4010)

  func testHeaderFramingAcrossPartialReads() throws {
    let message = DoIPMessage(type: 0x8001, payload: [0x0E, 0x80, 0x40, 0x10, 0x22, 0xF1, 0x90])
    XCTAssertEqual(Array(message.encoded.prefix(8)), [0x02, 0xFD, 0x80, 0x01, 0, 0, 0, 7])
    var buffer = Array(message.encoded.prefix(10))
    XCTAssertNil(try DoIPMessage.take(from: &buffer))
    buffer += message.encoded.dropFirst(10) + message.encoded
    XCTAssertEqual(try DoIPMessage.take(from: &buffer), message)
    XCTAssertEqual(try DoIPMessage.take(from: &buffer), message)
    XCTAssertTrue(buffer.isEmpty)
    var broken: [UInt8] = [0x02, 0x02, 0x80, 0x01, 0, 0, 0, 0]
    XCTAssertThrowsError(try DoIPMessage.take(from: &broken))
  }

  func testRoutingActivationThenReadWithAliveCheckAndPendingAnswer() async throws {
    let gateway = Gateway()
    let link = DoIPLink(stream: gateway)
    do {
      _ = try await link.transact([0x22, 0xF1, 0x90], to: engine, timeout: .seconds(1))
      XCTFail("Sent before routing activation")
    } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
    try await link.open()
    let address = await link.gatewayAddress
    XCTAssertEqual(address, 0x1010)
    let vin = try await UDSClient(link: link, address: engine).readData(0xF190)
    XCTAssertEqual(String(decoding: vin, as: UTF8.self), "WVWZZZ3DZ88001234")
    let types = await gateway.receivedTypes
    XCTAssertEqual(types, [0x0005, 0x8001, 0x0008])
    do {
      _ = try await UDSClient(link: link, address: engine).readData(0x1234)
      XCTFail("Expected a refusal")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x22, code: 0x31)) }
    do {
      _ = try await UDSClient(link: link, address: .init(request: 0x4099, response: 0x4099)).readData(0xF190)
      XCTFail("Expected an unreachable module")
    } catch { XCTAssertEqual(error as? DoIPError, .messageRefused(0x03)) }
  }

  func testRefusedRoutingAndTierEnforcement() async throws {
    let refusing = DoIPLink(stream: Gateway(routingCode: 0x00))
    do {
      try await refusing.open()
      XCTFail("Opened refused routing")
    } catch { XCTAssertEqual(error as? DoIPError, .routingRefused(0x00)) }

    let authorization = AccessAuthorization()
    let gateway = Gateway()
    let link = DoIPLink(stream: gateway, authorization: authorization)
    try await link.open()
    let client = UDSClient(link: link, address: engine)
    do {
      try await client.clearFaults()
      XCTFail("Cleared without a grant")
    } catch { XCTAssertEqual(error as? TransportError, .accessDenied(.clear)) }
    do {
      _ = try await link.transact([0x34, 0x00], to: engine, timeout: .seconds(1))
      XCTFail("Sent a download request")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
    let before = await gateway.receivedTypes.count
    XCTAssertEqual(before, 1)
    try await authorization.grant(.clear, operation: "uds.clearFaultMemory")
    try await client.clearFaults()
  }
}

/// A DoIP entity with one engine module behind it.
private actor Gateway: ByteStream {
  private let routingCode: UInt8
  private var incoming: [UInt8] = []
  private var outgoing: [UInt8] = []
  var receivedTypes: [UInt16] = []
  init(routingCode: UInt8 = 0x10) { self.routingCode = routingCode }
  func open() async throws {}
  func close() async {}
  func read(timeout: Duration) async throws -> [UInt8] {
    if outgoing.isEmpty { try await Task.sleep(for: min(timeout, .milliseconds(3))) }
    // Hand bytes over in small pieces, as a TCP stream may.
    let chunk = Array(outgoing.prefix(5))
    outgoing.removeFirst(chunk.count)
    return chunk
  }
  func write(_ bytes: [UInt8]) async throws {
    incoming.append(contentsOf: bytes)
    while let message = try DoIPMessage.take(from: &incoming) {
      receivedTypes.append(message.type)
      switch message.type {
      case 0x0005: send(0x0006, Array(message.payload.prefix(2)) + [0x10, 0x10, routingCode, 0, 0, 0, 0])
      case 0x8001:
        let source = Array(message.payload[0..<2]), target = Array(message.payload[2..<4])
        let request = Array(message.payload.dropFirst(4))
        guard target == [0x40, 0x10] else {
          send(0x8003, target + source + [0x03])
          continue
        }
        send(0x8002, target + source + [0x00])
        func answer(_ data: [UInt8]) { send(0x8001, target + source + data) }
        switch request {
        case [0x22, 0xF1, 0x90]:
          send(0x0007, [])
          answer([0x7F, 0x22, 0x78])
          answer([0x62, 0xF1, 0x90] + Array("WVWZZZ3DZ88001234".utf8))
        case [0x14, 0xFF, 0xFF, 0xFF]: answer([0x54])
        default: answer([0x7F, request[0], 0x31])
        }
      default: continue
      }
    }
  }
  private func send(_ type: UInt16, _ payload: [UInt8]) { outgoing.append(contentsOf: DoIPMessage(type: type, payload: payload).encoded) }
}
