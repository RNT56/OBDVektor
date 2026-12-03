import XCTest
@testable import ApexCore

final class WorkshopUpgradeTests: XCTestCase {
    func testExpressionsReadIdentifiersAndLegacyAffineArchive() throws {
        let field = try CustomSensorDefinition(name: "Sensor", pid: 0x34, equation: "((A*B) - C) / (D + E)", extendedRequest: "22 12 34")
        XCTAssertEqual(field.request, "221234")
        XCTAssertEqual(field.decode([10, 4, 4, 1, 2]), 12)
        XCTAssertNil(field.decode([10, 4, 4, 0, 0]))
        XCTAssertNil(field.decode([10, 4]))
        XCTAssertTrue(field.available(on: []))
        XCTAssertEqual(try JSONDecoder().decode(CustomSensorDefinition.self, from: JSONEncoder().encode(field)), field)
        for expression in ["A*()", "A/B/C/", "A + E);", "system(A)", String(repeating: "-", count: 129)] {
            XCTAssertThrowsError(try CustomSensorDefinition(name: "x", pid: 1, equation: expression))
        }
        XCTAssertThrowsError(try CustomSensorDefinition(name: "x", pid: 1, extendedRequest: "0401"))
        let old = try CustomSensorDefinition(name: "Old", pid: 11, byteWidth: 2, scale: 0.1)
        XCTAssertEqual(try JSONDecoder().decode(CustomSensorDefinition.self, from: JSONEncoder().encode(old)).decode([0, 100]), 10)
        XCTAssertNil(ELM327Session.consoleRead("010C\r04"))
        XCTAssertNil(ELM327Session.consoleRead("ATSP6"))
        XCTAssertNil(ELM327Session.consoleRead("04"))
        XCTAssertEqual(ELM327Session.consoleRead("22 12 34"), "221234")
    }

    func testJournalWritesEachExchangeAndRecoversAfterAnIncompleteTail() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = AdapterJournal()
        try await journal.startFile(at: url)
        await journal.append(request: "0902", response: "PRIVATE")
        await journal.append(request: "010C", response: "7E8 04 41 0C 21 98", duration: 0.010)
        let bytes = try Data(contentsOf: url)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("PRIVATE"))
        XCTAssertEqual(try AdapterCaptureDocument.importData(bytes).entries.map(\.request), ["010C"])
        XCTAssertEqual(try AdapterCaptureDocument.importData(bytes + Data("{\"requ".utf8)).entries.count, 1)
        XCTAssertThrowsError(try AdapterCaptureDocument.importData(bytes + Data("oops\n".utf8)))
        await journal.stop()
    }
}
