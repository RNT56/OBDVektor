import Foundation
import XCTest
@testable import ApexCore

final class AutomaticSerialTests: XCTestCase {
    func testWrongBaudsCloseBeforeSuccessAndSelectedTransportForwardsCommands() async throws {
        let timedOut = SerialProbeFake(behavior: .failure(.timedOut))
        let wrongReply = SerialProbeFake(behavior: .response("ATE0\rBOOK\rOKAY\r"))
        let success = SerialProbeFake(behavior: .response("ATE0\rOK\r"))
        let factory = SerialProbeFactory(transports: [38400: timedOut, 115200: wrongReply, 9600: success])
        let transport = makeTransport(factory: factory, rates: [38400, 115200, 9600])

        try await transport.open()
        let detected = await transport.detectedBaudRate
        XCTAssertEqual(detected, 9600)
        XCTAssertEqual(factory.createdRates, [38400, 115200, 9600])
        XCTAssertEqual(factory.createdPaths, Array(repeating: "/dev/cu.selected-adapter", count: 3))
        let first = await timedOut.state
        let second = await wrongReply.state
        let selected = await success.state
        XCTAssertEqual(first.closes, 1)
        XCTAssertEqual(second.closes, 1)
        XCTAssertEqual(selected.closes, 0)
        XCTAssertEqual(first.commands, ["ATE0"])
        XCTAssertEqual(second.commands, ["ATE0"])
        XCTAssertEqual(selected.commands, ["ATE0"])
        XCTAssertEqual(first.timeouts, [.milliseconds(700)])
        XCTAssertEqual(second.timeouts, [.milliseconds(700)])
        XCTAssertEqual(selected.timeouts, [.milliseconds(700)])

        _ = try await transport.exchange("ATZ", timeout: .seconds(5))
        let forwarded = await success.state
        XCTAssertEqual(forwarded.commands, ["ATE0", "ATZ"])
        XCTAssertEqual(forwarded.timeouts.last, .seconds(5))
        await transport.close()
        await transport.close()
        let closed = await success.state
        let cleared = await transport.detectedBaudRate
        XCTAssertEqual(closed.closes, 1)
        XCTAssertNil(cleared)
        do {
            _ = try await transport.exchange("ATZ", timeout: .seconds(1))
            XCTFail("A closed automatic transport must require reopening")
        } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
    }

    func testAccessFaultStopsWithoutTryingAnotherBaud() async {
        let denied = SerialProbeFake(behavior: .response("OK\r"), openError: .unavailable("Access denied"))
        let factory = SerialProbeFactory(transports: [38400: denied])
        let transport = makeTransport(factory: factory)
        do {
            try await transport.open()
            XCTFail("Expected the serial access error")
        } catch { XCTAssertEqual(error as? TransportError, .unavailable("Access denied")) }
        let state = await denied.state
        XCTAssertEqual(factory.createdRates, [38400])
        XCTAssertEqual(state.opens, 1)
        XCTAssertEqual(state.closes, 1)
        XCTAssertTrue(state.commands.isEmpty)
    }

