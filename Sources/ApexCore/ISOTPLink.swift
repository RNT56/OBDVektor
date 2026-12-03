import Foundation

/// The CAN identifiers and address bytes that carry ISO-TP between the tester and one module.
struct ISOTPRoute: Equatable, Sendable {
  let transmitID: UInt32
  let receiveID: UInt32
  let extended: Bool
  /// Address bytes that lead every transmitted frame.
  let transmitPrefix: [UInt8]
  /// Address bytes that may lead a received frame. An answer must start with one of them.
  let receivePrefixes: [[UInt8]]

  static let testerAddress: UInt8 = 0xF1

  init?(_ address: ModuleAddress) {
    switch address.transport ?? .can11 {
    case .can11:
      guard address.request <= 0x7FF, address.response <= 0x7FF else { return nil }
      self.init(transmitID: UInt32(address.request), receiveID: UInt32(address.response), extended: false)
    case .can29:
      guard address.request <= 0xFF else { return nil }
      let ecu = UInt32(address.request)
      self.init(
        transmitID: 0x18DA_0000 | ecu << 8 | UInt32(Self.testerAddress),
        receiveID: 0x18DA_0000 | UInt32(Self.testerAddress) << 8 | ecu, extended: true)
    case .bmwExtended:
      guard address.request <= 0xFF else { return nil }
      self.init(
        transmitID: 0x600 | UInt32(Self.testerAddress), receiveID: 0x600 | UInt32(address.request), extended: false,
        transmitPrefix: [UInt8(address.request)], receivePrefixes: [[Self.testerAddress]])
    case .extendedAddress:
      guard address.request <= 0x7FF, address.response <= 0x7FF, let target = address.targetExtension else { return nil }
      // The standard answers with the tester's address. Toyota body modules echo their own.
      self.init(
        transmitID: UInt32(address.request), receiveID: UInt32(address.response), extended: false,
        transmitPrefix: [target], receivePrefixes: [[target], [Self.testerAddress]])
    case .tp20, .kline: return nil
    }
  }

  private init(
    transmitID: UInt32, receiveID: UInt32, extended: Bool, transmitPrefix: [UInt8] = [], receivePrefixes: [[UInt8]] = [[]]
  ) {
    self.transmitID = transmitID
    self.receiveID = receiveID
    self.extended = extended
    self.transmitPrefix = transmitPrefix
    self.receivePrefixes = receivePrefixes
  }

  /// The ISO-TP bytes of a frame that belongs to this route, without its address prefix.
  func payload(of frame: CANFrame) -> ArraySlice<UInt8>? {
    guard frame.id == receiveID, frame.isExtended == extended else { return nil }
    for prefix in receivePrefixes where frame.data.count > prefix.count && Array(frame.data.prefix(prefix.count)) == prefix {
      return frame.data.dropFirst(prefix.count)
    }
    return nil
  }
}

/// ISO 15765-2 segmentation for classic CAN and CAN FD frames.
enum ISOTPCodec {
  /// Bytes of ISO-TP a frame holds after `prefix` address bytes.
  static func capacity(fd: Bool, prefix: Int) -> Int { (fd ? 64 : 8) - prefix }

  /// The frames that open a request: one single frame, or a first frame with the remainder to send.
  static func opening(_ request: [UInt8], fd: Bool, prefix: Int) -> (frame: [UInt8], sent: Int) {
    let room = capacity(fd: fd, prefix: prefix)
    if request.count <= min(room, 8 - prefix) - 1 { return ([UInt8(request.count)] + request, request.count) }
    // CAN FD single frames longer than a classic frame carry their length in a second byte.
    if fd, request.count <= room - 2 { return ([0x00, UInt8(request.count)] + request, request.count) }
    let head = Array(request.prefix(room - 2))
    return ([0x10 | UInt8(request.count >> 8), UInt8(request.count & 0xFF)] + head, head.count)
  }

  /// Classic frames are filled to eight bytes. CAN FD frames are filled to the next valid length.
  static func padded(_ bytes: [UInt8], fd: Bool) -> [UInt8] {
    let length = fd ? max(8, CANFrame.fdLength(for: bytes.count) ?? 64) : 8
    return bytes + Array(repeating: fd ? 0xCC : 0x00, count: max(0, length - bytes.count))
  }

  /// The pause a flow-control frame asks for between consecutive frames.
  static func separation(_ value: UInt8) -> Duration {
    switch value {
    case 0x00...0x7F: .milliseconds(Int(value))
    case 0xF1...0xF9: .microseconds(Int(value - 0xF0) * 100)
    default: .milliseconds(127)
    }
  }
}

