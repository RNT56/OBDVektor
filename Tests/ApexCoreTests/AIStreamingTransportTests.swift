import Foundation
import os
import XCTest
@testable import ApexCore

// Leave the two live requests open. Reading the first event or stopping them cannot rely on EOF.
private final class FixtureStreamProtocol: URLProtocol, @unchecked Sendable {
    static let stopped = Notification.Name("FixtureStreamProtocol.stopped")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.lastPathComponent
        let type = path == "json" ? "application/json" : "text/event-stream; charset=utf-8"
        let status = path == "limit" ? 429 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let wire = path == "oversized" ? ": " + String(repeating: "x", count: 100) : "data: Grüße 🚗\r\n\r\n"
        let bytes = Data(wire.utf8)
        client?.urlProtocol(self, didLoad: bytes.prefix(9))
        client?.urlProtocol(self, didLoad: bytes.dropFirst(9))
        if path != "live" && path != "cancel" { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        NotificationCenter.default.post(name: Self.stopped, object: request.url)
    }
}

@MainActor
final class AIStreamingTransportTests: XCTestCase {
    private func request(_ path: String) -> URLRequest {
        URLRequest(url: URL(string: "https://api.openai.com/" + path)!, timeoutInterval: 3)
    }

    func testRealAsyncBytesDeliversACompleteEventBeforeHTTPCloses() async throws {
        let transport = SecureAIHTTPTransport(protocolClasses: [FixtureStreamProtocol.self])
        let received = OSAllocatedUnfairLock(initialState: [String]())
        try await transport.consumeEvents(request("live"), maximumBytes: 512) { event in
            received.withLock { $0.append(event) }
            return true
        }
        XCTAssertEqual(received.withLock { $0 }, ["Grüße 🚗"])
    }

    func testStopCancelsAnIdleURLSessionTaskAfterItsFirstEvent() async throws {
        let transport = SecureAIHTTPTransport(protocolClasses: [FixtureStreamProtocol.self])
        let received = OSAllocatedUnfairLock(initialState: false)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let req = request("cancel")
        let observation = NotificationCenter.default.addObserver(forName: FixtureStreamProtocol.stopped, object: nil, queue: nil) { note in
            if (note.object as? URL) == req.url { stopped.withLock { $0 = true } }
        }
        defer { NotificationCenter.default.removeObserver(observation) }
        let task = Task {
            try await transport.consumeEvents(req, maximumBytes: 512) { _ in
                received.withLock { $0 = true }
                return false
            }
        }
        defer { task.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !received.withLock({ $0 }) && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(received.withLock { $0 })
        task.cancel()
        do { try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
        let stopDeadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !stopped.withLock({ $0 }) && .now < stopDeadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(stopped.withLock { $0 })
    }

    func testUnexpectedEOFContentTypeHTTPStatusAndCommentBytes() async {
        let transport = SecureAIHTTPTransport(protocolClasses: [FixtureStreamProtocol.self])
        for (path, error): (String, AIError) in [("truncated", .outputIncomplete), ("json", .invalidResponse),
                                                 ("limit", .rateLimited), ("oversized", .responseTooLarge)] {
            do {
                try await transport.consumeEvents(request(path), maximumBytes: 64) { _ in false }
                XCTFail("Expected " + path + " to fail")
            } catch let failure as AIError {
                XCTAssertEqual(failure, error)
            } catch { XCTFail("Unexpected error \(error)") }
        }
    }
}
