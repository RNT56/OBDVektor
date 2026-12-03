import Foundation

/// VW Transport Protocol 2.0: the connection-oriented CAN transport that carries KWP2000 on
/// VW, Audi, Seat and Skoda cars built before UDS. Constants follow the publicly documented
/// protocol description. Nothing here is verified on a car.
public enum TP20 {
  /// Channel setup requests are broadcast here. A module answers on this plus its logical address.
  public static let setupID: UInt32 = 0x200
  /// The identifier the tester asks the module to transmit on.
  public static let defaultTesterID: UInt16 = 0x300

  enum Opcode {
    static let setupRequest: UInt8 = 0xC0
    static let setupPositive: UInt8 = 0xD0
    /// 0xD6 application type not supported, 0xD7 temporarily not supported, 0xD8 no free resources.
    static let setupNegative: ClosedRange<UInt8> = 0xD6...0xD8
    static let parametersRequest: UInt8 = 0xA0
    static let parametersResponse: UInt8 = 0xA1
    static let channelTest: UInt8 = 0xA3
    static let breakTransfer: UInt8 = 0xA4
    static let disconnect: UInt8 = 0xA8
    /// High nibbles of a data packet's first byte. The low nibble is the sequence number.
    static let acknowledge: UInt8 = 0xB
    static let notReady: UInt8 = 0x9
  }
  /// KWP2000 is the only application type diagnostics use.
  static let applicationKWP2000: UInt8 = 0x01
  /// Set in the high identifier byte of a setup frame when the field carries no identifier.
  static let identifierInvalid: UInt8 = 0x10
  /// The length prefix is two bytes, the top bit reserved.
  static let maximumMessageLength = 4095

  /// One timing byte: the top two bits select the unit (0.1, 1, 10, 100 ms), the low six count it.
  public static func duration(ofTimingByte byte: UInt8) -> Duration {
    .microseconds([100, 1_000, 10_000, 100_000][Int(byte >> 6)] * Int(byte & 0x3F))
  }

  /// The timing byte for `duration` in the finest unit that holds it, rounded up. 0xFF when it does not fit.
  public static func timingByte(for duration: Duration) -> UInt8 {
    let parts = duration.components
    let micros = max(0, Int(parts.seconds) * 1_000_000 + Int(parts.attoseconds / 1_000_000_000_000))
    for (index, unit) in [100, 1_000, 10_000, 100_000].enumerated() {
      let count = (micros + unit - 1) / unit
      if count <= 0x3F { return UInt8(index << 6 | count) }
    }
    return 0xFF
  }

  /// The data packets of one KWP2000 message. The first carries the two-byte length. The last asks
  /// for an acknowledge (0x1), as does every `blockSize`-th packet (0x0); the others do not (0x2).
  /// `sequence` runs on across messages for the life of the channel.
  static func packets(for message: [UInt8], sequence: inout UInt8, blockSize: Int) -> [[UInt8]] {
    let body = [UInt8(message.count >> 8), UInt8(message.count & 0xFF)] + message
    var result: [[UInt8]] = []
    var inBlock = 0
    for start in stride(from: 0, to: body.count, by: 7) {
      let last = start + 7 >= body.count
      inBlock += 1
      let opcode: UInt8 = last ? 0x10 : (inBlock >= max(blockSize, 1) ? 0x00 : 0x20)
      if opcode != 0x20 { inBlock = 0 }
      result.append([opcode | sequence] + body[start..<min(start + 7, body.count)])
      sequence = (sequence + 1) & 0x0F
    }
    return result
  }
}

public enum TP20Error: LocalizedError, Equatable, Sendable {
  /// The module answered the channel setup with 0xD6, 0xD7 or 0xD8.
  case setupRefused(UInt8)
  /// The module ended the channel while a request was in flight.
  case channelClosed
  /// The module did not acknowledge a packet in time.
  case notAcknowledged

