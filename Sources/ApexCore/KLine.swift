import Foundation

// K-line diagnostics through a plain "KKL" USB serial cable: ISO 9141 wake-up, ISO 14230 (KWP2000)
// and KWP1281, the VW protocol that preceded it. The cable is half duplex and echoes every byte
// the tester sends. Nothing in this file has been verified on a vehicle.

/// A serial port whose line the tester can drive directly, which the K-line wake-up patterns need.
public protocol SerialLineControl: ByteStream {
  /// Holds the transmit line low while `on`.
  func setBreak(_ on: Bool) async throws
  func setBaudRate(_ baudRate: Int) async throws
}

public enum KLineProtocol: String, Sendable, Codable, Equatable {
  /// ISO 14230 with length and address header.
  case kwp2000
  /// ISO 9141-2 with the fixed OBD header 68 6A F1.
  case iso9141
  /// The VW block protocol announced by key bytes 01 8A.
  case kwp1281
}

public enum KLineInitMode: Sendable, Equatable {
  /// Fast init first, then the 5-baud address.
  case automatic
  case fast
  case fiveBaud
}

/// How the 5-baud address byte is framed. ISO 9141 and VW modules expect seven bits with odd
/// parity. ISO 9141-2 sends the OBD address 0x33 as eight bits without parity.
public enum KLineAddressFormat: Sendable, Equatable { case sevenOdd, eightNone }

public enum KLineError: LocalizedError, Equatable, Sendable {
  /// The cable returned nothing of what was sent. A KKL cable only echoes while the K-line has 12 V.
  case noEcho
  /// The echo differs from what was sent, so something else drove the line.
  case busCollision
  case checksum
  case incompleteFrame
  case protocolViolation
  case unknownKeyBytes(UInt8, UInt8)
  /// The module speaks this protocol, which the called interface does not carry.
  case unsupportedProtocol(KLineProtocol)
  /// A KWP1281 module answered a request with a no-acknowledge block.
  case refused

  public var errorDescription: String? {
    switch self {
    case .noEcho:
      L10n.text("The diagnostic cable returned no echo. Connect it to the vehicle and switch the ignition on.", table: "KLine")
    case .busCollision: L10n.text("Another device transmitted on the K-line at the same time.", table: "KLine")
    case .checksum: L10n.text("The module's answer arrived with a checksum error.", table: "KLine")
    case .incompleteFrame: L10n.text("The module's answer broke off before it was complete.", table: "KLine")
    case .protocolViolation: L10n.text("The module sent data that does not fit the K-line protocol.", table: "KLine")
    case .unknownKeyBytes(let first, let second):
      L10n.format("The module announced an unknown protocol (key bytes %02X %02X).", table: "KLine", Int(first), Int(second))
    case .unsupportedProtocol(let kind):
      switch kind {
      case .kwp1281: L10n.text("This module speaks KWP1281 and does not accept KWP2000 requests.", table: "KLine")
      case .kwp2000, .iso9141: L10n.text("This module does not speak KWP1281.", table: "KLine")
      }
    case .refused: L10n.text("The module does not support this function.", table: "KLine")
    }
  }
}

/// Times from ISO 9141-2 and ISO 14230-2. The receive limits are the widest the standards allow,
/// because a USB cable delivers bytes in bursts and a late answer is better than a lost one.
public struct KLineTiming: Sendable, Equatable {
  public var baudRate = 10400
  /// One bit of the 5-baud address.
  public var fiveBaudBit: Duration = .milliseconds(200)
  /// Low and high phase of the fast-init wake-up pattern (TiniL, and the rest of TWuP).
  public var fastInitLow: Duration = .milliseconds(25)
  public var fastInitHigh: Duration = .milliseconds(25)
  /// Longest wait for the synchronisation byte after the address (W1).
  public var w1Max: Duration = .milliseconds(300)
  /// Longest gap before each key byte (W2, W3).
  public var w2Max: Duration = .milliseconds(20)
  /// Pause before the tester returns the inverted second key byte (W4, 25 to 50 ms).
  public var w4: Duration = .milliseconds(30)
  /// Idle time the line needs before an initialisation starts (W5).
  public var w5: Duration = .milliseconds(300)
  /// Longest gap between two bytes of an answer.
  public var p1Max: Duration = .milliseconds(20)
  /// Longest wait for the start of an answer. 50 ms with normal timing, 1 s with extended timing.
  public var p2Max: Duration = .milliseconds(1000)
  /// Longest wait for the next answer after the module asked for more time (P2*).
  public var p2Pending: Duration = .milliseconds(5000)
  /// Shortest pause between an answer and the next request.
  public var p3Min: Duration = .milliseconds(55)
  /// A KWP2000 module ends the session after P3max (5 s) without a request. The link starts over
  /// when the line was idle for this long, a little earlier than the module gives up.
  public var sessionIdleLimit: Duration = .milliseconds(4500)
  /// Pause between two bytes of a request (P4, 5 to 20 ms).
  public var p4: Duration = .milliseconds(5)
  /// Added to every receive wait for the latency of the USB adapter.
  public var adapterLatency: Duration = .milliseconds(40)
  /// Pause before the tester acknowledges a KWP1281 byte.
  public var kwp1281ByteDelay: Duration = .milliseconds(2)
  /// Longest wait for the acknowledgement or the next byte inside a KWP1281 block.
  public var kwp1281ByteTimeout: Duration = .milliseconds(100)
  /// Pause between a received KWP1281 block and the tester's next block.
  public var kwp1281BlockDelay: Duration = .milliseconds(25)
  /// Longest wait for the start of a KWP1281 block.
  public var kwp1281BlockTimeout: Duration = .milliseconds(1000)
  /// A KWP1281 module expects a block from the tester continuously. Without one for this long the
  /// link starts over instead of trusting the session.
  public var kwp1281IdleLimit: Duration = .milliseconds(500)

  public init() {}
}

public struct KLineConfiguration: Sendable, Equatable {
  public var timing = KLineTiming()
  public var initMode: KLineInitMode = .automatic
  public var addressFormat: KLineAddressFormat = .sevenOdd
  public var testerAddress: UInt8 = 0xF1
  /// A KKL cable echoes. Clear this only for an interface that suppresses its own echo.
  public var expectsEcho = true
  /// Speeds tried for the 5-baud init, in order. A module that answers at another speed shows up
  /// as bytes that are not the synchronisation pattern 0x55.
  public var fiveBaudRates = [10400, 9600, 4800, 2400, 1200]

