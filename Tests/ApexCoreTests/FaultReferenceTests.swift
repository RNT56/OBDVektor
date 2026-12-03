import XCTest
@testable import ApexCore

final class FaultReferenceTests: XCTestCase {
    func testBundledDefinitionsUseTheRequestedLanguage() throws {
        for code in ["P0420", "B0001", "C0035", "U0100"] {
            let german = try XCTUnwrap(FaultReference.shared.entry(code: code, language: .german))
            let english = try XCTUnwrap(FaultReference.shared.entry(code: code, language: .english))
            XCTAssertNotEqual(german.title, english.title)
            XCTAssertFalse(german.explanation.isEmpty)
        }
    }

    func testSupplementalManufacturerEntryAndSharedPIDIndex() throws {
        let entry = try XCTUnwrap(FaultReference.shared.entry(code: "B1200", language: .english))
        XCTAssertFalse(entry.title.isEmpty)
        XCTAssertEqual(entry.sources.first?.host, "github.com")
        XCTAssertEqual(StandardPIDReference.byPID.count, 157)
        XCTAssertEqual(StandardPIDReference.byPID.values.map(\.count).reduce(0, +), 165)
        XCTAssertEqual(OBDDecoder.value(pid: 0xA6, data: [0, 0, 0x30, 0x39]), 1234.5)
        XCTAssertNil(OBDDecoder.value(pid: 0x74, data: [0, 0x12, 0x34]))
        XCTAssertEqual(OBDDecoder.value(pid: 0x74, data: [1, 0x12, 0x34]), 4660)
        let narrow = try XCTUnwrap(CompanionSignals.fields.first { $0.pid == 0x14 })
        XCTAssertNil(narrow.decode([0, 255]))
        XCTAssertEqual(narrow.decode([0, 128]), 0)
    }

    func testFreeTextAndUnknownCodes() {
        XCTAssertFalse(FaultReference.shared.search("Lambdasonde", language: .german).isEmpty)
        XCTAssertTrue(FaultReference.shared.search("%' OR 1 = 1").isEmpty)
        XCTAssertNil(FaultReference.shared.entry(code: "XXXXX"))
    }
}
