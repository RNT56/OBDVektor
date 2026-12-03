import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class CaptureReplayWorkbenchTests: XCTestCase {
    func testLiveCaptureReopensThroughNormalProgressiveStartupAndFinishes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = RecordingArchive(directory: root.appendingPathComponent("Sessions"))
        let suite = "VectorOrderedReplayTests-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let live = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        let playback = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        defer {
            live.shutdown()
            playback.shutdown()
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        await live.adapterJournal.start()
        live.connect(using: OrderedReplayAdapter())
        try await waitUntil { (live.readings[.rpm] ?? 0) >= 2200 }
        await live.adapterJournal.stop()
        let data = try await live.adapterJournal.exportData(format: .vector)
        let document = try AdapterCaptureDocument.importData(data)
        let rpmResponses = document.entries.filter { $0.request == "010C" }
        XCTAssertGreaterThanOrEqual(rpmResponses.count, 3)
        let expected = try XCTUnwrap(rpmResponses.last)
        let expectedMessage = try XCTUnwrap(OBDDecoder.messages(expected.response).first)
        let expectedValue = try XCTUnwrap(OBDDecoder.value(pid: 0x0C, data: Array(expectedMessage.bytes.dropFirst(2))))
        live.disconnect()

        let replay = try ReplayELMTransport(document: document)
        XCTAssertEqual(replay.mode, .ordered)
        XCTAssertTrue(replay.includesInitialization)
        playback.connect(using: replay, replay: true)
        try await waitUntil { playback.status != .connecting && playback.status != .live }
        XCTAssertEqual(playback.status, .disconnected)
        XCTAssertEqual(playback.readings[.rpm], expectedValue)
        XCTAssertTrue(playback.isReplay)
        XCTAssertGreaterThanOrEqual(playback.history[.rpm]?.count ?? 0, 3)
        XCTAssertEqual(playback.statusMessage, try XCTUnwrap(AdapterReplayError.completed.errorDescription))
    }

    func testMidSessionCaptureExplainsHowToUseExploratoryReplay() async throws {
        let document = try AdapterCaptureDocument(entries: [
            .init(request: "010C", response: "41 0C 1F 40", duration: 0.001)
        ])
        let suite = "VectorMidSessionReplayTests-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences)
        defer {
            store.shutdown()
            preferences.removePersistentDomain(forName: suite)
        }
        store.connect(using: try ReplayELMTransport(document: document), replay: true)
        try await waitUntil { store.status == .failed }
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertEqual(store.statusMessage, try XCTUnwrap(AdapterReplayError.missingInitialization.errorDescription))
        let looping = try ReplayELMTransport(document: document, mode: .looping)
        store.connect(using: looping, replay: true)
        try await waitUntil { store.readings[.rpm] == 2000 }
        XCTAssertEqual(store.status, .live)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Replay did not reach the expected application state")
    }

    func testRecordedDriveSurvivesReopeningAndExportsTheReplayedSamples() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "OBDVektorReplayRecording.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        func workbench(_ archive: RecordingArchive) -> Workbench {
            Workbench(startInDemo: false, recordingArchive: archive,
                      telemetryPreferences: preferences, caseArchive: .init(directory: directory.appendingPathComponent("Cases")))
        }
        let capture = workbench(RecordingArchive(directory: directory))
        defer {
            capture.shutdown()
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let document = try AdapterCaptureDocument(entries: [
            .init(request: "010C", response: "7E8 04 41 0C 1F 40", duration: 0.001)
        ])
        capture.connect(using: try ReplayELMTransport(document: document, mode: .looping), replay: true)
        try await waitUntil { capture.readings[.rpm] == 2000 }
        capture.toggleRecording()
        let previous = capture.history[.rpm]?.last?.timestamp
        try await waitUntil { capture.history[.rpm]?.last?.timestamp != previous }
        capture.toggleRecording()
        await capture.flushRecordings()
        let saved = try XCTUnwrap(capture.sessions.first)
        capture.disconnect()

        let archive = RecordingArchive(directory: directory)
        let reopened = workbench(archive)
        defer { reopened.shutdown() }
        try await waitUntil { reopened.sessions.contains { $0.id == saved.id } }
        WorkbenchDestination.recording(saved.id).open(in: reopened)
        XCTAssertEqual(reopened.selectedPage, .sessions)
        reopened.reviewRecording(saved)
        let review = try await reopened.loadRecordingReview(try XCTUnwrap(reopened.reviewSession))
        XCTAssertGreaterThan(review.sampleCount, 0)
        XCTAssertEqual(review.recording.session.exportSource, "replay")
        XCTAssertTrue(review.signals.contains { $0.pid == 0x0C && $0.streams.contains { $0.ecu == "7E8" } })
        let csv = directory.appendingPathComponent("review.csv")
        try await archive.exportCSV(saved, to: csv)
        let exported = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(exported.contains("7E8"))
        XCTAssertTrue(exported.contains("replay"))
        let damaged = directory.appendingPathComponent(UUID().uuidString + ".vectorlog")
        try Data("damaged\n".utf8).write(to: damaged)
        await reopened.refreshSessions()
        XCTAssertEqual(reopened.sessions.map(\.id), [saved.id])
        XCTAssertEqual(reopened.unreadableRecordingCount, 1)
        try FileManager.default.removeItem(at: damaged)
        try await archive.delete(saved)
        await reopened.refreshSessions()
        XCTAssertTrue(reopened.sessions.isEmpty)
        XCTAssertEqual(reopened.unreadableRecordingCount, 0)
    }
}

private actor OrderedReplayAdapter: ELMTransport {
    private var rpm = 1900
    func open() async throws { }
    func close() async { }
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        switch command {
        case "ATZ": return "ELM327 v2.3"
        case "ATDP": return "ISO 15765-4 (CAN 11/500)"
        case "0100": return "7E8 06 41 00 00 10 00 00"
        case "010C":
            rpm += 100
            return String(format: "7E8 04 41 0C %02X %02X", (rpm * 4) >> 8, (rpm * 4) & 255)
        default: return command.hasPrefix("AT") ? "OK" : "NO DATA"
        }
    }
}
