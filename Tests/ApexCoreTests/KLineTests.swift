import XCTest

@testable import ApexCore

/// A simulated module behind the fake cable. All of its data is invented for the tests.
private struct SimulatedKLineECU: Sendable {
  var address: UInt8
  var fastInit = false
  /// Key bytes after a 5-baud address. Nil for a module that only knows the fast init.
  var keyBytes: KLineKeyBytes?
  var baudRate = 10400
  /// Answers to one KWP2000 request, in the order they go out.
  var answers: @Sendable ([UInt8]) -> [[UInt8]] = { _ in [] }
  var corruptChecksum = false
  var lengthByteAnswers = false
  // KWP1281
  var identification: [String] = []
  var faults: [UInt8] = []
  var groups: [UInt8: [UInt8]] = [:]
}

/// A KKL cable on a K-line: echoes every byte, turns break pulses into wake-up patterns and
/// carries the bytes to the simulated modules. It also is the clock of the link under test, so
/// waiting costs no time and every duration is exact.
private actor FakeKLine: SerialLineControl {
  static let bit: Duration = .milliseconds(200)

  private var ecus: [UInt8: SimulatedKLineECU]
  private var now = ContinuousClock().now
  private var rx: [UInt8] = []
  private var baudRate = 0
  private var lowSince: ContinuousClock.Instant?
  private var transitions: [(at: ContinuousClock.Instant, high: Bool)] = []
  private var wokenAt: ContinuousClock.Instant?
  private var awaitingComplement: UInt8?
  private var active: UInt8?
  private var inbound: [UInt8] = []
  private var blockOut: [UInt8] = []
  private var blockIndex = 0
  private var blockIn: [UInt8] = []
  private var counter: UInt8 = 0
  private var queue: [KWP1281Block] = []

  var powered = true
  private(set) var written: [UInt8] = []
  private(set) var baudRates: [Int] = []
  private(set) var fastInits = 0
  private(set) var slowInits = 0
  private(set) var wakeUps = 0
  private(set) var slowBytes: [UInt8] = []
  private(set) var requests: [[UInt8]] = []
  private(set) var stopped: [UInt8] = []
  private(set) var titles: [UInt8] = []
  private(set) var counterErrors = 0
  private(set) var wakeUpLows: [Duration] = []
  private(set) var writeTimes: [ContinuousClock.Instant] = []

  func time() -> ContinuousClock.Instant { now }
  func sleep(until instant: ContinuousClock.Instant) { now = max(now, instant) }
  func advance(_ duration: Duration) { now = now.advanced(by: duration) }

  init(_ ecus: [SimulatedKLineECU]) {
    self.ecus = Dictionary(uniqueKeysWithValues: ecus.map { ($0.address, $0) })
  }

  func setPowered(_ value: Bool) { powered = value }
  /// The module forgets its session, as it does after its own timeout.
  func dropSession() { active = nil }
  func faults(of address: UInt8) -> [UInt8] { ecus[address]?.faults ?? [] }

  func open() {}
  func close() {}
  func setBaudRate(_ baudRate: Int) {
    self.baudRate = baudRate
    baudRates.append(baudRate)
  }

  func setBreak(_ on: Bool) {
    if on {
      lowSince = now
      transitions.append((now, false))
    } else if let since = lowSince {
      lowSince = nil
      transitions.append((now, true))
      if powered { rx.append(0x00) }
      if transitions.count == 2, since.duration(to: now) < .milliseconds(100) {
        wakeUpLows.append(since.duration(to: now))
        transitions = []
        wokenAt = now
        wakeUps += 1
      }
    }
  }

  func write(_ bytes: [UInt8]) {
    guard powered else { return }
    for byte in bytes {
      written.append(byte)
      writeTimes.append(now)
      rx.append(byte)
      receive(byte)
    }
  }

  func read(timeout: Duration) throws -> [UInt8] {
    try Task.checkCancellation()
    decodeSlowAddress()
    if rx.isEmpty {
      // Nothing yet: time runs on to the module's answer to the address, or to the timeout.
      let deadline = now.advanced(by: timeout)
      now = min(deadline, slowAnswerDue ?? deadline)
      decodeSlowAddress()
    }
    defer { rx = [] }
    return rx
  }

  /// The module answers the address W1 (here 60 ms) after the stop bit.
  private var slowAnswerDue: ContinuousClock.Instant? {
    guard lowSince == nil else { return nil }
    return transitions.first?.at.advanced(by: Self.bit * 10 + .milliseconds(60))
  }

  /// Samples the break timeline in the middle of each bit once the stop bit and W1 have passed.
  private func decodeSlowAddress() {
    guard let start = transitions.first?.at, let due = slowAnswerDue, now >= due else { return }
    var value: UInt8 = 0
    for bit in 0..<8 {
      let sample = start.advanced(by: Self.bit * (bit + 1) + Self.bit / 2)
      if transitions.last(where: { $0.at <= sample })?.high ?? true { value |= 1 << UInt8(bit) }
    }
    transitions = []
    slowBytes.append(value)
    active = nil
    guard powered, let ecu = ecus[value] ?? ecus[value & 0x7F], let keys = ecu.keyBytes else { return }
    guard ecu.baudRate == baudRate else {
      rx += [0xF0, 0x3C, 0xE1]
      return
    }
    slowInits += 1
    rx += [0x55, keys.first, keys.second]
    awaitingComplement = ecu.address
  }

  private func receive(_ byte: UInt8) {
    if let address = awaitingComplement, let ecu = ecus[address], let keys = ecu.keyBytes {
      awaitingComplement = nil
      guard byte == ~keys.second else { return }
      active = address
      if keys.kind == .kwp1281 {
        counter = 0
        queue = ecu.identification.map { KWP1281Block(title: KWP1281Block.asciiAnswer, data: Array($0.utf8)) }
        startBlock(queue.isEmpty ? .init(title: KWP1281Block.acknowledge) : queue.removeFirst())
      } else {
        rx.append(~address)
      }
      return
    }
    if let active, ecus[active]?.keyBytes?.kind == .kwp1281 {
      receiveBlockByte(byte)
      return
    }
    inbound.append(byte)
    if let active, ecus[active]?.keyBytes?.kind == .iso9141 {
      // ISO 9141-2 has no length. The request is complete when its checksum fits.
      guard inbound.count >= 5, KWP2000Frame.checksum(inbound.dropLast()) == byte else { return }
      let request = Array(inbound[3..<(inbound.count - 1)])
      inbound = []
      requests.append(request)
      for answer in ecus[active]?.answers(request) ?? [] {
        let body = [0x48, 0x6B, active] + answer
        rx += body + [KWP2000Frame.checksum(body)]
      }
      return
    }
    guard let length = KWP2000Frame.length(of: inbound), inbound.count >= length else { return }
    let frame = try? KWP2000Frame.decode(inbound)
    inbound = []
    guard let frame, let target = frame.target, let ecu = ecus[target] else { return }
    if frame.data == [0x81] {
      defer { wokenAt = nil }
      guard ecu.fastInit, let wokenAt, wokenAt.duration(to: now) < .milliseconds(200) else { return }
      fastInits += 1
      active = target
      answer([0xC1, 0xE9, 0x8F], from: ecu)
      return
    }
    guard active == target else { return }
    if frame.data == [0x82] {
      stopped.append(target)
      active = nil
      answer([0xC2], from: ecu)
      return
    }
    requests.append(frame.data)
    for payload in ecu.answers(frame.data) { answer(payload, from: ecu) }
  }

  private func answer(_ payload: [UInt8], from ecu: SimulatedKLineECU) {
    let header =
      ecu.lengthByteAnswers ? KWP2000Header(addressed: true, lengthInFormat: false, lengthByte: true) : .standard
    guard var frame = try? KWP2000Frame.encode(payload, target: 0xF1, source: ecu.address, header: header) else { return }
    if ecu.corruptChecksum { frame[frame.count - 1] ^= 0x55 }
    rx += frame
  }

  // MARK: KWP1281

  private func startBlock(_ block: KWP1281Block) {
    counter &+= 1
    blockOut = block.encoded(counter: counter)
    blockIndex = 0
    rx.append(blockOut[0])
  }

  private func receiveBlockByte(_ byte: UInt8) {
    if !blockOut.isEmpty {
      guard byte == ~blockOut[blockIndex] else {
        active = nil
        return
      }
      blockIndex += 1
      rx.append(blockOut[blockIndex])
      if blockIndex == blockOut.count - 1 { blockOut = [] }
      return
    }
    blockIn.append(byte)
    guard blockIn.count == Int(blockIn[0]) + 1 else {
      rx.append(~byte)
      return
    }
    let block = blockIn
    blockIn = []
    guard block.count >= 4, let address = active, var ecu = ecus[address] else { return }
    if block[1] != counter &+ 1 { counterErrors += 1 }
    counter = block[1]
    titles.append(block[2])
    switch block[2] {
    case KWP1281Block.acknowledge:
      startBlock(queue.isEmpty ? .init(title: KWP1281Block.acknowledge) : queue.removeFirst())
    case KWP1281Block.readFaults, KWP1281Block.clearFaults:
      if block[2] == KWP1281Block.clearFaults {
        ecu.faults = []
        ecus[address] = ecu
      }
      let all = ecu.faults.isEmpty ? [0xFF, 0xFF, 0x88] : ecu.faults
      // Four faults per block, so a long memory spans several.
      queue = stride(from: 0, to: all.count, by: 12).map {
        KWP1281Block(title: KWP1281Block.faultAnswer, data: Array(all[$0..<min($0 + 12, all.count)]))
      }
      startBlock(queue.removeFirst())
    case KWP1281Block.readGroup:
      if let data = ecu.groups[block[3]] {
        startBlock(.init(title: KWP1281Block.groupAnswer, data: data))
      } else {
        startBlock(.init(title: KWP1281Block.noAcknowledge, data: [block[1]]))
      }
    case KWP1281Block.endOutput:
      active = nil
    default:
      startBlock(.init(title: KWP1281Block.noAcknowledge, data: [block[1]]))
    }
  }
}

