import XCTest
@testable import ApexCore

private let tester = J1939ID.serviceTool
private let engine: UInt8 = 0
private let transmission: UInt8 = 3
private let brakes: UInt8 = 11

private func frame(_ pgn: UInt32, from source: UInt8, to destination: UInt8 = 0xFF, priority: UInt8 = 6, _ data: [UInt8]) -> CANFrame {
  guard let id = J1939ID(priority: priority, pgn: pgn, source: source, destination: destination) else {
    return CANFrame(id: 0, data: [])
  }
  return CANFrame(id: id.raw, data: data, extended: true)
}

private func pgnBytes(_ pgn: UInt32) -> [UInt8] { [UInt8(pgn & 0xFF), UInt8((pgn >> 8) & 0xFF), UInt8((pgn >> 16) & 0xFF)] }

private func announcement(_ control: UInt8, pgn: UInt32, size: Int, window: UInt8 = 0xFF, from source: UInt8, to destination: UInt8) -> CANFrame {
  frame(J1939PGN.transportControl, from: source, to: destination, priority: 7,
        [control, UInt8(size & 0xFF), UInt8(size >> 8), UInt8((size + 6) / 7), window] + pgnBytes(pgn))
}

private func dataPackets(_ payload: [UInt8], from source: UInt8, to destination: UInt8) -> [CANFrame] {
  stride(from: 0, to: payload.count, by: 7).enumerated().map { index, start in
    var chunk = Array(payload[start..<min(start + 7, payload.count)])
    while chunk.count < 7 { chunk.append(0xFF) }
    return frame(J1939PGN.transportData, from: source, to: destination, priority: 7, [UInt8(index + 1)] + chunk)
  }
}

private func broadcast(_ pgn: UInt32, _ payload: [UInt8], from source: UInt8) -> [CANFrame] {
  [announcement(32, pgn: pgn, size: payload.count, from: source, to: 0xFF)] + dataPackets(payload, from: source, to: 0xFF)
}

/// A bus with scripted control units. It answers requests the way J1939-21 prescribes.
private actor SimulatedJ1939Bus: CANBus {
  enum Response: Sendable {
    case single([UInt8])
    case broadcast([UInt8])
    /// RTS/CTS to the requester, accepting `window` packets per CTS.
    case connection([UInt8], window: UInt8)
    case acknowledge(UInt8)
  }
  private struct Key: Hashable {
    let address: UInt8
    let pgn: UInt32
  }

  private var inbound: [CANFrame] = []
  private(set) var sent: [CANFrame] = []
  private(set) var isOpen = false
  private(set) var completedConnections = 0
  private(set) var clearToSendCount = 0
  private var script: [Key: Response] = [:]
  private var connections: [UInt8: [UInt8]] = [:]
  private var contestClaim = false

  func open() async throws { isOpen = true }
  func close() async { isOpen = false }
  func inject(_ frames: [CANFrame]) { inbound.append(contentsOf: frames) }
  func answer(_ pgn: UInt32, at address: UInt8, with response: Response) { script[Key(address: address, pgn: pgn)] = response }
  func contestAddressClaim() { contestClaim = true }

  func receive(timeout: Duration) async throws -> CANFrame? {
    if inbound.isEmpty { try await Task.sleep(for: min(timeout, .milliseconds(2))) }
    return inbound.isEmpty ? nil : inbound.removeFirst()
  }

  func send(_ frame: CANFrame) async throws {
    guard isOpen else { throw TransportError.notConnected }
    sent.append(frame)
    guard let id = J1939ID(frame: frame) else { return }
    switch id.pgn {
    case J1939PGN.addressClaimed where contestClaim:
      inbound.append(ApexCoreTests.frame(J1939PGN.addressClaimed, from: id.source, [1, 2, 3, 4, 5, 6, 7, 8]))
    case J1939PGN.request where frame.data.count == 3:
      let pgn = UInt32(frame.data[0]) | UInt32(frame.data[1]) << 8 | UInt32(frame.data[2]) << 16
      guard let response = script[Key(address: id.destination, pgn: pgn)] else { return }
      let ecu = id.destination
      switch response {
      case .single(let data): inbound.append(ApexCoreTests.frame(pgn, from: ecu, data))
      case .broadcast(let data): inbound.append(contentsOf: ApexCoreTests.broadcast(pgn, data, from: ecu))
      case .connection(let data, let window):
        connections[ecu] = data
        inbound.append(announcement(16, pgn: pgn, size: data.count, window: window, from: ecu, to: id.source))
      case .acknowledge(let control):
        inbound.append(ApexCoreTests.frame(J1939PGN.acknowledgement, from: ecu, [control, 0xFF, 0xFF, 0xFF, id.source] + pgnBytes(pgn)))
      }
    case J1939PGN.transportControl where frame.data.count == 8:
      guard let payload = connections[id.destination] else { return }
      if frame.data[0] == 17 {
        clearToSendCount += 1
        let packets = dataPackets(payload, from: id.destination, to: id.source)
        let first = Int(frame.data[2]) - 1
        guard first >= 0, first < packets.count else { return }
        inbound.append(contentsOf: packets[first..<min(first + Int(frame.data[1]), packets.count)])
      } else if frame.data[0] == 19 {
        completedConnections += 1
        connections[id.destination] = nil
      }
    default: break
    }
  }
}

final class J1939Tests: XCTestCase {
  private let start = ContinuousClock.now

  // MARK: Identifier