  public init() {}
}

/// The two key bytes a module sends after the 5-baud address or in the StartCommunication answer.
public struct KLineKeyBytes: Sendable, Equatable {
  public let first: UInt8
  public let second: UInt8
  public init(_ first: UInt8, _ second: UInt8) {
    self.first = first
    self.second = second
  }

  /// The key word, such as 1281 or 2025. Each byte carries seven bits and a parity bit.
  public var keyword: Int { Int(first & 0x7F) | Int(second & 0x7F) << 7 }

  public var kind: KLineProtocol? {
    switch (first & 0x7F, second & 0x7F) {
    case (0x01, 0x0A): .kwp1281
    case (0x08, 0x08), (0x14, 0x14): .iso9141
    case (_, 0x0F): .kwp2000
    default: nil
    }
  }
}

/// Which header forms a KWP2000 module accepts, from the low bits of its first key byte.
public struct KWP2000Header: Sendable, Equatable {
  public var addressed: Bool
  public var lengthInFormat: Bool
  public var lengthByte: Bool

  /// Format byte with length, target and source, which every module that follows ISO 14230-4 accepts.
  public static let standard = KWP2000Header(addressed: true, lengthInFormat: true, lengthByte: false)

  public init(addressed: Bool, lengthInFormat: Bool, lengthByte: Bool) {
    self.addressed = addressed
    self.lengthInFormat = lengthInFormat
    self.lengthByte = lengthByte
  }

  /// Bit 0: length in the format byte. Bit 1: additional length byte. Bit 2: one-byte header.
  /// Bit 3: header with target and source address.
  public init(keyByte first: UInt8) {
    let both = first & 0x03 == 0
    addressed = first & 0x08 != 0 || first & 0x04 == 0
    lengthInFormat = first & 0x01 != 0 || both
    lengthByte = first & 0x02 != 0
  }
}

/// One ISO 14230-2 message: format byte, optional target and source, optional length byte, data
/// and a checksum that is the sum of every preceding byte.
public struct KWP2000Frame: Sendable, Equatable {
  public let target: UInt8?
  public let source: UInt8?
  public let data: [UInt8]

  public static func checksum(_ bytes: some Sequence<UInt8>) -> UInt8 { bytes.reduce(0, &+) }

  public static func encode(
    _ data: [UInt8], target: UInt8, source: UInt8, header: KWP2000Header = .standard
  ) throws -> [UInt8] {
    guard !data.isEmpty else { throw UDSError.malformed }
    var frame: [UInt8]
    if data.count <= 63, header.lengthInFormat || !header.lengthByte {
      frame = [UInt8(data.count)]
    } else if header.lengthByte, data.count <= 255 {
      frame = [0]
    } else {
      throw UDSError.requestTooLong(data.count)
    }
    if header.addressed {
      frame[0] |= 0x80
      frame += [target, source]
    }
    if frame[0] & 0x3F == 0 { frame.append(UInt8(data.count)) }
    frame += data
    frame.append(checksum(frame))
    return frame
  }

  /// The full length of the message that starts with `prefix`, or nil while that is not known.
  public static func length(of prefix: [UInt8]) -> Int? {
    guard let format = prefix.first else { return nil }
    let header = format & 0xC0 != 0 ? 3 : 1
    let short = Int(format & 0x3F)
    if short != 0 { return header + short + 1 }
    guard prefix.count > header else { return nil }
    return header + 1 + Int(prefix[header]) + 1
  }

  public static func decode(_ bytes: [UInt8]) throws -> KWP2000Frame {
    guard let length = length(of: bytes), bytes.count == length, let last = bytes.last else {
      throw KLineError.incompleteFrame
    }
    guard checksum(bytes.dropLast()) == last else { throw KLineError.checksum }
    let addressed = bytes[0] & 0xC0 != 0
    let start = (addressed ? 3 : 1) + (bytes[0] & 0x3F == 0 ? 1 : 0)
    guard start < length - 1 else { throw KLineError.protocolViolation }
    return KWP2000Frame(
      target: addressed ? bytes[1] : nil, source: addressed ? bytes[2] : nil, data: Array(bytes[start..<(length - 1)]))
  }
}

// MARK: - KWP1281 data

public struct KWP1281Block: Sendable, Equatable {
  public static let readIdentification: UInt8 = 0x00
  public static let clearFaults: UInt8 = 0x05
  public static let endOutput: UInt8 = 0x06
  public static let readFaults: UInt8 = 0x07
  public static let acknowledge: UInt8 = 0x09
  public static let noAcknowledge: UInt8 = 0x0A
  public static let readGroup: UInt8 = 0x29
  public static let groupAnswer: UInt8 = 0xE7
  public static let asciiAnswer: UInt8 = 0xF6
  public static let faultAnswer: UInt8 = 0xFC
  static let end: UInt8 = 0x03

  public let title: UInt8
  public let data: [UInt8]
  public init(title: UInt8, data: [UInt8] = []) {
    self.title = title
    self.data = data
  }

  /// Length, block counter, title, data and the end byte. The length counts everything after itself.
  public func encoded(counter: UInt8) -> [UInt8] { [UInt8(data.count + 3), counter, title] + data + [Self.end] }
}

/// A stored fault as K-line modules report it: a two-byte number and one status byte.
public struct KLineFault: Sendable, Equatable, Codable, Identifiable {
  public var id: String { String(format: "%04X%02X", number, status) }
  public let number: UInt16
  public let status: UInt8
  public let source: KLineProtocol

  public init(number: UInt16, status: UInt8, source: KLineProtocol) {
    self.number = number
    self.status = status
    self.source = source
  }

  /// The five-digit decimal form VW documentation uses for these numbers, such as 00532.
  public var vagNumber: String { String(format: "%05d", Int(number)) }

  /// True when the fault was stored but is not present now.
  public var isIntermittent: Bool {
    switch source {
    // KWP1281 sets the top bit of the status byte for a sporadic fault.
    case .kwp1281: status & 0x80 != 0
    // ISO 14230-3 storage state in bits 5 and 6: 01 stored and absent, 10 maturing.
    case .kwp2000, .iso9141: [0x20, 0x40].contains(status & 0x60)
    }
  }