  public var errorDescription: String? {
    switch self {
    case .setupRefused(let code):
      L10n.format("The module refused the diagnostic channel (0x%02X).", table: "TP20", Int(code))
    case .channelClosed: L10n.text("The module closed the diagnostic channel.", table: "TP20")
    case .notAcknowledged: L10n.text("The module did not acknowledge the request.", table: "TP20")
    }
  }
}

/// How one logical address answered a channel setup.
public enum TP20Presence: Equatable, Sendable {
  case absent
  case present
  /// The module is there but would not open a channel (0xD6–0xD8).
  case refused(UInt8)
}

public struct TP20SweepEntry: Equatable, Sendable, Identifiable {
  public var id: UInt8 { address }
  public let address: UInt8
  /// The negative setup opcode when the module answered but refused the channel.
  public let refusal: UInt8?
  public init(address: UInt8, refusal: UInt8? = nil) {
    self.address = address
    self.refusal = refusal
  }
  public var moduleAddress: ModuleAddress { .tp20(address) }
}

/// KWP2000 over TP 2.0 on a CAN bus the caller has opened. One channel is open at a time. It is
/// opened on first use and checked with a channel test when a request arrives after a pause; a
/// channel the module dropped is reopened without the caller noticing. There is no background
/// keep-alive, so a link nobody uses puts no traffic on the bus.
public actor TP20Link: DiagnosticLink {
  private struct Channel {
    let address: UInt8
    /// Tester to module, module to tester.
    let txID: UInt32
    let rxID: UInt32
    /// What the module asked for in its channel parameters.
    var blockSize = 1
    var acknowledgeTimeout: Duration = .milliseconds(250)
    var separation: Duration = .milliseconds(10)
    var txSequence: UInt8 = 0
    var rxSequence: UInt8 = 0
    /// Nil when the channel must be tested before its next use.
    var lastActivity: ContinuousClock.Instant?
  }

  private let bus: any CANBus
  private let authorization: AccessAuthorization?
  private let testerID: UInt16
  private let setupTimeout: Duration
  private let idleBeforeTest: Duration
  private let clock = ContinuousClock()
  private var channel: Channel?
  private var busy = false
  /// Set by `close()` so a request in flight stops instead of talking on a closed channel.
  private var interrupted = false

  /// `bus` must be open. `idleBeforeTest` is the pause after which a channel is tested before reuse.
  public init(
    bus: any CANBus, authorization: AccessAuthorization? = nil, testerID: UInt16 = TP20.defaultTesterID,
    setupTimeout: Duration = .milliseconds(500), idleBeforeTest: Duration = .milliseconds(500)
  ) {
    self.bus = bus
    self.authorization = authorization
    self.testerID = testerID & 0x7FF
    self.setupTimeout = setupTimeout
    self.idleBeforeTest = idleBeforeTest
  }

  /// The logical address of the module the open channel leads to.
  public var openAddress: UInt8? { channel?.address }

  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try await AdapterCommandPolicy.authorize(request: request, with: authorization)
    guard address.transport == .tp20, let logical = Self.logical(address.request), let service = request.first else {
      throw UDSError.malformed
    }
    guard request.count <= TP20.maximumMessageLength else { throw UDSError.requestTooLong(request.count) }
    guard !busy else { throw TransportError.busy }
    busy = true
    interrupted = false
    defer { busy = false }
    do {
      var reused = try await prepareChannel(to: logical)
      while true {
        do {
          try await send(request)
          break
        } catch let error as TP20Error where reused && (error == .notAcknowledged || error == .channelClosed) {
          // The module forgot the channel, so it never took the request. Only a read is repeated:
          // a request that changes the vehicle must not risk running twice.
          channel = nil
          guard AdapterCommandPolicy.tier(for: AdapterCommandPolicy.hex(request)) == .read else { throw UDSError.noResponse }
          reused = false
          try await open(logical, timeout: setupTimeout)
        }
      }
      let answer = try await receive(service: service, timeout: max(timeout, .milliseconds(200)))
      channel?.lastActivity = clock.now
      return answer
    } catch UDSError.noResponse {
      // The module may have dropped the channel. The next request finds out with a channel test.
      channel?.lastActivity = nil
      throw UDSError.noResponse
    } catch UDSError.responsePending {
      channel?.lastActivity = nil
      throw UDSError.responsePending
    } catch TP20Error.notAcknowledged {
      channel = nil
      throw UDSError.noResponse
    } catch {
      // Sequence numbers are unknown after a failure in the middle of a message.
      await disconnect()
      throw error
    }
  }

  /// Ends the open channel. The bus stays open; it belongs to the caller.
  public func close() async {
    interrupted = true
    await disconnect()
  }

  /// Attempts a channel setup with `logical` and releases the channel again.
  public func probe(_ logical: UInt8, timeout: Duration = .milliseconds(150)) async throws -> TP20Presence {
    guard Self.logical(UInt16(logical)) != nil else { return .absent }
    guard !busy else { throw TransportError.busy }
    busy = true
    interrupted = false
    defer { busy = false }
    await disconnect()
    do {
      try await setup(logical, timeout: timeout)
    } catch UDSError.noResponse {
      return .absent
    } catch TP20Error.setupRefused(let code) {
      return .refused(code)
    }
    // A granted channel occupies the module until it is released.
    await disconnect()
    return .present
  }

  /// Probes each address in turn. `onProgress(done, total)` returns false to stop early.
  public func sweep(
    _ addresses: [UInt8] = VAGModuleDirectory.addresses, timeout: Duration = .milliseconds(150),
    onProgress: (@Sendable (Int, Int) async -> Bool)? = nil
  ) async throws -> [TP20SweepEntry] {
    var found: [TP20SweepEntry] = []
    for (index, address) in addresses.enumerated() {
      try Task.checkCancellation()
      switch try await probe(address, timeout: timeout) {
      case .absent: break
      case .present: found.append(.init(address: address))
      case .refused(let code): found.append(.init(address: address, refusal: code))
      }
      if let onProgress, await !onProgress(index + 1, addresses.count) { break }
    }
    return found
  }

  /// Sweeps `addresses`, then reads identification and fault memory from every module that opened
  /// a channel. A module that refused the channel is listed without data.
  public func scanModules(
    _ addresses: [UInt8] = VAGModuleDirectory.addresses, probeTimeout: Duration = .milliseconds(150),
    onProgress: (@Sendable (ModuleScanProgress) async -> Bool)? = nil
  ) async throws -> ModuleScanResult {
    let started = Date()
    var probed = 0
    var stopped = false
    var entries: [TP20SweepEntry] = []
    for address in addresses {
      try Task.checkCancellation()
      switch try await probe(address, timeout: probeTimeout) {
      case .absent: break
      case .present: entries.append(.init(address: address))
      case .refused(let code): entries.append(.init(address: address, refusal: code))
      }
      probed += 1
      if let onProgress, await !onProgress(.init(phase: .discovering, completed: probed, total: addresses.count, found: entries.count)) {
        stopped = probed < addresses.count
        break
      }
    }
    var modules: [ScannedModule] = []
    for (index, entry) in entries.enumerated() {
      try Task.checkCancellation()
      if entry.refusal == nil {
        modules.append(try await TP20ModuleReader.read(entry.address, link: self))
      } else {
        modules.append(.init(requestID: UInt16(entry.address), responseID: entry.moduleAddress.label))
      }
      if let onProgress, await !onProgress(.init(phase: .reading, completed: index + 1, total: entries.count, found: entries.count)) {
        stopped = stopped || index + 1 < entries.count
        break
      }
    }
    await close()
    return .init(
      modules: modules, startedAt: started, completedAt: Date(), probedAddresses: probed,
      totalAddresses: addresses.count, isComplete: !stopped, flowControlConfigured: true)
  }

  // MARK: Channel

  /// 0x00 is the tester's own address in a setup answer, and 0x200 + 0x100 would leave the setup range.
  private static func logical(_ value: UInt16) -> UInt8? { (0x01...0xFE).contains(value) ? UInt8(value) : nil }

  /// What the tester asks of the module: 15 packets per block, 100 ms to acknowledge, 5 ms between packets.
  private func parameters(_ opcode: UInt8) -> [UInt8] { [opcode, 0x0F, 0x8A, 0xFF, 0x32, 0xFF] }

  /// Leaves a tested channel to `logical` open. True when an existing channel was kept.
  private func prepareChannel(to logical: UInt8) async throws -> Bool {
    if let current = channel, current.address != logical { await disconnect() }
    if let current = channel {
      // Frames that arrived during the pause: the module may have said goodbye.
      var drained = 0
      while drained < 512, let frame = try await bus.receive(timeout: .zero) {
        drained += 1
        if frame.id == current.rxID, frame.data.first == TP20.Opcode.disconnect { channel = nil }
      }
      if channel != nil, current.lastActivity.map({ clock.now - $0 > idleBeforeTest }) ?? true {
        try await bus.send(CANFrame(id: current.txID, data: [TP20.Opcode.channelTest]))
        if try await control(TP20.Opcode.parametersResponse, on: current.rxID, timeout: current.acknowledgeTimeout) == nil {
          channel = nil
        }
      }
      if channel != nil { return true }
    }
    try await open(logical, timeout: setupTimeout)
    return false
  }

  private func open(_ logical: UInt8, timeout: Duration) async throws {
    try await setup(logical, timeout: timeout)
    guard let current = channel else { throw TP20Error.channelClosed }
    try await bus.send(CANFrame(id: current.txID, data: parameters(TP20.Opcode.parametersRequest)))
    guard let reply = try await control(TP20.Opcode.parametersResponse, on: current.rxID, timeout: max(timeout, .milliseconds(200))),
      reply.count >= 5
    else {
      await disconnect()
      throw UDSError.noResponse
    }
    channel?.blockSize = min(max(Int(reply[1]), 1), 15)
    // T1 is how long the module allows for an acknowledge. A serial CAN interface adds latency of its own.
    channel?.acknowledgeTimeout = max(TP20.duration(ofTimingByte: reply[2]), .milliseconds(250))
    channel?.separation = TP20.duration(ofTimingByte: reply[4])
    channel?.lastActivity = clock.now
  }

  /// The setup exchange alone: afterwards the module holds a channel that has no parameters yet.
  private func setup(_ logical: UInt8, timeout: Duration) async throws {
    channel = nil
    var drained = 0
    while drained < 512, try await bus.receive(timeout: .zero) != nil { drained += 1 }
    // The receive identifier is left for the module to choose; it transmits on the tester's.
    try await bus.send(CANFrame(id: TP20.setupID, data: [
      logical, TP20.Opcode.setupRequest, 0x00, TP20.identifierInvalid, UInt8(testerID & 0xFF), UInt8(testerID >> 8),
      TP20.applicationKWP2000,
    ]))
    let deadline = clock.now.advanced(by: timeout)
    while let frame = try await frame(on: TP20.setupID + UInt32(logical), until: deadline) {
      let data = frame.data
      guard data.count >= 2 else { continue }
      if TP20.Opcode.setupNegative.contains(data[1]) { throw TP20Error.setupRefused(data[1]) }
      guard data[1] == TP20.Opcode.setupPositive else { continue }
      guard data.count >= 6, data[3] & TP20.identifierInvalid == 0, data[5] & TP20.identifierInvalid == 0 else {
        throw UDSError.malformed
      }
      // The answer names the identifier the tester listens on, then the one it transmits on.
      channel = Channel(
        address: logical, txID: UInt32(data[4]) | UInt32(data[5] & 0x07) << 8, rxID: UInt32(data[2]) | UInt32(data[3] & 0x07) << 8)
      return
    }
    throw UDSError.noResponse
  }

  /// Best effort: the module frees the channel on its own timeout when this is lost.
  private func disconnect() async {
    guard let current = channel else { return }
    channel = nil
    guard (try? await bus.send(CANFrame(id: current.txID, data: [TP20.Opcode.disconnect]))) != nil else { return }
    let deadline = clock.now.advanced(by: .milliseconds(100))
    while clock.now < deadline {
      guard let frame = try? await bus.receive(timeout: .milliseconds(10)) else { continue }
      if frame.id == current.rxID, frame.data.first == TP20.Opcode.disconnect { return }
    }
  }

  // MARK: Frames

  private func frame(on id: UInt32, until deadline: ContinuousClock.Instant) async throws -> CANFrame? {
    while true {
      try Task.checkCancellation()
      guard !interrupted else { throw TransportError.disconnected }
      let remaining = clock.now.duration(to: deadline)
      guard remaining > .zero else { return nil }
      if let frame = try await bus.receive(timeout: min(remaining, .milliseconds(20))), frame.id == id, !frame.isExtended, !frame.isFD {
        return frame
      }
    }
  }

  /// Waits for one channel control frame, ignoring everything else on the channel.
  private func control(_ opcode: UInt8, on id: UInt32, timeout: Duration) async throws -> [UInt8]? {
    let deadline = clock.now.advanced(by: timeout)
    while let frame = try await frame(on: id, until: deadline) {
      if frame.data.first == opcode { return frame.data }
      if frame.data.first == TP20.Opcode.disconnect {
        channel = nil
        return nil
      }
    }
    return nil
  }

  /// The next data, acknowledge or break frame of the channel. The module's own channel tests are
  /// answered here, and its disconnect ends the request.
  private func packet(until deadline: ContinuousClock.Instant) async throws -> [UInt8]? {
    guard let current = channel else { throw TP20Error.channelClosed }
    while let frame = try await frame(on: current.rxID, until: deadline) {
      switch frame.data.first {
      case nil, TP20.Opcode.parametersResponse: continue
      case TP20.Opcode.channelTest, TP20.Opcode.parametersRequest:
        try await bus.send(CANFrame(id: current.txID, data: parameters(TP20.Opcode.parametersResponse)))
      case TP20.Opcode.disconnect:
        channel = nil
        try? await bus.send(CANFrame(id: current.txID, data: [TP20.Opcode.disconnect]))
        throw TP20Error.channelClosed
      default: return frame.data
      }
    }
    return nil
  }

  private func send(_ message: [UInt8]) async throws {
    guard let current = channel else { throw TP20Error.channelClosed }
    var sequence = current.txSequence
    let packets = TP20.packets(for: message, sequence: &sequence, blockSize: current.blockSize)
    for (index, packet) in packets.enumerated() {
      try Task.checkCancellation()
      // T3: the module's minimum gap between two packets.
      if index > 0, current.separation > .zero { try await Task.sleep(for: current.separation) }
      try await bus.send(CANFrame(id: current.txID, data: packet))
      let next = (packet[0] &+ 1) & 0x0F
      channel?.txSequence = next
      if packet[0] & 0x20 == 0 { try await awaitAcknowledge(next, timeout: current.acknowledgeTimeout) }
    }
  }

  /// An acknowledge carries the sequence number the module expects next.
  private func awaitAcknowledge(_ expected: UInt8, timeout: Duration) async throws {
    var deadline = clock.now.advanced(by: timeout)
    var postponements = 0
    while let data = try await packet(until: deadline) {
      if data[0] == TP20.Opcode.acknowledge << 4 | expected { return }
      // "Not ready": the module holds the block and acknowledges once it has room. Bounded.
      if data[0] >> 4 == TP20.Opcode.notReady, postponements < 20 {
        postponements += 1
        deadline = clock.now.advanced(by: timeout)
      }
    }
    throw TP20Error.notAcknowledged
  }

  /// Reassembles the module's messages until the final answer to `service` arrives.
  private func receive(service: UInt8, timeout: Duration) async throws -> [UInt8] {
    var deadline = clock.now.advanced(by: timeout)
    // A module may ask for more time again and again. This is the most it gets in total.
    let limit = clock.now.advanced(by: max(timeout, .seconds(30)))
    var pending = false
    var buffer: [UInt8] = []
    var expected: Int?
    while let data = try await packet(until: deadline) {
      guard let current = channel else { throw TP20Error.channelClosed }
      if data[0] == TP20.Opcode.breakTransfer {
        buffer = []
        expected = nil
        continue
      }
      let opcode = data[0] >> 4
      guard opcode <= 3 else { continue }
      let wantsAcknowledge = opcode & 0x2 == 0
      guard data[0] & 0x0F == current.rxSequence else {
        // A repeated packet: say again which one is expected.
        if wantsAcknowledge { try await bus.send(CANFrame(id: current.txID, data: [TP20.Opcode.acknowledge << 4 | current.rxSequence])) }
        continue
      }
      let next = (current.rxSequence + 1) & 0x0F
      channel?.rxSequence = next
      if wantsAcknowledge { try await bus.send(CANFrame(id: current.txID, data: [TP20.Opcode.acknowledge << 4 | next])) }
      var bytes = data.dropFirst()
      if expected == nil {
        guard bytes.count >= 2 else { throw UDSError.malformed }
        let length = Int(data[1] & 0x7F) << 8 | Int(data[2])
        guard (1...TP20.maximumMessageLength).contains(length) else { throw UDSError.malformed }
        expected = length
        bytes = bytes.dropFirst(2)
      }
      buffer.append(contentsOf: bytes)
      guard let length = expected, buffer.count <= length + 7 else { throw UDSError.malformed }
      guard opcode & 0x1 == 1 else { continue }
      guard buffer.count >= length else { throw UDSError.malformed }
      let message = Array(buffer.prefix(length))
      buffer = []
      expected = nil
      if message.count >= 3, message[0] == 0x7F, message[1] == service, message[2] == 0x78 {
        // KWP2000 response pending: the final answer follows as a new message.
        pending = true
        deadline = min(clock.now.advanced(by: .seconds(5)), limit)
      } else if message[0] == service &+ 0x40 || (message.count >= 3 && message[0] == 0x7F && message[1] == service) {
        return message
      }
    }
    throw pending ? UDSError.responsePending : UDSError.noResponse
  }
}

