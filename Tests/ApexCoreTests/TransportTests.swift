import XCTest
import Darwin
@testable import ApexCore

final class TransportTests: XCTestCase {
    func testReadOnlyBoundaryRejectsWritesAndCommandInjection() {
        for command in ["04", "08", "2E123400", "ATCAF0", "ATCFC0", "ATSPA", "ATSPB", "01FF1234", "090200", "020C0100", "0601FF", "ATSH123", "010C\r04", "ATZ\n04", "", "010"] {
            XCTAssertFalse(AdapterCommandPolicy.allows(command), command)
        }
        for command in ["ATZ", "ATE0", "ATSP0", "ATSTFF", "010C", "01 00", "020C00", "020C01", "050101", "03", "07", "0902", "0A"] {
            XCTAssertTrue(AdapterCommandPolicy.allows(command), command)
        }
    }

    func testTCPCollectsFragmentedResponseThroughPrompt() async throws {
        let server = try TestAdapterServer()
        let responder = Task { try await server.respond(chunks: ["010C\r", "41 0C 1A", " F8\r>"]) }
        defer { responder.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: server.port)
        try await transport.open()
        let response = try await transport.exchange("010C", timeout: .seconds(2))
        XCTAssertEqual(response, "010C\r41 0C 1A F8\r")
        let command = try await responder.value
        XCTAssertEqual(command, "010C\r")
        await transport.close()
    }

    func testTimeoutClosesStreamBeforeNextRequest() async throws {
        let server = try TestAdapterServer()
        let responder = Task { try await server.respond(chunks: [], linger: .milliseconds(500)) }
        defer { responder.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: server.port)
        try await transport.open()
        do {
            _ = try await transport.exchange("010C", timeout: .milliseconds(50))
            XCTFail("Expected response timeout")
        } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
        do {
            _ = try await transport.exchange("010D", timeout: .seconds(1))
            XCTFail("A timed-out stream must require reconnection")
        } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
        await transport.close()
    }

    func testCancellationClosesConnection() async throws {
        let server = try TestAdapterServer()
        let responder = Task { try await server.respond(chunks: [], linger: .seconds(1)) }
        defer { responder.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: server.port)
        try await transport.open()
        let request = Task { try await transport.exchange("010C", timeout: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        request.cancel()
        do {
            _ = try await request.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        do {
            _ = try await transport.exchange("010C", timeout: .seconds(1))
            XCTFail("A canceled stream must require reconnection")
        } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
        await transport.close()
    }

    func testConcurrentRequestCannotConsumeAnotherCommandsReply() async throws {
        let server = try TestAdapterServer()
        let responder = Task { try await server.respond(chunks: [], linger: .seconds(1)) }
        defer { responder.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: server.port)
        try await transport.open()
        let first = Task { try await transport.exchange("010C", timeout: .seconds(2)) }
        try await Task.sleep(for: .milliseconds(30))
        do {
            _ = try await transport.exchange("010D", timeout: .seconds(1))
            XCTFail("Concurrent requests must be rejected")
        } catch { XCTAssertEqual(error as? TransportError, .busy) }
        await transport.close()
        do {
            _ = try await first.value
            XCTFail("Closing the adapter must interrupt an in-flight request")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
    }

    func testOversizedResponseClosesConnection() async throws {
        let server = try TestAdapterServer()
        let responder = Task { try await server.respond(chunks: Array(repeating: String(repeating: "A", count: 4096), count: 17)) }
        defer { responder.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: server.port)
        try await transport.open()
        do {
            _ = try await transport.exchange("010C", timeout: .seconds(2))
            XCTFail("Expected a bounded response")
        } catch { XCTAssertEqual(error as? TransportError, .responseTooLarge) }
        await transport.close()
    }
}

private final class TestAdapterServer: Sendable {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard socket >= 0 else { throw TransportError.unavailable("Test socket failed") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(socket, 1) == 0, fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(socket)
            throw TransportError.unavailable("Test socket configuration failed")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(socket, $0, &length) }
        }
        descriptor = socket
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { Darwin.close(descriptor) }

    func respond(chunks: [String], linger: Duration = .zero) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var client: Int32 = -1
        while client < 0 {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw TransportError.timedOut }
            client = accept(descriptor, nil, nil)
            if client < 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        defer { Darwin.close(client) }
        _ = fcntl(client, F_SETFL, O_NONBLOCK)
        var enabled: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var command: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 128)
        while !command.contains(13) {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw TransportError.timedOut }
            let count = Darwin.read(client, &buffer, buffer.count)
            if count > 0 { command.append(contentsOf: buffer.prefix(count)) }
            else { try await Task.sleep(for: .milliseconds(5)) }
        }
        for chunk in chunks {
            let bytes = Array(chunk.utf8)
            _ = bytes.withUnsafeBytes { Darwin.write(client, $0.baseAddress!, bytes.count) }
            try await Task.sleep(for: .milliseconds(10))
        }
        if linger > .zero { try await Task.sleep(for: linger) }
        return String(decoding: command, as: UTF8.self)
    }
}
