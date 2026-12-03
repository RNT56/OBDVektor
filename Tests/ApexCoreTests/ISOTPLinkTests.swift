import XCTest
@testable import ApexCore

/// Modules on one bus under four addressing schemes, each an ISO-TP server.
private actor AddressedBus: CANBus {
  struct Module {
    let route: ISOTPRoute
    var records: [UInt16: [UInt8]]
    var kwp = false
    var pendingFirst = false
  }
  private var modules: [Module]
  private var queue: [CANFrame] = []
  private var assembling: (index: Int, total: Int, bytes: [UInt8])?
  private var sending: [CANFrame] = []
  private(set) var sent: [CANFrame] = []
  private(set) var longRequests: [[UInt8]] = []
  private let fd: Bool

  init(_ modules: [(ModuleAddress, [UInt16: [UInt8]], Bool)], fd: Bool = false, pendingFirst: Bool = false) {
    self.modules = modules.map { .init(route: ISOTPRoute($0.0)!, records: $0.1, kwp: $0.2, pendingFirst: pendingFirst) }
    self.fd = fd
  }

  func open() async throws {}
  func close() async {}
  func receive(timeout: Duration) async throws -> CANFrame? {
    if queue.isEmpty, timeout > .zero { try await Task.sleep(for: min(timeout, .milliseconds(2))) }
    return queue.isEmpty ? nil : queue.removeFirst()
  }

  func send(_ frame: CANFrame) async throws {
    sent.append(frame)
    guard
      let index = modules.firstIndex(where: {
        $0.route.transmitID == frame.id && $0.route.extended == frame.isExtended
          && Array(frame.data.prefix($0.route.transmitPrefix.count)) == $0.route.transmitPrefix
      })
    else { return }
    let bytes = Array(frame.data.dropFirst(modules[index].route.transmitPrefix.count))
    guard let pci = bytes.first else { return }
    switch pci >> 4 {
    case 0:
      let escaped = pci == 0 && frame.isFD
      let length = escaped ? Int(bytes[1]) : Int(pci & 0x0F)
      handle(Array(bytes.dropFirst(escaped ? 2 : 1).prefix(length)), index)
    case 1:
      assembling = (index, Int(pci & 0x0F) << 8 | Int(bytes[1]), Array(bytes.dropFirst(2)))
      // Block size 2 and 1 ms separation exercise the sender's pacing.
      emit([0x30, 0x02, 0x01], index)
    case 2:
      guard var state = assembling, state.index == index else { return }
      state.bytes.append(contentsOf: bytes.dropFirst())
      if state.bytes.count >= state.total {
        assembling = nil
        let request = Array(state.bytes.prefix(state.total))
        longRequests.append(request)
        handle(request, index)
      } else {
        assembling = state
        if (state.bytes.count - (fd ? 62 : 6 - modules[index].route.transmitPrefix.count)) % (2 * chunk(index)) == 0 {
          emit([0x30, 0x02, 0x01], index)
        }
      }
    case 3:
      queue.append(contentsOf: sending)
      sending = []
    default: return
    }
  }

  private func chunk(_ index: Int) -> Int { (fd ? 64 : 8) - modules[index].route.transmitPrefix.count - 1 }

  private func emit(_ isotp: [UInt8], _ index: Int, to list: inout [CANFrame]) {
    let route = modules[index].route
    // The module answers on the tester's receive identifier, led by the first accepted prefix.
    let data = ISOTPCodec.padded(route.receivePrefixes[0] + isotp, fd: fd)
    list.append(.init(id: route.receiveID, data: data, extended: route.extended, fd: fd))
  }
  private func emit(_ isotp: [UInt8], _ index: Int) { emit(isotp, index, to: &queue) }

  private func handle(_ request: [UInt8], _ index: Int) {
    guard let service = request.first else { return }
    if modules[index].pendingFirst {
      modules[index].pendingFirst = false
      emit([0x03, 0x7F, service, 0x78], index)
    }
    var answer: [UInt8] = [0x7F, service, 0x11]
    if service == 0x22, request.count == 3, !modules[index].kwp {
      let did = UInt16(request[1]) << 8 | UInt16(request[2])
      answer = modules[index].records[did].map { [0x62, request[1], request[2]] + $0 } ?? [0x7F, 0x22, 0x31]
    } else if service == 0x19, !modules[index].kwp {
      answer = [0x59, 0x02, 0xFF, 0x01, 0x71, 0x00, 0x09]
    } else if service == 0x2E, !modules[index].kwp {
      answer = [0x6E, request[1], request[2]]
    } else if service == 0x1A, modules[index].kwp {
      answer = request[1] == 0x80 ? [0x5A, 0x80] + Array("DME 7.2".utf8) : [0x7F, 0x1A, 0x12]
    } else if service == 0x18, modules[index].kwp {
      answer = request.suffix(2) == [0xFF, 0xFF] ? [0x58, 0x01, 0x27, 0x8A, 0x61] : [0x7F, 0x18, 0x31]
    }
    reply(answer, index)
  }

  private func reply(_ payload: [UInt8], _ index: Int) {
    let prefix = modules[index].route.receivePrefixes[0].count
    let room = (fd ? 64 : 8) - prefix
    if payload.count <= min(room, 8 - prefix) - 1 { return emit([UInt8(payload.count)] + payload, index) }
    if fd, payload.count <= room - 2 { return emit([0x00, UInt8(payload.count)] + payload, index) }
    emit([0x10 | UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)] + payload.prefix(room - 2), index)
    var offset = room - 2
    var sequence: UInt8 = 1
    while offset < payload.count {
      emit([0x20 | sequence] + payload[offset..<min(offset + room - 1, payload.count)], index, to: &sending)
      offset += room - 1
      sequence = (sequence + 1) & 0x0F
    }
  }
}