final class KLineTests: XCTestCase {
  private static let engine = ModuleAddress.kline(0x10)

  private func configuration(_ mode: KLineInitMode = .automatic) -> KLineConfiguration {
    var configuration = KLineConfiguration()
    configuration.initMode = mode
    return configuration
  }

  /// A link with the standard timing, which runs on the fake line's clock.
  private func makeLink(
    _ line: FakeKLine, stream: (any SerialLineControl)? = nil, authorization: AccessAuthorization? = nil,
    configuration: KLineConfiguration? = nil
  ) -> KLineLink {
    KLineLink(
      stream: stream ?? line, authorization: authorization, configuration: configuration ?? self.configuration(),
      time: KLineTime(now: { await line.time() }, sleep: { await line.sleep(until: $0) }))
  }

  private func fastECU(_ address: UInt8 = 0x10, answers: @escaping @Sendable ([UInt8]) -> [[UInt8]]) -> SimulatedKLineECU {
    var ecu = SimulatedKLineECU(address: address)
    ecu.fastInit = true
    ecu.answers = answers
    return ecu
  }

  private func slowECU(_ address: UInt8, answers: @escaping @Sendable ([UInt8]) -> [[UInt8]]) -> SimulatedKLineECU {
    var ecu = SimulatedKLineECU(address: address)
    ecu.keyBytes = KLineKeyBytes(0xE9, 0x8F)
    ecu.answers = answers
    return ecu
  }

