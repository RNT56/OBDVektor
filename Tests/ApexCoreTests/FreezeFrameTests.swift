import XCTest
@testable import ApexCore

final class FreezeFrameTests: XCTestCase {
    func testArchivedFreezeFrameSeparatesReadTimeFromUnknownEventTime() throws {
        let legacy = Data(#"{"state":"captured","frames":[],"timestamp":123.5}"#.utf8)
        let frame = try JSONDecoder().decode(FreezeFrameResult.self, from: legacy)
        let encoded = try JSONEncoder().encode(frame)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(fields["retrievedAt"] as? Double, 123.5)
        XCTAssertTrue(fields["faultOccurredAt"] is NSNull)
        XCTAssertEqual(fields["readingTimestampBasis"] as? String, "retrieval")
        XCTAssertEqual(try JSONDecoder().decode(FreezeFrameResult.self, from: encoded), frame)
    }

    func testFrameNumberIsValidatedAndExcludedFromValue() {
        let response = OBDMessage(ecu: "7E8", bytes: [0x42, 0x0C, 0, 0x1A, 0xF8])
        let data = FreezeFrameDecoder.payload(response, pid: 0x0C)
        XCTAssertEqual(data, [0x1A, 0xF8])
        XCTAssertEqual(OBDDecoder.value(pid: 0x0C, data: data!), 1726)
        XCTAssertNil(FreezeFrameDecoder.payload(.init(ecu: "7E8", bytes: [0x42, 0x0C, 1, 0x1A, 0xF8]), pid: 0x0C))
        XCTAssertNil(FreezeFrameDecoder.payload(response, pid: 0x0D))
    }

    func testEmptyFrameRequiresExplicitZeroTrigger() {
        XCTAssertEqual(FreezeFrameDecoder.trigger(.init(ecu: "7E8", bytes: [0x42, 2, 0, 0, 0])), "")
        XCTAssertNil(FreezeFrameDecoder.trigger(.init(ecu: "7E8", bytes: [0x42, 2, 0, 0])))
        XCTAssertEqual(FreezeFrameDecoder.trigger(.init(ecu: "7E8", bytes: [0x42, 2, 0, 3, 1])), "P0301")
    }

    func testReadKeepsECUFramesSeparateAndRequestsOnlyAdvertisedSignals() async throws {
        let adapter = FreezeFrameAdapter(responses: [
            "020000": "7E8 07 42 00 00 40 18 00 00\r7E9 07 42 00 00 40 08 00 00",
            "020200": "7E8 05 42 02 00 03 01\r7E9 05 42 02 00 01 71",
            "020C00": "7E8 05 42 0C 00 1A F8",
            "020D00": "7E8 04 42 0D 00 50\r7E9 04 42 0D 00 28"
        ])
        let result = try await ELM327Session(transport: adapter).readFreezeFrame()
        XCTAssertEqual(result.state, .captured)
        XCTAssertEqual(result.frames.map(\.triggerCode), ["P0301", "P0171"])
        XCTAssertEqual(result.frames.first?.readings.count, 2)
        XCTAssertEqual(result.frames.last?.readings.count, 1)
        let commands = await adapter.commands
        XCTAssertEqual(Set(commands), ["020000", "020200", "020C00", "020D00"])
    }

    func testMissingBitmapFallbackRemainsScopedToTheReportingController() async throws {
        let adapter = FreezeFrameAdapter(responses: [
            "020000": "7E9 07 42 00 00 00 00 00 00",
            "020200": "7E8 05 42 02 00 03 01\r7E9 05 42 02 00 01 71",
            "020300": "7E8 05 42 03 00 02 10\r7E9 05 42 03 00 02 00",
            "020C00": "7E8 05 42 0C 00 21 98\r7E9 05 42 0C 00 21 98"
        ])
        let result = try await ELM327Session(transport: adapter).readFreezeFrame()
        XCTAssertEqual(result.frames.first?.readings.first?.value, 2150)
        XCTAssertEqual(result.frames.first?.fuelSystems.map(\.state), [.closed, .closedFault])
        XCTAssertTrue(result.frames[1].readings.isEmpty)
        XCTAssertTrue(result.frames[1].fuelSystems.isEmpty)
        let commands = await adapter.commands
        XCTAssertEqual(commands.count, 21)
    }

    func testBundledWorkshopCaptureThroughNormalDiagnostics() async throws {
        let capture = try AdapterCaptureDocument.workshopDemo()
        XCTAssertEqual(capture.entries.count, 1127)
        for omitMask in [false, true] {
            let entries = capture.entries.filter { !omitMask || !["020000", "022000", "024000"].contains($0.request) }
            let replay = try ReplayELMTransport(document: AdapterCaptureDocument(entries: entries), mode: .looping)
            let session = ELM327Session(transport: replay)
            let scan = try await session.initialize()
            XCTAssertEqual(scan.codes.count, 8)
            let saved = try await session.readFreezeFrame()
            let frame = try XCTUnwrap(saved.frames.first { $0.ecu == "7E8" && $0.triggerCode == "P0301" })
            XCTAssertEqual(frame.readings.first { $0.definition.id == 0x0C }?.value, 2150)
            XCTAssertEqual(frame.readings.first { $0.definition.id == 0x0D }?.value, 72)
            XCTAssertEqual(frame.fuelSystems.first?.state, .closed)
            await session.close()
        }
        let legacy = Data(#"{"ecu":"7E8","triggerCode":"P0301","readings":[],"supportedPIDs":[]}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(FreezeFrameSnapshot.self, from: legacy).fuelSystems.isEmpty)
    }

    func testNoReplyAndConfirmedEmptyRemainDistinct() async throws {
        let unavailable = try await ELM327Session(transport: FreezeFrameAdapter(responses: [:])).readFreezeFrame()
        XCTAssertEqual(unavailable.state, .unavailable)
        let empty = try await ELM327Session(transport: FreezeFrameAdapter(responses: ["020200": "7E8 05 42 02 00 00 00"])).readFreezeFrame()
        XCTAssertEqual(empty.state, .empty)
    }
}

private actor FreezeFrameAdapter: ELMTransport {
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
