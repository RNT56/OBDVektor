import Darwin
import Foundation

/// An unframed byte connection to an interface: a serial port or a TCP socket.
public protocol ByteStream: Sendable {
  func open() async throws
  func write(_ bytes: [UInt8]) async throws
  /// Bytes that arrived within `timeout`. Empty when nothing arrived.
  func read(timeout: Duration) async throws -> [UInt8]
  func close() async
}

public actor POSIXByteStream: ByteStream {
  public enum Endpoint: Sendable { case serial(path: String, baudRate: Int), tcp(host: String, port: UInt16) }
  private let endpoint: Endpoint
  private var descriptor: Int32 = -1
  private let clock = ContinuousClock()

  public init(endpoint: Endpoint) { self.endpoint = endpoint }
  deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

  public func open() async throws {
    close()
    switch endpoint {
    case .serial(let path, let baudRate):
      guard path.hasPrefix("/dev/cu."), !path.contains("/../"), !path.contains("\0") else {
        throw TransportError.invalidEndpoint("Select a macOS serial callout device.")
      }
      guard (9600...4_000_000).contains(baudRate) else { throw TransportError.unsupportedBaudRate(baudRate) }
      descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { throw failure("Unable to open the adapter") }
      var terminal = termios()
      guard ioctl(descriptor, TIOCEXCL) == 0, tcgetattr(descriptor, &terminal) == 0 else {
        throw failure("Unable to read serial settings")
      }
      cfmakeraw(&terminal)
      cfsetspeed(&terminal, speed_t(baudRate))
      terminal.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
      terminal.c_cflag &= ~tcflag_t(CSTOPB | PARENB | CCTS_OFLOW | CRTS_IFLOW)
      guard tcsetattr(descriptor, TCSANOW, &terminal) == 0 else { throw failure("Unable to configure the serial adapter") }
      tcflush(descriptor, TCIOFLUSH)
    case .tcp(let host, let port):
      guard port > 0 else { throw TransportError.invalidEndpoint("Enter an adapter port between 1 and 65535.") }
      var hints = addrinfo()
      hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
      hints.ai_socktype = SOCK_STREAM
      hints.ai_protocol = IPPROTO_TCP
      var addresses: UnsafeMutablePointer<addrinfo>?
      guard getaddrinfo(host.trimmingCharacters(in: .whitespacesAndNewlines), String(port), &hints, &addresses) == 0,
        let address = addresses
      else { throw TransportError.invalidEndpoint("Enter the adapter's IPv4 or IPv6 address.") }
      defer { freeaddrinfo(addresses) }
      descriptor = socket(address.pointee.ai_family, SOCK_STREAM, IPPROTO_TCP)
      guard descriptor >= 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0, fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
        throw failure("Unable to create the adapter connection")
      }
      var enabled: Int32 = 1
      setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
      setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
      if Darwin.connect(descriptor, address.pointee.ai_addr, address.pointee.ai_addrlen) != 0 {
        guard errno == EINPROGRESS else { throw failure("Unable to connect to the adapter") }
        let deadline = clock.now.advanced(by: .seconds(8))
        while true {
          try Task.checkCancellation()
          guard descriptor >= 0 else { throw TransportError.disconnected }
          guard clock.now < deadline else {
            close()
            throw TransportError.timedOut
          }
          var event = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
          if poll(&event, 1, 0) > 0 {
            var code: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &code, &length)
            guard code == 0 else {
              close()
              throw TransportError.system("Adapter connection failed", code)
            }
            break
          }
          try await Task.sleep(for: .milliseconds(8))
        }
      }
    }
  }

  public func write(_ bytes: [UInt8]) async throws {
    var written = 0
    let deadline = clock.now.advanced(by: .seconds(3))
    while written < bytes.count {
      try Task.checkCancellation()
      guard descriptor >= 0 else { throw TransportError.notConnected }
      guard clock.now < deadline else { throw TransportError.timedOut }
      let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!.advanced(by: written), bytes.count - written) }
      if count > 0 { written += count } else if count == -1, errno != EAGAIN, errno != EWOULDBLOCK, errno != EINTR {
        throw failure("Write failed")
      } else { try await Task.sleep(for: .milliseconds(2)) }
    }
  }

  public func read(timeout: Duration) async throws -> [UInt8] {
    let deadline = clock.now.advanced(by: timeout)
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      try Task.checkCancellation()
      guard descriptor >= 0 else { throw TransportError.notConnected }
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 { return Array(buffer.prefix(count)) }
      if count == 0, case .tcp = endpoint { throw TransportError.disconnected }
      if count < 0, errno != EAGAIN, errno != EWOULDBLOCK, errno != EINTR { throw failure("Read failed") }
      guard clock.now < deadline else { return [] }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  public func close() {
    if descriptor >= 0 { Darwin.close(descriptor) }
    descriptor = -1
  }

  private func failure(_ message: String) -> TransportError {
    let code = errno
    close()
    return .system(message, code)
  }
}

