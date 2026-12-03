import Foundation

public enum DoIPError: LocalizedError, Equatable, Sendable {
  case routingRefused(UInt8)
  case messageRefused(UInt8)
  case protocolViolation

  public var errorDescription: String? {
    switch self {
    case .routingRefused(let code): L10n.format("The vehicle gateway refused the diagnostic connection (code 0x%02X).", Int(code))
    case .messageRefused(let code): L10n.format("The vehicle gateway did not forward the request (code 0x%02X).", Int(code))
    case .protocolViolation: L10n.text("The vehicle gateway sent data that is not valid DoIP.")
    }
  }
}

struct DoIPMessage: Equatable, Sendable {
  static let routingActivationRequest: UInt16 = 0x0005
  static let routingActivationResponse: UInt16 = 0x0006
  static let aliveCheckRequest: UInt16 = 0x0007
  static let aliveCheckResponse: UInt16 = 0x0008
  static let diagnostic: UInt16 = 0x8001
  static let diagnosticAck: UInt16 = 0x8002
  static let diagnosticNack: UInt16 = 0x8003

  let type: UInt16
  let payload: [UInt8]

  /// ISO 13400-2 generic header: version, inverse version, payload type, payload length.
  var encoded: [UInt8] {
    let length = UInt32(payload.count)
    return [0x02, 0xFD, UInt8(type >> 8), UInt8(type & 0xFF), UInt8(length >> 24), UInt8((length >> 16) & 0xFF),
            UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF)] + payload
  }

  /// Removes one complete message from the front of `buffer`, or returns nil when more bytes are needed.
  static func take(from buffer: inout [UInt8]) throws -> DoIPMessage? {
    guard buffer.count >= 8 else { return nil }
    guard buffer[0] ^ buffer[1] == 0xFF else { throw DoIPError.protocolViolation }
    let length = Int(buffer[4]) << 24 | Int(buffer[5]) << 16 | Int(buffer[6]) << 8 | Int(buffer[7])
    guard length <= 1_048_576 else { throw DoIPError.protocolViolation }
    guard buffer.count >= 8 + length else { return nil }
    let message = DoIPMessage(type: UInt16(buffer[2]) << 8 | UInt16(buffer[3]), payload: Array(buffer[8..<(8 + length)]))
    buffer.removeFirst(8 + length)
    return message
  }
}

/// Diagnostics over Ethernet (ISO 13400-2) through the vehicle's gateway on TCP port 13400.
/// Module addresses are 16-bit logical addresses.
public actor DoIPLink: DiagnosticLink {
  public static let port: UInt16 = 13400
  private let stream: any ByteStream
  private let testerAddress: UInt16
  private let authorization: AccessAuthorization?
  private var buffer: [UInt8] = []
  private var busy = false
  public private(set) var gatewayAddress: UInt16?

  public init(stream: any ByteStream, testerAddress: UInt16 = 0x0E80, authorization: AccessAuthorization? = nil) {
    self.stream = stream
    self.testerAddress = testerAddress
    self.authorization = authorization
  }
  public init(host: String, authorization: AccessAuthorization? = nil) {
    self.init(stream: POSIXByteStream(endpoint: .tcp(host: host, port: Self.port)), authorization: authorization)
  }

  /// Connects and activates routing. No diagnostic message is forwarded before this succeeds.
  public func open() async throws {
    try await stream.open()
    buffer = []
    gatewayAddress = nil
    let source = [UInt8(testerAddress >> 8), UInt8(testerAddress & 0xFF)]
    try await stream.write(DoIPMessage(type: DoIPMessage.routingActivationRequest, payload: source + [0x00, 0, 0, 0, 0]).encoded)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while true {
      guard let message = try await next(until: deadline) else {
        await stream.close()
        throw TransportError.timedOut
      }
      guard message.type == DoIPMessage.routingActivationResponse, message.payload.count >= 5 else { continue }
      guard message.payload[4] == 0x10 else {
        await stream.close()
        throw DoIPError.routingRefused(message.payload[4])
      }
      gatewayAddress = UInt16(message.payload[2]) << 8 | UInt16(message.payload[3])
      return
    }
  }

  public func close() async {
    gatewayAddress = nil
    await stream.close()
  }

  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try await AdapterCommandPolicy.authorize(request: request, with: authorization)
    guard gatewayAddress != nil else { throw TransportError.notConnected }
    guard !busy else { throw TransportError.busy }
    guard let service = request.first else { throw UDSError.malformed }
    busy = true
    defer { busy = false }
    let source = [UInt8(testerAddress >> 8), UInt8(testerAddress & 0xFF)]
    let target = [UInt8(address.request >> 8), UInt8(address.request & 0xFF)]
    do {
      try await stream.write(DoIPMessage(type: DoIPMessage.diagnostic, payload: source + target + request).encoded)
      var deadline = ContinuousClock.now.advanced(by: max(timeout, .seconds(2)))
      var pending = false
      while let message = try await next(until: deadline) {
        switch message.type {
        case DoIPMessage.aliveCheckRequest:
          try await stream.write(DoIPMessage(type: DoIPMessage.aliveCheckResponse, payload: source).encoded)
        case DoIPMessage.diagnosticNack:
          throw DoIPError.messageRefused(message.payload.count >= 5 ? message.payload[4] : 0)
        case DoIPMessage.diagnostic:
          let payload = message.payload
          guard payload.count >= 5, Array(payload[0..<2]) == target, Array(payload[2..<4]) == source else { continue }
          let data = Array(payload.dropFirst(4))
          if data.count >= 3, data[0] == 0x7F, data[1] == service, data[2] == 0x78 {
            pending = true
            deadline = ContinuousClock.now.advanced(by: .seconds(5))
          } else if data[0] == service &+ 0x40 || (data.count >= 3 && data[0] == 0x7F && data[1] == service) {
            return data
          }
        default: continue
        }
      }
      throw pending ? UDSError.responsePending : UDSError.noResponse
    } catch let error as UDSError {
      throw error
    } catch DoIPError.messageRefused(let code) {
      // The gateway stays usable when one target address is unknown or unreachable.
      throw DoIPError.messageRefused(code)
    } catch {
      // After a stream or gateway failure the connection state is unknown.
      await close()
      throw error
    }
  }

  private func next(until deadline: ContinuousClock.Instant) async throws -> DoIPMessage? {
    while true {
      if let message = try DoIPMessage.take(from: &buffer) { return message }
      let remaining = ContinuousClock.now.duration(to: deadline)
      guard remaining > .zero else { return nil }
      buffer.append(contentsOf: try await stream.read(timeout: min(remaining, .milliseconds(50))))
    }
  }
}
