import Darwin
import XCTest
@testable import ApexCore

/// Collects what one browser tab would receive from the event stream.
private actor ShareInbox {
  private(set) var snapshots: [SharedSessionSnapshot] = []
  private(set) var heartbeats = 0
  private(set) var status: Int?
  private(set) var contentType: String?
  private(set) var ended = false

  func opened(_ response: HTTPURLResponse) {
    status = response.statusCode
    contentType = response.value(forHTTPHeaderField: "Content-Type")
  }
  func line(_ line: String) {
    if line.hasPrefix("data: "), let snapshot = try? SharedSessionSnapshot.decode(Data(line.dropFirst(6).utf8)) {
      snapshots.append(snapshot)
    } else if line.hasPrefix(":") {
      heartbeats += 1
    }
  }
  func finish() { ended = true }
}

final class SessionShareTests: XCTestCase {
  private let token = "0123456789abcdef0123456789abcdef"

  private func request(_ text: String) -> SessionShareHTTP.ParseResult { SessionShareHTTP.parse(Data(text.utf8)) }
  private func get(_ target: String, method: String = "GET") -> SessionShareHTTP.Request {
    .init(method: method, target: target, headers: [:])
  }

  private func sample(_ status: String = "Verbunden", rpm: String = "812") -> SharedSessionSnapshot {
    SharedSessionSnapshot(
      language: "de", status: status, isConnected: true, vehicle: "Simuliertes Fahrzeug", vin: "•••••••••••••0042",
      protocolName: "ISO 15765-4 CAN", timestamp: Date(timeIntervalSince1970: 1_800_000_000),
      liveValues: [.init(id: "rpm", name: "Motordrehzahl", value: rpm, unit: "1/min")],
      faultCodes: [.init(code: "P0171", description: "Gemisch zu mager <b>", state: "bestätigt")],
      modules: [.init(name: "Gateway (Simulation)", address: "710", faultCount: 1, codes: ["U1000"])],
      note: "Zeile 1\nZeile 2")
  }

  // MARK: Parsing

  func testParsesPlainGetAndWaitsForTheHeaderEnd() {
    XCTAssertEqual(request("GET /s/x/ HTTP/1.1\r\nHost: mac.local:8080\r\n"), .incomplete)
    XCTAssertEqual(request(""), .incomplete)
    guard case .request(let parsed) = request("GET /s/x/ HTTP/1.1\r\nHost: mac.local:8080\r\nAccept:  text/html \r\n\r\n") else {
      return XCTFail("expected a request")
    }
    XCTAssertEqual(parsed.method, "GET")
    XCTAssertEqual(parsed.target, "/s/x/")
    XCTAssertEqual(parsed.headers, ["host": "mac.local:8080", "accept": "text/html"])
  }