extension POSIXByteStream: SerialLineControl {
  /// Holds the transmit line low while `on`, which is how a K-line wake-up pattern is bit-banged.
  public func setBreak(_ on: Bool) throws {
    guard descriptor >= 0 else { throw TransportError.notConnected }
    // TIOCSBRK and TIOCCBRK, which Swift does not import.
    guard ioctl(descriptor, on ? 0x2000_747B : 0x2000_747A) == 0 else {
      throw TransportError.system("Unable to configure the serial adapter", errno)
    }
  }

  /// Sets any speed the driver supports. 10400 baud is not a termios rate, so this uses IOSSIOSPEED.
  public func setBaudRate(_ baudRate: Int) throws {
    guard descriptor >= 0, case .serial = endpoint else { throw TransportError.notConnected }
    guard (300...4_000_000).contains(baudRate) else { throw TransportError.unsupportedBaudRate(baudRate) }
    var speed = speed_t(baudRate)
    guard ioctl(descriptor, 0x8008_5402, &speed) == 0 else {
      throw TransportError.system("Unable to configure the serial adapter", errno)
    }
  }
}

public struct CANFrame: Sendable, Equatable {
  /// An 11-bit identifier, or a 29-bit one when `isExtended` is set.
  public let id: UInt32
  /// Up to 8 bytes, or up to 64 in a CAN FD frame.
  public let data: [UInt8]
  public let isExtended: Bool
  public let isFD: Bool
  public init(id: UInt32, data: [UInt8], extended: Bool = false, fd: Bool = false) {
    self.id = id
    self.data = data
    self.isExtended = extended
    self.isFD = fd
  }
  public init(id: UInt16, data: [UInt8]) { self.init(id: UInt32(id), data: data) }

  /// Payload sizes a CAN FD frame can carry.
  public static let fdLengths = [0, 1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 20, 24, 32, 48, 64]
  /// The smallest CAN FD payload size that holds `count` bytes.
  public static func fdLength(for count: Int) -> Int? { fdLengths.first { $0 >= count } }
  /// True when the identifier and payload fit the frame format.
  public var isValid: Bool {
    id <= (isExtended ? 0x1FFF_FFFF : 0x7FF) && (isFD ? Self.fdLengths.contains(data.count) : data.count <= 8)
  }
}

/// A CAN bus. Interfaces that only carry classic frames reject CAN FD frames on `send`.
public protocol CANBus: Sendable {
  func open() async throws
  func send(_ frame: CANFrame) async throws
  /// The next received frame, or nil when none arrived within `timeout`.
  func receive(timeout: Duration) async throws -> CANFrame?
  func close() async
}

public enum CANBitrate: Int, Sendable, CaseIterable {
  case kbit250 = 250, kbit500 = 500
  public var bitsPerSecond: Int { rawValue * 1000 }
  var slcanCode: Character { self == .kbit500 ? "6" : "5" }
  /// The ELM327 protocol number for 11-bit CAN at this speed.
  var elmProtocol: String { self == .kbit500 ? "6" : "8" }
}