final class ISOTPLinkTests: XCTestCase {
  private let vin = Array("WVWZZZ3DZ68001234".utf8)

  func testRoutesBuildTheIdentifiersOfEachAddressingScheme() {
    XCTAssertEqual(ISOTPRoute(.init(request: 0x7E0, response: 0x7E8))?.transmitID, 0x7E0)
    let fixed = ISOTPRoute(.can29(0x10))
    XCTAssertEqual(fixed?.transmitID, 0x18DA_10F1)
    XCTAssertEqual(fixed?.receiveID, 0x18DA_F110)
    XCTAssertEqual(fixed?.extended, true)
    let bmw = ISOTPRoute(.bmw(0x12))
    XCTAssertEqual(bmw?.transmitID, 0x6F1)
    XCTAssertEqual(bmw?.receiveID, 0x612)
    XCTAssertEqual(bmw?.transmitPrefix, [0x12])
    XCTAssertEqual(bmw?.receivePrefixes, [[0xF1]])
    XCTAssertEqual(ISOTPRoute(.extended(request: 0x750, response: 0x758, target: 0x40))?.transmitPrefix, [0x40])
    XCTAssertNil(ISOTPRoute(.tp20(0x01)))
    XCTAssertNil(ISOTPRoute(.init(request: 0x750, response: 0x758, transport: .extendedAddress)))
  }

  func testLongAnswersReassembleUnderEveryScheme() async throws {
    let addresses: [ModuleAddress] = [
      .init(request: 0x7E0, response: 0x7E8), .can29(0x10), .bmw(0x12), .extended(request: 0x750, response: 0x758, target: 0x40),
    ]
    let bus = AddressedBus(addresses.map { ($0, [0xF190: vin], false) })
    let link = CANDiagnosticLink(bus: bus)
    for address in addresses {
      let record = try await UDSClient(link: link, address: address).readData(0xF190)
      XCTAssertEqual(record, vin, address.label)
    }
    let frames = await bus.sent
    XCTAssertTrue(frames.contains(.init(id: 0x18DA_10F1, data: [0x03, 0x22, 0xF1, 0x90, 0, 0, 0, 0], extended: true)))
    XCTAssertTrue(frames.contains(.init(id: 0x6F1, data: [0x12, 0x03, 0x22, 0xF1, 0x90, 0, 0, 0])))
    // The flow-control frame carries the address prefix too.
    XCTAssertTrue(frames.contains(.init(id: 0x750, data: [0x40, 0x30, 0x00, 0x00, 0, 0, 0, 0])))
  }

  func testLongRequestsFollowTheModulesFlowControl() async throws {
    let authorization = AccessAuthorization()
    _ = try await authorization.grant(.code, operation: "test.write", duration: 60)
    for address in [ModuleAddress.can29(0x10), .bmw(0x12)] {
      let bus = AddressedBus([(address, [:], false)])
      let link = CANDiagnosticLink(bus: bus, authorization: authorization)
      try await UDSClient(link: link, address: address).writeData(0xF190, vin)
      let received = await bus.longRequests
      XCTAssertEqual(received, [[0x2E, 0xF1, 0x90] + vin], address.label)
    }
  }

