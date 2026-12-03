import XCTest
@testable import ApexCore

final class TP20Tests: XCTestCase {
  private let engine = ModuleAddress.tp20(0x01)
  /// Simulated record, not taken from a vehicle.
  private static let identification: [UInt8] =
    Array("3D0907553B  ".utf8) + Array("0007".utf8) + [0x03, 0x00, 0x2E, 0xED] + [0x00, 0x00, 0x00, 0x01, 0x23, 0x45]
    + Array("SIMULATED ENGINE".utf8)

  private func link(_ bus: SimulatedTP20Bus, authorization: AccessAuthorization? = nil) -> TP20Link {
    TP20Link(bus: bus, authorization: authorization, setupTimeout: .milliseconds(150), idleBeforeTest: .milliseconds(60))
  }

  func testTimingBytesAndPacketOpcodes() {
    XCTAssertEqual(TP20.duration(ofTimingByte: 0x8A), .milliseconds(100))
    XCTAssertEqual(TP20.duration(ofTimingByte: 0x4A), .milliseconds(10))
    XCTAssertEqual(TP20.duration(ofTimingByte: 0x32), .milliseconds(5))
    XCTAssertEqual(TP20.duration(ofTimingByte: 0xC2), .milliseconds(200))
    XCTAssertEqual(TP20.timingByte(for: .milliseconds(5)), 0x32)
    XCTAssertEqual(TP20.timingByte(for: .milliseconds(10)), 0x4A)
    XCTAssertEqual(TP20.timingByte(for: .milliseconds(100)), 0x8A)
    XCTAssertEqual(TP20.timingByte(for: .seconds(60)), 0xFF)

    var sequence: UInt8 = 0xE
    let single = TP20.packets(for: [0x1A, 0x9B], sequence: &sequence, blockSize: 15)
    XCTAssertEqual(single, [[0x1E, 0x00, 0x02, 0x1A, 0x9B]])
    // 20 bytes plus the length prefix are four packets; a block of two asks for an acknowledge after the second.
    let long = TP20.packets(for: Array(0..<20), sequence: &sequence, blockSize: 2)
    XCTAssertEqual(long.map { $0[0] }, [0x2F, 0x00, 0x21, 0x12])
    XCTAssertEqual(Array(long[0].dropFirst()), [0x00, 20, 0, 1, 2, 3, 4])
    XCTAssertEqual(long[3], [0x12, 19])
    XCTAssertEqual(sequence, 3)
  }