/// The Lawicel serial protocol used by CANable, CANtact and similar USB interfaces.
public actor SLCANBus: CANBus {
  private let stream: any ByteStream
  private let bitrate: CANBitrate
  private let fdDataBitrate: CANFDDataBitrate?
  private var pending: [UInt8] = []
  private var frames: [CANFrame] = []

  /// `fdDataBitrate` switches a CAN FD capable interface (CANable 2 firmware) to FD frames.
  public init(stream: any ByteStream, bitrate: CANBitrate = .kbit500, fdDataBitrate: CANFDDataBitrate? = nil) {
    self.stream = stream
    self.bitrate = bitrate
    self.fdDataBitrate = fdDataBitrate
  }

  public func open() async throws {
    try await stream.open()
    pending = []
    frames = []
    // Closing first makes the speed command valid whatever state the interface was left in.
    try await stream.write(Array("C\r".utf8))
    _ = try await stream.read(timeout: .milliseconds(150))
    var setup = ["S\(bitrate.slcanCode)\r"]
    if let fdDataBitrate { setup.append("Y\(fdDataBitrate.slcanCode)\r") }
    for command in setup + ["O\r"] {
      try await stream.write(Array(command.utf8))
      let reply = try await stream.read(timeout: .milliseconds(300))
      guard !reply.contains(0x07) else {
        await stream.close()
        throw TransportError.unavailable("The CAN interface rejected its setup. Check that it runs SLCAN firmware.")
      }
      try ingest(reply)
    }
  }

  public func send(_ frame: CANFrame) async throws {
    guard frame.isValid, !frame.isFD || fdDataBitrate != nil else { throw TransportError.prohibitedCommand }
    try await stream.write(Array((Self.encode(frame) + "\r").utf8))
  }

  public func receive(timeout: Duration) async throws -> CANFrame? {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while frames.isEmpty {
      // One read always happens, so a zero timeout still drains what the interface buffered.
      let remaining = clock.now.duration(to: deadline)
      try ingest(try await stream.read(timeout: max(.zero, min(remaining, .milliseconds(20)))))
      if frames.isEmpty, remaining <= .zero { return nil }
    }
    return frames.removeFirst()
  }

  public func close() async {
    try? await stream.write(Array("C\r".utf8))
    await stream.close()
  }

  private func ingest(_ bytes: [UInt8]) throws {
    pending.append(contentsOf: bytes)
    guard pending.count <= 65_536 else { throw TransportError.responseTooLarge }
    while let end = pending.firstIndex(where: { $0 == 0x0D || $0 == 0x07 }) {
      let line = String(decoding: pending[..<end], as: UTF8.self)
      pending.removeSubrange(...end)
      // Data frames only. Acknowledgements and remote frames are skipped.
      if let frame = Self.decode(line) { frames.append(frame) }
    }
  }

  /// Lawicel text for a frame: `t`/`T` classic, `d`/`D` CAN FD, `b`/`B` CAN FD with bit-rate switch.
  /// Lower case carries an 11-bit identifier, upper case a 29-bit one.
  static func encode(_ frame: CANFrame) -> String {
    let kind: Character = frame.isFD ? (frame.isExtended ? "B" : "b") : (frame.isExtended ? "T" : "t")
    let id = frame.isExtended ? String(format: "%08X", frame.id) : String(format: "%03X", frame.id)
    let code = frame.isFD ? CANFrame.fdLengths.firstIndex(of: frame.data.count) ?? 0 : frame.data.count
    return String(kind) + id + String(code, radix: 16, uppercase: true) + frame.data.map { String(format: "%02X", $0) }.joined()
  }

  static func decode(_ line: String) -> CANFrame? {
    guard let kind = line.first, "tTdDbB".contains(kind) else { return nil }
    let extended = kind.isUppercase
    let fd = kind != "t" && kind != "T"
    let idDigits = extended ? 8 : 3
    let body = line.dropFirst()
    guard body.count > idDigits, let id = UInt32(body.prefix(idDigits), radix: 16), id <= (extended ? 0x1FFF_FFFF : 0x7FF),
      let code = Int(String(body.dropFirst(idDigits).prefix(1)), radix: 16), fd || code <= 8
    else { return nil }
    let length = fd ? CANFrame.fdLengths[code] : code
    let payload = body.dropFirst(idDigits + 1)
    // Interfaces may append a timestamp after the payload.
    guard payload.count >= length * 2, let data = HexBytes(text: String(payload.prefix(length * 2))) else { return nil }
    return .init(id: id, data: data.bytes, extended: extended, fd: fd)
  }
}

/// The data-phase speed of a CAN FD bus.
public enum CANFDDataBitrate: Int, Sendable, CaseIterable {
  case mbit2 = 2000, mbit5 = 5000
  public var bitsPerSecond: Int { rawValue * 1000 }
  var slcanCode: Character { self == .mbit5 ? "5" : "2" }
}

