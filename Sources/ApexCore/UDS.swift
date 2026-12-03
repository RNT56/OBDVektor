import Foundation

/// The request and response identifiers of one control module. On CAN these are 11-bit
/// arbitration IDs. On DoIP `request` is the module's logical address and `response` equals it.
public struct ModuleAddress: Hashable, Codable, Sendable {
  public let request: UInt16
  public let response: UInt16
  /// How the module is reached. Nil is 11-bit CAN with ISO-TP, or DoIP on an Ethernet link.
  public var transport: ModuleTransport?
  /// The address byte that leads every frame under `.extendedAddress`.
  public var targetExtension: UInt8?
  public init(request: UInt16, response: UInt16, transport: ModuleTransport? = nil, targetExtension: UInt8? = nil) {
    self.request = request
    self.response = response
    self.transport = transport
    self.targetExtension = targetExtension
  }
  public var label: String {
    switch transport ?? .can11 {
    case .can11: String(format: "%03X", request)
    case .extendedAddress: String(format: "%03X:%02X", request, targetExtension ?? 0)
    case .can29, .bmwExtended, .tp20, .kline: String(format: "%02X", request)
    }
  }

  /// A module at `ecu` on 29-bit CAN with normal fixed addressing (ISO 15765-2), tester 0xF1.
  public static func can29(_ ecu: UInt8) -> ModuleAddress { .init(request: UInt16(ecu), response: UInt16(ecu), transport: .can29) }
  /// A BMW module: requests on 0x6F1 led by the module address, answers on 0x600 + address led by 0xF1.
  public static func bmw(_ ecu: UInt8) -> ModuleAddress { .init(request: UInt16(ecu), response: UInt16(ecu), transport: .bmwExtended) }
  /// A module behind an 11-bit identifier that several modules share, selected by a leading address byte.
  public static func extended(request: UInt16, response: UInt16, target: UInt8) -> ModuleAddress {
    .init(request: request, response: response, transport: .extendedAddress, targetExtension: target)
  }
  /// A VW module on TP 2.0, by its logical address (0x01 engine, 0x03 brakes …).
  public static func tp20(_ logical: UInt8) -> ModuleAddress { .init(request: UInt16(logical), response: UInt16(logical), transport: .tp20) }
  /// A module on the K-line, by its ISO 14230 address.
  public static func kline(_ ecu: UInt8) -> ModuleAddress { .init(request: UInt16(ecu), response: UInt16(ecu), transport: .kline) }
}

/// The transport and addressing scheme between the tester and one module.
public enum ModuleTransport: String, Codable, Sendable, CaseIterable {
  /// ISO 15765-2 on 11-bit identifiers. `request` and `response` are the identifiers.
  case can11
  /// ISO 15765-2 normal fixed addressing on 29-bit identifiers (0x18DA ecu F1). `request` is the module address.
  case can29
  /// BMW extended addressing: every frame is led by the target address. `request` is the module address.
  case bmwExtended
  /// ISO 15765-2 extended addressing on 11-bit identifiers, as Toyota body modules use behind 0x750.
  case extendedAddress
  /// VW Transport Protocol 2.0 carrying KWP2000. `request` is the logical module address.
  case tp20
  /// KWP2000 on the K-line (ISO 14230). `request` is the module address.
  case kline

  /// True when the module speaks KWP2000 services instead of UDS.
  public var usesKWP2000: Bool { self == .tp20 || self == .kline }
}

public enum UDSError: LocalizedError, Equatable, Sendable {
  case negative(service: UInt8, code: UInt8)
  case noResponse
  /// The module asked for more time and the link saw no final answer.
  case responsePending
  case malformed
  /// The interface cannot carry a request of this length.
  case requestTooLong(Int)

  public var errorDescription: String? {
    switch self {
    case .negative(_, let code):
      L10n.format("The module declined the request: %@ (0x%02X).", L10n.text(Self.name(of: code)), Int(code))
    case .noResponse: L10n.text("The module did not answer.")
    case .responsePending: L10n.text("The module asked for more time and sent no final answer.")
    case .malformed: L10n.text("The module sent an answer that does not match the request.")
    case .requestTooLong(let count):
      L10n.format("This interface cannot send a %d-byte request. Use a CAN or Ethernet interface.", count)
    }
  }

