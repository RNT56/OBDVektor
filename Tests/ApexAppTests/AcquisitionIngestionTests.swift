import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AcquisitionIngestionTests: XCTestCase {
    func testDemoHistorySeedingPauseAndScansDoNotInventReceivedSamples() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VectorAcquisitionTests-\(UUID().uuidString)/Sessions")
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory))
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }
        XCTAssertNil(store.lastUpdated)
        XCTAssertEqual(store.sampleRate, 0)
        store.startDemo()
        let sourceTime = try XCTUnwrap(store.rawReadings.map(\.timestamp).max())
        XCTAssertEqual(store.lastUpdated, sourceTime)
        XCTAssertEqual(store.sampleRate, 0, "Historical demo seeding has no observed acquisition interval")
        store.togglePause()
        store.scanDiagnostics()
        XCTAssertEqual(store.lastUpdated, sourceTime)
        XCTAssertEqual(store.sampleRate, 0)
        store.togglePause()
        XCTAssertEqual(store.sampleRate, 0, "Resume starts a new observed interval")
        store.disconnect()
        XCTAssertNil(store.lastUpdated)
        XCTAssertEqual(store.sampleRate, 0)
    }
}