/// UDS and KWP2000 requests over a raw CAN bus: 11-bit and 29-bit identifiers, extended
/// addressing as BMW and Toyota use it, and CAN FD frames. One request is in flight at a time.
public actor CANDiagnosticLink: DiagnosticLink {
  private let bus: any CANBus
  private let authorization: AccessAuthorization?
  /// Send CAN FD frames. The bus must have been opened with a data bit rate.
  private let fd: Bool
  private var busy = false
  /// Largest answer accepted, so a corrupt length cannot exhaust memory.
  static let maximumAnswer = 65_535

  public init(bus: any CANBus, fd: Bool = false, authorization: AccessAuthorization? = nil) {
    self.bus = bus
    self.fd = fd
    self.authorization = authorization
  }

  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try await AdapterCommandPolicy.authorize(request: request, with: authorization)
    guard let service = request.first, request.count <= 4095, let route = ISOTPRoute(address) else { throw UDSError.malformed }
    guard !busy else { throw TransportError.busy }
    busy = true
    defer { busy = false }
    let clock = ContinuousClock()
    // Frames left over from an earlier exchange are not answers to this one.
    while try await bus.receive(timeout: .zero) != nil {}
    try await send(request, route: route, clock: clock)

    var deadline = clock.now.advanced(by: max(timeout, .milliseconds(20)))
    var pending = false
    while true {
      guard let answer = try await receive(route: route, deadline: deadline, clock: clock) else {
        throw pending ? UDSError.responsePending : UDSError.noResponse
      }
      if answer.count >= 3, answer[0] == 0x7F, answer[1] == service, answer[2] == 0x78 {
        // After "response pending" the module may take up to five seconds for its final answer.
        pending = true
        deadline = clock.now.advanced(by: .seconds(5))
      } else if answer.first == service &+ 0x40 || (answer.count >= 3 && answer[0] == 0x7F && answer[1] == service) {
        return answer
      }
    }
  }

  private func frame(_ isotp: [UInt8], route: ISOTPRoute) -> CANFrame {
    .init(id: route.transmitID, data: ISOTPCodec.padded(route.transmitPrefix + isotp, fd: fd), extended: route.extended, fd: fd)
  }

  private func send(_ request: [UInt8], route: ISOTPRoute, clock: ContinuousClock) async throws {
    let prefix = route.transmitPrefix.count
    let opening = ISOTPCodec.opening(request, fd: fd, prefix: prefix)
    try await bus.send(frame(opening.frame, route: route))
    var sent = opening.sent
    var sequence: UInt8 = 1
    let chunk = ISOTPCodec.capacity(fd: fd, prefix: prefix) - 1
    while sent < request.count {
      // The module's flow control sets how many frames may follow and how fast.
      let wait = clock.now.advanced(by: .seconds(1))
      var control: ArraySlice<UInt8>?
      while control == nil {
        try Task.checkCancellation()
        let remaining = clock.now.duration(to: wait)
        guard remaining > .zero else { throw UDSError.noResponse }
        if let received = try await bus.receive(timeout: min(remaining, .milliseconds(20))),
          let payload = route.payload(of: received), payload.count >= 3, payload[payload.startIndex] >> 4 == 3
        {
          control = payload
        }
      }
      guard let control else { throw UDSError.noResponse }
      let base = control.startIndex
      switch control[base] & 0x0F {
      case 0: break
      case 1: continue
      default: throw UDSError.requestTooLong(request.count)
      }
      let block = Int(control[base + 1])
      let separation = ISOTPCodec.separation(control[base + 2])
      var inBlock = 0
      while sent < request.count, block == 0 || inBlock < block {
        if separation > .zero { try await Task.sleep(for: separation) }
        let end = min(sent + chunk, request.count)
        try await bus.send(frame([0x20 | sequence] + request[sent..<end], route: route))
        sent = end
        sequence = (sequence + 1) & 0x0F
        inBlock += 1
      }
    }
  }

  /// One reassembled message from the module, or nil when none completed before the deadline.
  private func receive(route: ISOTPRoute, deadline: ContinuousClock.Instant, clock: ContinuousClock) async throws -> [UInt8]? {
    var limit = deadline
    var expected = 0
    var next: UInt8 = 1
    var message: [UInt8] = []
    while true {
      try Task.checkCancellation()
      let remaining = clock.now.duration(to: limit)
      guard remaining > .zero else { return nil }
      guard let received = try await bus.receive(timeout: min(remaining, .milliseconds(10))),
        let payload = route.payload(of: received), let pci = payload.first
      else { continue }
      let bytes = Array(payload)
      switch pci >> 4 {
      case 0:
        var length = Int(pci & 0x0F)
        var start = 1
        if length == 0, received.isFD, bytes.count >= 2 {
          length = Int(bytes[1])
          start = 2
        }
        guard length > 0, bytes.count >= start + length else { continue }
        return Array(bytes[start..<(start + length)])
      case 1:
        guard bytes.count >= 2 else { continue }
        var length = Int(pci & 0x0F) << 8 | Int(bytes[1])
        var start = 2
        if length == 0, bytes.count >= 6 {
          length = Int(bytes[2]) << 24 | Int(bytes[3]) << 16 | Int(bytes[4]) << 8 | Int(bytes[5])
          start = 6
        }
        guard length > bytes.count - start, length <= Self.maximumAnswer else { throw UDSError.malformed }
        expected = length
        message = Array(bytes[start...])
        next = 1
        try await bus.send(frame([0x30, 0x00, 0x00], route: route))
        limit = max(limit, clock.now.advanced(by: .seconds(1)))
      case 2:
        guard expected > 0 else { continue }
        // A lost frame cannot be repaired. The caller sees no answer and may repeat the request.
        guard pci & 0x0F == next else { return nil }
        message.append(contentsOf: bytes.dropFirst())
        next = (next + 1) & 0x0F
        if message.count >= expected { return Array(message.prefix(expected)) }
        limit = max(limit, clock.now.advanced(by: .seconds(1)))
      default: continue
      }
    }
  }
}