  /// ISO 14229-1 negative response codes that explain a refusal to the user.
  public static func name(of code: UInt8) -> String {
    switch code {
    case 0x10: "General reject"
    case 0x11: "Service not supported"
    case 0x12: "Sub-function not supported"
    case 0x13: "Incorrect message length"
    case 0x14: "Response too long"
    case 0x21: "Busy, repeat request"
    case 0x22: "Conditions not correct"
    case 0x24: "Request sequence error"
    case 0x31: "Request out of range"
    case 0x33: "Security access denied"
    case 0x35: "Invalid key"
    case 0x36: "Exceeded number of attempts"
    case 0x37: "Required time delay not expired"
    case 0x72: "General programming failure"
    case 0x7E: "Sub-function not supported in active session"
    case 0x7F: "Service not supported in active session"
    default: "Manufacturer-specific refusal"
    }
  }
}

/// Carries one UDS request to one module and returns its final answer, positive or negative.
/// Every implementation applies the access policy before the request leaves the Mac.
public protocol DiagnosticLink: Sendable {
  func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8]
}

public enum UDSSession: UInt8, Sendable { case standard = 0x01, extended = 0x03 }

/// ISO 14229 services against one module. Each call is one request.
public struct UDSClient: Sendable {
  public let link: any DiagnosticLink
  public let address: ModuleAddress
  public init(link: any DiagnosticLink, address: ModuleAddress) {
    self.link = link
    self.address = address
  }

  /// Sends a request and returns the bytes after the echoed `echo` bytes of a positive answer.
  @discardableResult
  public func request(_ bytes: [UInt8], echo: Int, timeout: Duration = .seconds(4)) async throws -> [UInt8] {
    guard let service = bytes.first, echo >= 1, echo <= bytes.count else { throw UDSError.malformed }
    let response = try await link.transact(bytes, to: address, timeout: timeout)
    if response.count >= 3, response[0] == 0x7F, response[1] == service {
      throw UDSError.negative(service: service, code: response[2])
    }
    // The sub-function echo never carries the suppress-response bit.
    var expected = Array(bytes.prefix(echo))
    expected[0] = service &+ 0x40
    if echo >= 2, [0x10, 0x11, 0x27, 0x31, 0x3E].contains(service) { expected[1] &= 0x7F }
    guard response.count >= echo, Array(response.prefix(echo)) == expected else { throw UDSError.malformed }
    return Array(response.dropFirst(echo))
  }

  public func readData(_ did: UInt16) async throws -> [UInt8] {
    try await request([0x22, UInt8(did >> 8), UInt8(did & 0xFF)], echo: 3)
  }
  /// KWP2000 ReadDataByLocalIdentifier, used by many modules built before UDS.
  public func readLocalData(_ identifier: UInt8) async throws -> [UInt8] {
    try await request([0x21, identifier], echo: 2)
  }
  /// Reads a record by a one-byte local identifier or a two-byte data identifier.
  public func read(identifier: [UInt8]) async throws -> [UInt8] {
    switch identifier.count {
    case 1: return try await readLocalData(identifier[0])
    case 2: return try await readData(UInt16(identifier[0]) << 8 | UInt16(identifier[1]))
    default: throw UDSError.malformed
    }
  }
  public func readFaults(mask: UInt8 = 0x0D) async throws -> [ModuleDiagnosticCode] {
    ModuleScanDecoder.codes(try await request([0x19, 0x02, mask], echo: 2, timeout: .seconds(6)))
  }
  public func clearFaults() async throws {
    try await request([0x14, 0xFF, 0xFF, 0xFF], echo: 1, timeout: .seconds(10))
  }
  public func start(_ session: UDSSession) async throws { try await request([0x10, session.rawValue], echo: 2) }
  public func testerPresent() async throws { try await request([0x3E, 0x00], echo: 2) }
  /// InputOutputControlByIdentifier. Parameter 0x03 adjusts an output, 0x00 returns control to the module.
  public func ioControl(_ did: UInt16, parameter: UInt8, state: [UInt8] = []) async throws -> [UInt8] {
    try await request([0x2F, UInt8(did >> 8), UInt8(did & 0xFF), parameter] + state, echo: 4)
  }
  /// RoutineControl. Sub-function 0x01 starts, 0x02 stops, 0x03 requests results.
  public func routine(_ subFunction: UInt8, _ rid: UInt16, parameters: [UInt8] = []) async throws -> [UInt8] {
    try await request([0x31, subFunction, UInt8(rid >> 8), UInt8(rid & 0xFF)] + parameters, echo: 4, timeout: .seconds(10))
  }
  public func writeData(_ did: UInt16, _ data: [UInt8]) async throws {
    try await request([0x2E, UInt8(did >> 8), UInt8(did & 0xFF)] + data, echo: 3, timeout: .seconds(10))
  }
  public func securitySeed(level: UInt8) async throws -> [UInt8] { try await request([0x27, level], echo: 2) }
  public func securityKey(level: UInt8, key: [UInt8]) async throws { try await request([0x27, level &+ 1] + key, echo: 2) }
  public func reset(hard: Bool) async throws { try await request([0x11, hard ? 0x01 : 0x03], echo: 2) }
}