  /// The fault in the scan model, which is built around UDS records.
  ///
  /// The three raw bytes are the two number bytes followed by the status byte exactly as the
  /// module sent it, so `display` shows the original status after the dash and nothing is lost.
  /// `code` renders the number as SAE J2012, which fits ISO 14230-4 modules. VW modules number
  /// their faults differently; use `vagNumber` for those.
  ///
  /// The UDS status mask is derived as follows.
  /// KWP2000 (ISO 14230-3 statusOfDTC): storage state 11 (present) sets testFailed and confirmed,
  /// 01 (stored, absent now) sets confirmed, 10 (maturing) sets pending, and bit 7 (warning lamp)
  /// sets warningIndicatorRequested.
  /// KWP1281: every listed fault is stored, so confirmed is set; testFailed is set unless the
  /// module marks the fault sporadic.
  public var moduleCode: ModuleDiagnosticCode {
    var mask: UInt8 = 0
    switch source {
    case .kwp1281:
      mask = isIntermittent ? 0x08 : 0x09
    case .kwp2000, .iso9141:
      switch status & 0x60 {
      case 0x60: mask = 0x09
      case 0x20: mask = 0x08
      case 0x40: mask = 0x04
      default: mask = 0
      }
      if status & 0x80 != 0 { mask |= 0x80 }
    }
    return ModuleDiagnosticCode(raw: UInt32(number) << 8 | UInt32(status), status: mask)
  }
}

/// One of the values in a KWP1281 measuring group: a formula type and two operands.
public struct KWP1281Measurement: Sendable, Equatable {
  public let type: UInt8
  public let a: UInt8
  public let b: UInt8
  public init(type: UInt8, a: UInt8, b: UInt8) {
    self.type = type
    self.a = a
    self.b = b
  }

  public var raw: [UInt8] { [type, a, b] }

  /// The scaled value for the formula types of the commonly published table. Nil for a type that
  /// is not in this list or does not yield a number; show `raw` then.
  public var value: Double? {
    let a = Double(a), b = Double(b)
    switch type {
    case 1: return 0.2 * a * b
    case 2, 3: return 0.002 * a * b
    case 4: return abs(b - 127) * 0.01 * a
    case 5: return a * (b - 100) * 0.1
    case 6, 12, 21, 22, 24: return 0.001 * a * b
    case 7, 15, 19: return 0.01 * a * b
    case 8: return 0.1 * a * b
    case 9: return (b - 127) * 0.02 * a
    case 11: return 0.0001 * a * (b - 128) + 1
    case 13: return (b - 127) * 0.001 * a
    case 14: return 0.005 * a * b
    case 18: return 0.04 * a * b
    case 20: return a * (b - 128) / 128
    case 23: return b / 256 * a
    case 25: return b * 1.421 + a / 182
    case 26: return b - a
    case 27: return abs(b - 128) * 0.01 * a
    case 36: return a * 2560 + b * 10
    default: return nil
    }
  }

  public var unit: String? {
    switch type {
    case 1: L10n.text("rpm", table: "KLine")
    case 2, 20, 23: "%"
    case 3, 4, 9, 27: "°"
    case 5, 26: "°C"
    case 6, 21: "V"
    case 7: "km/h"
    case 12: "Ω"
    case 13: "mm"
    case 14: "bar"
    case 15, 22: "ms"
    case 18: "mbar"
    case 19: "l"
    case 24: "A"
    case 25: "g/s"
    case 36: "km"
    default: nil
    }
  }

  /// Types that carry text instead of a number.
  public var text: String? {
    switch type {
    case 10: return b == 0 ? L10n.text("Cold", table: "KLine") : L10n.text("Warm", table: "KLine")
    case 17:
      guard [a, b].allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
      return String(decoding: [a, b], as: UTF8.self)
    default: return nil
    }
  }

  public var display: String {
    if let text { return text }
    guard let value else { return raw.map { String(format: "%02X", $0) }.joined(separator: " ") }
    let number = L10n.number(value, decimals: value == value.rounded() ? 0 : 2)
    return unit.map { number + " " + $0 } ?? number
  }
}

public enum KWP1281Decoder {
  /// Fault blocks carry three bytes per fault. FF FF 88 stands for an empty memory.
  public static func faults(_ blocks: [KWP1281Block]) -> [KLineFault] {
    var result: [KLineFault] = []
    for block in blocks where block.title == KWP1281Block.faultAnswer {
      for index in stride(from: 0, to: block.data.count - block.data.count % 3, by: 3) {
        let number = UInt16(block.data[index]) << 8 | UInt16(block.data[index + 1])
        guard number != 0xFFFF else { continue }
        result.append(.init(number: number, status: block.data[index + 2], source: .kwp1281))
      }
    }
    return result
  }

  /// The three-byte entries of a group answer (title 0xE7).
  public static func measurements(_ data: [UInt8]) -> [KWP1281Measurement] {
    stride(from: 0, to: data.count - data.count % 3, by: 3).map {
      .init(type: data[$0], a: data[$0 + 1], b: data[$0 + 2])
    }
  }

  /// The printable part of an identification block.
  public static func text(_ data: [UInt8]) -> String {
    String(decoding: data.map { $0 & 0x7F }.filter { (0x20...0x7E).contains($0) }, as: UTF8.self)
      .trimmingCharacters(in: .whitespaces)
  }
}

public enum KWP2000Decoder {
  /// The answer to ReadDTCsByStatus (18 02 FF 00): 58, a count, then two number bytes and a
  /// status byte per fault.
  public static func faults(_ response: [UInt8]) -> [KLineFault] {
    guard response.count >= 2, response[0] == 0x58 else { return [] }
    let records = Array(response.dropFirst(2))
    var result: [KLineFault] = []
    for index in stride(from: 0, to: records.count - records.count % 3, by: 3) {
      let number = UInt16(records[index]) << 8 | UInt16(records[index + 1])
      guard number != 0, number != 0xFFFF else { continue }
      result.append(.init(number: number, status: records[index + 2], source: .kwp2000))
    }
    return result
  }

