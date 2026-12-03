import Darwin
import Foundation
import Network
import SystemConfiguration

/// What a remote viewer sees. Every field is already display text so the page carries no app logic,
/// and nothing in here can be sent back: the share is one-way by construction.
public struct SharedSessionSnapshot: Codable, Sendable, Equatable {
  public struct LiveValue: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var value: String
    public var unit: String

    public init(id: String, name: String, value: String, unit: String = "") {
      self.id = id; self.name = name; self.value = value; self.unit = unit
    }
  }

  public struct FaultCode: Codable, Sendable, Equatable {
    public var code: String
    public var description: String
    public var state: String

    public init(code: String, description: String = "", state: String = "") {
      self.code = code; self.description = description; self.state = state
    }
  }

  public struct Module: Codable, Sendable, Equatable {
    public var name: String
    public var address: String
    public var faultCount: Int
    public var codes: [String]

    public init(name: String, address: String, faultCount: Int, codes: [String] = []) {
      self.name = name; self.address = address; self.faultCount = faultCount; self.codes = codes
    }
  }

  /// "de" or "en"; the page picks its own labels from this.
  public var language: String
  public var status: String
  public var isConnected: Bool
  public var vehicle: String
  /// Shown as given. The caller masks it first when the user chose to hide the VIN.
  public var vin: String
  public var protocolName: String
  public var timestamp: Date
  public var liveValues: [LiveValue]
  public var faultCodes: [FaultCode]
  public var modules: [Module]
  public var note: String?

  enum CodingKeys: String, CodingKey {
    case language, status, isConnected = "connected", vehicle, vin, protocolName = "protocol"
    case timestamp, liveValues, faultCodes, modules, note
  }

  public init(
    language: String = L10n.language.rawValue, status: String, isConnected: Bool = false, vehicle: String = "",
    vin: String = "", protocolName: String = "", timestamp: Date = Date(), liveValues: [LiveValue] = [],
    faultCodes: [FaultCode] = [], modules: [Module] = [], note: String? = nil
  ) {
    self.language = language; self.status = status; self.isConnected = isConnected; self.vehicle = vehicle
    self.vin = vin; self.protocolName = protocolName; self.timestamp = timestamp; self.liveValues = liveValues
    self.faultCodes = faultCodes; self.modules = modules; self.note = note
  }

  public static let maximumRows = 250
  public static let maximumTextLength = 400

  /// A misbehaving ECU must not be able to grow the pushed document without bound.
  public func clamped() -> SharedSessionSnapshot {
    func cut(_ text: String) -> String { String(text.prefix(Self.maximumTextLength)) }
    var copy = self
    copy.language = language == "en" ? "en" : "de"
    copy.status = cut(status); copy.vehicle = cut(vehicle); copy.vin = cut(vin); copy.protocolName = cut(protocolName)
    copy.note = note.map(cut)
    copy.liveValues = liveValues.prefix(Self.maximumRows).map {
      .init(id: cut($0.id), name: cut($0.name), value: cut($0.value), unit: cut($0.unit))
    }
    copy.faultCodes = faultCodes.prefix(Self.maximumRows).map {
      .init(code: cut($0.code), description: cut($0.description), state: cut($0.state))
    }
    copy.modules = modules.prefix(Self.maximumRows).map {
      .init(name: cut($0.name), address: cut($0.address), faultCount: $0.faultCount,
            codes: $0.codes.prefix(40).map(cut))
    }
    return copy
  }

  /// One line, stable key order: it is written verbatim into a server-sent event.
  public func jsonData() -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return (try? encoder.encode(self)) ?? Data("null".utf8)
  }

  public static func decode(_ data: Data) throws -> SharedSessionSnapshot {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SharedSessionSnapshot.self, from: data)
  }
}

public enum SessionShareError: Error, LocalizedError, Equatable, Sendable {
  case alreadyRunning
  case listenerFailed(String)
  case listenerSystemError(Int32)
  case cancelled
  case networkChanged
  case timedOut