// MARK: - Identification

/// The KWP2000 "ECU identification" record of a VW module (ReadEcuIdentification 1A, option 9B).
/// The field offsets follow the layout commonly published for this record. Modules deviate, so
/// `raw` is always kept and every field is optional.
public struct TP20Identification: Equatable, Sendable {
  /// Where the record is stored in `ScannedModule.identification`: the KWP2000 option byte.
  public static let recordID: UInt16 = 0x009B

  /// The bytes after `5A 9B`.
  public let raw: [UInt8]
  /// Bytes 0–11, such as "3D0907553B".
  public let partNumber: String?
  /// Bytes 12–15.
  public let softwareVersion: String?
  /// Bytes 16–19 as sent: a format byte, then the coding value.
  public let codingBytes: [UInt8]
  /// Bytes 17–19, big-endian. Short ("soft") coding as a number.
  public let coding: UInt32?
  /// Bytes 20–25 as sent: importer, equipment and workshop numbers packed together.
  public let workshopBytes: [UInt8]
  /// The low 17 bits of bytes 23–25, the workshop code (WSC) of the last coding.
  public let workshopCode: UInt32?
  /// Bytes 26 onwards, such as "Motorelektronik".
  public let component: String?

  public init(payload: [UInt8]) {
    raw = payload
    func slice(_ range: Range<Int>) -> [UInt8] { payload.count >= range.upperBound ? Array(payload[range]) : [] }
    partNumber = Self.text(slice(0..<12))
    softwareVersion = Self.text(slice(12..<16))
    codingBytes = slice(16..<20)
    coding = codingBytes.count == 4 ? UInt32(codingBytes[1]) << 16 | UInt32(codingBytes[2]) << 8 | UInt32(codingBytes[3]) : nil
    workshopBytes = slice(20..<26)
    workshopCode = workshopBytes.count == 6
      ? (UInt32(workshopBytes[3]) << 16 | UInt32(workshopBytes[4]) << 8 | UInt32(workshopBytes[5])) & 0x1FFFF : nil
    component = payload.count > 26 ? Self.text(Array(payload[26...])) : nil
  }

