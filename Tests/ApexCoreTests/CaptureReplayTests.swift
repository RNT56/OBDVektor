import XCTest
@testable import ApexCore

final class CaptureReplayTests: XCTestCase {
    func testObdiumSchemaImportsAndReplaysThroughNormalSessionInitialization() async throws {
        // Independently authored fixture using the upstream documented file schema.
        let data = Data("""
        [
          {"request":"010C","request_type":"PIDCommand","response":"7E8 04 41 0C 2E E0\\r"},
          {"request":"010D","request_type":"PIDCommand","response":"7E8 03 41 0D 50\\r"},
          {"request":"010C","request_type":"PIDCommand","response":"7E8 04 41 0C 1F 40\\r"},
          {"request":"0142","request_type":"PIDCommand","response":"NO DATA"},
          {"request":"221470","request_type":"Arbitrary","response":"NO DATA"}
        ]
        """.utf8)
        let document = try AdapterCaptureDocument.importData(data)
        XCTAssertEqual(document.entries.count, 5)
        let replay = try ReplayELMTransport(document: document)
        let session = ELM327Session(transport: replay)
        let initial = try await session.initialize()
        XCTAssertEqual(initial.supportedPIDs, [0x0C, 0x0D])
        XCTAssertTrue(initial.identity.adapterName.contains("offline replay"))
        let snapshot = try await session.poll()
        XCTAssertEqual(snapshot.readings.first { $0.definition.id == 0x0C }?.value, 3000)
        XCTAssertEqual(snapshot.readings.first { $0.definition.id == 0x0D }?.value, 80)
        let next = try await session.poll()
        XCTAssertEqual(next.readings.first { $0.definition.id == 0x0C }?.value, 2000)
        let looped = try await session.poll()
        XCTAssertEqual(looped.readings.first { $0.definition.id == 0x0C }?.value, 3000)
        await session.close()
    }

    func testInferredSupportTraversesExtendedPidPagesWithoutInventingSensors() async throws {
        let replay = try ReplayELMTransport(document: .init(entries: [
            .init(request: "010C", response: "41 0C 0F A0"),
            .init(request: "015C", response: "41 5C 78")
        ]))
        let session = ELM327Session(transport: replay)
        let snapshot = try await session.initialize()
        XCTAssertEqual(snapshot.supportedPIDs, [0x0C, 0x20, 0x40, 0x5C])
        let readings = try await session.poll()
        XCTAssertEqual(readings.readings.first { $0.definition.id == 0x5C }?.value, 80)
        await session.close()
    }

    func testCaptureAndExportExcludeIdentifiersUnlessExplicitlyIncluded() async throws {
        let journal = AdapterJournal()
        await journal.append(request: "010C", response: "41 0C 00 00")
        let idle = await journal.summary()
        XCTAssertEqual(idle.count, 0)
        await journal.start()
        await journal.append(request: "0902", response: "VIN")
        await journal.append(request: "ATI", response: "Adapter serial 123")
        await journal.append(request: "010C", response: "41 0C 00 00")
        let privateData = try await journal.exportData(format: .obdium)
        let privateCapture = try AdapterCaptureDocument.importData(privateData)
        XCTAssertEqual(privateCapture.entries.map(\.request), ["010C"])
        await journal.start(includeIdentifiers: true)
        await journal.append(request: "0902", response: "49 02 01 31 32 33")
        await journal.append(request: "010D", response: "41 0D 01")
        let scrubbed = try await journal.exportData(format: .vector)
        XCTAssertFalse(try AdapterCaptureDocument.importData(scrubbed).includesIdentifiers)
        let full = try await journal.exportData(format: .vector, includeIdentifiers: true)
        XCTAssertTrue(try AdapterCaptureDocument.importData(full).includesIdentifiers)
        await journal.stop()
        await journal.append(request: "0105", response: "41 05 5A")
        let stopped = await journal.summary()
        XCTAssertEqual(stopped.count, 2)
    }

    func testMalformedAndOversizedInputAreRejectedBeforeReplay() throws {
        XCTAssertThrowsError(try AdapterCaptureDocument.importData(Data("{}".utf8)))
        XCTAssertThrowsError(try AdapterCaptureDocument.importData(Data("[]".utf8)))
        XCTAssertThrowsError(try AdapterCaptureDocument.importData(Data(repeating: 32, count: AdapterCaptureDocument.maximumFileBytes + 1)))
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C\r04", response: "OK")]))
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C", response: String(repeating: "A", count: 65_537))]))
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C", response: "41\u{0}0C")]))
        let valid = try AdapterCaptureDocument(entries: [.init(request: "010C", response: "41 0C 00 00")])
        let versionTwo = try valid.exportData(format: .vector).replacingASCII("\"version\" : 1", with: "\"version\" : 99")
        XCTAssertThrowsError(try AdapterCaptureDocument.importData(versionTwo))
    }

