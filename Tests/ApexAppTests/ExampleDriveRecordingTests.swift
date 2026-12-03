import Foundation
import XCTest
@testable import ApexApp

final class ExampleDriveRecordingTests: XCTestCase {
    func testExampleCycleHasCoherentMeasurementsAndAcquisitionOffsets() throws {
        let example = ExampleDriveRecording.make()
        XCTAssertTrue(example.session.isDemo)
        XCTAssertEqual(example.session.exportSource, "demo")
        XCTAssertEqual(example.session.duration, 120.07, accuracy: 0.00001)
        XCTAssertEqual(example.frames.count, 121)
        XCTAssertEqual(example.session.sampleCount, example.frames.count)
        XCTAssertEqual(example.frames.first?.values["speed"], 0)
        XCTAssertEqual(example.frames.last?.values["speed"], 0)
        XCTAssertGreaterThan(example.session.peakSpeed, 79)
        XCTAssertLessThan(example.session.peakSpeed, 83)
        XCTAssertGreaterThan(example.session.peakRPM, 2_500)
        XCTAssertLessThan(example.session.peakRPM, 4_000)
        for (index, frame) in example.frames.enumerated() {
            let measurements = try XCTUnwrap(frame.measurements)
            XCTAssertEqual(measurements.count, ExampleDriveRecording.metrics.count)
            for (offset, measurement) in measurements.enumerated() {
                let metric = ExampleDriveRecording.metrics[offset]
                XCTAssertEqual(measurement.ecu, "SIMULATOR")
                XCTAssertEqual(measurement.pid, metric.pid)
                XCTAssertEqual(measurement.unit, metric.definition.unit)
                XCTAssertEqual(measurement.value, frame.values[metric.rawValue])
                XCTAssertEqual(measurement.timestamp.timeIntervalSince(example.session.startedAt),
                    Double(index) + Double(offset) * 0.01, accuracy: 0.00001)
                XCTAssertLessThanOrEqual(measurement.timestamp, frame.timestamp)
            }
            XCTAssertTrue((69...85).contains(try XCTUnwrap(frame.values["coolant"])))
            XCTAssertTrue((14...14.4).contains(try XCTUnwrap(frame.values["voltage"])))
            if frame.values["speed"] == 0 {
                XCTAssertTrue((760...810).contains(try XCTUnwrap(frame.values["rpm"])))
            }
        }
    }

    func testExampleUsesOrdinaryJournalReviewAndCSVWithoutDuplicatingOnRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = RecordingArchive(directory: directory.appendingPathComponent("Sessions"))
        let saved = try await archive.saveExampleDriveRecording()
        let filename = try XCTUnwrap(saved.filename)
        let path = directory.appendingPathComponent("Sessions").appendingPathComponent(filename)
        let first = try Data(contentsOf: path)
        let reopened = try await archive.saveExampleDriveRecording()
        XCTAssertEqual(saved.id, reopened.id)
        XCTAssertEqual(try Data(contentsOf: path), first)
        let sessions = try await archive.list()
        XCTAssertEqual(sessions.count, 1)
        let review = try await archive.review(filename: filename)
        XCTAssertEqual(review.signals.count, 8)
        XCTAssertEqual(review.sampleCount, 121 * 8)
        XCTAssertEqual(review.recording.session.exportSource, "demo")
        let csv = directory.appendingPathComponent("example.csv")
        try await archive.exportCSV(saved, to: csv)
        let rows = try String(contentsOf: csv, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(rows.count, 1 + 121 * 8)
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0.hasSuffix(",\"demo\"") && $0.contains("\"SIMULATOR\"") })
        XCTAssertTrue(rows.contains { $0.contains("\"km/h\"") })
        XCTAssertTrue(rows.contains { $0.contains("\"rpm\"") })
    }

    func testExampleCannotReplaceARealRecordingWithTheSameIdentifier() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = RecordingArchive(directory: directory)
        var foreign = ExampleDriveRecording.make()
        foreign.session.isDemo = false
        foreign.session.vehicleName = "Customer vehicle"
        let saved = try await archive.save(session: foreign.session, frames: foreign.frames)
        let path = directory.appendingPathComponent(try XCTUnwrap(saved.filename))
        let original = try Data(contentsOf: path)
        do {
            _ = try await archive.saveExampleDriveRecording()
            XCTFail("An example must preserve an existing vehicle recording")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: path), original)
    }

    func testExampleCompletesAnInterruptedOwnCheckpoint() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = RecordingArchive(directory: directory)
        let example = ExampleDriveRecording.make()
        _ = try await archive.save(session: example.session, frames: Array(example.frames.prefix(100)))
        let saved = try await archive.saveExampleDriveRecording()
        let loaded = try await archive.load(filename: try XCTUnwrap(saved.filename))
        XCTAssertEqual(loaded.frames.count, 121)
        XCTAssertEqual(loaded.session.sampleCount, 121)
        XCTAssertEqual(loaded.session.exportSource, "demo")
    }
}