  func testIdentifierRoundTrips() throws {
    let request = try XCTUnwrap(J1939ID(priority: 6, pgn: J1939PGN.request, source: tester, destination: engine))
    XCTAssertEqual(request.raw, 0x18EA_00F9)
    XCTAssertTrue(request.isPDU1)
    XCTAssertEqual(J1939ID(raw: 0x18EA_00F9), request)

    let speed = J1939ID(raw: 0x0CF0_0400)
    XCTAssertEqual(speed.priority, 3)
    XCTAssertEqual(speed.pgn, 61444)
    XCTAssertEqual(speed.source, engine)
    XCTAssertEqual(speed.destination, J1939ID.global)
    XCTAssertFalse(speed.isPDU1)
    XCTAssertEqual(speed.raw, 0x0CF0_0400)

    let faults = J1939ID(raw: 0x18FE_CA0B)
    XCTAssertEqual(faults.pgn, J1939PGN.activeFaults)
    XCTAssertEqual(faults.source, brakes)

    // The data page bit is part of the group number.
    let paged = try XCTUnwrap(J1939ID(priority: 7, pgn: 0x1FEF0, source: 0x21))
    XCTAssertEqual(J1939ID(raw: paged.raw), paged)
    XCTAssertEqual(paged.raw, 0x1DFE_F021)

    for raw: UInt32 in [0, 0x1FFF_FFFF, 0x1CEC_F900, 0x18EB_FF03, 0x00FE_E6EE] {
      XCTAssertEqual(J1939ID(raw: raw).raw, raw)
    }
  }

  func testIdentifierRejectsInvalidFields() {
    XCTAssertNil(J1939ID(priority: 8, pgn: 61444, source: 0))
    XCTAssertNil(J1939ID(pgn: 0x40000, source: 0))
    // A PDU1 group number has no low byte; the destination takes its place.
    XCTAssertNil(J1939ID(pgn: 0xEA01, source: 0, destination: 1))
    // A broadcast group ignores any destination.
    XCTAssertEqual(J1939ID(pgn: 65262, source: 0, destination: 5)?.destination, J1939ID.global)
    XCTAssertNil(J1939ID(frame: CANFrame(id: 0x7E8, data: [0])))
    XCTAssertNotNil(J1939ID(frame: CANFrame(id: 0x18FE_EE00, data: [0], extended: true)))
  }

  // MARK: Transport protocol

  func testBroadcastReassemblyWithInterleavedSources() {
    var transport = J1939Transport()
    let first = (0..<20).map { UInt8($0) }
    let second = (0..<9).map { UInt8(0x80 + $0) }
    let a = broadcast(J1939PGN.activeFaults, first, from: engine)
    let b = broadcast(J1939PGN.vehicleIdentification, second, from: transmission)
    var messages: [J1939Message] = []
    var replies: [CANFrame] = []
    for item in [a[0], b[0], a[1], b[1], a[2], b[2], a[3]] {
      let output = transport.handle(J1939ID(raw: item.id), data: item.data, answering: true, now: start)
      replies += output.frames
      if let message = output.message { messages.append(message) }
    }
    XCTAssertTrue(replies.isEmpty, "A broadcast is never answered")
    XCTAssertEqual(messages, [
      J1939Message(pgn: J1939PGN.vehicleIdentification, source: transmission, data: second),
      J1939Message(pgn: J1939PGN.activeFaults, source: engine, data: first),
    ])
    XCTAssertEqual(transport.activeSessions, 0)
  }

  func testConnectionToTesterIsAnsweredWithFlowControl() throws {
    var transport = J1939Transport()
    let payload = (0..<30).map { UInt8($0) }  // 5 packets
    let rts = announcement(16, pgn: J1939PGN.previouslyActiveFaults, size: 30, window: 2, from: engine, to: tester)
    var output = transport.handle(J1939ID(raw: rts.id), data: rts.data, answering: true, now: start)
    XCTAssertEqual(output.frames.map(\.id), [0x1CEC_00F9])
    XCTAssertEqual(output.frames.first?.data, [17, 2, 1, 0xFF, 0xFF, 0xCB, 0xFE, 0x00])

    var controls: [[UInt8]] = []
    var message: J1939Message?
    for packet in dataPackets(payload, from: engine, to: tester) {
      output = transport.handle(J1939ID(raw: packet.id), data: packet.data, answering: true, now: start)
      controls += output.frames.map(\.data)
      message = output.message ?? message
    }
    XCTAssertEqual(controls, [
      [17, 2, 3, 0xFF, 0xFF, 0xCB, 0xFE, 0x00],
      [17, 1, 5, 0xFF, 0xFF, 0xCB, 0xFE, 0x00],
      [19, 30, 0, 5, 0xFF, 0xCB, 0xFE, 0x00],
    ])
    XCTAssertEqual(message, J1939Message(pgn: J1939PGN.previouslyActiveFaults, source: engine, destination: tester, data: payload))
  }

  func testConnectionBetweenOtherNodesIsFollowedSilently() {
    var transport = J1939Transport()
    let payload = (0..<15).map { UInt8($0) }
    var frames = [announcement(16, pgn: 65259, size: 15, from: engine, to: 0x17)] + dataPackets(payload, from: engine, to: 0x17)
    // The same exchange addressed to the tester while it holds no address.
    frames += [announcement(16, pgn: 65259, size: 15, from: transmission, to: tester)] + dataPackets(payload, from: transmission, to: tester)
    var messages = 0
    for item in frames {
      let output = transport.handle(J1939ID(raw: item.id), data: item.data, answering: item.id & 0xFF == 0, now: start)
      XCTAssertTrue(output.frames.isEmpty)
      if output.message?.data == payload { messages += 1 }
    }
    XCTAssertEqual(messages, 2)
  }

