import XCTest
import Darwin
@testable import ApexCore

final class LiveSessionTests: XCTestCase {
    func testRealTCPVehicleSessionDiscoversReadsAndReconnectsAfterPhysicalLoss() async throws {
        let adapter = try LiveAdapterFixture()
        let server = Task { try await adapter.run() }
        defer { server.cancel() }
        let transport = TCPELMTransport(host: "127.0.0.1", port: adapter.port)
        let session = ELM327Session(transport: transport)

        let initial = try await session.initialize()
        XCTAssertEqual(initial.identity.adapterName, "ELM327 v2.3")
        XCTAssertEqual(initial.identity.protocolName, "ISO 15765-4 (CAN 11/500)")
        XCTAssertEqual(initial.identity.ecuAddresses, ["7E8", "7E9"])
        XCTAssertEqual(initial.identity.vin, "1M8GDM9AXKP042788")
        XCTAssertEqual(initial.supportedPIDs, [0x01, 0x0C, 0x0D])
        XCTAssertEqual(initial.milOn, true)
        XCTAssertEqual(initial.reportedDTCCount, 1)
        XCTAssertEqual(initial.monitors.count, 6)
        XCTAssertTrue(initial.monitors.allSatisfy(\.complete))
        XCTAssertEqual(initial.codes.map(\.code), ["P0171", "P0300", "P0420"])
        XCTAssertEqual(initial.codes.map(\.status), [.stored, .pending, .permanent])
        XCTAssertTrue(DiagnosticStatus.allCases.allSatisfy { initial.diagnosticsAvailability[$0] == true })

        let measured = try await session.poll()
        XCTAssertEqual(measured.readings.count, 2)
        XCTAssertEqual(measured.readings.first { $0.definition.id == 0x0C }?.value, 3000)
        XCTAssertEqual(measured.readings.first { $0.definition.id == 0x0C }?.ecu, "7E8")
        XCTAssertEqual(measured.readings.first { $0.definition.id == 0x0D }?.value, 88)
        XCTAssertEqual(measured.readings.first { $0.definition.id == 0x0D }?.ecu, "7E9")

        let refreshed = try await session.refreshDiagnostics()
        XCTAssertEqual(refreshed.codes, initial.codes)
        XCTAssertEqual(refreshed.readings, measured.readings)

        await adapter.trace.disconnectNextRequest()
        do {
            _ = try await session.poll()
            XCTFail("Removing the adapter must fail the active wire request")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }

        // The same session and transport can reopen after a physical connection loss.
        let reconnected = try await session.initialize()
        XCTAssertEqual(reconnected.identity, initial.identity)
        XCTAssertTrue(reconnected.readings.isEmpty)
        let secondReadout = try await session.poll()
        XCTAssertEqual(secondReadout.readings.map(\.value), measured.readings.map(\.value))
        await session.close()

        let commands = await adapter.trace.commands
        let initialization = ["ATZ", "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0", "0100", "ATDP", "0902", "0900", "0101", "03", "07", "0A"]
        XCTAssertEqual(commands, initialization + ["010C", "010D", "0101", "03", "07", "0A", "010C"] + initialization + ["010C", "010D"])
        XCTAssertTrue(commands.allSatisfy(AdapterCommandPolicy.allows))
        XCTAssertFalse(commands.contains("04"))
        let connections = await adapter.trace.connectionCount
        XCTAssertEqual(connections, 2)
        server.cancel()
        do { try await server.value } catch { XCTAssertTrue(error is CancellationError) }
    }
}

private actor LiveWireTrace {
    private(set) var commands: [String] = []
    private(set) var connectionCount = 0
    private var shouldDisconnect = false

    func connected() { connectionCount += 1 }
    func disconnectNextRequest() { shouldDisconnect = true }
    func received(_ command: String) -> Bool {
        commands.append(command)
        let disconnect = shouldDisconnect
        shouldDisconnect = false
        return disconnect
    }
}

/// A separate TCP peer exercises the actual transport, framing, and session engine together.
private final class LiveAdapterFixture: Sendable {
    let port: UInt16
    let trace = LiveWireTrace()
    private let listener: Int32

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard socket >= 0 else { throw TransportError.unavailable("Unable to create the loopback adapter") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, listen(socket, 2) == 0, fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(socket)
            throw TransportError.unavailable("Unable to listen for the loopback adapter")
        }
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(socket, $0, &size) }
        }
        listener = socket
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit { Darwin.close(listener) }

    func run() async throws {
        while true {
            try Task.checkCancellation()
            let client = accept(listener, nil, nil)
            if client < 0 {
                try await Task.sleep(for: .milliseconds(2))
                continue
            }
            await trace.connected()
            do { try await handle(client) }
            catch {
                Darwin.close(client)
                throw error
            }
            Darwin.close(client)
        }
    }

    private func handle(_ client: Int32) async throws {
        _ = fcntl(client, F_SETFL, O_NONBLOCK)
        var enabled: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var pending: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 256)
        while true {
            try Task.checkCancellation()
            let count = Darwin.read(client, &buffer, buffer.count)
            if count == 0 { return }
            if count < 0 {
                guard errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR else { return }
                try await Task.sleep(for: .milliseconds(2))
                continue
            }
            pending.append(contentsOf: buffer.prefix(count))
            while let delimiter = pending.firstIndex(of: 13) {
                let command = String(decoding: pending[..<delimiter], as: UTF8.self)
                pending.removeFirst(delimiter + 1)
                if await trace.received(command) { return }
                let response = Self.responses[command] ?? "?\r"
                try await writeResponse(response + ">", to: client)
            }
        }
    }

    private func writeResponse(_ response: String, to descriptor: Int32) async throws {
        let bytes = Array(response.utf8)
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            let length = min(11, bytes.count - offset)
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), length)
            }
            if written > 0 { offset += written }
            else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                try await Task.sleep(for: .milliseconds(2))
            } else { throw TransportError.disconnected }
            await Task.yield()
        }
    }

    private static let responses: [String: String] = [
        "ATZ": "ATZ\rELM327 v2.3\r",
        "ATE0": "OK\r", "ATL0": "OK\r", "ATS1": "OK\r", "ATH1": "OK\r", "ATSP0": "OK\r",
        "ATDP": "ISO 15765-4 (CAN 11/500)\r",
        "0100": "SEARCHING...\r7E8 06 41 00 80 10 00 00\r7E9 06 41 00 00 08 00 00\r",
        "0900": "7E8 06 49 00 40 00 00 00\r",
        "0902": "7E8 10 14 49 02 01 31 4D 38\r7E9 10 14 49 02 01 57 56 57\r7E8 21 47 44 4D 39 41 58 4B\r7E9 21 5A 5A 5A 31 4A 5A 58\r7E8 22 50 30 34 32 37 38 38\r7E9 22 57 30 30 30 30 30 31\r",
        "0101": "7E8 06 41 01 81 07 21 00\r7E9 06 41 01 00 04 00 00\r",
        "010C": "7E8 04 41 0C 2E E0\r",
        "010D": "7E9 03 41 0D 58\r",
        "03": "7E8 04 43 01 01 71\r7E9 02 43 00\r",
        "07": "7E8 04 47 01 03 00\r",
        "0A": "7E8 04 4A 01 04 20\r"
    ]
}
