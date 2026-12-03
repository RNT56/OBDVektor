import XCTest
import Darwin
import CryptoKit
@testable import ApexApp
import ApexCore

final class RecordingArchiveTests: XCTestCase {
    private func fixture() -> (URL, RecordingArchive) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OBDVektor-archive-test-\(UUID().uuidString)")
        return (root, RecordingArchive(directory: root.appendingPathComponent("Sessions")))
    }

    private func session(id: UUID = UUID(), start: Date, count: Int) -> DriveSession {
        DriveSession(id: id, startedAt: start, endedAt: start.addingTimeInterval(Double(max(count - 1, 0)) * 0.125),
                     vehicleName: "Test vehicle", isDemo: false, sampleCount: count, peakRPM: 4000, peakSpeed: 90, filename: nil)
    }

    private func frame(at timestamp: Date, value: Double = 2000) -> RecordedFrame {
        RecordedFrame(timestamp: timestamp, values: ["rpm": value], measurements: [
            RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: value, unit: "rpm", ecu: "7E8", timestamp: timestamp),
            RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: value + 100, unit: "rpm", ecu: "7E9", timestamp: timestamp.addingTimeInterval(0.002))
        ])
    }

    func testIncrementalCheckpointsAreAppendOnlyAndPreserveSubsecondsAndAllECUs() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000.123456)
        var frames = (0..<20).map { frame(at: start.addingTimeInterval(Double($0) * 0.125)) }
        var drive = session(start: start, count: frames.count)
        drive = try await archive.save(session: drive, frames: frames)
        let url = root.appendingPathComponent("Sessions/\(try XCTUnwrap(drive.filename))")
        let first = try Data(contentsOf: url)
        frames.append(frame(at: start.addingTimeInterval(2.5), value: 2500))
        drive.endedAt = frames.last!.timestamp
        drive.sampleCount = frames.count
        _ = try await archive.save(session: drive, frames: frames)
        let second = try Data(contentsOf: url)
        XCTAssertTrue(second.starts(with: first))
        XCTAssertGreaterThan(second.count, first.count)
        _ = try await archive.save(session: drive, frames: frames)
        XCTAssertEqual(try Data(contentsOf: url), second, "Retrying an acknowledged checkpoint must not duplicate samples")
        let restored = try await archive.load(filename: try XCTUnwrap(drive.filename))
        XCTAssertEqual(restored.frames.count, 21)
        XCTAssertEqual(restored.frames[0].timestamp.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 0.000001)
        XCTAssertEqual(restored.frames[0].measurements?.map(\.ecu), ["7E8", "7E9"])
        XCTAssertEqual(restored.frames[0].measurements?[1].timestamp.timeIntervalSince(start) ?? 0, 0.002, accuracy: 0.000001)
        let filePermissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        let directoryPermissions = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(filePermissions?.intValue, 0o600)
        XCTAssertEqual(directoryPermissions?.intValue, 0o700)
    }

    func testInterruptedTailLoadsPreviousCheckpointAndRecoversOnNextSave() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000.125)
        var frames = [frame(at: start)]
        let drive = try await archive.save(session: session(start: start, count: 1), frames: frames)
        let filename = try XCTUnwrap(drive.filename)
        let url = root.appendingPathComponent("Sessions/\(filename)")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"payload\":\"interrupted".utf8))
        try handle.close()
        let prior = try await archive.load(filename: filename)
        XCTAssertEqual(prior.frames.count, 1)
        frames.append(frame(at: start.addingTimeInterval(0.125)))
        _ = try await archive.save(session: drive, frames: frames)
        let recovered = try await archive.load(filename: filename)
        XCTAssertEqual(recovered.frames.count, 2)
        XCTAssertEqual(recovered.session.sampleCount, 2)
    }

    func testLibraryReflectsExternalAppendsAndRejectsSameLengthCorruptionAfterListing() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("Sessions")
        let other = RecordingArchive(directory: directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = frame(at: start, value: 1200)
        let saved = try await archive.save(session: session(start: start, count: 1), frames: [first])
        let initial = try await archive.list()
        XCTAssertEqual(initial.first?.peakRPM, 1200)
        let frames = [first, frame(at: start.addingTimeInterval(1), value: 2400)]
        _ = try await other.save(session: saved, frames: frames)
        let updated = try await archive.list()
        XCTAssertEqual(updated.first?.sampleCount, 2)
        XCTAssertEqual(updated.first?.peakRPM, 2400)
        XCTAssertEqual(updated.first?.endedAt, frames.last?.timestamp)

        let url = directory.appendingPathComponent(try XCTUnwrap(saved.filename))
        var bytes = try Data(contentsOf: url)
        let marker = try XCTUnwrap(bytes.range(of: Data(#""sha256":""#.utf8)))
        bytes[marker.upperBound] = bytes[marker.upperBound] == 48 ? 49 : 48
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        try bytes.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        let afterCorruption = try await archive.list()
        XCTAssertTrue(afterCorruption.isEmpty)
        do {
            _ = try await other.save(session: saved, frames: frames + [frame(at: start.addingTimeInterval(2))])
            XCTFail("An identical file size cannot establish a trusted append checkpoint")
        } catch {}
    }

    func testEmptyJournalCanBeReopenedAndThenExtended() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let saved = try await archive.save(session: session(start: start, count: 0), frames: [])
        let filename = try XCTUnwrap(saved.filename)
        let empty = try await archive.load(filename: filename)
        XCTAssertEqual(empty.session.sampleCount, 0)
        _ = try await archive.save(session: saved, frames: [frame(at: start)])
        let extended = try await archive.load(filename: filename)
        XCTAssertEqual(extended.frames.count, 1)
    }

    func testRejectedCheckpointPreservesDurableDataAndAllowsRetry() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let original = [frame(at: start)]
        let drive = try await archive.save(session: session(start: start, count: 1), frames: original)
        let filename = try XCTUnwrap(drive.filename)
        let url = root.appendingPathComponent("Sessions/\(filename)")
        let durable = try Data(contentsOf: url)
        do {
            _ = try await archive.save(session: drive, frames: original + [frame(at: start.addingTimeInterval(1), value: .nan)])
            XCTFail("Nonfinite measurements must be rejected")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: url), durable)
        _ = try await archive.save(session: drive, frames: original + [frame(at: start.addingTimeInterval(1), value: 2100)])
        let retried = try await archive.load(filename: filename)
        XCTAssertEqual(retried.frames.count, 2)
    }

    func testChecksumsRejectCorruptedCompletedRecords() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let drive = try await archive.save(session: session(start: start, count: 1), frames: [frame(at: start)])
        let filename = try XCTUnwrap(drive.filename)
        let url = root.appendingPathComponent("Sessions/\(filename)")
        let line = try Data(contentsOf: url)
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
        record["sha256"] = String(repeating: "0", count: 64)
        var changed = try JSONSerialization.data(withJSONObject: record)
        changed.append(0x0A)
        try changed.write(to: url)
        do {
            _ = try await archive.load(filename: filename)
            XCTFail("A completed record with an incorrect checksum must fail validation")
        } catch { }
    }

    func testPathsAndSymbolicLinksCannotEscapeTheLibrary() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date()
        let drive = try await archive.save(session: session(start: start, count: 1), frames: [frame(at: start)])
        do {
            _ = try await archive.load(filename: "../\(try XCTUnwrap(drive.filename))")
            XCTFail("Path traversal must fail")
        } catch { }
        let outside = root.appendingPathComponent("outside.json")
        try Data("private".utf8).write(to: outside)
        let linkedID = UUID()
        let linked = root.appendingPathComponent("Sessions/\(linkedID.uuidString).vectorlog")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside)
        do {
            _ = try await archive.load(filename: linked.lastPathComponent)
            XCTFail("Symbolic-link reads must fail")
        } catch { }
        do {
            _ = try await archive.save(session: session(id: linkedID, start: start, count: 1), frames: [frame(at: start)])
            XCTFail("Symbolic-link writes must fail")
        } catch { }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "private")
    }

    func testExistingParentPermissionsArePreservedAndSpecialFilesAreRejected() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let start = Date()
        _ = try await archive.save(session: session(start: start, count: 1), frames: [frame(at: start)])
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o755)
        let id = UUID()
        let fifo = root.appendingPathComponent("Sessions/\(id.uuidString).vectorlog")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        do {
            _ = try await archive.save(session: session(id: id, start: start, count: 1), frames: [frame(at: start)])
            XCTFail("Special files must fail without blocking the archive actor")
        } catch { }
        do {
            _ = try await archive.load(filename: fifo.lastPathComponent)
            XCTFail("Special-file reads must fail")
        } catch { }
    }

    func testCSVIncludesEveryECUSampleAndFractionalTimestamp() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000.125)
        let frames = (0..<4).map { frame(at: start.addingTimeInterval(Double($0) * 0.125), value: Double(2000 + $0)) }
        let drive = try await archive.save(session: session(start: start, count: frames.count), frames: frames)
        let destination = root.appendingPathComponent("export.csv")
        try await archive.exportCSV(drive, to: destination)
        let csv = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertEqual(csv.split(separator: "\n").count, 9)
        XCTAssertTrue(csv.contains("\"7E8\""))
        XCTAssertTrue(csv.contains("\"7E9\""))
        XCTAssertTrue(csv.contains(".125Z"))
        XCTAssertTrue(csv.contains("\"2103.0\""))
        try await archive.exportCSV(drive, to: destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), csv)
    }

    func testLegacyJSONRemainsReadableReviewableAndExportable() async throws {
        struct Legacy: Encodable { var version = 1; var session: DriveSession; var frames: [RecordedFrame] }
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var drive = session(start: start, count: 1)
        drive.filename = "\(drive.id.uuidString).json"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(Legacy(session: drive, frames: [RecordedFrame(timestamp: start, values: ["rpm": 1234], measurements: nil)]))
        try data.write(to: folder.appendingPathComponent(drive.filename!))
        let restored = try await archive.load(filename: drive.filename!)
        XCTAssertEqual(restored.frames[0].values["rpm"], 1234)
        let review = try await archive.review(filename: drive.filename!)
        XCTAssertEqual(review.sampleCount, 1)
        XCTAssertEqual(review.signals.first?.streams.first?.ecu, "Primary")
        let destination = root.appendingPathComponent("legacy.csv")
        try await archive.exportCSV(drive, to: destination)
        XCTAssertTrue(try String(contentsOf: destination, encoding: .utf8).contains("\"1234.0\""))
    }

    func testCustomChannelsStayDistinctFromStandardAndPreserveUnitsAndECUs() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000.125)
        let coolant = try XCTUnwrap(MetricDefinition.catalog.first { $0.id == 0x05 })
        let sensorID = UUID()
        let first = try CustomSensorDefinition(id: sensorID, name: "Auxiliary resistance", pid: 0x05, unit: "kΩ")
        let second = try CustomSensorDefinition(name: "Second resistance", pid: 0x05, unit: "kΩ")
        let revision = try CustomSensorDefinition(id: sensorID, name: first.name, pid: 0x05, unit: "V")
        let measurements = [
            RecordedMeasurement(MetricReading(definition: coolant, value: 90, timestamp: start, ecu: "7E8")),
            RecordedMeasurement(CustomSensorReading(definition: first, value: 1.25, ecu: "7E8", timestamp: start)),
            RecordedMeasurement(CustomSensorReading(definition: first, value: 2, ecu: "7E9", timestamp: start)),
            RecordedMeasurement(CustomSensorReading(definition: second, value: 9, ecu: "7E8", timestamp: start))
        ]
        let frames = [
            RecordedFrame(timestamp: start, values: ["coolant": 90], measurements: measurements),
            RecordedFrame(timestamp: start.addingTimeInterval(0.125), values: [:], measurements: [
                RecordedMeasurement(CustomSensorReading(definition: revision, value: 0.75, ecu: "7E8", timestamp: start.addingTimeInterval(0.123)))
            ])
        ]
        let drive = try await archive.save(session: session(start: start, count: frames.count), frames: frames)
        let filename = try XCTUnwrap(drive.filename)
        let loaded = try await archive.load(filename: filename)
        XCTAssertNil(loaded.frames[0].measurements?[0].customSensorID)
        XCTAssertEqual(loaded.frames[0].measurements?[1].customSensorID, sensorID)
        XCTAssertEqual(loaded.frames[1].measurements?[0].unit, "V")
        let review = try await archive.review(filename: filename)
        XCTAssertEqual(review.sampleCount, 5)
        XCTAssertEqual(review.signals.count, 4)
        XCTAssertEqual(Set(review.signals.map(\.id)).count, 4)
        let standard = try XCTUnwrap(review.signals.first { $0.customSensorID == nil })
        XCTAssertEqual(standard.standardMetric, .coolant)
        XCTAssertEqual(standard.streams[0].samples[0].value, 90)
        let custom = try XCTUnwrap(review.signals.first { $0.customSensorID == sensorID && $0.unit == "kΩ" })
        XCTAssertEqual(custom.name, first.name)
        XCTAssertEqual(Set(custom.streams.map(\.ecu)), ["7E8", "7E9"])
        XCTAssertNil(custom.standardMetric, "Custom values must bypass the standard PID's SI/US conversion")
        XCTAssertTrue(custom.pickerTitle.contains("kΩ"))
        XCTAssertTrue(custom.pickerTitle.contains(String(sensorID.uuidString.prefix(8))))
        let revised = try XCTUnwrap(review.signals.first { $0.customSensorID == sensorID && $0.unit == "V" })
        XCTAssertNil(revised.standardMetric)
        XCTAssertNotEqual(custom.id, revised.id, "A changed unit must start a separate chart channel")
        XCTAssertEqual(revised.streams[0].samples[0].value, 0.75)
        let exported = root.appendingPathComponent("custom.csv")
        try await archive.exportCSV(drive, to: exported)
        let csv = try String(contentsOf: exported, encoding: .utf8)
        XCTAssertTrue(csv.hasPrefix("measured_at,frame_at,ecu,pid,custom_sensor_id,signal,value,unit,source"))
        XCTAssertEqual(csv.split(separator: "\n").count, 6)
        XCTAssertTrue(csv.contains("\"\(sensorID.uuidString)\",\"Auxiliary resistance\",\"1.25\",\"kΩ\""))
        XCTAssertTrue(csv.contains("\"\(sensorID.uuidString)\",\"Auxiliary resistance\",\"0.75\",\"V\""))
        XCTAssertTrue(csv.contains("\"\(second.id.uuidString)\""))
    }

    func testVersionTwoStandardReadingsDecodeWithoutCustomIDAndAcceptNewCustomCheckpoint() async throws {
        struct OldEntry: Encodable {
            var version = 2
            var session: DriveSession
            var startIndex = 0
            var frames: [RecordedFrame]
        }
        struct OldRecord: Encodable { var payload: Data; var sha256: String }
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let start = Date(timeIntervalSince1970: 1_800_000_000.125)
        let standardFrame = frame(at: start)
        var drive = session(start: start, count: 1)
        drive.filename = "\(drive.id.uuidString).vectorlog"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let payload = try encoder.encode(OldEntry(session: drive, frames: [standardFrame]))
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("customSensorID"))
        let checksum = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        var data = try encoder.encode(OldRecord(payload: payload, sha256: checksum))
        data.append(0x0A)
        let url = folder.appendingPathComponent(try XCTUnwrap(drive.filename))
        try data.write(to: url)
        let oldReview = try await archive.review(filename: try XCTUnwrap(drive.filename))
        XCTAssertEqual(oldReview.signals.count, 1)
        XCTAssertNil(oldReview.signals[0].customSensorID)
        XCTAssertEqual(oldReview.signals[0].standardMetric, .rpm)
        let definition = try CustomSensorDefinition(name: "Pulse width", pid: 0x0C, unit: "ms")
        let customFrame = RecordedFrame(timestamp: start.addingTimeInterval(0.125), values: [:], measurements: [
            RecordedMeasurement(CustomSensorReading(definition: definition, value: 3.25, ecu: "7E8", timestamp: start.addingTimeInterval(0.125)))
        ])
        _ = try await archive.save(session: drive, frames: [standardFrame, customFrame])
        XCTAssertTrue(try Data(contentsOf: url).starts(with: data))
        let review = try await archive.review(filename: try XCTUnwrap(drive.filename))
        XCTAssertEqual(review.signals.count, 2)
        XCTAssertEqual(review.sampleCount, 3)
        XCTAssertEqual(review.signals.first { $0.customSensorID == definition.id }?.unit, "ms")
        XCTAssertNil(review.signals.first { $0.customSensorID == definition.id }?.standardMetric)
    }

    func testReviewIndexesFullResolutionAndBoundsChartVerticesWhilePreservingPeaks() async throws {
        let (root, archive) = fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000.25)
        let count = 36_000
        let frames = (0..<count).map { index in
            frame(at: start.addingTimeInterval(Double(index) * 0.125), value: index == 18_001 ? 7999 : index == 18_002 ? 1 : Double(2000 + index % 20))
        }
        let drive = try await archive.save(session: session(start: start, count: count), frames: frames)
        let review = try await archive.review(filename: drive.filename!)
        XCTAssertEqual(review.sampleCount, count * 2)
        let signal = try XCTUnwrap(review.signals.first)
        XCTAssertEqual(signal.streams.count, 2)
        let stream = try XCTUnwrap(signal.streams.first { $0.ecu == "7E8" })
        XCTAssertEqual(stream.samples.count, count)
        XCTAssertLessThanOrEqual(stream.overviewSamples.count, 900)
        XCTAssertEqual(stream.overviewSamples.map(\.value).max(), 7999)
        XCTAssertEqual(stream.overviewSamples.map(\.value).min(), 1)
        XCTAssertEqual(stream.latest(at: start.addingTimeInterval(18_001 * 0.125))?.value, 7999)
        XCTAssertNil(stream.latest(at: start.addingTimeInterval(-1)))
        let domain = start.addingTimeInterval(18_000 * 0.125)...start.addingTimeInterval(18_010 * 0.125)
        let detailed = stream.points(in: domain, fullSession: false)
        XCTAssertTrue(detailed.contains { $0.value == 7999 })
        XCTAssertLessThanOrEqual(detailed.count, 900)
    }
}