  private static func text(_ bytes: [UInt8]) -> String? { ModuleIdentificationRecord(did: 0, bytes: bytes).text }
}

/// Reads one KWP2000 module into the scan model. Works over any link that reaches the address.
public enum TP20ModuleReader {
  static let identificationRequest: [UInt8] = [0x1A, 0x9B]
  /// ReadDTCsByStatus, status "all identified", every group.
  static let faultRequest: [UInt8] = [0x18, 0x02, 0xFF, 0x00]

  /// Identification (1A 9B) and fault memory (18 02 FF 00). A module that declines or does not
  /// answer one of them still yields a result; link failures such as a denied tier are thrown.
  ///
  /// `startSession` first sends 10 89, the VW diagnostic session some modules want before they
  /// answer reads. The access policy rates it as an actuation, so it needs a grant.
  public static func read(
    _ logical: UInt8, link: any DiagnosticLink, startSession: Bool = false, timeout: Duration = .seconds(2)
  ) async throws -> ScannedModule {
    let address = ModuleAddress.tp20(logical)
    let client = UDSClient(link: link, address: address)
    var module = ScannedModule(requestID: UInt16(logical), responseID: address.label)
    if startSession {
      do { try await client.request([0x10, 0x89], echo: 2, timeout: timeout) } catch let error as UDSError { _ = error }
    }
    do {
      let payload = try await client.request(identificationRequest, echo: 2, timeout: timeout)
      module.identification = records(TP20Identification(payload: payload))
    } catch let error as UDSError { _ = error }
    do {
      let payload = try await client.request(faultRequest, echo: 1, timeout: timeout)
      module.codes = codes(payload)
      module.faultMemory = .read
    } catch UDSError.negative(_, let code) {
      module.negativeResponseCode = code
      module.faultMemory = code == 0x11 || code == 0x12 ? .unsupported : .refused
    } catch let error as UDSError {
      _ = error
      module.faultMemory = .noResponse
    }
    return module
  }