    func testReplayAndJournalWrapperRejectVehicleWrites() async throws {
        let replay = try ReplayELMTransport(document: .init(entries: [.init(request: "010C", response: "41 0C 00 00")]))
        try await replay.open()
        for transport: any ELMTransport in [replay, JournaledELMTransport(base: replay, journal: AdapterJournal())] {
            do {
                _ = try await transport.exchange("04", timeout: .seconds(1))
                XCTFail("Accepted an ECU write")
            } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
        }
        await replay.close()
        do {
            _ = try await replay.exchange("010C", timeout: .seconds(1))
            XCTFail("Closed replay accepted a read")
        } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
    }

    func testFailuresAndTimingRoundTripPrivatelyAndRemainOBDiumCompatible() async throws {
        let journal = AdapterJournal()
        await journal.start()
        let base = FailingCaptureTransport()
        let transport = JournaledELMTransport(base: base, journal: journal)
        for command in ["0902", "010C", "010D"] {
            do { _ = try await transport.exchange(command, timeout: .seconds(1)) }
            catch { }
        }
        let data = try await journal.exportData(format: .vector)
        let restored = try AdapterCaptureDocument.importData(data)
        XCTAssertEqual(restored.version, 2)
        XCTAssertEqual(restored.entries.map(\.request), ["010C", "010D"])
        XCTAssertEqual(restored.entries.first?.failure, .timedOut)
        XCTAssertNotNil(restored.entries.first?.duration)
        XCTAssertNotNil(restored.entries.first?.timestamp)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("VIN"))
        let legacyData = try await journal.exportData(format: .obdium)
        let legacy = try AdapterCaptureDocument.importData(legacyData)
        XCTAssertEqual(legacy.version, 1)
        XCTAssertEqual(legacy.entries.map(\.request), ["010D"])
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [[String: String]])
        XCTAssertEqual(Set(objects[0].keys), ["request", "request_type", "response"])
    }

    func testOrderedReplayPreservesCrossCommandOrderFailuresAndFiniteEnd() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000.125)
        let document = try AdapterCaptureDocument(entries: [
            .init(request: "010C", response: "41 0C 0F A0", timestamp: start, duration: 0.001),
            .init(request: "010D", response: "", timestamp: start.addingTimeInterval(0.002), duration: 0.001, failure: .timedOut),
            .init(request: "010C", response: "", timestamp: start.addingTimeInterval(0.004), duration: 0.001, failure: .disconnected)
        ])
        let restored = try AdapterCaptureDocument.importData(document.exportData(format: .vector))
        XCTAssertEqual(try XCTUnwrap(restored.entries[0].timestamp).timeIntervalSince1970,
                       start.timeIntervalSince1970, accuracy: 0.001)
        let replay = try ReplayELMTransport(document: restored)
        try await replay.open()
        _ = try await replay.exchange("ATZ", timeout: .seconds(1))
        do {
            _ = try await replay.exchange("010D", timeout: .seconds(1))
            XCTFail("Out-of-order command accepted")
        } catch { XCTAssertEqual(error as? AdapterReplayError, .requestMismatch) }
        let first = try await replay.exchange("010C", timeout: .seconds(1))
        XCTAssertEqual(first, "41 0C 0F A0")
        do {
            _ = try await replay.exchange("010D", timeout: .seconds(1))
            XCTFail("Recorded timeout omitted")
        } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
        do {
            _ = try await replay.exchange("010C", timeout: .seconds(1))
            XCTFail("Recorded disconnect omitted")
        } catch { XCTAssertEqual(error as? TransportError, .disconnected) }
        do {
            _ = try await replay.exchange("0105", timeout: .seconds(1))
            XCTFail("Completed session accepted an uncaptured command")
        } catch { XCTAssertEqual(error as? AdapterReplayError, .completed) }
        await replay.close()
        try await replay.open()
        let restarted = try await replay.exchange("010C", timeout: .seconds(1))
        XCTAssertEqual(restarted, first)
    }

    func testOrderedReplayHonorsTimingCancellationAndCallerTimeout() async throws {
        let document = try AdapterCaptureDocument(entries: [
            .init(request: "010C", response: "41 0C 0F A0", duration: 0.06)
        ])
        let replay = try ReplayELMTransport(document: document)
        try await replay.open()
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await replay.exchange("010C", timeout: .seconds(1))
        XCTAssertGreaterThanOrEqual(started.duration(to: clock.now), .milliseconds(50))
        await replay.close()
        try await replay.open()
        do {
            _ = try await replay.exchange("010C", timeout: .milliseconds(1))
            XCTFail("Caller timeout ignored")
        } catch { XCTAssertEqual(error as? TransportError, .timedOut) }
        await replay.close()
        try await replay.open()
        let pending = Task { try await replay.exchange("010C", timeout: .seconds(1)) }
        pending.cancel()
        do { _ = try await pending.value; XCTFail("Cancelled replay returned a response") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testClosingOrderedReplayInterruptsLongRecordedWait() async throws {
        let replay = try ReplayELMTransport(document: .init(entries: [
            .init(request: "010C", response: "41 0C 0F A0", duration: 60)
        ]))
        try await replay.open()
        let pending = Task { try await replay.exchange("010C", timeout: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(10))
        await replay.close()
        do { _ = try await pending.value; XCTFail("Closed replay returned a response") }
        catch { XCTAssertEqual(error as? TransportError, .disconnected) }
    }

    func testOrderedReplayHonorsGapsBetweenCommands() async throws {
        let start = Date()
        let replay = try ReplayELMTransport(document: .init(entries: [
            .init(request: "010C", response: "41 0C 0F A0", timestamp: start, duration: 0),
            .init(request: "010D", response: "41 0D 50", timestamp: start.addingTimeInterval(0.06), duration: 0)
        ]))
        try await replay.open()
        let clock = ContinuousClock()
        let began = clock.now
        _ = try await replay.exchange("010C", timeout: .seconds(1))
        _ = try await replay.exchange("010D", timeout: .seconds(1))
        XCTAssertGreaterThanOrEqual(began.duration(to: clock.now), .milliseconds(50))
    }

    func testOrderedReplayAcceptsFailureOnlyCapturesAndRejectsInvalidTiming() async throws {
        let document = try AdapterCaptureDocument(entries: [
            .init(request: "0100", response: "", duration: 0.001, failure: .disconnected)
        ])
        let replay = try ReplayELMTransport(document: document)
        try await replay.open()
        do { _ = try await replay.exchange("0100", timeout: .seconds(1)); XCTFail("Failure omitted") }
        catch { XCTAssertEqual(error as? TransportError, .disconnected) }
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C", response: "", duration: -1)]))
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C", response: "", duration: .infinity)]))
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [.init(request: "010C", response: "VIN", failure: .timedOut)]))
        XCTAssertThrowsError(try document.exportData(format: .obdium))
        let start = Date()
        XCTAssertThrowsError(try AdapterCaptureDocument(entries: [
            .init(request: "010C", response: "", timestamp: start, duration: 0),
            .init(request: "010D", response: "", timestamp: start.addingTimeInterval(-1), duration: 0)
        ]))
    }

    func testStorageLimitStopsCaptureWithoutOverwritingPriorReplies() async throws {
        let journal = AdapterJournal()
        await journal.start()
        let response = String(repeating: "A", count: 65_536)
        for _ in 0..<130 { await journal.append(request: "010C", response: response) }
        let summary = await journal.summary()
        XCTAssertTrue(summary.limitReached)
        XCTAssertFalse(summary.isRecording)
        XCTAssertGreaterThan(summary.count, 0)
        XCTAssertLessThanOrEqual(summary.bytes, AdapterCaptureDocument.maximumResponseBytes)
        let data = try await journal.exportData(format: .vector)
        XCTAssertEqual(try AdapterCaptureDocument.importData(data).entries.count, summary.count)
    }
}

private extension Data {
    func replacingASCII(_ text: String, with replacement: String) -> Data {
        Data(String(decoding: self, as: UTF8.self).replacingOccurrences(of: text, with: replacement).utf8)
    }
}

private actor FailingCaptureTransport: ELMTransport {
    func open() async throws { }
    func close() async { }
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        if command == "0902" { return "VIN" }
        if command == "010C" { throw TransportError.timedOut }
        return "41 0D 50"
    }
}