  func testSetupParametersAndSingleFrameExchange() async throws {
    let bus = SimulatedTP20Bus(modules: [0x01: .init(answers: [[0x21, 0x01]: [[0x61, 0x01, 0xAA]]])])
    let link = link(bus)
    let answer = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x61, 0x01, 0xAA])
    let sent = await bus.sent
    XCTAssertEqual(sent[0], CANFrame(id: UInt32(0x200), data: [0x01, 0xC0, 0x00, 0x10, 0x00, 0x03, 0x01]))
    XCTAssertEqual(sent[1], CANFrame(id: UInt32(0x740), data: [0xA0, 0x0F, 0x8A, 0xFF, 0x32, 0xFF]))
    XCTAssertEqual(sent[2], CANFrame(id: UInt32(0x740), data: [0x10, 0x00, 0x02, 0x21, 0x01]))
    // The module's answer was its packet 0, so the tester expects 1 next.
    XCTAssertEqual(sent[3], CANFrame(id: UInt32(0x740), data: [0xB1]))
    let open = await link.openAddress
    XCTAssertEqual(open, 0x01)

    // A second request right away reuses the channel without a test.
    _ = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    var state = await bus.state
    XCTAssertEqual(state.setups, 1)
    XCTAssertEqual(state.tests, 0)

    // After a pause the channel is tested first.
    try await Task.sleep(for: .milliseconds(90))
    _ = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    state = await bus.state
    XCTAssertEqual(state.setups, 1)
    XCTAssertEqual(state.tests, 1)

    await link.close()
    state = await bus.state
    XCTAssertEqual(state.disconnects, 1)
    XCTAssertEqual(state.violations, [])
    let closed = await link.openAddress
    XCTAssertNil(closed)
  }

  func testMultiPacketBothDirectionsWithBlocksAndSequenceWrap() async throws {
    let request: [UInt8] = [0x31, 0x01] + (0..<62).map { UInt8($0) }
    let reply: [UInt8] = [0x71, 0x01] + (0..<150).map { UInt8(255 - $0) }
    // The module takes three packets per block and sends its last packet without asking for an acknowledge.
    let bus = SimulatedTP20Bus(modules: [
      0x01: .init(answers: [request: [reply], [0x21, 0x02]: [[0x61, 0x02]]], blockSize: 3, acknowledgeLast: false, notReadyOnce: true)
    ])
    let authorization = AccessAuthorization()
    try await authorization.grant(.actuate, operation: "test")
    let link = link(bus, authorization: authorization)
    for _ in 0..<3 {
      let answer = try await link.transact(request, to: engine, timeout: .seconds(1))
      XCTAssertEqual(answer, reply)
    }
    let short = try await link.transact([0x21, 0x02], to: engine, timeout: .seconds(1))
    XCTAssertEqual(short, [0x61, 0x02])
    let state = await bus.state
    XCTAssertEqual(state.violations, [])
    XCTAssertEqual(state.setups, 1)
    // 66 bytes are ten packets per request, 154 are twenty-two per answer: both counters wrapped.
    XCTAssertEqual(state.received, [request, request, request, [0x21, 0x02]])
    XCTAssertGreaterThan(state.packetsReceived, 16)
    XCTAssertGreaterThan(state.packetsSent, 16)
    XCTAssertEqual(state.notReadySent, 1)
    // Ten packets in blocks of three: acknowledges after 3, 6, 9 and the last.
    let opcodes = await bus.sent.filter { $0.id == 0x740 && $0.data[0] < 0x40 }.prefix(10).map { $0.data[0] >> 4 }
    XCTAssertEqual(Array(opcodes), [2, 2, 0, 2, 2, 0, 2, 2, 0, 1])
  }

  func testNegativeSetupAndUnansweredSetup() async throws {
    let bus = SimulatedTP20Bus(modules: [0x02: .init(setupRefusal: 0xD8)])
    let link = link(bus)
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .tp20(0x02), timeout: .seconds(1))
      XCTFail("Opened a refused channel")
    } catch { XCTAssertEqual(error as? TP20Error, .setupRefused(0xD8)) }
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .tp20(0x03), timeout: .seconds(1))
      XCTFail("Opened a channel to nobody")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .init(request: 0x7E0, response: 0x7E8), timeout: .seconds(1))
      XCTFail("Accepted a CAN address")
    } catch { XCTAssertEqual(error as? UDSError, .malformed) }
  }

  func testDroppedChannelIsReopened() async throws {
    let bus = SimulatedTP20Bus(modules: [0x01: .init(answers: [[0x21, 0x01]: [[0x61, 0x01]], [0x14, 0xFF, 0x00]: [[0x54, 0xFF, 0x00]]])])
    let authorization = AccessAuthorization()
    let link = link(bus, authorization: authorization)
    _ = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))

    // Dropped during a pause: the channel test goes unanswered and the channel is set up again.
    await bus.dropChannel()
    try await Task.sleep(for: .milliseconds(90))
    var answer = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x61, 0x01])
    var state = await bus.state
    XCTAssertEqual(state.setups, 2)

    // Dropped between two back-to-back reads: the missing acknowledge triggers the reopen.
    await bus.dropChannel()
    answer = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x61, 0x01])
    state = await bus.state
    XCTAssertEqual(state.setups, 3)

    // A request that changes the vehicle is not repeated on its own.
    try await authorization.grant(.clear, operation: "test")
    await bus.dropChannel()
    do {
      _ = try await link.transact([0x14, 0xFF, 0x00], to: engine, timeout: .seconds(1))
      XCTFail("Repeated a clear request")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
    state = await bus.state
    XCTAssertEqual(state.setups, 3)
    answer = try await link.transact([0x14, 0xFF, 0x00], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x54, 0xFF, 0x00])

    // The module says goodbye itself: seen before the next request, which opens a new channel.
    await bus.disconnectFromModule()
    answer = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x61, 0x01])
    state = await bus.state
    XCTAssertEqual(state.setups, 5)
    XCTAssertEqual(state.violations, [])
  }

  func testSilentModuleTimesOutThenRecovers() async throws {
    let bus = SimulatedTP20Bus(modules: [0x01: .init(answers: [[0x21, 0x01]: [[0x61, 0x01]]])])
    let link = link(bus)
    do {
      // Acknowledged by the transport, never answered by the application.
      _ = try await link.transact([0x21, 0x7F], to: engine, timeout: .milliseconds(200))
      XCTFail("Expected a timeout")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
    let answer = try await link.transact([0x21, 0x01], to: engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x61, 0x01])
    let state = await bus.state
    // The unanswered request made the link test the channel, which was still there.
    XCTAssertEqual(state.tests, 1)
    XCTAssertEqual(state.setups, 1)
  }

  func testResponsePendingAndNegativeAnswer() async throws {
    let bus = SimulatedTP20Bus(modules: [
      0x01: .init(answers: [
        [0x1A, 0x9B]: [[0x7F, 0x1A, 0x78], [0x7F, 0x1A, 0x78], [0x5A, 0x9B] + Self.identification],
        [0x21, 0x05]: [[0x7F, 0x21, 0x78]],
        [0x21, 0x06]: [[0x7F, 0x21, 0x31]],
      ])
    ])
    let link = link(bus)
    let answer = try await link.transact([0x1A, 0x9B], to: engine, timeout: .milliseconds(300))
    XCTAssertEqual(answer, [0x5A, 0x9B] + Self.identification)
    do {
      _ = try await UDSClient(link: link, address: engine).readLocalData(0x06)
      XCTFail("Expected a refusal")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x21, code: 0x31)) }
    let violations = await bus.state.violations
    XCTAssertEqual(violations, [])
  }

  func testPolicyRejectsBeforeAnythingIsSent() async throws {
    let bus = SimulatedTP20Bus(modules: [0x01: .init()])
    let link = link(bus, authorization: AccessAuthorization())
    do {
      _ = try await link.transact([0x14, 0xFF, 0x00], to: engine, timeout: .seconds(1))
      XCTFail("Cleared without a grant")
    } catch { XCTAssertEqual(error as? TransportError, .accessDenied(.clear)) }
    do {
      // KWP2000 writeMemoryByAddress has no tier at all.
      _ = try await link.transact([0x3D, 0x00, 0x00, 0x00, 0x01, 0xFF], to: engine, timeout: .seconds(1))
      XCTFail("Sent a prohibited request")
    } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
    let sent = await bus.sent
    XCTAssertEqual(sent, [])
  }

  func testSweepFindsExactlyThePresentModules() async throws {
    let bus = SimulatedTP20Bus(modules: [0x01: .init(), 0x17: .init(), 0x19: .init(setupRefusal: 0xD7), 0x46: .init()])
    let link = TP20Link(bus: bus)
    let found = try await link.sweep(timeout: .milliseconds(15))
    XCTAssertEqual(found, [.init(address: 0x01), .init(address: 0x17), .init(address: 0x19, refusal: 0xD7), .init(address: 0x46)])
    let state = await bus.state
    // Every granted channel was released again.
    XCTAssertEqual(state.disconnects, 3)
    XCTAssertEqual(state.violations, [])
    let setups = await bus.sent.filter { $0.id == 0x200 }.map { $0.data[0] }
    XCTAssertEqual(setups, VAGModuleDirectory.addresses)
    let presence = try await link.probe(0x19, timeout: .milliseconds(15))
    XCTAssertEqual(presence, .refused(0xD7))
  }

  func testReadsModuleIntoScanModel() async throws {
    // 16705 present, stored, lamp on; 00532 stored but not present now. Simulated values.
    let faults: [UInt8] = [0x58, 0x02, 0x41, 0x41, 0xE2, 0x02, 0x14, 0x27]
    let bus = SimulatedTP20Bus(modules: [
      0x01: .init(answers: [[0x1A, 0x9B]: [[0x5A, 0x9B] + Self.identification], [0x18, 0x02, 0xFF, 0x00]: [faults]]),
      0x17: .init(answers: [[0x1A, 0x9B]: [[0x7F, 0x1A, 0x11]], [0x18, 0x02, 0xFF, 0x00]: [[0x7F, 0x18, 0x12]]]),
      0x19: .init(setupRefusal: 0xD8),
    ])
    let link = link(bus)
    let result = try await link.scanModules([0x01, 0x02, 0x17, 0x19], probeTimeout: .milliseconds(15))
    XCTAssertTrue(result.isComplete)
    XCTAssertEqual(result.probedAddresses, 4)
    XCTAssertEqual(result.modules.map(\.requestID), [0x01, 0x17, 0x19])

    let engine = result.modules[0]
    XCTAssertEqual(engine.responseID, "01")
    XCTAssertEqual(engine.record(0xF187)?.text, "3D0907553B")
    XCTAssertEqual(engine.record(0xF189)?.text, "0007")
    XCTAssertEqual(engine.record(0xF197)?.text, "SIMULATED ENGINE")
    XCTAssertEqual(engine.record(TP20Identification.recordID)?.bytes, Self.identification)
    let identification = TP20Identification(payload: Self.identification)
    XCTAssertEqual(identification.coding, 0x002EED)
    XCTAssertEqual(identification.workshopCode, 0x12345)
    XCTAssertEqual(engine.faultMemory, .read)
    XCTAssertEqual(engine.codes.map(TP20ModuleReader.vagNumber), ["16705", "00532"])
    XCTAssertEqual(engine.codes[0].status, 0x89)
    XCTAssertEqual(engine.codes[0].failureType, 0xE2)
    XCTAssertTrue(engine.codes[0].testFailed && engine.codes[0].isConfirmed && engine.codes[0].warningIndicatorRequested)
    XCTAssertEqual(engine.codes[1].status, 0x08)
    XCTAssertFalse(engine.codes[1].testFailed)

    let cluster = result.modules[1]
    XCTAssertEqual(cluster.identification, [])
    XCTAssertEqual(cluster.faultMemory, .unsupported)
    XCTAssertEqual(cluster.negativeResponseCode, 0x12)
    XCTAssertEqual(result.modules[2].faultMemory, .noResponse)

    // Truncated and padded fault lists, and a record too short for the layout.
    XCTAssertEqual(TP20ModuleReader.codes([0x03, 0x41, 0x41, 0x60, 0x02]).count, 1)
    XCTAssertEqual(TP20ModuleReader.codes([0x01, 0xFF, 0xFF, 0x88]), [])
    XCTAssertEqual(TP20ModuleReader.status(fromKWP2000: 0x40), 0x05)
    let short = TP20Identification(payload: Array("3D0907553B  ".utf8))
    XCTAssertEqual(short.partNumber, "3D0907553B")
    XCTAssertNil(short.softwareVersion)
    XCTAssertNil(short.coding)
    XCTAssertNil(short.component)
  }

  func testDirectoryNamesAreLocalized() {
    XCTAssertEqual(Set(VAGModuleDirectory.addresses).count, VAGModuleDirectory.addresses.count)
    XCTAssertEqual(VAGModuleDirectory.entry(0x19)?.name(in: .german), "Diagnoseinterface für Datenbus")
    XCTAssertEqual(VAGModuleDirectory.entry(0x19)?.name(in: .english), "CAN gateway")
    for entry in VAGModuleDirectory.entries {
      XCTAssertFalse(entry.name(in: .german).isEmpty)
      XCTAssertEqual(entry.name(in: .english), entry.key)
    }
    for address: UInt8 in [0x01, 0x02, 0x03, 0x08, 0x09, 0x15, 0x16, 0x17, 0x19, 0x25, 0x37, 0x46, 0x56] {
      XCTAssertNotNil(VAGModuleDirectory.name(of: address))
    }
  }
}