  /// The raw record under 0x009B, and the text fields under the ISO 14229 identifiers the scan
  /// views already show: F187 part number, F189 software version, F197 system name.
  static func records(_ identification: TP20Identification) -> [ModuleIdentificationRecord] {
    var records = [ModuleIdentificationRecord(did: TP20Identification.recordID, bytes: identification.raw)]
    for (did, text) in [(UInt16(0xF187), identification.partNumber), (0xF189, identification.softwareVersion), (0xF197, identification.component)] {
      if let text { records.append(.init(did: did, bytes: Array(text.utf8))) }
    }
    return records
  }

  /// Payload after `58`: a count, then three bytes per fault: the 16-bit VAG code and a status byte.
  ///
  /// Mapping to `ModuleDiagnosticCode`:
  /// - `raw` = code << 8 | KWP2000 status byte, so nothing the module sent is lost. `failureType`
  ///   is that status byte; its low nibble is the fault symptom.
  /// - `status` is rebuilt in ISO 14229 bits from the KWP2000 (ISO 14230-3) status byte: storage
  ///   state in bits 5–6 (01 stored but not present now, 10 present but not yet stored, 11 present
  ///   and stored) gives testFailed 0x01 when present, pending 0x04 for state 10 and confirmed
  ///   0x08 when stored; bit 7, the warning lamp, stays bit 7.
  /// `ModuleDiagnosticCode.code` prints SAE letters, which VAG numbers are not; use `vagNumber`.
  public static func codes(_ payload: [UInt8]) -> [ModuleDiagnosticCode] {
    guard let count = payload.first else { return [] }
    let records = Array(payload.dropFirst())
    var result: [ModuleDiagnosticCode] = []
    var seen = Set<UInt16>()
    for index in 0..<min(Int(count), records.count / 3) {
      let code = UInt16(records[index * 3]) << 8 | UInt16(records[index * 3 + 1])
      let kwp = records[index * 3 + 2]
      guard code != 0, code != 0xFFFF, seen.insert(code).inserted else { continue }
      result.append(.init(raw: UInt32(code) << 8 | UInt32(kwp), status: status(fromKWP2000: kwp)))
    }
    return result
  }