  public var errorDescription: String? {
    switch self {
    case .alreadyRunning: L10n.text("Sharing is already running.", table: "SessionShare")
    case .listenerFailed(let detail): L10n.format("Sharing could not be started: %@", table: "SessionShare", detail)
    case .listenerSystemError(let code): L10n.format("Sharing could not be started: %@", table: "SessionShare", L10n.systemError(code))
    case .cancelled: L10n.text("Operation cancelled")
    case .networkChanged: L10n.text("Sharing ended because the network connection of this Mac changed.", table: "SessionShare")
    case .timedOut: L10n.text("Sharing could not be started in time.", table: "SessionShare")
    }
  }
}

public struct SessionShareConfiguration: Sendable, Equatable {
  public var maximumViewers = 8
  /// Open sockets in total, so half-open requests cannot starve the viewers.
  public var maximumConnections = 24
  public var requestTimeout: TimeInterval = 5
  public var heartbeatInterval: TimeInterval = 15

  public init() {}
}

/// The HTTP layer without sockets: parsing, routing and response bytes are pure so they can be tested exactly.
public enum SessionShareHTTP {
  public static let maximumRequestBytes = 8192
  public static let maximumHeaderCount = 48
  public static let maximumTargetLength = 256

  public struct Request: Equatable, Sendable {
    public var method: String
    public var target: String
    public var headers: [String: String]
  }

  public enum ParseResult: Equatable, Sendable {
    case incomplete
    case request(Request)
    /// The status to answer with before closing.
    case rejected(Int)
  }

  public enum Route: Equatable, Sendable {
    case page, events, snapshot
    /// The link without its trailing slash; relative URLs in the page need the slash.
    case redirectToPage
    case methodNotAllowed
    case notFound
  }