  func testTimeoutsDropSessionsAndAbortOnlyOwnConnection() {
    var transport = J1939Transport()
    let payload = (0..<20).map { UInt8($0) }
    let bam = broadcast(J1939PGN.activeFaults, payload, from: engine)
    let rts = announcement(16, pgn: J1939PGN.previouslyActiveFaults, size: 20, from: transmission, to: tester)
    _ = transport.handle(J1939ID(raw: bam[0].id), data: bam[0].data, answering: true, now: start)
    _ = transport.handle(J1939ID(raw: bam[1].id), data: bam[1].data, answering: true, now: start)
    _ = transport.handle(J1939ID(raw: rts.id), data: rts.data, answering: true, now: start)
    XCTAssertEqual(transport.activeSessions, 2)
    XCTAssertTrue(transport.isReceiving(from: engine))

    XCTAssertTrue(transport.expire(now: start.advanced(by: .milliseconds(700))).isEmpty)
    // The broadcast is past T1; the connection still waits for T2.
    XCTAssertTrue(transport.expire(now: start.advanced(by: .milliseconds(800))).isEmpty)
    XCTAssertFalse(transport.isReceiving(from: engine))
    XCTAssertEqual(transport.activeSessions, 1)
    let aborts = transport.expire(now: start.advanced(by: .milliseconds(1300)))
    XCTAssertEqual(aborts.map(\.id), [0x1CEC_03F9])
    XCTAssertEqual(aborts.first?.data, [255, 3, 0xFF, 0xFF, 0xFF, 0xCB, 0xFE, 0x00])
    XCTAssertEqual(transport.activeSessions, 0)

    // Late packets of the expired broadcast no longer complete anything.
    for packet in bam.dropFirst(2) {
      XCTAssertNil(transport.handle(J1939ID(raw: packet.id), data: packet.data, answering: true, now: start).message)
    }
  }

  func testTransportRejectsBadAnnouncementsAndSequences() {
    var transport = J1939Transport(sessionLimit: 2)
    func feed(_ item: CANFrame) -> J1939Transport.Output {
      transport.handle(J1939ID(raw: item.id), data: item.data, answering: true, now: start)
    }
    // Larger than the protocol allows, smaller than needs it, and a packet count that does not match.
    let tooLarge = frame(J1939PGN.transportControl, from: engine, priority: 7, [32, 0xFA, 0x06, 255, 0xFF] + pgnBytes(65226))
    let tooSmall = frame(J1939PGN.transportControl, from: engine, priority: 7, [32, 8, 0, 2, 0xFF] + pgnBytes(65226))
    let mismatch = frame(J1939PGN.transportControl, from: engine, priority: 7, [32, 20, 0, 9, 0xFF] + pgnBytes(65226))
    for item in [tooLarge, tooSmall, mismatch] { _ = feed(item) }
    XCTAssertEqual(transport.activeSessions, 0)
    // Truncated frames are ignored.
    XCTAssertEqual(transport.handle(J1939ID(raw: tooLarge.id), data: [32, 20], answering: true, now: start), .init())

    // A skipped packet ends a broadcast without a message.
    let bam = broadcast(65226, (0..<20).map { UInt8($0) }, from: engine)
    XCTAssertNil(feed(bam[0]).message)
    XCTAssertNil(feed(bam[2]).message)
    XCTAssertEqual(transport.activeSessions, 0)
    XCTAssertNil(feed(bam[3]).message)

    // In the tester's own connection it also tells the sender.
    _ = feed(announcement(16, pgn: 65227, size: 20, from: engine, to: tester))
    let packets = dataPackets((0..<20).map { UInt8($0) }, from: engine, to: tester)
    XCTAssertEqual(feed(packets[1]).frames.first?.data.prefix(2), [255, 7])

    // The session table is bounded.
    _ = feed(announcement(32, pgn: 65226, size: 20, from: 1, to: 0xFF))
    _ = feed(announcement(32, pgn: 65226, size: 20, from: 2, to: 0xFF))
    _ = feed(announcement(32, pgn: 65226, size: 20, from: 4, to: 0xFF))
    XCTAssertEqual(transport.activeSessions, 2)
    XCTAssertEqual(feed(announcement(16, pgn: 65227, size: 20, from: 5, to: tester)).frames.first?.data.prefix(2), [255, 1])

    // An abort from the sender frees its session.
    _ = feed(frame(J1939PGN.transportControl, from: 1, priority: 7, [255, 2, 0xFF, 0xFF, 0xFF] + pgnBytes(65226)))
    XCTAssertEqual(transport.activeSessions, 1)
  }

  func testLargestMessageReassembles() {
    var transport = J1939Transport()
    let payload = (0..<1785).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    var message: J1939Message?
    for item in broadcast(65259, payload, from: engine) {
      message = transport.handle(J1939ID(raw: item.id), data: item.data, answering: false, now: start).message ?? message
    }
    XCTAssertEqual(message?.data, payload)
  }

  // MARK: Diagnostic messages

