import XCTest
@testable import ApexCore

final class MonitorTestsTests: XCTestCase {
    func testCANProtocolRequiresExactStandardProtocolIdentifier() {
        for value in ["6", "A7", "8\r>", "ATDPN\rA9\r>"] {
            XCTAssertEqual(MonitorTestDecoder.canProtocol(value), true)
        }
        for value in ["3", "A3", "A", "AA", "B"] {
            XCTAssertEqual(MonitorTestDecoder.canProtocol(value), false)
        }
        for value in ["0", "A0", "?", "ISO 15765 CAN", "A6\r3"] {
            XCTAssertNil(MonitorTestDecoder.canProtocol(value))
        }
    }

    func testCANRecordsPreserveRawUnknownScalingAndPhysicalKnownScaling() {
        let message = OBDMessage(ecu: "7E8", bytes: [0x46, 1, 5, 0x10, 0, 72, 0, 0, 0, 100, 1, 0x80, 0xF0, 0xFF, 0xFE, 0x80, 0, 0x7F, 0xFF])
        let records = MonitorTestDecoder.results(message, mid: 1)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].scaling!.value(records[0].rawValue), 0.072, accuracy: 0.0000001)
        XCTAssertEqual(records[0].scaling?.unit, "s")
        XCTAssertEqual(records[0].passed, true)
        XCTAssertNil(records[1].scaling)
        XCTAssertNil(records[1].passed)
        XCTAssertEqual(records[1].rawValue, 0xFFFE)
        XCTAssertEqual(records[1].rawMinimum, 0x8000)
        XCTAssertEqual(records[1].rawMaximum, 0x7FFF)
    }

    func testSignedUnknownAndIncompleteRecordsNeverBecomePasses() {
        let values: [(UInt8, UInt16, UInt16, UInt16)] = [
            (0x90, 0xFFFF, 0x8000, 0x7FFF),
            (0x24, 0, 0, 0),
            (0x24, 3, 0, 0xFFFF),
            (0x24, 0xFFFF, 0, 100),
            (0x10, 10, 100, 0)
        ]
        for (scaling, value, minimum, maximum) in values {
            let result = OnboardMonitorResult(ecu: "7E8", mid: 1, testID: 5, scalingID: scaling, rawValue: value, rawMinimum: minimum, rawMaximum: maximum)
            XCTAssertNil(result.passed)
        }
        let incomplete = OnboardMonitorResult(ecu: "7E8", mid: 1, testID: 5, scalingID: 0x24, rawValue: 0, rawMinimum: 0, rawMaximum: 0)
        XCTAssertTrue(incomplete.isNotCompleted)
    }

    func testTruncatedRecordsAndOtherMIDsAreExcluded() {
        XCTAssertTrue(MonitorTestDecoder.results(.init(ecu: "7E8", bytes: [0x46, 1, 5, 0x10, 0, 72, 0, 0, 0]), mid: 1).isEmpty)
        XCTAssertTrue(MonitorTestDecoder.results(.init(ecu: "7E8", bytes: [0x46, 2, 5, 0x10, 0, 72, 0, 0, 0, 100]), mid: 1).isEmpty)
        XCTAssertTrue(MonitorTestDecoder.results(.init(ecu: "7E8", bytes: [0x46, 0, 0, 0, 0, 0]), mid: 0).isEmpty)
    }

    func testDiscoveryContinuesAdvertisedBitmapsAndPreservesMonitorUnion() async throws {
        let transport = MonitorAdapter(responses: [
            "ATDPN": "A6",
            "0600": "7E8 06 46 00 80 00 00 01\r7E9 06 46 00 40 00 00 00",
            "0620": "7E8 06 46 20 80 00 00 00"
        ])
        let discovery = try await ELM327Session(transport: transport).discoverMonitorTests()
        XCTAssertEqual(discovery.state, .available)
        XCTAssertEqual(discovery.monitorIDs, [1, 2, 0x21])
        let commands = await transport.commands
        XCTAssertEqual(commands, ["ATDPN", "0600", "0620"])
    }

    func testUnsupportedProtocolDoesNotSendMode06Requests() async throws {
        let transport = MonitorAdapter(responses: ["ATDPN": "A3"])
        let discovery = try await ELM327Session(transport: transport).discoverMonitorTests()
        XCTAssertEqual(discovery.state, .unsupported)
        let commands = await transport.commands
        XCTAssertEqual(commands, ["ATDPN"])
    }

    func testNoReplyAndExplicitEmptyBitmapAreDistinct() async throws {
        let noReply = try await ELM327Session(transport: MonitorAdapter(responses: ["ATDPN": "6"])).discoverMonitorTests()
        XCTAssertEqual(noReply.state, .unavailable)
        let empty = try await ELM327Session(transport: MonitorAdapter(responses: ["ATDPN": "6", "0600": "7E8 06 46 00 00 00 00 00"])).discoverMonitorTests()
        XCTAssertEqual(empty.state, .unsupported)
    }

    func testSelectedMIDRevalidatesSupportAndReadsMultiFrameTest() async throws {
        let transport = MonitorAdapter(responses: [
            "ATDPN": "A6",
            "0600": "7E8 06 46 00 80 00 00 00",
            "0601": "7E8 10 0A 46 01 05 10 00 48\r7E8 21 00 00 00 64 00 00 00"
        ])
        let session = ELM327Session(transport: transport)
        let results = try await session.readMonitorTests(mid: 1)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.rawValue, 72)
        XCTAssertEqual(results.first?.rawMaximum, 100)
        do {
            _ = try await session.readMonitorTests(mid: 2)
            XCTFail("Unadvertised MID must be rejected")
        } catch { XCTAssertTrue(error is MonitorTestError) }
        let commands = await transport.commands
        XCTAssertFalse(commands.contains("0602"))
    }
}

private actor MonitorAdapter: ELMTransport {
    let responses: [String: String]
    var commands: [String] = []
    init(responses: [String: String]) { self.responses = responses }
    func open() async throws {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        commands.append(command)
        return responses[command, default: "NO DATA"]
    }
    func close() async {}
}