/// Presents a CAN bus as an ELM327-compatible adapter, so every existing diagnostic path runs
/// over a real CAN interface. It adds what an ELM327 lacks: requests longer than one frame,
/// and waiting for the final answer after a module asks for more time.
public actor CANELMBridge: ELMTransport {
  private let bus: any CANBus
  private let bitrate: CANBitrate
  private let authorization: AccessAuthorization?
  private var header: UInt16 = 0x7DF
  /// The low 24 bits of a 29-bit header, as `ATSH` sets them. Nil is the functional request.
  private var header29: UInt32?
  /// Whether the vehicle answers OBD requests on 29-bit identifiers. Nil until a request was answered.
  private var extendedOBD: Bool?
  private var extra: [ModuleTransport: any DiagnosticLink] = [:]
  private var wideFilter = false
  private var window: Duration = .milliseconds(200)
  private var opened = false
  private var busy = false

  /// True when the bus was opened for CAN FD, so module links may use FD frames.
  public nonisolated let usesFD: Bool

  public init(bus: any CANBus, bitrate: CANBitrate = .kbit500, fd: Bool = false, authorization: AccessAuthorization? = nil) {
    self.bus = bus
    self.usesFD = fd
    self.bitrate = bitrate
    self.authorization = authorization
  }

  public func open() async throws {
    try await bus.open()
    opened = true
    reset()
  }
  public func close() async {
    opened = false
    await bus.close()
  }
  /// The bus behind the bridge, for links that speak to it directly while the session is held.
  public nonisolated var underlyingBus: any CANBus { bus }
  nonisolated var linkAuthorization: AccessAuthorization? { authorization }
  /// Links for transports that share this bus, such as VW TP 2.0.
  public var additionalLinks: [ModuleTransport: any DiagnosticLink] { extra }
  public func attach(_ link: any DiagnosticLink, for transport: ModuleTransport) { extra[transport] = link }

  private var usesExtended: Bool { extendedOBD == true }
  private var transmitID: UInt32 { usesExtended ? 0x1800_0000 | (header29 ?? 0xDB33F1) : UInt32(header) }
  private var physical: Bool { usesExtended ? header29 != nil : header != 0x7DF }
  private func reset() {
    header = 0x7DF
    header29 = nil
    wideFilter = false
    window = .milliseconds(200)
  }

  public func exchange(_ command: String, timeout: Duration) async throws -> String {
    try await AdapterCommandPolicy.authorize(command, with: authorization)
    guard opened else { throw TransportError.notConnected }
    guard !busy else { throw TransportError.busy }
    busy = true
    defer { busy = false }
    let compact = command.uppercased().replacingOccurrences(of: " ", with: "")
    if compact.hasPrefix("AT") { return adapterCommand(compact) }
    guard let request = HexBytes(text: compact)?.bytes, !request.isEmpty, request.count <= 4095 else { return "?" }
    do {
      let deadline = ContinuousClock.now.advanced(by: timeout)
      var answer = try await transact(request, deadline: deadline)
      // The first functional request finds out whether the vehicle uses 11-bit or 29-bit identifiers.
      if extendedOBD == nil, !physical {
        if answer != "NO DATA" {
          extendedOBD = false
        } else {
          extendedOBD = true
          answer = try await transact(request, deadline: deadline)
          if answer == "NO DATA" { extendedOBD = nil }
        }
      }
      return answer
    } catch {
      // A half-finished exchange must not leak frames into the next request.
      opened = false
      await bus.close()
      throw error
    }
  }

  private func adapterCommand(_ command: String) -> String {
    switch command {
    case "ATZ":
      reset()
      return "OBDVektor CAN bridge"
    case "ATI": return "OBDVektor CAN bridge"
    case "ATDP": return "ISO 15765-4 (CAN \(usesExtended ? 29 : 11)/\(bitrate.rawValue))"
    case "ATDPN": return usesExtended ? (bitrate == .kbit500 ? "7" : "9") : bitrate.elmProtocol
    case "ATSHDB33F1": header29 = nil
    case "ATRV": return "?"
    case "ATCF700", "ATCM700": wideFilter = true
    case "ATAR": wideFilter = false
    default:
      if command.hasPrefix("ATSH"), command.count == 7, let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
      if command.hasPrefix("ATSH"), command.count == 10, let value = UInt32(command.dropFirst(4), radix: 16) { header29 = value }
      if command.hasPrefix("ATST"), let value = UInt8(command.dropFirst(4), radix: 16) {
        window = .milliseconds(max(Int(value), 1) * 4)
      }
    }
    return "OK"
  }

  private func accepts(_ frame: CANFrame) -> Bool {
    guard frame.isExtended == usesExtended, !frame.isFD else { return false }
    if usesExtended {
      // Answers to the tester, from every module or from the one addressed.
      guard frame.id & 0x1FFF_FF00 == 0x18DA_F100 else { return false }
      return !physical || frame.id & 0xFF == (transmitID >> 8) & 0xFF
    }
    let id = UInt16(frame.id)
    return wideFilter ? (0x700...0x7FF).contains(id) && id != header : (0x7E8...0x7EF).contains(id)
  }
  private func padded(_ bytes: [UInt8]) -> [UInt8] { bytes + Array(repeating: 0, count: max(0, 8 - bytes.count)) }

  private func transact(_ request: [UInt8], deadline: ContinuousClock.Instant) async throws -> String {
    let clock = ContinuousClock()
    // Frames left over from an earlier exchange are not answers to this one.
    while try await bus.receive(timeout: .zero) != nil {}
    var lines: [String] = []
    let extended = usesExtended
    let header = transmitID
    let physical = physical
    func record(_ frame: CANFrame) { lines.append(String(format: extended ? "%08X " : "%03X ", frame.id) + frame.data.map { String(format: "%02X", $0) }.joined(separator: " ")) }

    if request.count <= 7 {
      try await bus.send(CANFrame(id: header, data: padded([UInt8(request.count)] + request), extended: extended))
    } else {
      try await bus.send(CANFrame(id: header, data: [0x10 | UInt8(request.count >> 8), UInt8(request.count & 0xFF)] + request.prefix(6), extended: extended))
      var sent = 6
      var sequence: UInt8 = 1
      while sent < request.count {
        // The module's flow control sets how many frames may follow and how fast.
        let wait = clock.now.advanced(by: .seconds(1))
        var control: CANFrame?
        while control == nil, clock.now < wait {
          if let frame = try await bus.receive(timeout: .milliseconds(20)), accepts(frame), frame.data.first.map({ $0 >> 4 }) == 3 { control = frame }
        }
        guard let control, control.data.count >= 3, control.data[0] & 0x0F != 2 else { return "NO DATA" }
        if control.data[0] & 0x0F == 1 { continue }
        let block = Int(control.data[1])
        let separation = control.data[2] <= 0x7F ? Duration.milliseconds(Int(control.data[2])) : .milliseconds(1)
        var inBlock = 0
        while sent < request.count, block == 0 || inBlock < block {
          if separation > .zero { try await Task.sleep(for: separation) }
          try await bus.send(CANFrame(id: header, data: padded([0x20 | sequence] + request[sent..<min(sent + 7, request.count)]), extended: extended))
          sent += 7
          sequence = (sequence + 1) & 0x0F
          inBlock += 1
        }
      }
    }

    // A physical request has one answer. A functional one is answered by every listening module.
    var quiet = clock.now.advanced(by: window)
    var expected: [UInt32: Int] = [:]
    var received: [UInt32: Int] = [:]
    var complete = false
    while clock.now < quiet, clock.now < deadline, !(physical && complete) {
      guard let frame = try await bus.receive(timeout: .milliseconds(10)), accepts(frame), let pci = frame.data.first else { continue }
      switch pci >> 4 {
      case 0:
        record(frame)
        // After "response pending" the module may take up to five seconds for its final answer.
        if frame.data.count >= 4, frame.data[1] == 0x7F, frame.data[3] == 0x78 {
          quiet = clock.now.advanced(by: .seconds(5))
        } else {
          complete = true
          quiet = max(quiet, clock.now.advanced(by: physical ? .zero : window))
        }
      case 1:
        guard frame.data.count == 8 else { continue }
        record(frame)
        expected[frame.id] = Int(pci & 0x0F) << 8 | Int(frame.data[1])
        received[frame.id] = 6
        let target = physical ? header : extended ? 0x18DA_00F1 | (frame.id & 0xFF) << 8 : frame.id &- 8
        try await bus.send(CANFrame(id: target, data: [0x30, 0x00, 0x00, 0, 0, 0, 0, 0], extended: extended))
        quiet = clock.now.advanced(by: .seconds(1))
      case 2:
        guard let total = expected[frame.id] else { continue }
        record(frame)
        received[frame.id, default: 0] += 7
        if received[frame.id, default: 0] >= total {
          expected[frame.id] = nil
          complete = true
          quiet = expected.isEmpty ? clock.now.advanced(by: physical ? .zero : window) : quiet
        } else {
          quiet = clock.now.advanced(by: .seconds(1))
        }
      default: continue
      }
    }
    return lines.isEmpty ? "NO DATA" : lines.joined(separator: "\r")
  }
}
