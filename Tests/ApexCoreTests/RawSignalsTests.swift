import XCTest
@testable import ApexCore

final class RawSignalsTests: XCTestCase {
    func testResponsesPreserveECUDataAndExcludeWrongServicesAndParameters() {
        let response = "7E9 04 41 0C 0F A0\r7E8 04 41 0C 1A F8\r7EA 03 41 0D 50\r7EB 04 42 0C 1A F8"
        let values = RawSignalDecoder.responses(response, pid: 0x0C)
        XCTAssertEqual(values.map(\.ecu), ["7E8", "7E9"])
        XCTAssertEqual(values.first?.data, [0x1A, 0xF8])
        XCTAssertEqual(values.first?.hex, "1A F8")
        XCTAssertEqual(values.first?.decodedValue, 1726)
    }

    func testUncataloguedMultiFramePayloadIsPreserved() {
        let response = "7E8 10 0A 41 A7 01 02 03 04\r7E8 21 05 06 07 08 00 00 00"
        let values = RawSignalDecoder.responses(response, pid: 0xA7)
        XCTAssertEqual(values.first?.data, [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertNil(values.first?.decodedValue)
        XCTAssertTrue(RawSignalDecoder.responses("7E8 10 0A 41 A7 01 02 03 04", pid: 0xA7).isEmpty)
        XCTAssertTrue(RawSignalDecoder.responses("NO DATA", pid: 0xA7).isEmpty)
    }

    func testSessionRejectsUnadvertisedPIDWithoutSendingRequest() async throws {
        let transport = RawSignalAdapter()
        let session = ELM327Session(transport: transport)
        _ = try await session.initialize()
        let before = await transport.commands.count
        do {
            _ = try await session.readRawSignal(pid: 0x0D)
            XCTFail("An unadvertised parameter should be rejected")
        } catch RawSignalError.unsupportedPID(let pid) {
            XCTAssertEqual(pid, 0x0D)
        }
        let after = await transport.commands.count
        XCTAssertEqual(before, after)
        let result = try await session.readRawSignal(pid: 0x0C)
        XCTAssertEqual(result.responses.first?.decodedValue, 1726)
        XCTAssertFalse(result.simulated)
        let uncatalogued = try await session.readRawSignal(pid: 0x13)
        XCTAssertEqual(uncatalogued.responses.first?.hex, "03")
        XCTAssertNil(uncatalogued.responses.first?.decodedValue)
    }
}

private actor RawSignalAdapter: ELMTransport {
    var commands: [String] = []
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        commands.append(command)
        switch command {
        case "ATZ": return "ELM327 v2.1"
        case "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0": return "OK"
        case "0100": return "7E8 06 41 00 00 10 20 00"
        case "010C": return "7E8 04 41 0C 1A F8"
        case "0113": return "7E8 03 41 13 03"
        case "ATDP": return "ISO 15765-4 CAN"
        default: return "NO DATA"
        }
    }
}