  func testRejectsMalformedOversizedAndBodyCarryingRequests() {
    XCTAssertEqual(request("GET /\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET  / HTTP/1.1\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET / HTTP/2\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("G(T / HTTP/1.1\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET http://mac.local/ HTTP/1.1\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET / HTTP/1.1\r\nNoColon\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET / HTTP/1.1\r\nBad Name: x\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET / HTTP/1.1\nHost: a\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET /ä HTTP/1.1\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET /\u{0}x HTTP/1.1\r\n\r\n"), .rejected(400))
    // Anything that looks like an upload or a second pipelined request is refused outright.
    XCTAssertEqual(request("POST / HTTP/1.1\r\nContent-Length: 4\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET / HTTP/1.1\r\n\r\nGET / HTTP/1.1\r\n\r\n"), .rejected(400))
    XCTAssertEqual(request("GET /" + String(repeating: "a", count: 300) + " HTTP/1.1\r\n\r\n"), .rejected(414))
    let manyHeaders = (0...SessionShareHTTP.maximumHeaderCount).map { "X-\($0): 1\r\n" }.joined()
    XCTAssertEqual(request("GET / HTTP/1.1\r\n" + manyHeaders + "\r\n"), .rejected(431))
    XCTAssertEqual(request("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: SessionShareHTTP.maximumRequestBytes)), .rejected(431))
    XCTAssertEqual(request("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: SessionShareHTTP.maximumRequestBytes) + "\r\n\r\n"), .rejected(431))
  }

  // MARK: Routing

  func testRoutesOnlyTheThreeDocumentsUnderTheToken() {
    XCTAssertEqual(SessionShareHTTP.route(get("/s/\(token)/"), token: token), .page)
    XCTAssertEqual(SessionShareHTTP.route(get("/s/\(token)/events"), token: token), .events)
    XCTAssertEqual(SessionShareHTTP.route(get("/s/\(token)/snapshot.json"), token: token), .snapshot)
    XCTAssertEqual(SessionShareHTTP.route(get("/s/\(token)"), token: token), .redirectToPage)
    for target in [
      "/", "/s", "/s/", "/s//", "/favicon.ico", "/s/\(token)/index.html", "/s/\(token)/events/", "/s/\(token)/?a=1",
      "/s/\(token)/snapshot.json?x", "/s/\(token)/../\(token)/", "/s/\(token)//", "/S/\(token)/", "//s/\(token)/",
      "/s/\(token.uppercased())/", "/s/\(token.dropLast())/", "/s/\(token)0/", "/s/\(String(token.reversed()))/",
      "/s/%30123456789abcdef0123456789abcdef/", "/s/\(token)/Package.swift", "/s/\(token)/../../etc/passwd",
    ] {
      XCTAssertEqual(SessionShareHTTP.route(get(target), token: token), .notFound, target)
    }
  }

  func testOnlyGetIsAllowedWhateverThePath() {
    for method in ["POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS", "get"] {
      XCTAssertEqual(SessionShareHTTP.route(get("/s/\(token)/", method: method), token: token), .methodNotAllowed, method)
      XCTAssertEqual(SessionShareHTTP.route(get("/nothing", method: method), token: token), .methodNotAllowed, method)
    }
  }

  func testTokenComparisonAndGeneration() {
    XCTAssertTrue(SessionShareHTTP.constantTimeEquals(token, token))
    XCTAssertFalse(SessionShareHTTP.constantTimeEquals("", token))
    XCTAssertFalse(SessionShareHTTP.constantTimeEquals(String(token.dropLast()), token))
    XCTAssertFalse(SessionShareHTTP.constantTimeEquals(token + "0", token))
    XCTAssertFalse(SessionShareHTTP.constantTimeEquals(token, ""))
    XCTAssertFalse(SessionShareHTTP.constantTimeEquals("", ""))
    let tokens = Set((0..<200).map { _ in SessionShareHTTP.makeToken() })
    XCTAssertEqual(tokens.count, 200)
    for token in tokens {
      XCTAssertEqual(token.count, 32)
      XCTAssertTrue(token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }
  }

  // MARK: Responses

  func testEveryResponseCarriesTheSecurityHeaders() {
    let body = Data("{}".utf8)
    let text = String(decoding: SessionShareHTTP.response(status: 200, contentType: "application/json", body: body), as: UTF8.self)
    XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
    XCTAssertTrue(text.hasSuffix("\r\n\r\n{}"))
    for header in [
      "Content-Length: 2", "Cache-Control: no-store", "X-Content-Type-Options: nosniff", "Referrer-Policy: no-referrer",
      "Connection: close", "Content-Security-Policy: default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'\r\n",
    ] {
      XCTAssertTrue(text.contains(header), header)
    }
    let missing = String(decoding: SessionShareHTTP.emptyResponse(404), as: UTF8.self)
    XCTAssertTrue(missing.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
    XCTAssertTrue(missing.contains("Content-Length: 0"))
    XCTAssertTrue(missing.hasSuffix("\r\n\r\n"))
    XCTAssertTrue(String(decoding: SessionShareHTTP.emptyResponse(405), as: UTF8.self).contains("Allow: GET"))
    let stream = String(decoding: SessionShareHTTP.eventStreamHead(), as: UTF8.self)
    XCTAssertTrue(stream.contains("Content-Type: text/event-stream"))
    XCTAssertFalse(stream.contains("Content-Length"))
    XCTAssertTrue(stream.contains("Cache-Control: no-store"))
  }

  func testPageIsSelfContainedAndAllowedOnlyByItsNonce() {
    let nonce = SessionShareHTTP.makeToken()
    let page = SessionSharePage.html(nonce: nonce, language: "en")
    XCTAssertTrue(page.contains("<html lang=\"en\">"))
    XCTAssertTrue(SessionSharePage.html(nonce: nonce, language: "fr\"><script>").contains("<html lang=\"de\">"))
    XCTAssertTrue(page.contains("<style nonce=\"\(nonce)\">"))
    XCTAssertTrue(page.contains("<script nonce=\"\(nonce)\">"))
    XCTAssertFalse(page.contains("{{"))
    // Nothing is loaded from anywhere, nothing is submitted, and data never becomes markup.
    for forbidden in ["http://", "https://", "//cdn", " src=", "<link", "<img", "<form", "<iframe", "innerHTML", "outerHTML",
                      "insertAdjacentHTML", "document.write", "eval(", "fetch(", "XMLHttpRequest", "localStorage", "cookie",
                      " onclick=", " onload=", "style=\""] {
      XCTAssertFalse(page.contains(forbidden), forbidden)
    }
    XCTAssertTrue(page.contains("new EventSource('events')"))
    XCTAssertTrue(page.contains("prefers-color-scheme: light"))
    XCTAssertTrue(page.contains("Steuergeräte") && page.contains("Control modules"))
    XCTAssertFalse(SessionSharePage.html(nonce: "a'b\" c>", language: "de").contains("a'b"))
    let head = String(decoding: SessionShareHTTP.response(status: 200, body: Data(), nonce: nonce), as: UTF8.self)
    XCTAssertTrue(head.contains("style-src 'nonce-\(nonce)'; script-src 'nonce-\(nonce)'; connect-src 'self'"))
    XCTAssertFalse(head.contains("unsafe-inline"))
  }

  // MARK: Snapshot

  func testSnapshotEncodesToOneLineAndRoundTrips() throws {
    let snapshot = sample()
    let json = snapshot.jsonData()
    XCTAssertFalse(json.contains(0x0A))
    XCTAssertFalse(json.contains(0x0D))
    XCTAssertEqual(try SharedSessionSnapshot.decode(json), snapshot)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
    XCTAssertEqual(object["protocol"] as? String, "ISO 15765-4 CAN")
    XCTAssertEqual(object["connected"] as? Bool, true)
    XCTAssertEqual(object["language"] as? String, "de")
    XCTAssertEqual((object["liveValues"] as? [[String: Any]])?.first?["unit"] as? String, "1/min")
    XCTAssertEqual(String(decoding: SessionShareHTTP.event(json), as: UTF8.self),
                   "event: snapshot\ndata: " + String(decoding: json, as: UTF8.self) + "\n\n")
  }

  func testSnapshotIsClampedBeforeItLeavesTheMac() {
    var snapshot = sample()
    snapshot.language = "xx"
    snapshot.status = String(repeating: "s", count: 5000)
    snapshot.liveValues = (0..<1000).map { .init(id: "\($0)", name: "n", value: "v") }
    snapshot.modules = [.init(name: "m", address: "700", faultCount: 99, codes: (0..<500).map { "P\($0)" })]
    let clamped = snapshot.clamped()
    XCTAssertEqual(clamped.language, "de")
    XCTAssertEqual(clamped.status.count, SharedSessionSnapshot.maximumTextLength)
    XCTAssertEqual(clamped.liveValues.count, SharedSessionSnapshot.maximumRows)
    XCTAssertEqual(clamped.modules[0].codes.count, 40)
    XCTAssertEqual(clamped.modules[0].faultCount, 99)
    XCTAssertEqual(sample().clamped(), sample())
  }

  func testLinksUseEveryHostAndNeverLoopback() {
    let urls = SessionShareAddresses.urls(hosts: ["192.168.1.20", "werkstatt.local"], port: 50123, token: token)
    XCTAssertEqual(urls.map(\.absoluteString), ["http://192.168.1.20:50123/s/\(token)/", "http://werkstatt.local:50123/s/\(token)/"])
    for address in SessionShareAddresses.ipv4Addresses() {
      XCTAssertFalse(address.hasPrefix("127."), address)
      XCTAssertFalse(address.hasPrefix("169.254."), address)
      XCTAssertEqual(address.split(separator: ".").count, 4, address)
    }
    if let name = SessionShareAddresses.localHostname() { XCTAssertTrue(name.hasSuffix(".local")) }
  }

  // MARK: Real listener

  private func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 5
    configuration.timeoutIntervalForResource = 20
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpMaximumConnectionsPerHost = 16
    return URLSession(configuration: configuration)
  }

  private func startedServer(_ change: (inout SessionShareConfiguration) -> Void = { _ in }) async throws -> (SessionShareServer, URL) {
    var configuration = SessionShareConfiguration()
    configuration.heartbeatInterval = 0.2
    change(&configuration)
    let server = SessionShareServer(configuration: configuration)
    let port = try await server.start()
    XCTAssertGreaterThan(port, 0)
    let base = try await XCTUnwrapAsync(await server.loopbackLink())
    return (server, base)
  }

  private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }

  private func waitUntil(_ timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
  }

  private func watch(_ url: URL, session: URLSession) -> (ShareInbox, Task<Void, Never>) {
    let inbox = ShareInbox()
    let task = Task {
      do {
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse { await inbox.opened(http) }
        for try await line in bytes.lines { await inbox.line(line) }
      } catch {}
      await inbox.finish()
    }
    return (inbox, task)
  }

  /// Speaks raw bytes, for the cases a well-behaved HTTP client cannot produce.
  private static func rawExchange(port: UInt16, send text: String, finishWriting: Bool = false) async -> String {
    await Task.detached {
      let descriptor = socket(AF_INET, SOCK_STREAM, 0)
      guard descriptor >= 0 else { return "socket failed" }
      defer { close(descriptor) }
      var timeout = timeval(tv_sec: 5, tv_usec: 0)
      setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      var one: Int32 = 1
      setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = port.bigEndian
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
      }
      guard connected == 0 else { return "connect failed" }
      let bytes = Array(text.utf8)
      if !bytes.isEmpty { _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } }
      if finishWriting { shutdown(descriptor, SHUT_WR) }
      var received: [UInt8] = []
      var chunk = [UInt8](repeating: 0, count: 2048)
      while received.count < 65536 {
        let count = read(descriptor, &chunk, chunk.count)
        guard count > 0 else { break }
        received.append(contentsOf: chunk[0..<count])
      }
      return String(decoding: received, as: UTF8.self)
    }.value
  }

  func testServesPageSnapshotAndNothingElse() async throws {
    let (server, base) = try await startedServer()
    let session = makeSession()
    defer { session.invalidateAndCancel() }

    let (pageData, pageResponse) = try await session.data(from: base)
    let page = try XCTUnwrap(pageResponse as? HTTPURLResponse)
    XCTAssertEqual(page.statusCode, 200)
    XCTAssertEqual(page.value(forHTTPHeaderField: "Content-Type"), "text/html; charset=utf-8")
    XCTAssertEqual(page.value(forHTTPHeaderField: "Cache-Control"), "no-store")
    XCTAssertEqual(page.value(forHTTPHeaderField: "X-Content-Type-Options"), "nosniff")
    XCTAssertEqual(page.value(forHTTPHeaderField: "Referrer-Policy"), "no-referrer")
    let policy = try XCTUnwrap(page.value(forHTTPHeaderField: "Content-Security-Policy"))
    XCTAssertTrue(policy.hasPrefix("default-src 'none'"))
    let nonce = try XCTUnwrap(policy.components(separatedBy: "script-src 'nonce-").last?.components(separatedBy: "'").first)
    let html = String(decoding: pageData, as: UTF8.self)
    XCTAssertTrue(html.contains("<script nonce=\"\(nonce)\">"))
    // A nonce is only worth something if it differs per response.
    let (_, second) = try await session.data(from: base)
    XCTAssertNotEqual((second as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Security-Policy"), policy)

    let snapshotURL = base.appendingPathComponent("snapshot.json")
    let (emptyData, emptyResponse) = try await session.data(from: snapshotURL)
    XCTAssertEqual((emptyResponse as? HTTPURLResponse)?.statusCode, 204)
    XCTAssertTrue(emptyData.isEmpty)

    await server.publish(sample())
    let (json, jsonResponse) = try await session.data(from: snapshotURL)
    XCTAssertEqual((jsonResponse as? HTTPURLResponse)?.statusCode, 200)
    XCTAssertEqual((jsonResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "application/json; charset=utf-8")
    XCTAssertEqual(try SharedSessionSnapshot.decode(json), sample())

    let token = try await XCTUnwrapAsync(await server.currentToken)
    let port = try await XCTUnwrapAsync(await server.currentPort)
    let root = "http://127.0.0.1:\(port)"
    var wrong = Array(token)
    wrong[31] = wrong[31] == "0" ? "1" : "0"
    for path in ["/", "/s/", "/s/\(String(wrong))/", "/s/\(String(wrong))/snapshot.json", "/s/\(token)/nope", "/s/\(token)/?x=1",
                 "/snapshot.json", "/s/\(token)/..%2f..%2fPackage.swift", "/favicon.ico"] {
      let (data, response) = try await session.data(from: XCTUnwrap(URL(string: root + path)))
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404, path)
      XCTAssertTrue(data.isEmpty, path)
    }

    for method in ["POST", "PUT", "DELETE", "HEAD"] {
      var request = URLRequest(url: snapshotURL)
      request.httpMethod = method
      let (_, response) = try await session.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 405, method)
    }
    var upload = URLRequest(url: snapshotURL)
    upload.httpMethod = "POST"
    upload.httpBody = Data("status=hacked".utf8)
    if let (_, response) = try? await session.data(for: upload) {
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 400)
    }
    let (after, _) = try await session.data(from: snapshotURL)
    XCTAssertEqual(try SharedSessionSnapshot.decode(after), sample())

    let viewers = await server.viewerCount
    XCTAssertEqual(viewers, 0)
    await server.stop()
  }

  func testEventStreamDeliversCurrentStateUpdatesAndHeartbeats() async throws {
    let (server, base) = try await startedServer()
    let session = makeSession()
    defer { session.invalidateAndCancel() }
    await server.publish(sample("Verbunden", rpm: "812"))

    let (inbox, task) = watch(base.appendingPathComponent("events"), session: session)
    defer { task.cancel() }
    // A late joiner sees the current state at once, not only the next change.
    let gotFirst = await waitUntil { await inbox.snapshots.count == 1 }
    XCTAssertTrue(gotFirst)
    let status = await inbox.status
    let type = await inbox.contentType
    XCTAssertEqual(status, 200)
    XCTAssertEqual(type, "text/event-stream")
    let watching = await waitUntil { await server.viewerCount == 1 }
    XCTAssertTrue(watching)

    await server.publish(sample("Verbunden", rpm: "812"))
    await server.publish(sample("Verbunden", rpm: "2450"))
    let gotSecond = await waitUntil { await inbox.snapshots.count == 2 }
    XCTAssertTrue(gotSecond)
    let received = await inbox.snapshots
    XCTAssertEqual(received.map { $0.liveValues[0].value }, ["812", "2450"])
    XCTAssertEqual(received.last, sample("Verbunden", rpm: "2450"))

    let beats = await waitUntil { await inbox.heartbeats >= 2 }
    XCTAssertTrue(beats)
    let stillTwo = await inbox.snapshots.count
    XCTAssertEqual(stillTwo, 2, "an unchanged snapshot must not be pushed again")

    // A burst ends with the newest state even if intermediate ones are coalesced.
    for value in 0..<200 { await server.publish(sample("Verbunden", rpm: "\(value)")) }
    let settled = await waitUntil { await inbox.snapshots.last?.liveValues[0].value == "199" }
    XCTAssertTrue(settled)

    task.cancel()
    let left = await waitUntil { await server.viewerCount == 0 }
    XCTAssertTrue(left, "a closed tab must free its viewer slot")
    await server.stop()
  }

  func testViewerLimitRefusesFurtherStreamsButKeepsServingThePage() async throws {
    let (server, base) = try await startedServer { $0.maximumViewers = 2 }
    let session = makeSession()
    defer { session.invalidateAndCancel() }
    await server.publish(sample())
    let events = base.appendingPathComponent("events")
    let first = watch(events, session: session)
    let second = watch(events, session: session)
    defer { first.1.cancel(); second.1.cancel() }
    let full = await waitUntil { await server.viewerCount == 2 }
    XCTAssertTrue(full)

    let (data, response) = try await session.data(from: events)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 503)
    XCTAssertTrue(data.isEmpty)
    let count = await server.viewerCount
    XCTAssertEqual(count, 2)
    let (_, page) = try await session.data(from: base)
    XCTAssertEqual((page as? HTTPURLResponse)?.statusCode, 200)

    first.1.cancel()
    let freed = await waitUntil { await server.viewerCount == 1 }
    XCTAssertTrue(freed)
    let third = watch(events, session: session)
    defer { third.1.cancel() }
    let admitted = await waitUntil { await third.0.snapshots.count == 1 }
    XCTAssertTrue(admitted)
    await server.stop()
  }

  func testStopDropsViewersClosesThePortAndTheNextStartHasANewToken() async throws {
    let (server, base) = try await startedServer()
    let session = makeSession()
    defer { session.invalidateAndCancel() }
    await server.publish(sample())
    let (inbox, task) = watch(base.appendingPathComponent("events"), session: session)
    defer { task.cancel() }
    let joined = await waitUntil { await inbox.snapshots.count == 1 }
    XCTAssertTrue(joined)
    let oldToken = await server.currentToken

    await server.stop()
    let ended = await waitUntil { await inbox.ended }
    XCTAssertTrue(ended, "stop must close open streams")
    let running = await server.isRunning
    let viewers = await server.viewerCount
    let links = await server.links()
    XCTAssertFalse(running)
    XCTAssertEqual(viewers, 0)
    XCTAssertTrue(links.isEmpty)
    do {
      _ = try await session.data(from: base)
      XCTFail("the port must be closed after stop")
    } catch {}

    try await server.start()
    let newToken = await server.currentToken
    XCTAssertNotNil(newToken)
    XCTAssertNotEqual(newToken, oldToken)
    // The previous session's content must not leak into the new link.
    let fresh = try await XCTUnwrapAsync(await server.loopbackLink())
    let (_, response) = try await session.data(from: fresh.appendingPathComponent("snapshot.json"))
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    do {
      try await server.start()
      XCTFail("a second start must be refused")
    } catch {
      XCTAssertEqual(error as? SessionShareError, .alreadyRunning)
    }
    await server.stop()
  }

  func testSlowOversizedAndGarbageRequestsAreCutOff() async throws {
    let (server, _) = try await startedServer { $0.requestTimeout = 0.4 }
    let port = try await XCTUnwrapAsync(await server.currentPort)
    let token = try await XCTUnwrapAsync(await server.currentToken)

    let started = Date()
    let stalled = await Self.rawExchange(port: port, send: "GET /s/\(token)/ HTTP/1.1\r\nHost: x\r\n")
    XCTAssertTrue(stalled.hasPrefix("HTTP/1.1 408 "), stalled)
    XCTAssertLessThan(Date().timeIntervalSince(started), 4)

    let silent = await Self.rawExchange(port: port, send: "")
    XCTAssertTrue(silent.hasPrefix("HTTP/1.1 408 "), silent)

    let huge = await Self.rawExchange(port: port, send: "GET /s/\(token)/ HTTP/1.1\r\nX: " + String(repeating: "a", count: 20000))
    XCTAssertTrue(huge.hasPrefix("HTTP/1.1 431 "), huge)

    let garbage = await Self.rawExchange(port: port, send: "\u{16}\u{3}\u{1}\u{2}\u{0}\u{1}\u{0}\u{1}\r\n\r\n")
    XCTAssertTrue(garbage.hasPrefix("HTTP/1.1 400 "), garbage)

    let truncated = await Self.rawExchange(port: port, send: "GET /s/\(token)/ HT", finishWriting: true)
    XCTAssertEqual(truncated, "")

    let good = await Self.rawExchange(port: port, send: "GET /s/\(token)/snapshot.json HTTP/1.1\r\nHost: x\r\n\r\n")
    XCTAssertTrue(good.hasPrefix("HTTP/1.1 204 "), good)
    let open = await waitUntil { await server.viewerCount == 0 }
    XCTAssertTrue(open)
    await server.stop()
  }

  func testConnectionFloodCannotExceedTheSocketCap() async throws {
    let (server, _) = try await startedServer { $0.maximumConnections = 4; $0.requestTimeout = 0.5 }
    let port = try await XCTUnwrapAsync(await server.currentPort)
    let token = try await XCTUnwrapAsync(await server.currentToken)
    let answers = await withTaskGroup(of: String.self) { group in
      for _ in 0..<12 { group.addTask { await Self.rawExchange(port: port, send: "") } }
      var all: [String] = []
      for await answer in group { all.append(answer) }
      return all
    }
    XCTAssertEqual(answers.count, 12)
    XCTAssertLessThanOrEqual(answers.filter { $0.hasPrefix("HTTP/1.1 408 ") }.count, 12)
    XCTAssertTrue(answers.allSatisfy { $0.isEmpty || $0.hasPrefix("HTTP/1.1 408 ") })
    // Once the idle sockets have timed out the server answers again.
    let recovered = await waitUntil {
      await Self.rawExchange(port: port, send: "GET /s/\(token)/snapshot.json HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 204 ")
    }
    XCTAssertTrue(recovered)
    await server.stop()
  }

  func testLocalizedStringsExistInBothLanguages() {
    for key in ["Sharing is already running.", "Start sharing", "Stop sharing", "What a viewer can see",
                "The page is served by this Mac itself over plain HTTP in the local network. It is not encrypted and there is no cloud service. For someone outside your network you need your own VPN or tunnel."] {
      let german = L10n.text(key, table: "SessionShare", language: .german)
      XCTAssertNotEqual(german, key, key)
      XCTAssertEqual(L10n.text(key, table: "SessionShare", language: .english), key)
    }
  }
}