  public static func parse(_ buffer: Data) -> ParseResult {
    let bytes = [UInt8](buffer)
    guard let end = headerEnd(bytes) else {
      return bytes.count >= maximumRequestBytes ? .rejected(431) : .incomplete
    }
    guard end <= maximumRequestBytes else { return .rejected(431) }
    // A viewer never sends a body; bytes after the header mean pipelining or an upload attempt.
    guard end + 4 == bytes.count else { return .rejected(400) }
    let head = bytes[..<end]
    guard head.allSatisfy({ ($0 >= 0x20 && $0 < 0x7F) || $0 == 0x0D || $0 == 0x0A }) else { return .rejected(400) }
    let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
    guard let requestLine = lines.first, !requestLine.contains("\n"), !requestLine.contains("\r") else { return .rejected(400) }
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3, isToken(parts[0]), parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { return .rejected(400) }
    let target = String(parts[1])
    guard target.hasPrefix("/") else { return .rejected(400) }
    guard target.utf8.count <= maximumTargetLength else { return .rejected(414) }
    guard lines.count - 1 <= maximumHeaderCount else { return .rejected(431) }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard !line.contains("\n"), !line.contains("\r"), let colon = line.firstIndex(of: ":") else { return .rejected(400) }
      let name = line[..<colon]
      guard isToken(name) else { return .rejected(400) }
      headers[name.lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    if headers["transfer-encoding"] != nil { return .rejected(400) }
    if let length = headers["content-length"], length != "0" { return .rejected(400) }
    return .request(Request(method: String(parts[0]), target: target, headers: headers))
  }

  public static func route(_ request: Request, token: String) -> Route {
    guard request.method == "GET" else { return .methodNotAllowed }
    // No query strings, no encoded segments, no dot segments: the three routes are literal.
    let parts = request.target.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3 || parts.count == 4, parts[0].isEmpty, parts[1] == "s",
          constantTimeEquals(String(parts[2]), token) else { return .notFound }
    if parts.count == 3 { return .redirectToPage }
    switch parts[3] {
    case "": return .page
    case "events": return .events
    case "snapshot.json": return .snapshot
    default: return .notFound
    }
  }

  /// Compares every byte regardless of where the first difference is, so timing does not reveal a prefix.
  public static func constantTimeEquals(_ candidate: String, _ secret: String) -> Bool {
    let a = Array(candidate.utf8), b = Array(secret.utf8)
    guard !b.isEmpty else { return false }
    var difference = UInt8(a.count == b.count ? 0 : 1)
    for index in b.indices {
      difference |= (index < a.count ? a[index] : 0xFF) ^ b[index]
    }
    return difference == 0
  }

  public static func makeToken() -> String {
    var generator = SystemRandomNumberGenerator()
    return (0..<2).map { _ in
      let word = UInt64.random(in: .min ... .max, using: &generator)
      return String(repeating: "0", count: 16 - String(word, radix: 16).count) + String(word, radix: 16)
    }.joined()
  }

  public static func reason(_ status: Int) -> String {
    switch status {
    case 200: "OK"
    case 204: "No Content"
    case 308: "Permanent Redirect"
    case 400: "Bad Request"
    case 404: "Not Found"
    case 405: "Method Not Allowed"
    case 408: "Request Timeout"
    case 414: "URI Too Long"
    case 431: "Request Header Fields Too Large"
    case 503: "Service Unavailable"
    default: "Error"
    }
  }

  /// Headers every answer carries. The policy allows nothing but what the page itself brings.
  public static func securityHeaders(nonce: String? = nil) -> [(String, String)] {
    var policy = "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    if let nonce { policy += "; style-src 'nonce-\(nonce)'; script-src 'nonce-\(nonce)'; connect-src 'self'" }
    return [
      ("Content-Security-Policy", policy),
      ("Cache-Control", "no-store"),
      ("X-Content-Type-Options", "nosniff"),
      ("Referrer-Policy", "no-referrer"),
      ("X-Frame-Options", "DENY"),
      ("Cross-Origin-Resource-Policy", "same-origin")
    ]
  }

  public static func head(status: Int, contentType: String? = nil, contentLength: Int?, nonce: String? = nil,
                          extra: [(String, String)] = []) -> Data {
    var lines = ["HTTP/1.1 \(status) \(reason(status))"]
    if let contentType { lines.append("Content-Type: \(contentType)") }
    if let contentLength { lines.append("Content-Length: \(contentLength)") }
    for (name, value) in securityHeaders(nonce: nonce) + extra { lines.append("\(name): \(value)") }
    lines.append("Connection: close")
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
  }

  public static func response(status: Int, contentType: String? = nil, body: Data = Data(), nonce: String? = nil,
                              extra: [(String, String)] = []) -> Data {
    head(status: status, contentType: contentType, contentLength: body.count, nonce: nonce, extra: extra) + body
  }

  /// Errors say nothing: a wrong token and a wrong path are indistinguishable.
  public static func emptyResponse(_ status: Int) -> Data {
    response(status: status, extra: status == 405 ? [("Allow", "GET")] : [])
  }

  public static func eventStreamHead() -> Data {
    head(status: 200, contentType: "text/event-stream", contentLength: nil, extra: [("X-Accel-Buffering", "no")])
  }

  public static func event(_ json: Data) -> Data {
    Data("event: snapshot\ndata: ".utf8) + json + Data("\n\n".utf8)
  }

  public static let heartbeat = Data(": keep-alive\n\n".utf8)
  /// Sent once at the start so a dropped viewer retries calmly instead of hammering the Mac.
  public static let streamPreamble = Data("retry: 3000\n\n".utf8)

  private static func headerEnd(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 4 else { return nil }
    for index in 0...(bytes.count - 4) where bytes[index] == 0x0D && bytes[index + 1] == 0x0A
      && bytes[index + 2] == 0x0D && bytes[index + 3] == 0x0A {
      return index
    }
    return nil
  }

  private static func isToken(_ text: Substring) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
        || "!#$%&'*+-.^_`|~".utf8.contains(byte)
    }
  }
}