  private func radio() -> SimulatedKLineECU {
    var ecu = SimulatedKLineECU(address: 0x56)
    ecu.keyBytes = KLineKeyBytes(0x01, 0x8A)
    ecu.identification = ["SIM0000000A ", " DEMO RADIO ", "0001"]
    // Five faults, so the answer needs two blocks. The second is marked sporadic.
    ecu.faults = [0x02, 0x14, 0x1B, 0x03, 0x4C, 0x9D, 0x00, 0x01, 0x23, 0x00, 0x02, 0x23, 0x00, 0x03, 0x23]
    ecu.groups = [1: [1, 40, 100, 5, 10, 190, 6, 100, 138, 17, 0x4F, 0x4B]]
    return ecu
  }

  private static let identification: @Sendable ([UInt8]) -> [[UInt8]] = { request in
    switch request {
    case [0x1A, 0x9B]: [[0x5A, 0x9B] + Array("SIM1234567AB".utf8) + [0x00, 0x03] + Array("DEMO ENGINE".utf8)]
    case [0x1A, 0x91]: [[0x7F, 0x1A, 0x12]]
    case [0x18, 0x02, 0xFF, 0x00]: [[0x58, 0x02, 0x03, 0x00, 0xE8, 0x01, 0x15, 0x28]]
    default: [[0x7F, request[0], 0x11]]
    }
  }

  // MARK: Framing

  func testFrameEncodingChecksumAndDecoding() throws {
    XCTAssertEqual(try KWP2000Frame.encode([0x81], target: 0x10, source: 0xF1), [0x81, 0x10, 0xF1, 0x81, 0x03])
    let long = [UInt8](repeating: 0xAA, count: 64)
    XCTAssertThrowsError(try KWP2000Frame.encode(long, target: 0x10, source: 0xF1)) {
      XCTAssertEqual($0 as? UDSError, .requestTooLong(64))
    }
    let header = KWP2000Header(keyByte: 0xEF)
    XCTAssertTrue(header.lengthByte && header.lengthInFormat && header.addressed)
    let encoded = try KWP2000Frame.encode(long, target: 0x10, source: 0xF1, header: header)
    XCTAssertEqual(Array(encoded.prefix(4)), [0x80, 0x10, 0xF1, 64])
    XCTAssertEqual(KWP2000Frame.length(of: [0x80, 0x10, 0xF1]), nil)
    XCTAssertEqual(KWP2000Frame.length(of: Array(encoded.prefix(4))), encoded.count)
    XCTAssertEqual(try KWP2000Frame.decode(encoded), KWP2000Frame(target: 0x10, source: 0xF1, data: long))
    // A header without addresses.
    XCTAssertEqual(try KWP2000Frame.decode([0x02, 0x5A, 0x9B, 0xF7]), KWP2000Frame(target: nil, source: nil, data: [0x5A, 0x9B]))
    XCTAssertThrowsError(try KWP2000Frame.decode([0x81, 0x10, 0xF1, 0x81, 0x04])) {
      XCTAssertEqual($0 as? KLineError, .checksum)
    }
    XCTAssertThrowsError(try KWP2000Frame.decode([0x82, 0x10, 0xF1, 0x81])) {
      XCTAssertEqual($0 as? KLineError, .incompleteFrame)
    }
  }

  func testKeyBytesNameTheProtocol() {
    XCTAssertEqual(KLineKeyBytes(0x01, 0x8A).kind, .kwp1281)
    XCTAssertEqual(KLineKeyBytes(0x01, 0x8A).keyword, 1281)
    XCTAssertEqual(KLineKeyBytes(0x08, 0x08).kind, .iso9141)
    XCTAssertEqual(KLineKeyBytes(0x94, 0x94).kind, .iso9141)
    XCTAssertEqual(KLineKeyBytes(0xE9, 0x8F).kind, .kwp2000)
    XCTAssertEqual(KLineKeyBytes(0xE9, 0x8F).keyword, 2025)
    XCTAssertNil(KLineKeyBytes(0x12, 0x34).kind)
  }