  /// Runs of at least four printable characters in an identification answer, which mixes text
  /// with binary fields.
  public static func texts(_ bytes: [UInt8]) -> [String] {
    var result: [String] = []
    var run: [UInt8] = []
    for byte in bytes + [0] {
      if (0x20...0x7E).contains(byte) {
        run.append(byte)
        continue
      }
      let text = String(decoding: run, as: UTF8.self).trimmingCharacters(in: .whitespaces)
      if text.count >= 4 { result.append(text) }
      run = []
    }
    return result
  }
}

// MARK: - Link

/// Where the link takes its time from.
struct KLineTime: Sendable {
  var now: @Sendable () async -> ContinuousClock.Instant
  var sleep: @Sendable (ContinuousClock.Instant) async throws -> Void

  static let system = KLineTime(
    now: { ContinuousClock().now },
    sleep: { try await Task.sleep(until: $0, tolerance: .zero, clock: ContinuousClock()) })
}

/// KWP2000 requests to modules on the K-line. One module is active at a time: the first request
/// to an address initialises that module, and a request to another address ends the session
/// first. No keep-alive runs in the background, because TesterPresent is not a read. A session
/// that timed out in the meantime is initialised again before the next request.
public actor KLineLink: DiagnosticLink {
  private struct Session {
    let address: UInt8
    let kind: KLineProtocol
    let keyBytes: KLineKeyBytes?
    let header: KWP2000Header
    var counter: UInt8 = 0
    var identification: [String] = []
  }

  private static let bufferLimit = 4096
  private static let pendingLimit = 12
  private static let blockLimit = 32

  private let stream: any SerialLineControl
  private let authorization: AccessAuthorization?
  private let configuration: KLineConfiguration
  private var timing: KLineTiming { configuration.timing }
  private let time: KLineTime
  private var buffer: [UInt8] = []
  private var busy = false
  private var isOpen = false
  private var session: Session?
  private var lastActivity: ContinuousClock.Instant
  /// Modules that ignored the fast init, so a later initialisation goes straight to the address.
  private var slowAddresses: Set<UInt8> = []

  public init(
    stream: any SerialLineControl, authorization: AccessAuthorization? = nil,
    configuration: KLineConfiguration = KLineConfiguration()
  ) {
    self.stream = stream
    self.authorization = authorization
    self.configuration = configuration
    time = .system
    lastActivity = ContinuousClock().now
  }

  /// For tests, which run the timing against a clock that does not wait.
  init(stream: any SerialLineControl, authorization: AccessAuthorization?, configuration: KLineConfiguration, time: KLineTime) {
    self.stream = stream
    self.authorization = authorization
    self.configuration = configuration
    self.time = time
    lastActivity = ContinuousClock().now
  }

  /// A KKL cable on a serial port. The port opens at a termios speed and then switches to 10400 baud.
  public init(
    path: String, authorization: AccessAuthorization? = nil, configuration: KLineConfiguration = KLineConfiguration()
  ) {
    self.init(
      stream: POSIXByteStream(endpoint: .serial(path: path, baudRate: 9600)), authorization: authorization,
      configuration: configuration)
  }

  /// The module the link is talking to, and the protocol it announced.
  public var activeModule: (address: UInt8, kind: KLineProtocol, keyBytes: KLineKeyBytes?)? {
    session.map { ($0.address, $0.kind, $0.keyBytes) }
  }

  public func open() async throws {
    try begin()
    defer { busy = false }
    try await openStream()
  }

  /// Ends the active session and releases the port.
  public func close() async {
    if !busy {
      busy = true
      await endSession()
      busy = false
    }
    session = nil
    isOpen = false
    await stream.close()
  }

  /// Ends the active session and leaves the port open.
  public func disconnect() async throws {
    try begin()
    defer { busy = false }
    await endSession()
  }

  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    guard address.transport == .kline, address.request <= 0xFF, let service = request.first else {
      throw UDSError.malformed
    }
    guard request.count <= 255 else { throw UDSError.requestTooLong(request.count) }
    try await AdapterCommandPolicy.authorize(request: request, with: authorization)
    try begin()
    defer { busy = false }
    let ecu = UInt8(address.request)
    // Only a read is safe to send twice when its first answer went missing.
    let repeatable = AdapterCommandPolicy.tier(for: AdapterCommandPolicy.hex(request)) == .read
    var fresh = try await establish(ecu, mode: configuration.initMode)
    while true {
      guard let session else { throw UDSError.noResponse }
      guard session.kind != .kwp1281 else { throw KLineError.unsupportedProtocol(.kwp1281) }
      do {
        return try await exchange(request, service: service, session: session, timeout: timeout)
      } catch UDSError.noResponse where !fresh && repeatable {
        // The module most likely ended the session on its own. Start over once.
        self.session = nil
        fresh = try await establish(ecu, mode: configuration.initMode)
      } catch let error as KLineError {
        await drain()
        throw error
      }
    }
  }

  /// Initialises the module at `address` and reports the protocol it speaks. Sends the wake-up
  /// only, and is admitted like the identification read that follows it.
  @discardableResult
  public func connect(to address: UInt8, mode: KLineInitMode? = nil) async throws -> KLineProtocol {
    try await AdapterCommandPolicy.authorize(request: [0x1A, 0x9B], with: authorization)
    try begin()
    defer { busy = false }
    try await establish(address, mode: mode ?? configuration.initMode)
    guard let session else { throw UDSError.noResponse }
    return session.kind
  }

  // MARK: KWP1281 entry points

  /// One KWP1281 request and the blocks the module answers with. `equivalent` is the KWP2000
  /// request with the same effect, which the access policy judges in its place.
  func kwp1281(
    _ block: KWP1281Block, to address: UInt8, authorizedAs equivalent: [UInt8]
  ) async throws -> [KWP1281Block] {
    try await AdapterCommandPolicy.authorize(request: equivalent, with: authorization)
    try begin()
    defer { busy = false }
    let repeatable = AdapterCommandPolicy.tier(for: AdapterCommandPolicy.hex(equivalent)) == .read
    var fresh = try await establish(address, mode: .fiveBaud)
    while true {
      guard let session else { throw UDSError.noResponse }
      guard session.kind == .kwp1281 else { throw KLineError.unsupportedProtocol(session.kind) }
      do {
        return try await blockExchange(block)
      } catch KLineError.refused {
        throw KLineError.refused
      } catch {
        // A block that broke off leaves the counter and the turn order unknown.
        self.session = nil
        await drain()
        guard !fresh, repeatable, !(error is CancellationError) else { throw error }
        fresh = try await establish(address, mode: .fiveBaud)
      }
    }
  }

  /// The text blocks the module sent after its initialisation.
  func kwp1281Identification(_ address: UInt8) async throws -> [String] {
    try await AdapterCommandPolicy.authorize(request: [0x1A, 0x9B], with: authorization)
    try begin()
    defer { busy = false }
    try await establish(address, mode: .fiveBaud)
    guard let session else { throw UDSError.noResponse }
    guard session.kind == .kwp1281 else { throw KLineError.unsupportedProtocol(session.kind) }
    return session.identification
  }

  func kwp1281End(_ address: UInt8) async throws {
    try begin()
    defer { busy = false }
    if session?.address == address { await endSession() }
  }

  // MARK: Session

  private func begin() throws {
    guard !busy else { throw TransportError.busy }
    busy = true
  }

  private func openStream() async throws {
    guard !isOpen else { return }
    try await stream.open()
    try await stream.setBaudRate(timing.baudRate)
    isOpen = true
    lastActivity = await time.now()
  }

  /// Makes `address` the active module. Returns true when it had to be initialised.
  @discardableResult
  private func establish(_ address: UInt8, mode: KLineInitMode) async throws -> Bool {
    try await openStream()
    if let session {
      let limit = session.kind == .kwp1281 ? timing.kwp1281IdleLimit : timing.sessionIdleLimit
      if session.address == address, await time.now() - lastActivity < limit { return false }
      if session.address == address { self.session = nil } else { await endSession() }
    }
    var opened: Session?
    if mode != .fiveBaud, !slowAddresses.contains(address) || mode == .fast {
      opened = try await fastInit(address)
    }
    if opened == nil, mode != .fast {
      opened = try await fiveBaudInit(address)
      if opened != nil { slowAddresses.insert(address) }
    }
    guard let opened else { throw UDSError.noResponse }
    session = opened
    if opened.kind == .kwp1281 { try await collectIdentification() }
    return true
  }

  /// Tells the active module the session is over, so the next one finds an idle line.
  private func endSession() async {
    guard let session else { return }
    self.session = nil
    do {
      switch session.kind {
      case .kwp2000:
        // StopCommunication belongs to the link like the wake-up. It carries no diagnostic request.
        try await pause(until: lastActivity.advanced(by: timing.p3Min))
        await drain()
        try await send(
          KWP2000Frame.encode([0x82], target: session.address, source: configuration.testerAddress, header: session.header),
          gap: timing.p4)
        _ = try await readFrame(first: min(timing.p2Max, .milliseconds(150)))
      case .kwp1281:
        if await time.now() - lastActivity < timing.kwp1281IdleLimit {
          self.session = session
          defer { self.session = nil }
          try await sendBlock(.init(title: KWP1281Block.endOutput))
        }
      case .iso9141:
        break
      }
    } catch {
      await drain()
    }
    lastActivity = await time.now()
  }

  // MARK: Initialisation

  /// ISO 14230-2 fast init: the line low for 25 ms, high for 25 ms, then StartCommunication.
  private func fastInit(_ address: UInt8) async throws -> Session? {
    try await stream.setBaudRate(timing.baudRate)
    try await pause(until: lastActivity.advanced(by: timing.w5))
    await drain()
    let start = await time.now()
    try await stream.setBreak(true)
    do {
      try await pause(until: start.advanced(by: timing.fastInitLow))
    } catch {
      try? await stream.setBreak(false)
      throw error
    }
    try await stream.setBreak(false)
    try await pause(until: start.advanced(by: timing.fastInitLow + timing.fastInitHigh))
    // The low phase comes back from the cable as a zero byte.
    await drain()
    let request = try KWP2000Frame.encode([0x81], target: address, source: configuration.testerAddress)
    try await send(request, gap: timing.p4, afterBreak: true)
    do {
      // The answer to StartCommunication is due within the normal P2 of 50 ms.
      guard let frame = try await readFrame(first: min(timing.p2Max, .milliseconds(200))), frame.data.first == 0xC1
      else { return nil }
      if let source = frame.source, source != address { return nil }
      let keys = frame.data.count >= 3 ? KLineKeyBytes(frame.data[1], frame.data[2]) : nil
      // ISO 9141 modules have no fast init, so any key bytes here describe a KWP2000 header.
      return Session(
        address: address, kind: .kwp2000, keyBytes: keys, header: keys.map { .init(keyByte: $0.first) } ?? .standard)
    } catch is KLineError {
      await drain()
      return nil
    }
  }

  /// The address at 5 baud, then the synchronisation byte 0x55 and two key bytes from the module.
  /// The tester answers with the inverted second key byte.
  private func fiveBaudInit(_ address: UInt8) async throws -> Session? {
    for baudRate in configuration.fiveBaudRates {
      try Task.checkCancellation()
      try await stream.setBaudRate(baudRate)
      try await pause(until: lastActivity.advanced(by: timing.w5))
      try await sendAddress(address)
      // The cable turned the slow bits into meaningless bytes.
      await drain()
      let sync = try await byte(within: timing.w1Max + timing.adapterLatency)
      lastActivity = await time.now()
      // Silence means no module at this address, whatever the speed.
      guard let sync else { break }
      guard sync == 0x55 else {
        // Something answered at another speed. Let it finish before the next attempt.
        while try await byte(within: timing.w1Max) != nil { try Task.checkCancellation() }
        lastActivity = await time.now()
        continue
      }
      guard let first = try await byte(within: timing.w2Max + timing.adapterLatency),
        let second = try await byte(within: timing.w2Max + timing.adapterLatency)
      else { break }
      let keys = KLineKeyBytes(first, second)
      guard let kind = keys.kind else { throw KLineError.unknownKeyBytes(first, second) }
      try await pause(for: timing.w4)
      try await send([~second], gap: .zero)
      if kind != .kwp1281 {
        // ISO 9141-2 and KWP2000 modules close the handshake with the inverted address.
        _ = try await byte(within: timing.w4 * 2 + timing.adapterLatency)
      }
      lastActivity = await time.now()
      return Session(address: address, kind: kind, keyBytes: keys, header: .init(keyByte: first))
    }
    // Leave the port at the standard speed for the next fast init.
    try await stream.setBaudRate(timing.baudRate)
    return nil
  }

  /// Bit-bangs one byte at 5 baud with the break state: start bit, data bits from the lowest,
  /// parity when the format has one, stop bit.
  private func sendAddress(_ address: UInt8) async throws {
    // Line levels, true for high.
    var levels = [false]
    let dataBits = configuration.addressFormat == .sevenOdd ? 7 : 8
    var ones = 0
    for bit in 0..<dataBits {
      let high = address >> UInt8(bit) & 1 == 1
      levels.append(high)
      if high { ones += 1 }
    }
    if configuration.addressFormat == .sevenOdd { levels.append(ones.isMultiple(of: 2)) }
    levels.append(true)
    let start = await time.now()
    var current = true
    do {
      for (index, level) in levels.enumerated() {
        if level != current {
          try await stream.setBreak(!level)
          current = level
        }
        try await pause(until: start.advanced(by: timing.fiveBaudBit * (index + 1)))
      }
    } catch {
      try? await stream.setBreak(false)
      throw error
    }
  }

  // MARK: KWP2000 and ISO 9141 messages

  private func exchange(
    _ request: [UInt8], service: UInt8, session: Session, timeout: Duration
  ) async throws -> [UInt8] {
    let frame: [UInt8]
    if session.kind == .iso9141 {
      let body = [0x68, 0x6A, configuration.testerAddress] + request
      frame = body + [KWP2000Frame.checksum(body)]
    } else {
      frame = try KWP2000Frame.encode(
        request, target: session.address, source: configuration.testerAddress, header: session.header)
    }
    try await pause(until: lastActivity.advanced(by: timing.p3Min))
    await drain()
    try await send(frame, gap: timing.p4)
    var deadline = await time.now().advanced(by: timeout)
    var wait = timing.p2Max
    var pending = 0
    while true {
      try Task.checkCancellation()
      let remaining = await time.now().duration(to: deadline)
      let answer: [UInt8]
      if remaining <= .zero {
        throw pending > 0 ? UDSError.responsePending : UDSError.noResponse
      } else if session.kind == .iso9141 {
        guard let data = try await readLegacyFrame(first: min(wait, remaining)) else {
          throw pending > 0 ? UDSError.responsePending : UDSError.noResponse
        }
        answer = data
      } else {
        guard let frame = try await readFrame(first: min(wait, remaining)) else {
          throw pending > 0 ? UDSError.responsePending : UDSError.noResponse
        }
        if let source = frame.source, source != session.address { continue }
        answer = frame.data
      }
      if answer.count >= 3, answer[0] == 0x7F, answer[1] == service, answer[2] == 0x78 {
        // The module needs more time. Each such answer restarts the longer wait.
        pending += 1
        guard pending <= Self.pendingLimit else { throw UDSError.responsePending }
        wait = timing.p2Pending
        deadline = await max(deadline, time.now().advanced(by: timing.p2Pending))
        continue
      }
      if answer.first == service &+ 0x40 || (answer.count >= 3 && answer[0] == 0x7F && answer[1] == service) {
        return answer
      }
    }
  }

  /// One ISO 14230 message, or nil when none started within `first`.
  private func readFrame(first: Duration) async throws -> KWP2000Frame? {
    guard let format = try await byte(within: first + timing.adapterLatency) else { return nil }
    var raw = [format]
    while raw.count < KWP2000Frame.length(of: raw) ?? Int.max {
      guard let next = try await byte(within: timing.p1Max + timing.adapterLatency) else {
        throw KLineError.incompleteFrame
      }
      raw.append(next)
    }
    lastActivity = await time.now()
    return try KWP2000Frame.decode(raw)
  }

  /// One ISO 9141-2 message, which has no length field and ends with a pause. Returns the data
  /// after the three header bytes.
  private func readLegacyFrame(first: Duration) async throws -> [UInt8]? {
    guard let head = try await byte(within: first + timing.adapterLatency) else { return nil }
    var raw = [head]
    while raw.count < 260, let next = try await byte(within: timing.p1Max + timing.adapterLatency) { raw.append(next) }
    lastActivity = await time.now()
    guard raw.count >= 5, let last = raw.last else { throw KLineError.incompleteFrame }
    guard KWP2000Frame.checksum(raw.dropLast()) == last else { throw KLineError.checksum }
    return Array(raw[3..<(raw.count - 1)])
  }

  // MARK: KWP1281 blocks

  /// After the handshake the module sends its identification as text blocks, each acknowledged
  /// by the tester, and ends with an acknowledge block of its own.
  private func collectIdentification() async throws {
    do {
      var texts: [String] = []
      for _ in 0..<Self.blockLimit {
        try Task.checkCancellation()
        let block = try await receiveBlock()
        guard block.title != KWP1281Block.acknowledge else {
          session?.identification = texts
          return
        }
        if block.title == KWP1281Block.asciiAnswer {
          let text = KWP1281Decoder.text(block.data)
          if !text.isEmpty { texts.append(text) }
        }
        try await sendBlock(.init(title: KWP1281Block.acknowledge))
      }
      throw KLineError.protocolViolation
    } catch {
      session = nil
      await drain()
      throw error
    }
  }

  /// Sends a block and collects the answer. Text and fault answers span several blocks, each of
  /// which the tester acknowledges until the module acknowledges in turn.
  private func blockExchange(_ block: KWP1281Block) async throws -> [KWP1281Block] {
    try await sendBlock(block)
    var answers: [KWP1281Block] = []
    for _ in 0..<Self.blockLimit {
      try Task.checkCancellation()
      let answer = try await receiveBlock()
      if answer.title == KWP1281Block.acknowledge { return answers }
      if answer.title == KWP1281Block.noAcknowledge { throw KLineError.refused }
      answers.append(answer)
      // Any other answer is a single block, after which the tester has the turn again.
      guard [KWP1281Block.asciiAnswer, KWP1281Block.faultAnswer].contains(answer.title) else { return answers }
      try await sendBlock(.init(title: KWP1281Block.acknowledge))
    }
    throw KLineError.protocolViolation
  }

  /// Every byte but the last is answered by the module with its complement before the next goes out.
  private func sendBlock(_ block: KWP1281Block) async throws {
    guard var session else { throw UDSError.noResponse }
    try await pause(until: lastActivity.advanced(by: timing.kwp1281BlockDelay))
    session.counter &+= 1
    self.session = session
    let bytes = block.encoded(counter: session.counter)
    for (index, byte) in bytes.enumerated() {
      try Task.checkCancellation()
      try await send([byte], gap: .zero)
      guard index < bytes.count - 1 else { break }
      guard let complement = try await self.byte(within: timing.kwp1281ByteTimeout + timing.adapterLatency) else {
        throw index == 0 ? UDSError.noResponse : KLineError.incompleteFrame
      }
      guard complement == ~byte else { throw KLineError.protocolViolation }
    }
    lastActivity = await time.now()
  }

  private func receiveBlock() async throws -> KWP1281Block {
    guard let length = try await byte(within: timing.kwp1281BlockTimeout + timing.adapterLatency) else {
      throw UDSError.noResponse
    }
    guard length >= 3 else { throw KLineError.protocolViolation }
    try await acknowledge(length)
    var body: [UInt8] = []
    for _ in 0..<(Int(length) - 1) {
      try Task.checkCancellation()
      guard let next = try await byte(within: timing.kwp1281ByteTimeout + timing.adapterLatency) else {
        throw KLineError.incompleteFrame
      }
      body.append(next)
      try await acknowledge(next)
    }
    guard let end = try await byte(within: timing.kwp1281ByteTimeout + timing.adapterLatency) else {
      throw KLineError.incompleteFrame
    }
    guard end == KWP1281Block.end else { throw KLineError.protocolViolation }
    session?.counter = body[0]
    lastActivity = await time.now()
    return KWP1281Block(title: body[1], data: Array(body.dropFirst(2)))
  }

  private func acknowledge(_ byte: UInt8) async throws {
    try await pause(for: timing.kwp1281ByteDelay)
    try await send([~byte], gap: .zero)
  }

  // MARK: Bytes

  /// Writes byte by byte and takes each echo off the line. `afterBreak` tolerates the zero byte a
  /// wake-up pulse can leave in front of the first echo.
  private func send(_ bytes: [UInt8], gap: Duration, afterBreak: Bool = false) async throws {
    for (index, byte) in bytes.enumerated() {
      try Task.checkCancellation()
      if index > 0, gap > .zero { try await pause(for: gap) }
      try await stream.write([byte])
      guard configuration.expectsEcho else { continue }
      let wait = Duration.milliseconds(60) + timing.adapterLatency
      guard var echo = try await self.byte(within: wait) else { throw KLineError.noEcho }
      if afterBreak, index == 0, echo == 0x00, echo != byte {
        guard let next = try await self.byte(within: wait) else { throw KLineError.noEcho }
        echo = next
      }
      guard echo == byte else { throw KLineError.busCollision }
    }
    lastActivity = await time.now()
  }

  private func byte(within timeout: Duration) async throws -> UInt8? {
    if buffer.isEmpty { buffer = Array(try await stream.read(timeout: timeout).prefix(Self.bufferLimit)) }
    return buffer.isEmpty ? nil : buffer.removeFirst()
  }

  /// Discards whatever is waiting, so the next echo comparison starts on a clean line.
  private func drain() async {
    buffer.removeAll()
    for _ in 0..<64 {
      guard let bytes = try? await stream.read(timeout: .zero), !bytes.isEmpty else { return }
    }
  }

  private func pause(for duration: Duration) async throws {
    try await pause(until: time.now().advanced(by: duration))
  }

  private func pause(until instant: ContinuousClock.Instant) async throws {
    guard await instant > time.now() else { return }
    try await time.sleep(instant)
  }
}

