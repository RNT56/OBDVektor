import XCTest
@testable import ApexApp

final class CodingBitEditorTests: XCTestCase {
    func testBitsToggleAndChangesAreListedExactly() {
        let original: [UInt8] = [0x01, 0x1F, 0x00, 0xA4]
        XCTAssertTrue(CodingBits.isSet(original, byte: 0, bit: 0))
        XCTAssertFalse(CodingBits.isSet(original, byte: 0, bit: 1))
        XCTAssertFalse(CodingBits.isSet(original, byte: 9, bit: 0))
        var edited = CodingBits.toggled(original, byte: 3, bit: 0)
        XCTAssertEqual(edited, [0x01, 0x1F, 0x00, 0xA5])
        edited = CodingBits.toggled(edited, byte: 1, bit: 4)
        XCTAssertEqual(edited, [0x01, 0x0F, 0x00, 0xA5])
        let changes = CodingBits.changes(from: original, to: edited)
        XCTAssertEqual(changes.map(\.byte), [1, 3])
        XCTAssertEqual(changes.map(\.bit), [4, 0])
        XCTAssertEqual(changes.map(\.set), [false, true])
        // Toggling twice restores the value, and out-of-range positions change nothing.
        XCTAssertEqual(CodingBits.toggled(CodingBits.toggled(original, byte: 2, bit: 7), byte: 2, bit: 7), original)
        XCTAssertEqual(CodingBits.toggled(original, byte: 4, bit: 0), original)
        XCTAssertEqual(CodingBits.toggled(original, byte: 0, bit: 8), original)
        XCTAssertTrue(CodingBits.changes(from: original, to: [0x01]).isEmpty)
    }

    func testDraftTextRoundTrips() {
        XCTAssertEqual(CodingBits.bytes(from: "01 1f 00 A4"), [0x01, 0x1F, 0x00, 0xA4])
        XCTAssertEqual(CodingBits.text([0x01, 0x1F, 0x00, 0xA4]), "01 1F 00 A4")
        XCTAssertNil(CodingBits.bytes(from: "01 1"))
        XCTAssertNil(CodingBits.bytes(from: "zz"))
    }
}