  // MARK: Initialisation and KWP2000

  func testFastInitStartsCommunicationOnce() async throws {
    let line = FakeKLine([fastECU(answers: Self.identification)])
    let link = makeLink(line)
    let first = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(Array(first.prefix(2)), [0x5A, 0x9B])
    let second = try await link.transact([0x1A, 0x91], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(second, [0x7F, 0x1A, 0x12])
    let (fast, slow, rates, written) = await (line.fastInits, line.slowInits, line.baudRates, line.written)
    XCTAssertEqual(fast, 1)
    XCTAssertEqual(slow, 0)
    XCTAssertEqual(rates.first, 10400)
    // StartCommunication, then the two requests with tester address F1.
    XCTAssertEqual(Array(written.prefix(5)), [0x81, 0x10, 0xF1, 0x81, 0x03])
    XCTAssertEqual(Array(written[5..<11]), [0x82, 0x10, 0xF1, 0x1A, 0x9B, 0x38])
    // 25 ms low, 25 ms high, 5 ms between request bytes and at least 55 ms before the next request.
    let (lows, times) = await (line.wakeUpLows, line.writeTimes)
    XCTAssertEqual(lows, [.milliseconds(25)])
    XCTAssertEqual(zip(times, times.dropFirst()).prefix(4).map { $0.duration(to: $1) }, Array(repeating: .milliseconds(5), count: 4))
    XCTAssertGreaterThanOrEqual(times[4].duration(to: times[5]), .milliseconds(55))
    let active = await link.activeModule
    XCTAssertEqual(active?.kind, .kwp2000)
    XCTAssertEqual(active?.keyBytes, KLineKeyBytes(0xE9, 0x8F))
  }

  func testFallsBackToFiveBaudAddressWithOddParity() async throws {
    // 0x56 has four one bits in its low seven, so odd parity sets the eighth.
    let line = FakeKLine([slowECU(0x56, answers: Self.identification)])
    let link = makeLink(line)
    let answer = try await link.transact([0x18, 0x02, 0xFF, 0x00], to: .kline(0x56), timeout: .seconds(1))
    XCTAssertEqual(answer.first, 0x58)
    var (wakeUps, slow, sent) = await (line.wakeUps, line.slowInits, line.slowBytes)
    XCTAssertEqual(wakeUps, 1)
    XCTAssertEqual(slow, 1)
    XCTAssertEqual(sent, [0xD6])
    // The inverted second key byte went out before the request.
    let written = await line.written
    XCTAssertEqual(Array(written.dropFirst(5).prefix(2)), [0x70, 0x84])

    // A module known to need the address is not offered the fast init again.
    await line.dropSession()
    _ = try await link.transact([0x1A, 0x9B], to: .kline(0x56), timeout: .seconds(1))
    (wakeUps, slow, sent) = await (line.wakeUps, line.slowInits, line.slowBytes)
    XCTAssertEqual(wakeUps, 1)
    XCTAssertEqual(slow, 2)
  }

  func testEightBitAddressAndISO9141Messages() async throws {
    var ecu = SimulatedKLineECU(address: 0x33)
    ecu.keyBytes = KLineKeyBytes(0x08, 0x08)
    ecu.answers = { $0 == [0x01, 0x00] ? [[0x41, 0x00, 0xBE, 0x1F, 0xB8, 0x10]] : [] }
    let line = FakeKLine([ecu])
    var configuration = configuration(.fiveBaud)
    configuration.addressFormat = .eightNone
    let link = makeLink(line, configuration: configuration)
    let answer = try await link.transact([0x01, 0x00], to: .kline(0x33), timeout: .seconds(1))
    XCTAssertEqual(answer, [0x41, 0x00, 0xBE, 0x1F, 0xB8, 0x10])
    let (sent, written) = await (line.slowBytes, line.written)
    XCTAssertEqual(sent, [0x33])
    XCTAssertEqual(Array(written.suffix(6)), [0x68, 0x6A, 0xF1, 0x01, 0x00, 0xC4])
    let kind = await link.activeModule?.kind
    XCTAssertEqual(kind, .iso9141)
  }

  func testFiveBaudFindsModuleAtAnotherSpeed() async throws {
    var ecu = slowECU(0x01, answers: Self.identification)
    ecu.baudRate = 9600
    let line = FakeKLine([ecu])
    let link = makeLink(line, configuration: configuration(.fiveBaud))
    let answer = try await link.transact([0x1A, 0x9B], to: .kline(0x01), timeout: .seconds(1))
    XCTAssertEqual(answer.first, 0x5A)
    let (sent, rates) = await (line.slowBytes, line.baudRates)
    XCTAssertEqual(sent, [0x01, 0x01])
    XCTAssertEqual(rates.last, 9600)
  }

  func testResponsePendingIsWaitedOut() async throws {
    let line = FakeKLine([
      fastECU { request in
        request == [0x18, 0x02, 0xFF, 0x00]
          ? [[0x7F, 0x18, 0x78], [0x7F, 0x18, 0x78], [0x58, 0x00]] : [[0x7F, request[0], 0x78]]
      }
    ])
    let link = makeLink(line)
    let answer = try await link.transact([0x18, 0x02, 0xFF, 0x00], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(answer, [0x58, 0x00])
    // Only "more time" and never an answer.
    do {
      _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .milliseconds(100))
      XCTFail("Expected a pending error")
    } catch {
      XCTAssertEqual(error as? UDSError, .responsePending)
    }
  }

  func testLengthByteAnswerLongerThanFormatByteHolds() async throws {
    let text = [UInt8](repeating: 0x41, count: 80)
    var ecu = fastECU { _ in [[0x5A, 0x9B] + text] }
    ecu.lengthByteAnswers = true
    let link = makeLink(FakeKLine([ecu]))
    let answer = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(answer.count, 82)
  }

  func testChecksumErrorIsReportedAndTheLinkRecovers() async throws {
    var ecu = fastECU(answers: Self.identification)
    ecu.corruptChecksum = true
    var good = fastECU(0x11, answers: Self.identification)
    good.fastInit = true
    let line = FakeKLine([ecu, good])
    // The corrupted StartCommunication answer makes the fast init fail, and nothing answers the address.
    let link = makeLink(line)
    do {
      _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected no response")
    } catch {
      XCTAssertEqual(error as? UDSError, .noResponse)
    }
    let answer = try await link.transact([0x1A, 0x9B], to: .kline(0x11), timeout: .seconds(1))
    XCTAssertEqual(answer.first, 0x5A)
  }

  func testChecksumErrorInAnAnswer() async throws {
    // Valid frames for the handshake, a wrong checksum byte inside the payload path.
    let line = FakeKLine([fastECU { _ in [[0x5A, 0x9B, 0x01]] }])
    let link = makeLink(line, stream: CorruptingLine(line, corruptFrom: 2))
    do {
      _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected a checksum error")
    } catch {
      XCTAssertEqual(error as? KLineError, .checksum)
    }
  }

  func testTruncatedAnswer() async throws {
    let line = FakeKLine([fastECU { _ in [[0x5A, 0x9B, 0x01]] }])
    let link = makeLink(line, stream: CorruptingLine(line, corruptFrom: 2, truncate: true))
    do {
      _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected an incomplete frame")
    } catch {
      XCTAssertEqual(error as? KLineError, .incompleteFrame)
    }
  }

  func testNoModuleAndSilentModule() async throws {
    let line = FakeKLine([fastECU { $0 == [0x1A, 0x9B] ? [[0x5A, 0x9B, 0x01]] : [] }])
    let link = makeLink(line)
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .kline(0x44), timeout: .seconds(1))
      XCTFail("Expected no response")
    } catch {
      XCTAssertEqual(error as? UDSError, .noResponse)
    }
    _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    do {
      _ = try await link.transact([0x21, 0x01], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected no response")
    } catch {
      XCTAssertEqual(error as? UDSError, .noResponse)
    }
    // The silent read was repeated once after a new initialisation.
    let (fast, requests) = await (line.fastInits, line.requests)
    XCTAssertEqual(fast, 2)
    XCTAssertEqual(requests.filter { $0 == [0x21, 0x01] }.count, 2)
  }