// MARK: - KWP1281 session

/// KWP1281 functions of one module. The policy judges each call by the KWP2000 request with the
/// same effect, so reading needs no grant and clearing needs the clear tier.
///
/// A KWP1281 module expects the tester to keep exchanging blocks. This session sends none in the
/// background, so calls that follow each other closely share one initialisation and a call after
/// a pause starts with a new one, which takes about three seconds.
public struct KWP1281Session: Sendable {
  public let link: KLineLink
  public let address: UInt8
  public init(link: KLineLink, address: UInt8) {
    self.link = link
    self.address = address
  }

  /// The text blocks the module sent after initialisation: part number, component and more.
  public func identification() async throws -> [String] {
    try await link.kwp1281Identification(address)
  }

  public func readFaults() async throws -> [KLineFault] {
    let blocks = try await link.kwp1281(
      .init(title: KWP1281Block.readFaults), to: address, authorizedAs: [0x18, 0x02, 0xFF, 0x00])
    guard blocks.contains(where: { $0.title == KWP1281Block.faultAnswer }) else { throw KLineError.protocolViolation }
    return KWP1281Decoder.faults(blocks)
  }

  /// Erases the fault memory. Returns the faults the module still reports afterwards.
  @discardableResult
  public func clearFaults() async throws -> [KLineFault] {
    KWP1281Decoder.faults(
      try await link.kwp1281(.init(title: KWP1281Block.clearFaults), to: address, authorizedAs: [0x14, 0xFF, 0x00]))
  }

