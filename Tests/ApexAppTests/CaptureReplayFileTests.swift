import XCTest
import ApexCore
@testable import ApexApp

final class CaptureReplayFileTests: XCTestCase {
    func testExportIsAtomicAndReadableOnlyByOwner() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("requests.json")
        try CaptureReplayFileIO.write(Data("old export".utf8), to: output)
        let document = try AdapterCaptureDocument(entries: [.init(request: "010C", response: "41 0C 00 00")])
        let data = try document.exportData(format: .obdium)
        try CaptureReplayFileIO.write(data, to: output)
        XCTAssertEqual(try CaptureReplayFileIO.read(output), data)
        let attributes = try FileManager.default.attributesOfItem(atPath: output.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["requests.json"])
    }

    func testFailedExportPreservesDestinationAndCleansTemporaryFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("requests.json")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        XCTAssertThrowsError(try CaptureReplayFileIO.write(Data("[]".utf8), to: destination))
        XCTAssertTrue(try destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["requests.json"])
    }

    func testImportRejectsOversizedFilesBeforeAllocatingTheirContents() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: output) }
        let file = try FileHandle(forWritingTo: output)
        try file.truncate(atOffset: UInt64(AdapterCaptureDocument.maximumFileBytes + 1))
        try file.close()
        XCTAssertThrowsError(try CaptureReplayFileIO.read(output)) { error in
            guard case AdapterCaptureError.oversized = error else { return XCTFail("Unexpected error \(error)") }
        }
    }
}