extension AdapterCommandPolicy {
  static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined() }
  /// The boundary check for links that carry bytes instead of adapter command text.
  static func authorize(request: [UInt8], with authorization: AccessAuthorization?) async throws {
    try await authorize(hex(request), with: authorization)
  }
}

// MARK: - ELM327 link

private struct ELMModuleLink: DiagnosticLink {
  let session: ELM327Session
  func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try await session.moduleTransact(request, to: address, timeout: timeout)
  }
}

/// Sends each request over the link that carries the module's transport.
public struct ModuleLinkRouter: DiagnosticLink {
  private let fallback: any DiagnosticLink
  private let routes: [ModuleTransport: any DiagnosticLink]
  public init(fallback: any DiagnosticLink, routes: [ModuleTransport: any DiagnosticLink]) {
    self.fallback = fallback
    self.routes = routes
  }
  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try await (routes[address.transport ?? .can11] ?? fallback).transact(request, to: address, timeout: timeout)
  }
}

extension ELM327Session {
  /// Opens physical addressing on the CAN bus for the duration of `body`, then restores
  /// functional OBD addressing. Standard polling cannot run while the link is open.
  public func withModuleLink<T: Sendable>(
    _ body: @Sendable (any DiagnosticLink) async throws -> T
  ) async throws -> T {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer {
      busy = false
      moduleLinkActive = false
    }
    return try await withModuleAddressing { try await self.withOpenModuleLink(body) }
  }

  /// Runs `body` with a module link. The caller holds `busy` and module addressing.
  func withOpenModuleLink<T: Sendable>(_ body: @Sendable (any DiagnosticLink) async throws -> T) async throws -> T {
    // An 11-bit bus answers in one shared range. On 29-bit the adapter derives the filter from the header.
    // 0x64 × 4 ms gives slow services such as routines time to answer.
    for command in (moduleBusExtended ? ["ATCP18"] : ["ATCF700", "ATCM700"]) + ["ATST64"] { try await moduleSetup(command) }
    moduleLinkHeader = nil
    moduleLinkFlowControl = nil
    moduleLinkTimeout = 0x64
    moduleLinkActive = true
    defer { moduleLinkActive = false }
    return try await body(await moduleLink())
  }

  /// On a raw CAN interface every transport the adapter protocol cannot express goes straight to the bus.
  private func moduleLink() async -> any DiagnosticLink {
    let adapter = ELMModuleLink(session: self)
    guard let bridge else { return adapter }
    let raw = CANDiagnosticLink(bus: bridge.underlyingBus, fd: bridge.usesFD, authorization: bridge.linkAuthorization)
    var routes: [ModuleTransport: any DiagnosticLink] = [.can29: raw, .bmwExtended: raw, .extendedAddress: raw]
    // The adapter protocol has no CAN FD, so on an FD bus every module request goes to the bus directly.
    if moduleBusExtended || bridge.usesFD { routes[.can11] = raw }
    for (transport, link) in await bridge.additionalLinks { routes[transport] = link }
    return ModuleLinkRouter(fallback: adapter, routes: routes)
  }