  func testNoEchoMeansNoCable() async throws {
    let line = FakeKLine([fastECU(answers: Self.identification)])
    await line.setPowered(false)
    let link = makeLink(line)
    do {
      _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected a missing echo")
    } catch {
      XCTAssertEqual(error as? KLineError, .noEcho)
    }
  }

  func testAddressSwitchEndsTheFirstSession() async throws {
    let line = FakeKLine([
      fastECU(0x10) { _ in [[0x5A, 0x9B, 0x10]] },
      slowECU(0x17) { _ in [[0x5A, 0x9B, 0x17]] },
    ])
    let link = makeLink(line)
    let first = try await link.transact([0x1A, 0x9B], to: .kline(0x10), timeout: .seconds(1))
    let second = try await link.transact([0x1A, 0x9B], to: .kline(0x17), timeout: .seconds(1))
    let third = try await link.transact([0x1A, 0x9B], to: .kline(0x10), timeout: .seconds(1))
    XCTAssertEqual([first.last, second.last, third.last], [0x10, 0x17, 0x10])
    let (stopped, fast, slow) = await (line.stopped, line.fastInits, line.slowInits)
    XCTAssertEqual(stopped, [0x10, 0x17])
    XCTAssertEqual(fast, 2)
    XCTAssertEqual(slow, 1)
    let active = await link.activeModule?.address
    XCTAssertEqual(active, 0x10)
  }

  func testSessionIsInitialisedAgainAfterItTimedOut() async throws {
    let line = FakeKLine([fastECU(answers: Self.identification)])
    let link = makeLink(line)
    _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    // Idle for longer than the module keeps a session: the link starts over by itself.
    await line.advance(.seconds(6))
    await line.dropSession()
    let answer = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(answer.first, 0x5A)
    var (fast, requests) = await (line.fastInits, line.requests)
    XCTAssertEqual(fast, 2)
    XCTAssertEqual(requests.count, 2)

    // The module dropped the session early: a read is repeated after a new initialisation.
    await line.dropSession()
    _ = try await link.transact([0x1A, 0x9B], to: Self.engine, timeout: .seconds(1))
    (fast, requests) = await (line.fastInits, line.requests)
    XCTAssertEqual(fast, 3)
    XCTAssertEqual(requests.count, 3)
  }