/// Addresses under which other devices on the same network can reach this Mac.
public enum SessionShareAddresses {
  /// Non-loopback IPv4 addresses of interfaces that are up. Link-local (169.254) is left out: it is not routable.
  public static func ipv4Addresses() -> [String] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return [] }
    defer { freeifaddrs(list) }
    var result: [String] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let entry = cursor {
      defer { cursor = entry.pointee.ifa_next }
      let flags = Int32(entry.pointee.ifa_flags)
      guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = entry.pointee.ifa_addr,
            address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
      else { continue }
      let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      if !text.hasPrefix("169.254."), !result.contains(text) { result.append(text) }
    }
    return result
  }

  /// The Bonjour name, which survives a changed IP address.
  public static func localHostname() -> String? {
    guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else { return nil }
    return name + ".local"
  }

  public static func hosts() -> [String] { ipv4Addresses() + (localHostname().map { [$0] } ?? []) }

  public static func urls(hosts: [String], port: UInt16, token: String) -> [URL] {
    hosts.compactMap { URL(string: "http://\($0):\(port)/s/\(token)/") }
  }
}

/// Serves one read-only page with the running session to browsers on the local network.
///
/// Plain HTTP, no relay and no cloud: whoever is on the same network and has the link can watch.
/// Someone outside the network needs the user's own VPN or tunnel. There is no route that writes
/// anything into the app, and nothing is ever read from disk.
public actor SessionShareServer {
  private struct Peer {
    let connection: NWConnection
    var buffer = Data()
    var isViewer = false
    /// One send at a time per viewer; a slow reader gets the newest snapshot, not a queue of old ones.
    var isSending = false
    var needsSnapshot = false
    var stalledBeats = 0
    var isClosing = false
    var deadline: Task<Void, Never>?
  }

  public let configuration: SessionShareConfiguration
  private let queue = DispatchQueue(label: "vector.session-share")
  private var listener: NWListener?
  private var port: UInt16?
  private var token: String?
  private var peers: [UInt64: Peer] = [:]
  private var nextPeerID: UInt64 = 0
  private var snapshot: SharedSessionSnapshot?
  private var snapshotJSON: Data?
  private var heartbeat: Task<Void, Never>?

  public init(configuration: SessionShareConfiguration = .init()) {
    self.configuration = configuration
  }

  public var isRunning: Bool { listener != nil && port != nil }
  public var viewerCount: Int { peers.values.reduce(0) { $0 + ($1.isViewer && !$1.isClosing ? 1 : 0) } }
  /// The secret path segment of the running share.
  public var currentToken: String? { token }
  public var currentPort: UInt16? { port }

  /// Starts listening on IPv4 and IPv6 and returns the bound port. Every start has a new token.
  @discardableResult
  public func start(port requested: UInt16 = 0) async throws -> UInt16 {
    guard listener == nil else { throw SessionShareError.alreadyRunning }
    let parameters = NWParameters.tcp
    parameters.allowLocalEndpointReuse = true
    let created: NWListener
    do {
      created = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: requested) ?? .any)
    } catch {
      if let network = error as? NWError, case .posix(let code) = network { throw SessionShareError.listenerSystemError(code.rawValue) }
      throw error
    }
    listener = created
    let (states, feed) = AsyncStream<NWListener.State>.makeStream(bufferingPolicy: .bufferingNewest(8))
    created.stateUpdateHandler = { feed.yield($0) }
    created.newConnectionHandler = { [weak self] connection in
      guard let self else { return connection.cancel() }
      Task { await self.accept(connection, from: created) }
    }
    created.start(queue: queue)
    let timeout = Task {
      try? await Task.sleep(for: .seconds(5))
      feed.finish()
    }
    defer { timeout.cancel() }

    var failure = SessionShareError.timedOut
    for await state in states {
      switch state {
      case .ready:
        guard listener === created, let bound = created.port?.rawValue else { break }
        created.stateUpdateHandler = { [weak self] state in
          if case .failed = state { Task { await self?.listenerDied(created) } }
        }
        port = bound
        token = SessionShareHTTP.makeToken()
        startHeartbeat()
        return bound
      case .failed(let error), .waiting(let error):
        if case .posix(let code) = error { failure = .listenerSystemError(code.rawValue) }
        else { failure = .listenerFailed(error.debugDescription) }
      case .cancelled:
        failure = .cancelled
      default:
        continue
      }
      break
    }
    if listener === created { stop() } else { created.cancel() }
    throw failure
  }

  /// Ends the share: the listener closes, every viewer is dropped and the link is dead for good.
  public func stop() {
    heartbeat?.cancel(); heartbeat = nil
    listener?.stateUpdateHandler = nil
    listener?.newConnectionHandler = nil
    listener?.cancel(); listener = nil
    port = nil; token = nil
    for peer in peers.values {
      peer.deadline?.cancel()
      peer.connection.cancel()
    }
    peers.removeAll()
    snapshot = nil; snapshotJSON = nil
  }

  /// Replaces what viewers see. Identical snapshots are not pushed again.
  public func publish(_ next: SharedSessionSnapshot) {
    let clamped = next.clamped()
    guard clamped != snapshot else { return }
    snapshot = clamped
    snapshotJSON = clamped.jsonData()
    for id in peers.keys where peers[id]?.isViewer == true { pushSnapshot(to: id) }
  }

  /// Links for the current share, one per reachable address of this Mac. Empty while stopped.
  public func links() -> [URL] {
    guard let port, let token else { return [] }
    return SessionShareAddresses.urls(hosts: SessionShareAddresses.hosts(), port: port, token: token)
  }

  /// Only meaningful on this Mac; used by tests and as a fallback when no network address exists.
  public func loopbackLink() -> URL? {
    guard let port, let token else { return nil }
    return SessionShareAddresses.urls(hosts: ["127.0.0.1"], port: port, token: token).first
  }

  // MARK: Connections

  private func accept(_ connection: NWConnection, from source: NWListener) {
    guard listener === source, peers.count < configuration.maximumConnections else { return connection.cancel() }
    nextPeerID += 1
    let id = nextPeerID
    let timeout = configuration.requestTimeout
    let deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled else { return }
      await self?.requestTimedOut(id)
    }
    peers[id] = Peer(connection: connection, deadline: deadline)
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled: Task { await self?.drop(id) }
      default: break
      }
    }
    connection.start(queue: queue)
    receive(id)
  }

  private func receive(_ id: UInt64) {
    guard let peer = peers[id] else { return }
    peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, isComplete, error in
      Task { await self?.received(id, data: data, ended: isComplete || error != nil) }
    }
  }

  private func received(_ id: UInt64, data: Data?, ended: Bool) {
    guard let peer = peers[id] else { return }
    // After the request line nothing more is expected; a viewer that keeps talking is cut off.
    if peer.isViewer || peer.isClosing {
      if ended || !(data ?? Data()).isEmpty { drop(id) } else { receive(id) }
      return
    }
    if let data { peers[id]?.buffer.append(data) }
    switch SessionShareHTTP.parse(peers[id]?.buffer ?? Data()) {
    case .incomplete:
      if ended { drop(id) } else { receive(id) }
    case .rejected(let status):
      finish(id, with: SessionShareHTTP.emptyResponse(status))
    case .request(let request):
      peers[id]?.buffer = Data()
      peers[id]?.deadline?.cancel()
      answer(id, request)
    }
  }

  private func answer(_ id: UInt64, _ request: SessionShareHTTP.Request) {
    guard let token else { return drop(id) }
    switch SessionShareHTTP.route(request, token: token) {
    case .notFound:
      finish(id, with: SessionShareHTTP.emptyResponse(404))
    case .methodNotAllowed:
      finish(id, with: SessionShareHTTP.emptyResponse(405))
    case .redirectToPage:
      finish(id, with: SessionShareHTTP.response(status: 308, extra: [("Location", "/s/\(token)/")]))
    case .page:
      let nonce = SessionShareHTTP.makeToken()
      let html = SessionSharePage.html(nonce: nonce, language: snapshot?.language ?? L10n.language.rawValue)
      finish(id, with: SessionShareHTTP.response(status: 200, contentType: "text/html; charset=utf-8",
                                                 body: Data(html.utf8), nonce: nonce))
    case .snapshot:
      if let snapshotJSON {
        finish(id, with: SessionShareHTTP.response(status: 200, contentType: "application/json; charset=utf-8", body: snapshotJSON))
      } else {
        finish(id, with: SessionShareHTTP.emptyResponse(204))
      }
    case .events:
      guard viewerCount < configuration.maximumViewers else {
        return finish(id, with: SessionShareHTTP.response(status: 503, extra: [("Retry-After", "10")]))
      }
      peers[id]?.isViewer = true
      peers[id]?.needsSnapshot = snapshotJSON != nil
      send(id, SessionShareHTTP.eventStreamHead() + SessionShareHTTP.streamPreamble)
      receive(id)
    }
  }

  private func pushSnapshot(to id: UInt64) {
    guard let peer = peers[id], peer.isViewer, !peer.isClosing else { return }
    guard !peer.isSending, let snapshotJSON else {
      peers[id]?.needsSnapshot = true
      return
    }
    peers[id]?.needsSnapshot = false
    send(id, SessionShareHTTP.event(snapshotJSON))
  }

  private func send(_ id: UInt64, _ data: Data) {
    guard let peer = peers[id] else { return }
    peers[id]?.isSending = true
    peer.connection.send(content: data, completion: .contentProcessed { [weak self] error in
      Task { await self?.sent(id, failed: error != nil) }
    })
  }

  private func sent(_ id: UInt64, failed: Bool) {
    guard peers[id] != nil else { return }
    if failed { return drop(id) }
    peers[id]?.isSending = false
    peers[id]?.stalledBeats = 0
    if peers[id]?.needsSnapshot == true { pushSnapshot(to: id) }
  }

  /// Writes the whole answer, then closes: one request per connection keeps the state machine trivial.
  private func finish(_ id: UInt64, with response: Data) {
    guard let peer = peers[id] else { return }
    peers[id]?.isClosing = true
    peers[id]?.deadline?.cancel()
    peer.connection.send(content: response, isComplete: true, completion: .contentProcessed { [weak self] _ in
      Task { await self?.drop(id) }
    })
  }

  private func requestTimedOut(_ id: UInt64) {
    guard let peer = peers[id], !peer.isViewer, !peer.isClosing else { return }
    finish(id, with: SessionShareHTTP.emptyResponse(408))
  }

  private func drop(_ id: UInt64) {
    guard let peer = peers.removeValue(forKey: id) else { return }
    peer.deadline?.cancel()
    peer.connection.stateUpdateHandler = nil
    peer.connection.cancel()
  }

  private func listenerDied(_ source: NWListener) {
    if listener === source { stop() }
  }

  private func startHeartbeat() {
    heartbeat?.cancel()
    let interval = configuration.heartbeatInterval
    heartbeat = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(interval))
        guard !Task.isCancelled else { return }
        await self?.beat()
      }
    }
  }

  /// Keeps proxies and phones from closing an idle stream, and notices viewers that vanished without a FIN.
  private func beat() {
    for (id, peer) in peers where peer.isViewer && !peer.isClosing {
      if !peer.isSending {
        send(id, SessionShareHTTP.heartbeat)
      } else if peer.stalledBeats >= 1 {
        drop(id)
      } else {
        peers[id]?.stalledBeats += 1
      }
    }
  }
}
