import XCTest
import ApexCore
@testable import ApexApp

@MainActor
final class ProgressiveConnectionTests: XCTestCase {
    func testRealConnectionPublishesAndRecordsFirstResponseBeforeLaterFailure() async throws {
        let suite = "VectorProgressiveConnectionTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = RecordingArchive(directory: directory)
        let store = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        let transport = ProgressiveConnectionTransport()
        defer {
            store.shutdown()
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        store.connect(using: transport)
        try await waitUntil { store.status == .live }
        store.toggleRecording()
        await transport.releaseRPM()
        try await waitUntil { store.readings[.rpm] == 2000 }
        XCTAssertEqual(store.history[.rpm]?.count, 1)
        let commands = await transport.commands
        XCTAssertFalse(commands.contains("0902"))
        XCTAssertFalse(commands.contains("03"))
        await transport.failSpeed()
        try await waitUntil { store.status == .failed }
        await store.flushRecordings()
        let saved = try XCTUnwrap(store.sessions.first)
        let loaded = try await archive.load(filename: XCTUnwrap(saved.filename))
        let measurements = loaded.frames.flatMap { $0.measurements ?? [] }
        XCTAssertEqual(measurements.count, 1)
        XCTAssertEqual(measurements.first?.value, 2000)
        XCTAssertEqual(measurements.first?.ecu, "7E8")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "The connection did not reach its expected state")
    }
}

private actor ProgressiveConnectionTransport: ELMTransport {
    private(set) var commands: [String] = []
    private var rpmReleased = false
    private var speedFailed = false
    private var rpmContinuation: CheckedContinuation<String, any Error>?
    private var speedContinuation: CheckedContinuation<String, any Error>?

    func open() async throws {}
    func close() async {
        rpmContinuation?.resume(throwing: TransportError.disconnected)
        rpmContinuation = nil
        speedContinuation?.resume(throwing: TransportError.disconnected)
        speedContinuation = nil
    }
    func releaseRPM() {
        rpmReleased = true
        rpmContinuation?.resume(returning: "7E8 04 41 0C 1F 40\r>")
        rpmContinuation = nil
    }
    func failSpeed() {
        speedFailed = true
        speedContinuation?.resume(throwing: TransportError.timedOut)
        speedContinuation = nil
    }
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        commands.append(command)
        switch command {
        case "ATZ": return "ELM327 v2.3\r>"
        case "0100": return "7E8 06 41 00 00 18 00 00\r>"
        case "010C":
            if rpmReleased { return "7E8 04 41 0C 1F 40\r>" }
            return try await withCheckedThrowingContinuation { rpmContinuation = $0 }
        case "010D":
            if speedFailed { throw TransportError.timedOut }
            return try await withCheckedThrowingContinuation { speedContinuation = $0 }
        default:
            if command.hasPrefix("AT") { return "OK\r>" }
            return "NO DATA\r>"
        }
    }
}