  func testDM1SingleFrameLampsAndCode() throws {
    // MIL off, red stop off, amber warning on, protect off; SPN 110 FMI 0, 5 occurrences.
    let message = try XCTUnwrap(J1939DiagnosticMessage(data: [0x04, 0xFF, 0x6E, 0x00, 0x00, 0x05, 0xFF, 0xFF]))
    XCTAssertEqual(message.lamps.malfunction, .off)
    XCTAssertEqual(message.lamps.redStop, .off)
    XCTAssertEqual(message.lamps.amberWarning, .on)
    XCTAssertEqual(message.lamps.protect, .off)
    XCTAssertTrue(message.lamps.anyLit)
    XCTAssertEqual(message.codes, [J1939DTC(spn: 110, fmi: 0, occurrenceCount: 5)])
    XCTAssertEqual(message.codes.first?.parameterName, L10n.text("Engine coolant temperature", table: "J1939"))
  }

  func testLampDecoding() {
    // MIL on and flashing fast, red stop on and flashing slowly, amber not available, protect on steady.
    let lamps = J1939Lamps(status: 0b01_01_11_01, flash: 0b01_00_11_11)
    XCTAssertEqual(lamps.malfunction, .fastFlash)
    XCTAssertEqual(lamps.redStop, .slowFlash)
    XCTAssertEqual(lamps.amberWarning, .notAvailable)
    XCTAssertEqual(lamps.protect, .on)
    // A lamp that is off stays off whatever the flash bits say.
    XCTAssertEqual(J1939Lamps(status: 0, flash: 0).malfunction, .off)
    XCTAssertFalse(J1939Lamps(status: 0, flash: 0).anyLit)
    XCTAssertFalse(J1939Lamps(status: 0xFF, flash: 0xFF).anyLit)
  }

  func testSuspectParameterBitPacking() throws {
    // SPN 1208 (0x4B8) FMI 4, count 10.
    let low = try XCTUnwrap(J1939DTC(bytes: [0xB8, 0x04, 0x04, 0x0A]))
    XCTAssertEqual(low, J1939DTC(spn: 1208, fmi: 4, occurrenceCount: 10))
    // The three highest SPN bits sit above the FMI: SPN 0x7FFFF, FMI 31, count not available.
    let high = try XCTUnwrap(J1939DTC(bytes: [0xFF, 0xFF, 0xFF, 0x7F]))
    XCTAssertEqual(high.spn, 0x7FFFF)
    XCTAssertEqual(high.fmi, 31)
    XCTAssertNil(high.occurrenceCount)
    XCTAssertFalse(high.usesLegacyConversion)
    // SPN 520198 = 0x7F006 → low 0x06, mid 0xF0, high bits 0b111.
    let proprietary = try XCTUnwrap(J1939DTC(bytes: [0x06, 0xF0, 0xE9, 0x81]))
    XCTAssertEqual(proprietary.spn, 520198)
    XCTAssertEqual(proprietary.fmi, 9)
    XCTAssertEqual(proprietary.occurrenceCount, 1)
    XCTAssertTrue(proprietary.usesLegacyConversion)
    for code in [low, high, proprietary] { XCTAssertEqual(J1939DTC(bytes: code.encoded), code) }
    XCTAssertNil(J1939DTC(bytes: [1, 2, 3]))
  }

  func testDiagnosticMessageEdges() throws {
    // "No active fault" is an all-zero code.
    let none = try XCTUnwrap(J1939DiagnosticMessage(data: [0x00, 0xFF, 0, 0, 0, 0, 0xFF, 0xFF]))
    XCTAssertTrue(none.codes.isEmpty)
    XCTAssertFalse(none.lamps.anyLit)
    XCTAssertNil(J1939DiagnosticMessage(data: [0x00]))
    // A truncated last code is dropped, a repeated one is listed once.
    let codes = [J1939DTC(spn: 100, fmi: 1, occurrenceCount: 2), J1939DTC(spn: 190, fmi: 2, occurrenceCount: 1)]
    let data = [0x50, 0xFF] + codes.flatMap(\.encoded) + codes[0].encoded + [0x12, 0x34]
    XCTAssertEqual(J1939DiagnosticMessage(data: data)?.codes, codes)
    let original = J1939DiagnosticMessage(lamps: J1939Lamps(status: 0x50, flash: 0xFF), codes: codes)
    XCTAssertEqual(J1939DiagnosticMessage(data: original.encoded), original)
  }

  func testFailureModeTextInBothLanguages() {
    for fmi in UInt8(0)...31 {
      let key = J1939FMI.english[fmi] ?? "Reserved failure mode"
      let german = L10n.text(key, table: "J1939", language: .german)
      XCTAssertNotEqual(german, key, "FMI \(fmi) has no German text")
      XCTAssertEqual(L10n.text(key, table: "J1939", language: .english), key)
    }
    XCTAssertEqual(J1939FMI.english.count, 23)
    XCTAssertEqual(L10n.text("Voltage above normal or shorted to high source", table: "J1939", language: .german),
                   "Spannung über Normalwert oder Kurzschluss nach Plus")
  }

  func testCatalogNamesAreLocalized() {
    XCTAssertEqual(Set(J1939Catalog.parameters.map(\.spn)).count, J1939Catalog.parameters.count)
    for parameter in J1939Catalog.parameters {
      XCTAssertNotEqual(L10n.text(parameter.name, table: "J1939", language: .german), parameter.name, parameter.name)
    }
    for name in J1939SourceAddress.english.values {
      XCTAssertNotEqual(L10n.text(name, table: "J1939", language: .german), name, name)
    }
  }