/// A CAN bus with simulated TP 2.0 modules on it. Each module grants one channel on 0x740,
/// checks the tester's sequence numbers, block sizes and acknowledges, and records what it saw.
private actor SimulatedTP20Bus: CANBus {
  struct Module: Sendable {
    /// KWP2000 request to the messages sent back. A request without an entry is acknowledged and ignored.
    var answers: [[UInt8]: [[UInt8]]] = [:]
    var setupRefusal: UInt8?
    /// Packets the module accepts before it wants to acknowledge.
    var blockSize = 15
    /// False sends the last packet of a message with opcode 0x3.
    var acknowledgeLast = true
    /// Answers the first acknowledge request with "not ready" before the real acknowledge.
    var notReadyOnce = false
  }
  struct State: Sendable {
    var setups = 0
    var tests = 0
    var disconnects = 0
    var notReadySent = 0
    var packetsReceived = 0
    var packetsSent = 0
    var received: [[UInt8]] = []
    var violations: [String] = []
  }
  private struct Channel {
    let address: UInt8
    let testerID: UInt32
    var testerBlockSize = 15
    var rxSequence: UInt8 = 0
    var txSequence: UInt8 = 0
    var sinceAcknowledge = 0
    var buffer: [UInt8] = []
    /// Packets waiting for the tester's acknowledge before they may go out.
    var outbound: [[UInt8]] = []
    var awaitingAcknowledge = false
  }

  private static let channelID: UInt32 = 0x740
  private var modules: [UInt8: Module]
  private var channel: Channel?
  private var queue: [CANFrame] = []
  private(set) var sent: [CANFrame] = []
  private(set) var state = State()

  init(modules: [UInt8: Module]) { self.modules = modules }

  func open() async throws {}
  func close() async {}

  func receive(timeout: Duration) async throws -> CANFrame? {
    if queue.isEmpty, timeout > .zero { try await Task.sleep(for: min(timeout, .milliseconds(1))) }
    return queue.isEmpty ? nil : queue.removeFirst()
  }

  /// The module loses the channel without a word, as after its own timeout.
  func dropChannel() { channel = nil }
  /// The module ends the channel with a disconnect frame.
  func disconnectFromModule() {
    guard let current = channel else { return }
    queue.append(.init(id: current.testerID, data: [0xA8]))
    channel = nil
  }

  func send(_ frame: CANFrame) async throws {
    sent.append(frame)
    if frame.id == 0x200 { return setup(frame.data) }
    guard frame.id == Self.channelID, var current = channel, let first = frame.data.first, let module = modules[current.address] else { return }
    defer { if channel != nil { channel = current } }
    switch first {
    case 0xA0:
      guard frame.data.count == 6 else { return state.violations.append("short parameters") }
      current.testerBlockSize = Int(frame.data[1])
      queue.append(.init(id: current.testerID, data: [0xA1, UInt8(module.blockSize), 0x8A, 0xFF, 0x05, 0xFF]))
    case 0xA3:
      state.tests += 1
      queue.append(.init(id: current.testerID, data: [0xA1, UInt8(module.blockSize), 0x8A, 0xFF, 0x05, 0xFF]))
    case 0xA8:
      state.disconnects += 1
      queue.append(.init(id: current.testerID, data: [0xA8]))
      channel = nil
    case 0xB0...0xBF:
      guard current.awaitingAcknowledge else { return state.violations.append("unexpected acknowledge") }
      if first & 0x0F != current.txSequence { state.violations.append("acknowledge \(first & 0x0F), expected \(current.txSequence)") }
      current.awaitingAcknowledge = false
      transmit(&current)
    case 0x00...0x3F:
      state.packetsReceived += 1
      if first & 0x0F != current.rxSequence { state.violations.append("sequence \(first & 0x0F), expected \(current.rxSequence)") }
      current.rxSequence = (first &+ 1) & 0x0F
      current.buffer += frame.data.dropFirst()
      current.sinceAcknowledge += 1
      if current.sinceAcknowledge > module.blockSize { state.violations.append("block of \(current.sinceAcknowledge)") }
      if first & 0x20 == 0 {
        current.sinceAcknowledge = 0
        if module.notReadyOnce, state.notReadySent == 0 {
          state.notReadySent += 1
          queue.append(.init(id: current.testerID, data: [0x90 | current.rxSequence]))
        }
        queue.append(.init(id: current.testerID, data: [0xB0 | current.rxSequence]))
      } else if first & 0x10 != 0 {
        state.violations.append("last packet without acknowledge request")
      }
      guard first & 0x10 != 0 else { return }
      let body = current.buffer
      current.buffer = []
      guard body.count >= 2, Int(body[0]) << 8 | Int(body[1]) == body.count - 2 else { return state.violations.append("length prefix") }
      let request = Array(body.dropFirst(2))
      state.received.append(request)
      for message in module.answers[request] ?? [] {
        let prefixed = [UInt8(message.count >> 8), UInt8(message.count & 0xFF)] + message
        var inBlock = 0
        for start in stride(from: 0, to: prefixed.count, by: 7) {
          let last = start + 7 >= prefixed.count
          inBlock += 1
          var opcode: UInt8 = last ? (module.acknowledgeLast ? 0x10 : 0x30) : (inBlock >= current.testerBlockSize ? 0x00 : 0x20)
          if !last, inBlock >= current.testerBlockSize { opcode = 0x00 }
          if opcode != 0x20 { inBlock = 0 }
          current.outbound.append([opcode] + prefixed[start..<min(start + 7, prefixed.count)])
        }
      }
      transmit(&current)
    default: state.violations.append(String(format: "unknown opcode %02X", first))
    }
  }

  /// Sends queued packets up to the next one that needs the tester's acknowledge.
  private func transmit(_ current: inout Channel) {
    while !current.awaitingAcknowledge, !current.outbound.isEmpty {
      var packet = current.outbound.removeFirst()
      packet[0] |= current.txSequence
      current.txSequence = (current.txSequence + 1) & 0x0F
      state.packetsSent += 1
      queue.append(.init(id: current.testerID, data: packet))
      if packet[0] & 0x20 == 0 { current.awaitingAcknowledge = true }
    }
  }

  private func setup(_ data: [UInt8]) {
    guard data.count == 7, data[1] == 0xC0, data[6] == 0x01, let module = modules[data[0]] else { return }
    let answerID = UInt32(0x200) + UInt32(data[0])
    if let refusal = module.setupRefusal {
      queue.append(.init(id: answerID, data: [0x00, refusal, 0x00, 0x10, 0x00, 0x10, 0x01]))
      return
    }
    if channel != nil { state.violations.append("second channel") }
    state.setups += 1
    channel = Channel(address: data[0], testerID: UInt32(data[4]) | UInt32(data[5]) << 8)
    queue.append(.init(id: answerID, data: [0x00, 0xD0, data[4], data[5], 0x40, 0x07, 0x01]))
  }
}