    func testPhysicalLossStopsWithoutTryingAnotherBaud() async {
        let disconnected = SerialProbeFake(behavior: .failure(.disconnected))
        let factory = SerialProbeFactory(transports: [38400: disconnected])
        let transport = makeTransport(factory: factory)
        do {
            try await transport.open()
            XCTFail("Expected physical connection loss")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
        let state = await disconnected.state
        XCTAssertEqual(factory.createdRates, [38400])
        XCTAssertEqual(state.closes, 1)
    }

    func testExhaustionClosesEveryCandidateAndKeepsConnectionClosed() async {
        let first = SerialProbeFake(behavior: .failure(.timedOut))
        let second = SerialProbeFake(behavior: .response("?\r"))
        let factory = SerialProbeFactory(transports: [38400: first, 115200: second])
        let transport = makeTransport(factory: factory, rates: [38400, 115200])
        do {
            try await transport.open()
            XCTFail("Unrecognized responses must exhaust the bounded baud list")
        } catch {
            guard case .unavailable = error as? TransportError else { return XCTFail("Expected adapter discovery failure") }
        }
        await transport.close()
        let firstState = await first.state
        let secondState = await second.state
        XCTAssertEqual(factory.createdRates, [38400, 115200])
        XCTAssertEqual(firstState.closes, 1)
        XCTAssertEqual(secondState.closes, 1)
        let detected = await transport.detectedBaudRate
        XCTAssertNil(detected)
    }

    func testTaskCancellationClosesProbeAndStopsDetection() async throws {
        let gate = SerialProbeGate()
        let candidate = SerialProbeFake(behavior: .suspended(gate))
        let factory = SerialProbeFactory(transports: [38400: candidate])
        let transport = makeTransport(factory: factory)
        let opening = Task { try await transport.open() }
        await gate.waitUntilEntered()
        opening.cancel()
        do {
            try await opening.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        let state = await candidate.state
        XCTAssertEqual(factory.createdRates, [38400])
        XCTAssertEqual(state.closes, 1)
        let detected = await transport.detectedBaudRate
        XCTAssertNil(detected)
    }

    func testClosingDuringProbeStopsDetectionAndRejectsConcurrentTraffic() async throws {
        let gate = SerialProbeGate()
        let candidate = SerialProbeFake(behavior: .suspended(gate))
        let factory = SerialProbeFactory(transports: [38400: candidate])
        let transport = makeTransport(factory: factory)
        let opening = Task { try await transport.open() }
        await gate.waitUntilEntered()
        do {
            try await transport.open()
            XCTFail("Expected one active detection operation")
        } catch { XCTAssertEqual(error as? TransportError, .busy) }
        do {
            _ = try await transport.exchange("ATZ", timeout: .seconds(1))
            XCTFail("Session traffic must wait for baud detection")
        } catch { XCTAssertEqual(error as? TransportError, .busy) }
        await transport.close()
        do {
            try await opening.value
            XCTFail("Closing must terminate baud detection")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
        let state = await candidate.state
        XCTAssertEqual(factory.createdRates, [38400])
        XCTAssertEqual(state.closes, 1)
        XCTAssertEqual(state.commands, ["ATE0"])
    }

    func testReopeningClosesPreviousSuccessfulConnection() async throws {
        let candidate = SerialProbeFake(behavior: .response("OK\r"))
        let factory = SerialProbeFactory(transports: [38400: candidate])
        let transport = makeTransport(factory: factory)
        try await transport.open()
        try await transport.open()
        let reopened = await candidate.state
        XCTAssertEqual(reopened.opens, 2)
        XCTAssertEqual(reopened.closes, 1)
        XCTAssertEqual(factory.createdRates, [38400, 38400])
        await transport.close()
        let closed = await candidate.state
        XCTAssertEqual(closed.closes, 2)
    }

    private func makeTransport(factory: SerialProbeFactory, rates: [Int] = [38400, 115200]) -> AutomaticSerialELMTransport {
        AutomaticSerialELMTransport(path: "/dev/cu.selected-adapter", baudRates: rates) {
            factory.make(path: $0, baudRate: $1)
        }
    }
}

private final class SerialProbeFactory: @unchecked Sendable {
    private let lock = NSLock()
    private let transports: [Int: SerialProbeFake]
    private var created: [(path: String, baudRate: Int)] = []

    init(transports: [Int: SerialProbeFake]) { self.transports = transports }

    var createdRates: [Int] { lock.withLock { created.map(\.baudRate) } }
    var createdPaths: [String] { lock.withLock { created.map(\.path) } }

    func make(path: String, baudRate: Int) -> any ELMTransport {
        lock.withLock {
            created.append((path, baudRate))
            return transports[baudRate] ?? SerialProbeFake(behavior: .failure(.unavailable("Unexpected baud probe")))
        }
    }
}

private actor SerialProbeGate {
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?

    func markEntered() {
        entered = true
        waiter?.resume()
        waiter = nil
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

private actor SerialProbeFake: ELMTransport {
    enum Behavior: Sendable {
        case response(String)
        case failure(TransportError)
        case suspended(SerialProbeGate)
    }

    struct State: Sendable {
        var opens = 0
        var closes = 0
        var commands: [String] = []
        var timeouts: [Duration] = []
    }

    private let behavior: Behavior
    private let openError: TransportError?
    private var pending: Task<String, Error>?
    private(set) var state = State()

    init(behavior: Behavior, openError: TransportError? = nil) {
        self.behavior = behavior
        self.openError = openError
    }

    func open() async throws {
        state.opens += 1
        if let openError { throw openError }
    }

    func exchange(_ command: String, timeout: Duration) async throws -> String {
        state.commands.append(command)
        state.timeouts.append(timeout)
        switch behavior {
        case .response(let response): return response
        case .failure(let error): throw error
        case .suspended(let gate):
            let task = Task<String, Error> {
                try await Task.sleep(for: .seconds(60))
                return "OK\r"
            }
            pending = task
            defer { pending = nil }
            await gate.markEntered()
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        }
    }

    func close() async {
        state.closes += 1
        pending?.cancel()
    }
}