  func testIdentificationText() {
    XCTAssertEqual(J1939Identification.vin(Array("1XKYDP9X0FJ123456*".utf8)), "1XKYDP9X0FJ123456")
    XCTAssertEqual(J1939Identification.component(Array("SIM*X15**UNIT7*".utf8) + [0xFF, 0xFF]), ["SIM", "X15", "", "UNIT7"])
    XCTAssertEqual(J1939Identification.software([2] + Array("SIM-1.0*CAL-7*".utf8)), ["SIM-1.0", "CAL-7"])
    XCTAssertNil(J1939Identification.vin([0xFF, 0xFF, 0x00]))
  }

  // MARK: Live values

  private func value(_ spn: UInt32, _ pgn: UInt32, _ data: [UInt8]) -> J1939ValueState? {
    J1939Catalog.decode(pgn: pgn, data: data).first { $0.parameter.spn == spn }?.state
  }

  private func assertValue(_ state: J1939ValueState?, _ expected: Double, accuracy: Double = 0.0001, line: UInt = #line) {
    guard case .value(let value)? = state else { return XCTFail("No value: \(String(describing: state))", line: line) }
    XCTAssertEqual(value, expected, accuracy: accuracy, line: line)
  }

  func testLiveValueScaling() {
    // EEC1: demand 40 %, actual 35 %, 621 rpm.
    let eec1: [UInt8] = [0xF0, 165, 160, 0x68, 0x13, 0xFF, 0xFF, 0xFF]
    assertValue(value(190, 61444, eec1), 621)
    assertValue(value(512, 61444, eec1), 40)
    assertValue(value(513, 61444, eec1), 35)
    // EEC2: pedal 50 %, load 64 %.
    assertValue(value(91, 61443, [0xFF, 125, 64, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 50)
    assertValue(value(92, 61443, [0xFF, 125, 64, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 64)
    // ET1: coolant 85 °C, fuel 30 °C, oil 90 °C.
    let et1: [UInt8] = [125, 70, 0x60, 0x2D, 0xFF, 0xFF, 0xFF, 0xFF]
    assertValue(value(110, 65262, et1), 85)
    assertValue(value(174, 65262, et1), 30)
    assertValue(value(175, 65262, et1), 90)
    // EFL/P1: oil pressure 400 kPa, coolant level 100 %.
    let efl: [UInt8] = [50, 0xFF, 200, 100, 0xFF, 0xFF, 0xFF, 250]
    assertValue(value(94, 65263, efl), 200)
    assertValue(value(98, 65263, efl), 80)
    assertValue(value(100, 65263, efl), 400)
    assertValue(value(111, 65263, efl), 100)
    // CCVS: 80 km/h.
    assertValue(value(84, 65265, [0xFF, 0x00, 0x50, 0xFF, 0xFF, 90, 0xFF, 0xFF]), 80)
    assertValue(value(86, 65265, [0xFF, 0x00, 0x50, 0xFF, 0xFF, 90, 0xFF, 0xFF]), 90)
    // LFE: 25 L/h.
    assertValue(value(183, 65266, [0xF4, 0x01, 0x00, 0x04, 0xFF, 0xFF, 0xFF, 0xFF]), 25)
    assertValue(value(184, 65266, [0xF4, 0x01, 0x00, 0x04, 0xFF, 0xFF, 0xFF, 0xFF]), 2)
    // AMB: 101 kPa, ambient 20 °C, inlet 25 °C.
    let amb: [UInt8] = [202, 0xFF, 0xFF, 0xA0, 0x24, 65, 0xFF, 0xFF]
    assertValue(value(108, 65269, amb), 101)
    assertValue(value(171, 65269, amb), 20)
    assertValue(value(172, 65269, amb), 25)
    // IC1: boost 180 kPa, intake 45 °C.
    assertValue(value(102, 65270, [0xFF, 90, 85, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 180)
    assertValue(value(105, 65270, [0xFF, 90, 85, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 45)
    // VEP1: -5 A net, 27.5 V battery.
    let vep: [UInt8] = [120, 40, 0x30, 0x02, 0x26, 0x02, 0xFF, 0xFF]
    assertValue(value(114, 65271, vep), -5)
    assertValue(value(167, 65271, vep), 28)
    assertValue(value(168, 65271, vep), 27.5)
    // HOURS: 12 345.65 h.
    assertValue(value(247, 65253, [0x81, 0xC4, 0x03, 0x00, 0xFF, 0xFF, 0xFF, 0xFF]), 12345.65)
    // VD: total 100 000 km; VDHR: total 100 000 km in 5 m steps.
    assertValue(value(245, 65248, [0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x35, 0x0C, 0x00]), 100_000)
    assertValue(value(917, 65217, [0x00, 0x2D, 0x31, 0x01, 0xFF, 0xFF, 0xFF, 0xFF]), 100_000)
    // TRF1: 1600 kPa, 80 °C.
    assertValue(value(127, 65272, [0xFF, 0xFF, 0xFF, 100, 0x20, 0x2C, 0xFF, 0xFF]), 1600)
    assertValue(value(177, 65272, [0xFF, 0xFF, 0xFF, 100, 0x20, 0x2C, 0xFF, 0xFF]), 80)
    // ETC2: sixth selected, reverse engaged, ratio 3.5.
    let etc2: [UInt8] = [131, 0xAC, 0x0D, 124, 0xFF, 0xFF, 0xFF, 0xFF]
    assertValue(value(524, 61445, etc2), 6)
    assertValue(value(523, 61445, etc2), -1)
    assertValue(value(526, 61445, etc2), 3.5)
    // DEF tank: 60 %, 15 °C.
    assertValue(value(1761, 65110, [150, 55, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 60)
    assertValue(value(3031, 65110, [150, 55, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]), 15)
  }

  func testNotAvailableAndErrorValues() {
    let et1: [UInt8] = [0xFF, 0xFE, 0x00, 0xFE, 0xFF, 0xFF, 0xFB, 0xFF]
    XCTAssertEqual(value(110, 65262, et1), .notAvailable)
    XCTAssertEqual(value(174, 65262, et1), .error)
    XCTAssertEqual(value(175, 65262, et1), .error)
    // The reserved band above the valid range is not a measurement.
    XCTAssertEqual(value(52, 65262, et1), .notAvailable)
    XCTAssertEqual(value(190, 61444, [0, 0, 0, 0x12, 0xFF, 0, 0, 0]), .notAvailable)
    XCTAssertEqual(value(247, 65253, [0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0]), .notAvailable)
    XCTAssertEqual(value(247, 65253, [0x00, 0x00, 0x00, 0xFE, 0, 0, 0, 0]), .error)
    // The highest valid raw values still decode.
    assertValue(value(110, 65262, [0xFA]), 210)
    assertValue(value(190, 61444, [0, 0, 0, 0xFF, 0xFA]), 8031.875)
    // A short payload yields only the parameters it holds.
    XCTAssertEqual(J1939Catalog.decode(pgn: 65262, data: [125, 70]).map(\.parameter.spn), [110, 174])
    XCTAssertTrue(J1939Catalog.decode(pgn: 65262, data: []).isEmpty)
    XCTAssertTrue(J1939Catalog.decode(pgn: 12345, data: [1, 2, 3, 4, 5, 6, 7, 8]).isEmpty)
    XCTAssertNil(J1939Reading(parameter: J1939Catalog.parameters[0], state: .error).formatted)
  }

  // MARK: Policy

  func testRequestWhitelist() async throws {
    for pgn in [J1939PGN.activeFaults, J1939PGN.previouslyActiveFaults, J1939PGN.vehicleIdentification,
                J1939PGN.componentIdentification, J1939PGN.softwareIdentification, 65253] {
      XCTAssertEqual(J1939RequestPolicy.tier(forRequesting: pgn, from: engine), .read)
      XCTAssertEqual(J1939RequestPolicy.tier(forRequesting: pgn, from: J1939ID.global), .read)
    }
    XCTAssertEqual(J1939RequestPolicy.tier(forRequesting: J1939PGN.clearActive, from: engine), .clear)
    XCTAssertEqual(J1939RequestPolicy.tier(forRequesting: J1939PGN.clearPreviouslyActive, from: engine), .clear)
    // A clear names one control unit.
    XCTAssertNil(J1939RequestPolicy.tier(forRequesting: J1939PGN.clearActive, from: J1939ID.global))
    // Memory access, proprietary groups, the transport protocol and anything unknown are never requested.
    for pgn: UInt32 in [55552, 54528, 61184, 65280, 60416, 60928, 61444, 0, 0x3FFFF] {
      XCTAssertNil(J1939RequestPolicy.tier(forRequesting: pgn, from: engine), "\(pgn)")
    }
    XCTAssertNil(J1939RequestPolicy.tier(forRequesting: J1939PGN.activeFaults, from: J1939ID.null))

    try await J1939RequestPolicy.authorize(requesting: J1939PGN.activeFaults, from: engine, with: nil)
    await assertThrows(TransportError.prohibitedCommand) {
      try await J1939RequestPolicy.authorize(requesting: 55552, from: engine, with: AccessAuthorization())
    }
    await assertThrows(TransportError.accessDenied(.clear)) {
      try await J1939RequestPolicy.authorize(requesting: J1939PGN.clearActive, from: engine, with: nil)
    }
  }

  // MARK: Monitor

  private func assertThrows<E: Error & Equatable>(_ expected: E, line: UInt = #line, _ body: () async throws -> Void) async {
    do {
      try await body()
      XCTFail("Expected \(expected)", line: line)
    } catch {
      XCTAssertEqual(error as? E, expected, line: line)
    }
  }

  private func settle(
    _ monitor: J1939Monitor, line: UInt = #line, until condition: @Sendable (J1939Snapshot) -> Bool
  ) async throws -> J1939Snapshot {
    for _ in 0..<400 {
      let snapshot = await monitor.snapshot()
      if condition(snapshot) { return snapshot }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("The monitor did not reach the expected state", line: line)
    return await monitor.snapshot()
  }

  private func makeMonitor(authorization: AccessAuthorization? = nil) async throws -> (J1939Monitor, SimulatedJ1939Bus) {
    let bus = SimulatedJ1939Bus()
    let monitor = J1939Monitor(bus: bus, authorization: authorization, claimSettle: .milliseconds(30))
    try await monitor.start()
    return (monitor, bus)
  }

  func testMonitorListensToSeveralSourcesWithoutTransmitting() async throws {
    let (monitor, bus) = try await makeMonitor()
    let codes = [
      J1939DTC(spn: 100, fmi: 1, occurrenceCount: 3), J1939DTC(spn: 110, fmi: 0, occurrenceCount: 1),
      J1939DTC(spn: 1761, fmi: 18, occurrenceCount: 9),
    ]
    let engineFaults = J1939DiagnosticMessage(lamps: J1939Lamps(status: 0b01_00_01_00, flash: 0xFF), codes: codes)
    let multi = broadcast(J1939PGN.activeFaults, engineFaults.encoded, from: engine)
    XCTAssertEqual(multi.count, 3)
    await bus.inject([
      frame(61444, from: engine, priority: 3, [0xF0, 165, 160, 0x68, 0x13, 0xFF, 0xFF, 0xFF]),
      multi[0],
      frame(61445, from: transmission, [131, 0xAC, 0x0D, 130, 0xFF, 0xFF, 0xFF, 0xFF]),
      multi[1],
      // A single-frame DM1 from the brakes while the engine's is still arriving.
      frame(J1939PGN.activeFaults, from: brakes, [0x10, 0xFF, 0x15, 0x03, 0x02, 0x01, 0xFF, 0xFF]),
      frame(65262, from: engine, [125, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]),
      multi[2],
      CANFrame(id: 0x7E8, data: [0x02, 0x41, 0x00]),
    ])
    let snapshot = try await settle(monitor) { $0.source(engine)?.active != nil && $0.source(brakes) != nil }
    XCTAssertEqual(snapshot.sources.map(\.address), [engine, transmission, brakes])
    XCTAssertEqual(snapshot.sources.map(\.name).first, J1939SourceAddress.name(0))
    let engineState = try XCTUnwrap(snapshot.source(engine))
    XCTAssertEqual(engineState.active, engineFaults)
    XCTAssertEqual(engineState.active?.lamps.malfunction, .on)
    XCTAssertEqual(engineState.active?.lamps.amberWarning, .on)
    XCTAssertEqual(engineState.readings.first { $0.parameter.spn == 190 }?.state, .value(621))
    XCTAssertEqual(engineState.readings.first { $0.parameter.spn == 110 }?.state, .value(85))
    XCTAssertEqual(engineState.readings.first { $0.parameter.spn == 174 }?.state, .notAvailable)
    XCTAssertEqual(snapshot.source(transmission)?.readings.first { $0.parameter.spn == 523 }?.state, .value(5))
    XCTAssertEqual(snapshot.source(brakes)?.active?.codes, [J1939DTC(spn: 789, fmi: 2, occurrenceCount: 1)])
    XCTAssertEqual(snapshot.source(brakes)?.active?.lamps.redStop, .on)
    XCTAssertEqual(snapshot.addressState, .unclaimed)
    XCTAssertTrue(snapshot.isRunning)
    let sent = await bus.sent
    XCTAssertTrue(sent.isEmpty, "Listening must not transmit")
    await monitor.stop()
    let open = await bus.isOpen
    XCTAssertFalse(open)
  }

  func testStoredFaultsOverConnectionAfterAddressClaim() async throws {
    let (monitor, bus) = try await makeMonitor()
    let stored = J1939DiagnosticMessage(
      lamps: J1939Lamps(status: 0, flash: 0xFF),
      codes: (0..<6).map { J1939DTC(spn: 500 + $0, fmi: UInt8($0), occurrenceCount: 2) })
    await bus.answer(J1939PGN.previouslyActiveFaults, at: engine, with: .connection(stored.encoded, window: 2))
    await bus.inject([frame(61444, from: engine, [0, 0, 0, 0, 0, 0, 0, 0])])

    let answer = try await monitor.requestStoredFaults(from: engine)
    XCTAssertEqual(answer, stored)
    let sent = await bus.sent
    XCTAssertEqual(sent.first?.id, 0x18EE_FFF9, "The address claim comes first")
    XCTAssertEqual(sent.first?.data.count, 8)
    XCTAssertEqual(sent.dropFirst().first, CANFrame(id: 0x18EA_00F9, data: [0xCB, 0xFE, 0x00], extended: true))
    let flow = sent.dropFirst(2)
    XCTAssertEqual(flow.map(\.id), Array(repeating: 0x1CEC_00F9, count: 3))
    XCTAssertEqual(flow.map { $0.data[0] }, [17, 17, 19])
    let completed = await bus.completedConnections
    XCTAssertEqual(completed, 1)
    let snapshot = await monitor.snapshot()
    XCTAssertEqual(snapshot.addressState, .claimed)
    XCTAssertEqual(snapshot.source(engine)?.previouslyActive, stored)

    // The address is claimed once only.
    _ = try await monitor.requestStoredFaults(from: engine)
    let claims = await bus.sent.filter { $0.id == 0x18EE_FFF9 }
    XCTAssertEqual(claims.count, 1)
    await monitor.stop()
  }

  func testIdentificationToleratesRefusalAndSilence() async throws {
    let (monitor, bus) = try await makeMonitor()
    await bus.answer(J1939PGN.vehicleIdentification, at: engine, with: .broadcast(Array("SIMULATED00000001*".utf8)))
    await bus.answer(J1939PGN.componentIdentification, at: engine, with: .acknowledge(1))
    await bus.inject([frame(61444, from: engine, [0, 0, 0, 0, 0, 0, 0, 0])])
    let identification = try await monitor.requestIdentification(from: engine, timeout: .milliseconds(120))
    XCTAssertEqual(identification, J1939Identification(vin: "SIMULATED00000001"))

    await bus.answer(J1939PGN.softwareIdentification, at: engine, with: .single([1] + Array("SIM*".utf8)))
    let second = try await monitor.requestIdentification(from: engine, timeout: .milliseconds(120))
    XCTAssertEqual(second.software, ["SIM"])

    // A control unit that never answers is reported, not waited on forever.
    await assertThrows(J1939Error.noResponse) {
      _ = try await monitor.requestIdentification(from: transmission, timeout: .milliseconds(60))
    }
    await assertThrows(J1939Error.noResponse) {
      _ = try await monitor.requestStoredFaults(from: transmission, timeout: .milliseconds(60))
    }
    await assertThrows(J1939Error.refused(1)) { [bus] in
      await bus.answer(J1939PGN.previouslyActiveFaults, at: brakes, with: .acknowledge(1))
      _ = try await monitor.requestStoredFaults(from: brakes, timeout: .milliseconds(200))
    }
    await assertThrows(J1939Error.invalidAddress) { _ = try await monitor.requestStoredFaults(from: 0xFF) }
    await assertThrows(TransportError.prohibitedCommand) { try await monitor.request(61444, from: engine) }
    await monitor.stop()
    await assertThrows(J1939Error.notRunning) { try await monitor.request(J1939PGN.activeFaults, from: engine) }
  }

  func testClearIsRefusedWithoutAuthorization() async throws {
    let authorization = AccessAuthorization()
    let (monitor, bus) = try await makeMonitor(authorization: authorization)
    await bus.answer(J1939PGN.clearActive, at: engine, with: .acknowledge(0))
    await assertThrows(TransportError.accessDenied(.clear)) { _ = try await monitor.clearFaults(.active, from: engine) }
    await assertThrows(TransportError.accessDenied(.clear)) { _ = try await monitor.clearFaults(.previouslyActive, from: engine) }
    var sent = await bus.sent
    XCTAssertTrue(sent.isEmpty, "A refused clear sends nothing, not even an address claim")
    let trail = await authorization.trail
    XCTAssertEqual(trail.map(\.decision), [.deniedNoGrant, .deniedNoGrant])

    // A monitor without any authorization can never clear.
    let unattended = J1939Monitor(bus: SimulatedJ1939Bus(), claimSettle: .milliseconds(10))
    try await unattended.start()
    await assertThrows(TransportError.accessDenied(.clear)) { _ = try await unattended.clearFaults(.active, from: engine) }
    await unattended.stop()

    // With the user's confirmation the request goes out and the acknowledgement decides the outcome.
    let grant = try await authorization.grant(.clear, operation: "j1939.clearActiveFaults")
    let cleared = try await monitor.clearFaults(.active, from: engine)
    XCTAssertEqual(cleared, .cleared)
    sent = await bus.sent
    XCTAssertEqual(sent.last, CANFrame(id: 0x18EA_00F9, data: [0xD3, 0xFE, 0x00], extended: true))
    await bus.answer(J1939PGN.clearPreviouslyActive, at: engine, with: .acknowledge(1))
    let declined = try await monitor.clearFaults(.previouslyActive, from: engine)
    XCTAssertEqual(declined, .declined(1))
    let silent = try await monitor.clearFaults(.active, from: transmission, timeout: .milliseconds(60))
    XCTAssertEqual(silent, .noResponse)
    await assertThrows(J1939Error.invalidAddress) { _ = try await monitor.clearFaults(.active, from: 0xFF) }

    await authorization.revoke(grant)
    await assertThrows(TransportError.accessDenied(.clear)) { _ = try await monitor.clearFaults(.active, from: engine) }
    await monitor.stop()
  }

  func testTesterYieldsWhenTheAddressIsContested() async throws {
    let (monitor, bus) = try await makeMonitor()
    await bus.contestAddressClaim()
    await bus.answer(J1939PGN.previouslyActiveFaults, at: engine, with: .single([0, 0xFF, 0, 0, 0, 0, 0xFF, 0xFF]))
    await assertThrows(J1939Error.addressContested) { _ = try await monitor.requestStoredFaults(from: engine) }
    await assertThrows(J1939Error.addressContested) { _ = try await monitor.requestStoredFaults(from: engine) }
    let sent = await bus.sent
    XCTAssertEqual(sent.map(\.id), [0x18EE_FFF9], "Only the single claim was sent, no request")
    let state = await monitor.snapshot().addressState
    XCTAssertEqual(state, .contested)
    await monitor.stop()

    // Traffic from 0xF9 before any claim: the tester does not even claim.
    let (second, secondBus) = try await makeMonitor()
    await secondBus.inject([frame(J1939PGN.request, from: tester, to: engine, [0xCA, 0xFE, 0x00])])
    _ = try await settle(second) { $0.frameCount == 1 }
    await assertThrows(J1939Error.addressContested) { try await second.request(J1939PGN.activeFaults, from: engine) }
    let silent = await secondBus.sent
    XCTAssertTrue(silent.isEmpty)
    await second.stop()
  }

  func testTesterAnswersRequestForItsAddressClaimOnlyAfterClaiming() async throws {
    let (monitor, bus) = try await makeMonitor()
    let ask = frame(J1939PGN.request, from: engine, to: J1939ID.global, [0x00, 0xEE, 0x00])
    await bus.inject([ask])
    _ = try await settle(monitor) { $0.frameCount == 1 }
    var sent = await bus.sent
    XCTAssertTrue(sent.isEmpty)
    await bus.answer(J1939PGN.activeFaults, at: engine, with: .single([0, 0xFF, 0, 0, 0, 0, 0xFF, 0xFF]))
    try await monitor.request(J1939PGN.activeFaults, from: engine)
    await bus.inject([ask])
    _ = try await settle(monitor) { $0.frameCount >= 3 }
    sent = await bus.sent
    XCTAssertEqual(sent.map(\.id), [0x18EE_FFF9, 0x18EA_00F9, 0x18EE_FFF9])
    XCTAssertEqual(sent.first?.data, sent.last?.data)
    await monitor.stop()
  }
}