  static func status(fromKWP2000 kwp: UInt8) -> UInt8 {
    let storage = (kwp >> 5) & 0x3
    var status: UInt8 = kwp & 0x80
    if storage & 0x2 != 0 { status |= 0x01 }
    if storage == 0x2 { status |= 0x04 }
    if storage & 0x1 != 0 { status |= 0x08 }
    return status
  }

  /// The five-digit decimal number VW documentation and testers print for a fault, such as "16705".
  public static func vagNumber(of code: ModuleDiagnosticCode) -> String { String(format: "%05d", Int(code.raw >> 8)) }
}

// MARK: - Addresses

/// The logical addresses VW group testers commonly list, with the usual module names. Which of
/// them a car has depends on model and equipment; the sweep finds out.
public enum VAGModuleDirectory {
  public struct Entry: Sendable, Equatable, Identifiable {
    public var id: UInt8 { address }
    public let address: UInt8
    /// English name and key of the localized one.
    public let key: String
    public var name: String { L10n.text(key, table: "TP20") }
    public func name(in language: AppLanguage) -> String { L10n.text(key, table: "TP20", language: language) }
    public var moduleAddress: ModuleAddress { .tp20(address) }
  }

  public static let entries: [Entry] = [
    (0x01, "Engine electronics"), (0x02, "Transmission electronics"), (0x03, "Brake electronics"),
    (0x05, "Access and start authorization"), (0x06, "Seat adjustment, passenger side"),
    (0x07, "Display and control unit"), (0x08, "Climate control"), (0x09, "Central electrics"),
    (0x0F, "Digital radio"), (0x10, "Parking aid 2"), (0x11, "Engine electronics 2"),
    (0x13, "Adaptive cruise control"), (0x14, "Suspension damping"), (0x15, "Airbag"),
    (0x16, "Steering wheel electronics"), (0x17, "Instrument cluster"), (0x18, "Auxiliary heater"),
    (0x19, "CAN gateway"), (0x1C, "Position sensing"), (0x22, "All-wheel drive"), (0x25, "Immobilizer"),
    (0x26, "Convertible top"), (0x28, "Climate control, rear"), (0x29, "Light control, left"),
    (0x34, "Level control"), (0x35, "Central locking"), (0x36, "Seat adjustment, driver side"),
    (0x37, "Navigation"), (0x38, "Roof electronics"), (0x39, "Light control, right"),
    (0x42, "Door electronics, driver"), (0x44, "Power steering"), (0x45, "Interior monitoring"),
    (0x46, "Comfort system central module"), (0x47, "Sound system"), (0x4F, "Central electrics 2"),
    (0x52, "Door electronics, passenger"), (0x53, "Parking brake"), (0x55, "Headlight range control"),
    (0x56, "Radio"), (0x57, "TV tuner"), (0x62, "Door electronics, rear left"), (0x65, "Tire pressure monitoring"),
    (0x66, "Seat adjustment, rear"), (0x67, "Voice control"), (0x68, "Wiper electronics"),
    (0x69, "Trailer function"), (0x6C, "Rear view camera"), (0x6D, "Trunk lid electronics"),
    (0x72, "Door electronics, rear right"), (0x75, "Telematics"), (0x76, "Parking aid"), (0x77, "Telephone"),
    (0x7D, "Auxiliary heater 2"),
  ].map { Entry(address: $0.0, key: $0.1) }

  public static let addresses: [UInt8] = entries.map(\.address)
  public static func entry(_ address: UInt8) -> Entry? { entries.first { $0.address == address } }
  /// The usual name of the module at `address`, or nil for an address the list does not know.
  public static func name(of address: UInt8) -> String? { entry(address)?.name }
}