  /// One measuring group. Empty when the module answered in a form other than three-byte entries.
  public func readGroup(_ group: UInt8) async throws -> [KWP1281Measurement] {
    let blocks = try await readGroupBlocks(group)
    return blocks.first { $0.title == KWP1281Block.groupAnswer }.map { KWP1281Decoder.measurements($0.data) } ?? []
  }

  /// The module's unprocessed answer to a group request.
  public func readGroupBlocks(_ group: UInt8) async throws -> [KWP1281Block] {
    try await link.kwp1281(.init(title: KWP1281Block.readGroup, data: [group]), to: address, authorizedAs: [0x21, group])
  }

  public func end() async throws { try await link.kwp1281End(address) }
}

// MARK: - Scan

/// A module address of the VW group as workshop literature lists it. Which of them a car has, and
/// which answer on the K-line instead of CAN, depends on the model and year.
public struct VWKLineModule: Sendable, Equatable, Identifiable {
  public var id: UInt8 { address }
  public let address: UInt8
  /// English name, which is also the key of the German one.
  public let key: String
  public var name: String { L10n.text(key, table: "KLine") }
  public var moduleAddress: ModuleAddress { .kline(address) }

  public static let standard: [VWKLineModule] = [
    .init(address: 0x01, key: "Engine electronics"),
    .init(address: 0x02, key: "Transmission electronics"),
    .init(address: 0x03, key: "Brake electronics"),
    .init(address: 0x05, key: "Access and start authorisation"),
    .init(address: 0x06, key: "Seat adjustment, passenger side"),
    .init(address: 0x07, key: "Display and control unit"),
    .init(address: 0x08, key: "Climate control"),
    .init(address: 0x09, key: "Central electrics"),
    .init(address: 0x11, key: "Engine electronics II"),
    .init(address: 0x13, key: "Distance control"),
    .init(address: 0x14, key: "Suspension electronics"),
    .init(address: 0x15, key: "Airbag"),
    .init(address: 0x16, key: "Steering wheel electronics"),
    .init(address: 0x17, key: "Instrument cluster"),
    .init(address: 0x18, key: "Auxiliary heating"),
    .init(address: 0x19, key: "Data bus gateway"),
    .init(address: 0x22, key: "All-wheel drive electronics"),
    .init(address: 0x25, key: "Immobiliser"),
    .init(address: 0x26, key: "Convertible top electronics"),
    .init(address: 0x28, key: "Climate control, rear"),
    .init(address: 0x34, key: "Level control"),
    .init(address: 0x35, key: "Central locking"),
    .init(address: 0x36, key: "Seat adjustment, driver side"),
    .init(address: 0x37, key: "Navigation"),
    .init(address: 0x38, key: "Roof electronics"),
    .init(address: 0x44, key: "Power steering"),
    .init(address: 0x45, key: "Interior monitoring"),
    .init(address: 0x46, key: "Convenience system central module"),
    .init(address: 0x47, key: "Sound system"),
    .init(address: 0x55, key: "Headlight range control"),
    .init(address: 0x56, key: "Radio"),
    .init(address: 0x57, key: "TV tuner"),
    .init(address: 0x65, key: "Tyre pressure monitoring"),
    .init(address: 0x69, key: "Trailer function"),
    .init(address: 0x76, key: "Parking aid"),
    .init(address: 0x77, key: "Telephone"),
  ]
}

