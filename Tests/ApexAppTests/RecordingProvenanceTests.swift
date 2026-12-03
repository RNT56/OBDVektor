import XCTest
@testable import ApexApp

final class RecordingProvenanceTests: XCTestCase {
    func testReplayProvenanceSurvivesArchiveLoadAndBothCSVMeasurementFormats() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = RecordingArchive(directory: directory.appendingPathComponent("Sessions"))
        let start = Date()
        let session = DriveSession(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(1),
                                   vehicleName: "Imported vehicle", isDemo: false, sampleCount: 2,
                                   peakRPM: 2000, peakSpeed: 0, isReplay: true)
        let frames = [
            RecordedFrame(timestamp: start, values: ["rpm": 1000], measurements: nil),
            RecordedFrame(timestamp: start.addingTimeInterval(1), values: ["rpm": 2000], measurements: [
                RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: 2000, unit: "rpm", ecu: "7E8", timestamp: start.addingTimeInterval(1))
            ])
        ]
        let saved = try await archive.save(session: session, frames: frames)
        let loaded = try await archive.load(filename: try XCTUnwrap(saved.filename))
        XCTAssertEqual(loaded.session.isReplay, true)
        XCTAssertEqual(loaded.session.exportSource, "replay")
        let output = directory.appendingPathComponent("drive.csv")
        try await archive.exportCSV(saved, to: output)
        let rows = try String(contentsOf: output, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.split(separator: ",").last, "source")
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0.hasSuffix(",\"replay\"") })
    }

    func testLegacyRecordingsRetainTheirOriginalProvenance() throws {
        var session = DriveSession(id: UUID(), startedAt: Date(), endedAt: Date(), vehicleName: "Legacy",
                                   isDemo: false, sampleCount: 0, peakRPM: 0, peakSpeed: 0)
        for isDemo in [true, false] {
            session.isDemo = isDemo
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as? [String: Any])
            object.removeValue(forKey: "isReplay")
            let loaded = try JSONDecoder().decode(DriveSession.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertNil(loaded.isReplay)
            XCTAssertEqual(loaded.exportSource, isDemo ? "demo" : "vehicle")
        }
    }
}