  private func isSTN() async throws -> Bool {
    if let stnAdapter { return stnAdapter }
    let identified = try await request("STI").uppercased().contains("STN")
    stnAdapter = identified
    return identified
  }

  func moduleTransact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    guard moduleLinkActive else { throw DiagnosticError.sessionBusy }
    let transport = address.transport ?? .can11
    guard transport == (moduleBusExtended ? .can29 : .can11) else { throw ModuleScanError.unsupportedTransport(transport) }
    guard !request.isEmpty, moduleBusExtended ? address.request <= 0xFF : AdapterCommandPolicy.diagnosticRequestIDs.contains(address.request)
    else { throw UDSError.malformed }
    let header = moduleBusExtended ? String(format: "18DA%02XF1", address.request) : address.label
    if moduleLinkHeader != address.request {
      try await moduleSetup("ATSH" + (moduleBusExtended ? String(header.dropFirst(2)) : header))
      moduleLinkHeader = address.request
      // Long answers need the tester's flow-control frame to carry this module's request ID.
      if moduleLinkFlowControl != false {
        var accepted = try await moduleAccepts("ATFCSH" + header)
        if accepted, moduleLinkFlowControl == nil {
          accepted = try await moduleAccepts("ATFCSD300000")
          if accepted { accepted = try await moduleAccepts("ATFCSM1") }
        }
        moduleLinkFlowControl = accepted
      }
    }
    // A sweep asks for a short wait. Everything else keeps the long one.
    let units: UInt8 = timeout <= .milliseconds(100) ? 0x19 : 0x64
    if units != moduleLinkTimeout {
      try await moduleSetup(String(format: "ATST%02X", units))
      moduleLinkTimeout = units
    }
    let hex = AdapterCommandPolicy.hex(request)
    // An ELM327 sends one frame. An OBDLink segments a longer request itself.
    let long = request.count > 7
    let extended = long ? try await isSTN() : false
    let text = try await self.request(
      extended ? "STPX H:\(header), D:\(hex), R:1" : hex, timeout: max(timeout, .seconds(2)))
    if text.contains("?") { throw UDSError.requestTooLong(request.count) }
    if ModuleScanDecoder.reportsBusFailure(text) { throw DiagnosticError.vehicleUnavailable }
    let expected = moduleBusExtended ? String(format: "18DAF1%02X", address.request) : String(format: "%03X", address.response)
    var outcome = Self.answer(in: text, from: expected, service: request[0])
    // A read is safe to repeat. An OBDLink can wait for the final answer that follows "response pending".
    if outcome.answer == nil, outcome.pending, [0x18, 0x19, 0x1A, 0x21, 0x22].contains(request[0]), try await isSTN() {
      let retry = try await self.request("STPX H:\(header), D:\(hex), T:5000, R:2", timeout: .seconds(8))
      outcome = Self.answer(in: retry, from: expected, service: request[0])
    }
    if let answer = outcome.answer { return answer }
    throw outcome.pending ? UDSError.responsePending : UDSError.noResponse
  }

  private static func answer(in text: String, from expected: String, service: UInt8) -> (answer: [UInt8]?, pending: Bool) {
    var pending = false
    var answer: [UInt8]?
    for message in OBDDecoder.messages(text) where message.ecu == expected {
      let bytes = message.bytes
      if bytes.count >= 3, bytes[0] == 0x7F, bytes[1] == service, bytes[2] == 0x78 {
        pending = true
      } else if bytes.first == service &+ 0x40 || (bytes.count >= 3 && bytes[0] == 0x7F && bytes[1] == service) {
        answer = bytes
      }
    }
    return (answer, pending)
  }
}