  // MARK: Access policy

  func testPolicyRejectsBeforeAnyByteIsSent() async throws {
    let line = FakeKLine([fastECU(answers: Self.identification)])
    let authorization = AccessAuthorization()
    let link = makeLink(line, authorization: authorization)
    // ReadMemoryByAddress, the programming session and StopCommunication have no tier.
    for request: [UInt8] in [[0x23, 0x00, 0x10, 0x00, 0x04], [0x10, 0x85], [0x82], [0x34, 0x00]] {
      do {
        _ = try await link.transact(request, to: Self.engine, timeout: .seconds(1))
        XCTFail("Expected a prohibited request")
      } catch {
        XCTAssertEqual(error as? TransportError, .prohibitedCommand)
      }
    }
    // Clearing is defined, and refused without a grant.
    do {
      _ = try await link.transact([0x14, 0xFF, 0x00], to: Self.engine, timeout: .seconds(1))
      XCTFail("Expected a denied request")
    } catch {
      XCTAssertEqual(error as? TransportError, .accessDenied(.clear))
    }
    // A CAN address never reaches the K-line.
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .init(request: 0x7E0, response: 0x7E8), timeout: .seconds(1))
      XCTFail("Expected a malformed request")
    } catch {
      XCTAssertEqual(error as? UDSError, .malformed)
    }
    let (written, wakeUps, rates) = await (line.written, line.wakeUps, line.baudRates)
    XCTAssertTrue(written.isEmpty)
    XCTAssertEqual(wakeUps, 0)
    XCTAssertTrue(rates.isEmpty)

    try await authorization.grant(.clear, operation: "test")
    let line2 = FakeKLine([fastECU { $0 == [0x14, 0xFF, 0x00] ? [[0x54, 0xFF, 0x00]] : [] }])
    let cleared = try await makeLink(line2, authorization: authorization)
      .transact([0x14, 0xFF, 0x00], to: Self.engine, timeout: .seconds(1))
    XCTAssertEqual(cleared, [0x54, 0xFF, 0x00])
  }

  // MARK: KWP1281

  func testKWP1281IdentificationFaultsAndGroup() async throws {
    let line = FakeKLine([radio()])
    let link = makeLink(line)
    let session = KWP1281Session(link: link, address: 0x56)
    let identification = try await session.identification()
    XCTAssertEqual(identification, ["SIM0000000A", "DEMO RADIO", "0001"])
    let faults = try await session.readFaults()
    XCTAssertEqual(faults.count, 5)
    XCTAssertEqual(faults[0].vagNumber, "00532")
    XCTAssertFalse(faults[0].isIntermittent)
    XCTAssertTrue(faults[1].isIntermittent)
    XCTAssertEqual(faults[1].number, 0x034C)

    let group = try await session.readGroup(1)
    XCTAssertEqual(group.count, 4)
    XCTAssertEqual(group[0].value, 800)
    XCTAssertEqual(group[1].value ?? 0, 90, accuracy: 0.001)
    XCTAssertEqual(group[2].value ?? 0, 13.8, accuracy: 0.001)
    XCTAssertEqual(group[3].text, "OK")
    do {
      _ = try await session.readGroup(99)
      XCTFail("Expected a refusal")
    } catch {
      XCTAssertEqual(error as? KLineError, .refused)
    }
    // A refusal keeps the session, so the next request needs no new initialisation.
    let again = try await session.readFaults()
    XCTAssertEqual(again.count, 5)
    try await session.end()

    let (slow, errors, titles, sent, wakeUps) = await (
      line.slowInits, line.counterErrors, line.titles, line.slowBytes, line.wakeUps
    )
    XCTAssertEqual(slow, 1)
    XCTAssertEqual(wakeUps, 0)
    XCTAssertEqual(errors, 0)
    XCTAssertEqual(sent, [0xD6])
    // Three identification blocks acknowledged, the fault read with one acknowledge between its
    // two blocks and one after, two group reads, the second fault read, end.
    XCTAssertEqual(titles, [0x09, 0x09, 0x09, 0x07, 0x09, 0x09, 0x29, 0x29, 0x07, 0x09, 0x09, 0x06])
    let active = await link.activeModule
    XCTAssertNil(active)
  }

  func testKWP1281ClearNeedsTheClearTier() async throws {
    let line = FakeKLine([radio()])
    let authorization = AccessAuthorization()
    let link = makeLink(line, authorization: authorization)
    let session = KWP1281Session(link: link, address: 0x56)
    do {
      try await session.clearFaults()
      XCTFail("Expected a denied request")
    } catch {
      XCTAssertEqual(error as? TransportError, .accessDenied(.clear))
    }
    var (written, stored) = await (line.written, line.faults(of: 0x56))
    XCTAssertTrue(written.isEmpty)
    XCTAssertEqual(stored.count, 15)
    let trail = await authorization.trail
    XCTAssertEqual(trail.last?.command, "14FF00")
    XCTAssertEqual(trail.last?.decision, .deniedNoGrant)

    // Reading works without a grant and sends no clear block.
    _ = try await session.readFaults()
    var titles = await line.titles
    XCTAssertFalse(titles.contains(KWP1281Block.clearFaults))

    try await authorization.grant(.clear, operation: "test")
    let remaining = try await session.clearFaults()
    XCTAssertTrue(remaining.isEmpty)
    (written, stored) = await (line.written, line.faults(of: 0x56))
    titles = await line.titles
    XCTAssertTrue(stored.isEmpty)
    XCTAssertEqual(titles.filter { $0 == KWP1281Block.clearFaults }.count, 1)
    let empty = try await session.readFaults()
    XCTAssertTrue(empty.isEmpty)
  }

  func testKWP1281ModuleDeclinesKWP2000AndTheReverse() async throws {
    let line = FakeKLine([radio(), slowECU(0x17, answers: Self.identification)])
    let link = makeLink(line, configuration: configuration(.fiveBaud))
    do {
      _ = try await link.transact([0x1A, 0x9B], to: .kline(0x56), timeout: .seconds(1))
      XCTFail("Expected a protocol error")
    } catch {
      XCTAssertEqual(error as? KLineError, .unsupportedProtocol(.kwp1281))
    }
    // The session that the failed request opened is still usable.
    let faults = try await KWP1281Session(link: link, address: 0x56).readFaults()
    XCTAssertEqual(faults.count, 5)
    let slow = await line.slowInits
    XCTAssertEqual(slow, 1)
    do {
      _ = try await KWP1281Session(link: link, address: 0x17).readFaults()
      XCTFail("Expected a protocol error")
    } catch {
      XCTAssertEqual(error as? KLineError, .unsupportedProtocol(.kwp2000))
    }
  }

  func testKWP1281SessionStartsOverAfterIdle() async throws {
    let line = FakeKLine([radio()])
    let session = KWP1281Session(link: makeLink(line), address: 0x56)
    _ = try await session.readFaults()
    await line.advance(.seconds(2))
    await line.dropSession()
    let faults = try await session.readFaults()
    XCTAssertEqual(faults.count, 5)
    let slow = await line.slowInits
    XCTAssertEqual(slow, 2)
  }

  // MARK: Decoding

  func testMeasurementFormulasAndUnknownTypes() {
    let previous = L10n.language
    defer { L10n.language = previous }
    L10n.language = .english
    XCTAssertEqual(KWP1281Measurement(type: 1, a: 40, b: 100).display, "800 rpm")
    XCTAssertEqual(KWP1281Measurement(type: 5, a: 10, b: 90).display, "-10 °C")
    XCTAssertEqual(KWP1281Measurement(type: 7, a: 100, b: 50).display, "50 km/h")
    XCTAssertEqual(KWP1281Measurement(type: 10, a: 0, b: 0).display, "Cold")
    let unknown = KWP1281Measurement(type: 0xC8, a: 0x12, b: 0x34)
    XCTAssertNil(unknown.value)
    XCTAssertEqual(unknown.display, "C8 12 34")
    XCTAssertEqual(KWP1281Decoder.measurements([1, 2, 3, 4, 5]).count, 1)
    L10n.language = .german
    XCTAssertEqual(KWP1281Measurement(type: 1, a: 40, b: 100).display, "800 1/min")
    XCTAssertEqual(KWP1281Measurement(type: 6, a: 100, b: 138).display, "13,80 V")
  }

  func testFaultStatusMapping() {
    let faults = KWP2000Decoder.faults([0x58, 0x03, 0x03, 0x00, 0xE8, 0x01, 0x15, 0x28, 0x04, 0x20, 0x41, 0xFF])
    XCTAssertEqual(faults.count, 3)
    // Present with the warning lamp on.
    let present = faults[0].moduleCode
    XCTAssertEqual(present.code, "P0300")
    XCTAssertEqual(present.failureType, 0xE8)
    XCTAssertTrue(present.testFailed && present.isConfirmed && present.warningIndicatorRequested)
    XCTAssertFalse(present.isPending)
    // Stored, absent now.
    let stored = faults[1].moduleCode
    XCTAssertTrue(stored.isConfirmed)
    XCTAssertFalse(stored.testFailed || stored.warningIndicatorRequested)
    XCTAssertTrue(faults[1].isIntermittent)
    // Maturing.
    let maturing = faults[2].moduleCode
    XCTAssertTrue(maturing.isPending)
    XCTAssertFalse(maturing.isConfirmed)
    XCTAssertTrue(KWP2000Decoder.faults([0x58, 0x00]).isEmpty)
    XCTAssertTrue(KWP2000Decoder.faults([0x7F, 0x18, 0x11]).isEmpty)

    let sporadic = KLineFault(number: 532, status: 0x9D, source: .kwp1281).moduleCode
    XCTAssertEqual(sporadic.raw, 0x02149D)
    XCTAssertTrue(sporadic.isConfirmed)
    XCTAssertFalse(sporadic.testFailed)
    XCTAssertTrue(KWP1281Decoder.faults([.init(title: 0xFC, data: [0xFF, 0xFF, 0x88])]).isEmpty)
  }

  // MARK: Scan

  func testScannerReadsBothProtocolsIntoTheScanModel() async throws {
    let line = FakeKLine([slowECU(0x01, answers: Self.identification), radio()])
    let link = makeLink(line, configuration: configuration(.fiveBaud))
    let modules = [0x01, 0x03, 0x56].compactMap { address in VWKLineModule.standard.first { $0.address == address } }
    XCTAssertEqual(modules.count, 3)
    let progress = ProgressLog()
    let readings = try await KLineScanner.sweep(link: link, modules: modules) { probed, total in
      await progress.add(probed, total)
    }
    XCTAssertEqual(readings.map(\.kind), [.kwp2000, .kwp1281])
    let steps = await progress.steps
    XCTAssertEqual(steps, [1, 2, 3])

    let engine = readings[0]
    XCTAssertEqual(engine.module.requestID, 0x01)
    XCTAssertEqual(engine.module.responseID, "01")
    XCTAssertEqual(engine.identification, ["SIM1234567AB", "DEMO ENGINE"])
    XCTAssertEqual(engine.module.identification.map(\.did), [0x9B])
    XCTAssertEqual(engine.module.faultMemory, .read)
    XCTAssertEqual(engine.module.codes.map(\.code), ["P0300", "P0115"])
    XCTAssertEqual(engine.faults.map(\.status), [0xE8, 0x28])

    let radio = readings[1]
    XCTAssertEqual(radio.module.requestID, 0x56)
    XCTAssertEqual(radio.module.identification.compactMap(\.text), ["SIM0000000A", "DEMO RADIO", "0001"])
    XCTAssertEqual(radio.module.faultMemory, .read)
    XCTAssertEqual(radio.module.codes.count, 5)
    XCTAssertEqual(radio.faults.first?.vagNumber, "00532")
    // Only reads went out: no clear, no session change.
    let (requests, titles) = await (line.requests, line.titles)
    XCTAssertEqual(requests, [[0x1A, 0x9B], [0x1A, 0x91], [0x18, 0x02, 0xFF, 0x00]])
    XCTAssertFalse(titles.contains(KWP1281Block.clearFaults))
    let active = await link.activeModule
    XCTAssertNil(active)
  }

  func testScannerReportsARefusedFaultMemory() async throws {
    let line = FakeKLine([fastECU { request in request[0] == 0x18 ? [[0x7F, 0x18, 0x33]] : [[0x7F, request[0], 0x11]] }])
    let reading = try await KLineScanner.read(0x10, link: makeLink(line))
    XCTAssertEqual(reading?.module.faultMemory, .refused)
    XCTAssertEqual(reading?.module.negativeResponseCode, 0x33)
    XCTAssertEqual(reading?.module.identification, [])
  }

  func testModuleListIsUniqueAndNamedInBothLanguages() {
    let previous = L10n.language
    defer { L10n.language = previous }
    XCTAssertEqual(Set(VWKLineModule.standard.map(\.address)).count, VWKLineModule.standard.count)
    for address: UInt8 in [0x01, 0x02, 0x03, 0x08, 0x15, 0x17, 0x19, 0x46, 0x56] {
      XCTAssertTrue(VWKLineModule.standard.contains { $0.address == address })
    }
    L10n.language = .german
    let german = VWKLineModule.standard.map(\.name)
    XCTAssertEqual(VWKLineModule.standard.first { $0.address == 0x17 }?.name, "Schalttafeleinsatz")
    L10n.language = .english
    XCTAssertEqual(VWKLineModule.standard.map(\.name), VWKLineModule.standard.map(\.key))
    XCTAssertEqual(zip(german, VWKLineModule.standard).filter { $0.0 == $0.1.key }.map(\.0), ["Airbag", "Navigation", "Radio"])
    XCTAssertEqual(VWKLineModule.standard[0].moduleAddress, .kline(0x01))
  }
}

