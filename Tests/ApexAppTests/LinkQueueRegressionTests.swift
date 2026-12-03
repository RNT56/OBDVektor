import ApexCore
import Foundation
import XCTest
@testable import ApexApp

/// Regressions from the review: work queued for the adapter must always get an answer.
@MainActor
final class LinkQueueRegressionTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-queue-\(UUID().uuidString)")
        suiteName = "vector.tests.queue.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
    private func liveStore(protocolReply: String) async throws -> Workbench {
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("S")), telemetryPreferences: defaults,
                              auditLog: WriteAuditLog(directory: root.appendingPathComponent("A")), codingStore: CodingBackupStore(directory: root.appendingPathComponent("C")), definitionsDirectory: nil)
        store.connect(using: QueueAdapter(protocolReply: protocolReply))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while store.status != .live {
            guard ContinuousClock.now < deadline else { XCTFail("Never connected"); break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return store
    }
    func testSweepOnAVehicleWithoutElevenBitCANFailsInsteadOfWaitingForever() async throws {
        let store = try await liveStore(protocolReply: "A3")
        defer { store.shutdown() }
        let result = await outcome(within: 8) {
            try await store.runProfileBoundedSweep(moduleAddress: .init(request: 0x7E0, response: 0x7E8), service: .uds22, start: 0xF400, end: 0xF402, samplesPerHit: 1)
        }
        guard case .failure(let error)? = result else { return XCTFail("The sweep did not report why it could not run: \(String(describing: result))") }
        XCTAssertTrue(error is ModuleScanError, "\(error)")
        XCTAssertEqual(store.status, .live, "A refused sweep must not end the connection")
    }

    func testEveryQueuedRequestRunsInOrder() async throws {
        let store = try await liveStore(protocolReply: "A6")
        defer { store.shutdown() }
        let order = OrderBox()
        async let first = outcome(within: 8) { try await store.withActiveDiagnosticLink { _ in await order.append(1); return 1 } }
        async let second = outcome(within: 8) { try await store.withActiveDiagnosticLink { _ in await order.append(2); return 2 } }
        async let third = outcome(within: 8) { try await store.withActiveDiagnosticLink { _ in await order.append(3); return 3 } }
        let results = await [first, second, third]
        XCTAssertEqual(results.compactMap { try? $0?.get() }.sorted(), [1, 2, 3])
        let ran = await order.values
        XCTAssertEqual(ran.sorted(), [1, 2, 3])
    }

    func testDisconnectingAnswersQueuedRequests() async throws {
        let store = try await liveStore(protocolReply: "A6")
        // Pausing does not stop the loop, so hold it busy with a long request first.
        async let blocked = outcome(within: 8) { try await store.withActiveDiagnosticLink { _ in try await Task.sleep(for: .seconds(2)); return 0 } }
        try await Task.sleep(for: .milliseconds(400))
        async let waiting = outcome(within: 8) { try await store.withActiveDiagnosticLink { _ in 1 } }
        try await Task.sleep(for: .milliseconds(200))
        store.disconnect()
        let second = await waiting
        guard case .failure(let error)? = second else { return XCTFail("The queued request was left waiting: \(String(describing: second))") }
        XCTAssertEqual(error as? TransportError, .disconnected)
        _ = await blocked
        store.shutdown()
    }

    func testRequestsWithoutAConnectionAreRefusedAtOnce() async {
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("S")), telemetryPreferences: defaults, definitionsDirectory: nil)
        defer { store.shutdown() }
        let result = await outcome(within: 3) { try await store.withActiveDiagnosticLink { _ in 1 } }
        guard case .failure(let error)? = result else { return XCTFail("Expected a refusal") }
        XCTAssertEqual(error as? TransportError, .notConnected)
    }
}

/// The outcome of `work`, or nil when it is still running after `seconds`.
@MainActor
private func outcome<T: Sendable>(within seconds: Double, _ work: @escaping @MainActor @Sendable () async throws -> T) async -> Result<T, any Error>? {
    let box = OutcomeBox<T>()
    Task { @MainActor in
        do { await box.set(.success(try await work())) } catch { await box.set(.failure(error)) }
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while ContinuousClock.now < deadline {
        if let value = await box.value { return value }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return await box.value
}

private actor OutcomeBox<T: Sendable> {
    var value: Result<T, any Error>?
    func set(_ result: Result<T, any Error>) { value = result }
}
private actor OrderBox {
    var values: [Int] = []
    func append(_ value: Int) { values.append(value) }
}

private actor QueueAdapter: ELMTransport {
    let protocolReply: String
    var header: UInt16 = 0x7DF
    init(protocolReply: String) { self.protocolReply = protocolReply }
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        if command == "ATZ" { return "ELM327 v1.5" }
        if command == "ATDPN" { return protocolReply }
        if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
        if command.hasPrefix("AT") { return "OK" }
        if header == 0x7DF { return command == "0100" ? "7E8 06 41 00 00 10 00 00" : "NO DATA" }
        return "NO DATA"
    }
}