  func testCANFDCarriesALongRequestAndAnswerInSingleFrames() async throws {
    let address = ModuleAddress.can29(0x10)
    let bus = AddressedBus([(address, [0xF190: vin], false)], fd: true)
    let link = CANDiagnosticLink(bus: bus, fd: true)
    let record = try await UDSClient(link: link, address: address).readData(0xF190)
    XCTAssertEqual(record, vin)
    let frames = await bus.sent
    XCTAssertEqual(frames.count, 1)
    XCTAssertTrue(frames[0].isFD)
    XCTAssertTrue(frames[0].isValid)
  }

  func testResponsePendingExtendsTheWaitAndSilenceIsNoResponse() async throws {
    let address = ModuleAddress.bmw(0x12)
    let bus = AddressedBus([(address, [0xF190: vin], false)], pendingFirst: true)
    let link = CANDiagnosticLink(bus: bus)
    let record = try await UDSClient(link: link, address: address).readData(0xF190)
    XCTAssertEqual(record, vin)
    do {
      _ = try await link.transact([0x22, 0xF1, 0x90], to: .bmw(0x40), timeout: .milliseconds(40))
      XCTFail("Expected no response")
    } catch let error as UDSError {
      XCTAssertEqual(error, .noResponse)
    }
  }

  func testThePolicyStopsARequestBeforeAnyFrameIsSent() async throws {
    let bus = AddressedBus([(.can29(0x10), [:], false)])
    let link = CANDiagnosticLink(bus: bus)
    for request: [UInt8] in [[0x2E, 0xF1, 0x90, 0x00], [0x34, 0x00], [0x10, 0x02]] {
      do {
        _ = try await link.transact(request, to: .can29(0x10), timeout: .milliseconds(50))
        XCTFail("Expected a refusal")
      } catch is TransportError {}
    }
    let frames = await bus.sent
    XCTAssertTrue(frames.isEmpty)
  }

  func testSweepFindsModulesAndFallsBackToKWP2000() async throws {
    let bus = AddressedBus([
      (.bmw(0x12), [:], true), (.bmw(0x60), [0xF190: vin, 0xF187: Array("8K0907115".utf8)], false),
    ])
    let link = CANDiagnosticLink(bus: bus)
    let result = try await LinkModuleScan.scan(
      link: link, candidates: LinkModuleScan.candidates(.bmwExtended), probeTimeout: .milliseconds(15))
    XCTAssertEqual(result.modules.map(\.requestID), [0x12, 0x60])
    XCTAssertTrue(result.isComplete)
    let legacy = result.modules[0]
    XCTAssertEqual(legacy.transport, .bmwExtended)
    XCTAssertEqual(legacy.identification.first?.text, "DME 7.2")
    XCTAssertEqual(legacy.faultMemory, .read)
    XCTAssertEqual(legacy.codes, [.init(raw: 0x278A00, status: 0x09)])
    let modern = result.modules[1]
    XCTAssertEqual(modern.record(0xF190)?.text, "WVWZZZ3DZ68001234")
    XCTAssertEqual(modern.codes, [.init(raw: 0x017100, status: 0x09)])
  }

  func testKWPStatusMapsOntoUDSStatusBits() {
    XCTAssertEqual(KWP2000Faults.status(0x20), 0x08)
    XCTAssertEqual(KWP2000Faults.status(0x40), 0x04)
    XCTAssertEqual(KWP2000Faults.status(0xE0), 0x89)
    XCTAssertEqual(KWP2000Faults.status(0x00), 0x00)
    XCTAssertEqual(KWP2000Faults.codes([0x02, 0x01, 0x02, 0x20, 0x01, 0x02, 0x20]).count, 1)
    XCTAssertTrue(KWP2000Faults.codes([0x03, 0x01]).isEmpty)
  }

  func testSLCANEncodesExtendedAndFDFrames() {
    XCTAssertEqual(SLCANBus.encode(.init(id: 0x18DA_10F1, data: [0x02, 0x3E, 0x00], extended: true)), "T18DA10F13023E00")
    let fd = CANFrame(id: 0x7E0, data: Array(repeating: 0xAA, count: 12), fd: true)
    XCTAssertEqual(SLCANBus.encode(fd), "b7E09" + String(repeating: "AA", count: 12))
    XCTAssertEqual(SLCANBus.decode(SLCANBus.encode(fd)), fd)
    XCTAssertNil(SLCANBus.decode("t7E0901"))
    XCTAssertNil(SLCANBus.decode("T18DA10F1"))
    XCTAssertFalse(CANFrame(id: 0x7E0, data: Array(repeating: 0, count: 9), fd: true).isValid)
  }
}