/// What a K-line module reported, in the scan model and in its own terms.
public struct KLineModuleReading: Sendable, Equatable {
  public let kind: KLineProtocol
  /// The module beside the CAN ones. `requestID` is the K-line address, and the identification
  /// records are numbered by the ReadEcuIdentification option (KWP2000) or from 1 in the order
  /// the text blocks arrived (KWP1281).
  public let module: ScannedModule
  public let identification: [String]
  public let faults: [KLineFault]
}

public enum KLineScanner {
  /// Reads identification and fault memory of one module with read requests only. Nil when no
  /// module answered the initialisation at this address.
  ///
  /// Some VW KWP2000 modules answer reads only inside a diagnostic session (10 89). Starting one
  /// is not a read, so those modules appear with a refused fault memory.
  public static func read(_ address: UInt8, link: KLineLink) async throws -> KLineModuleReading? {
    let kind: KLineProtocol
    do {
      kind = try await link.connect(to: address)
    } catch UDSError.noResponse {
      return nil
    }
    var module = ScannedModule(requestID: UInt16(address), responseID: ModuleAddress.kline(address).label)
    var texts: [String] = []
    var faults: [KLineFault] = []
    switch kind {
    case .kwp1281:
      let session = KWP1281Session(link: link, address: address)
      texts = try await session.identification()
      module.identification = texts.enumerated().map {
        .init(did: UInt16($0.offset + 1), bytes: Array($0.element.utf8))
      }
      do {
        faults = try await session.readFaults()
        module.faultMemory = .read
      } catch KLineError.refused {
        module.faultMemory = .unsupported
      } catch let error as UDSError where error == .noResponse {
        module.faultMemory = .noResponse
      } catch is KLineError {
        module.faultMemory = .noResponse
      }
    case .kwp2000, .iso9141:
      let target = ModuleAddress.kline(address)
      for option: UInt8 in [0x9B, 0x91] {
        try Task.checkCancellation()
        guard let answer = try? await link.transact([0x1A, option], to: target, timeout: .seconds(2)),
          answer.count > 2, answer[0] == 0x5A, answer[1] == option
        else { continue }
        let bytes = Array(answer.dropFirst(2))
        module.identification.append(.init(did: UInt16(option), bytes: bytes))
        texts += KWP2000Decoder.texts(bytes)
      }
      try Task.checkCancellation()
      do {
        let answer = try await link.transact([0x18, 0x02, 0xFF, 0x00], to: target, timeout: .seconds(4))
        if answer.first == 0x58 {
          faults = KWP2000Decoder.faults(answer)
          module.faultMemory = .read
        } else if answer.count >= 3 {
          module.faultMemory = [0x11, 0x12].contains(answer[2]) ? .unsupported : .refused
          module.negativeResponseCode = answer[2]
        }
      } catch let error as UDSError where error == .noResponse || error == .responsePending {
        module.faultMemory = .noResponse
      } catch is KLineError {
        module.faultMemory = .noResponse
      }
    }
    module.codes = faults.map(\.moduleCode)
    return KLineModuleReading(kind: kind, module: module, identification: texts, faults: faults)
  }

  /// Tries every address in turn and returns the modules that answered. A 5-baud initialisation
  /// takes over two seconds per address, so a full sweep runs for a few minutes.
  public static func sweep(
    link: KLineLink, modules: [VWKLineModule] = VWKLineModule.standard,
    progress: (@Sendable (_ probed: Int, _ total: Int) async -> Void)? = nil
  ) async throws -> [KLineModuleReading] {
    var found: [KLineModuleReading] = []
    for (index, entry) in modules.enumerated() {
      try Task.checkCancellation()
      if let reading = try await read(entry.address, link: link) { found.append(reading) }
      await progress?(index + 1, modules.count)
    }
    try await link.disconnect()
    return found
  }
}