private actor ProgressLog {
  private(set) var steps: [Int] = []
  func add(_ probed: Int, _ total: Int) { steps.append(probed) }
}

/// Damages the module's second answer frame onward: flips its last byte, or cuts it off.
private actor CorruptingLine: SerialLineControl {
  private let line: FakeKLine
  private let corruptFrom: Int
  private let truncate: Bool
  private var answers = 0
  private var pendingEcho = 0

  init(_ line: FakeKLine, corruptFrom: Int, truncate: Bool = false) {
    self.line = line
    self.corruptFrom = corruptFrom
    self.truncate = truncate
  }

  func open() async {}
  func close() async {}
  func setBreak(_ on: Bool) async { await line.setBreak(on) }
  func setBaudRate(_ baudRate: Int) async { await line.setBaudRate(baudRate) }
  func write(_ bytes: [UInt8]) async {
    pendingEcho += bytes.count
    await line.write(bytes)
  }

  func read(timeout: Duration) async throws -> [UInt8] {
    var bytes = try await line.read(timeout: timeout)
    // Echo bytes come first. Whatever follows them is the module's frame.
    let echo = min(pendingEcho, bytes.count)
    pendingEcho -= echo
    guard bytes.count > echo, bytes[echo] != 0x00 else { return bytes }
    answers += 1
    guard answers >= corruptFrom else { return bytes }
    if truncate { bytes.removeLast(2) } else { bytes[bytes.count - 1] ^= 0x01 }
    return bytes
  }
}
