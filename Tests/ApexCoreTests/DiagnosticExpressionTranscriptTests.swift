import XCTest
@testable import ApexCore

final class DiagnosticExpressionTranscriptTests: XCTestCase {
    func testPowersRemaindersAndMissingOrInvalidOperands() throws {
        func evaluate(_ expression: String) throws -> Double? {
            try CustomSensorDefinition(name: "Field", pid: 0x0C, equation: expression).decode([5, 3])
        }
        XCTAssertEqual(try evaluate("  a ^ 2 % b + 1 "), 2)
        XCTAssertEqual(try evaluate("-2^2"), -4)
        XCTAssertEqual(try evaluate("2^3^2"), 64)
        XCTAssertEqual(try evaluate("2^-2"), 0.25)
        XCTAssertEqual(try evaluate("(-5.5) % 2"), -1.5)
        for expression in ["A%0", "A^-10000 / 0", "(-1)^0.5", "2^2000", "C^2"] {
            XCTAssertNil(try evaluate(expression), expression)
        }
        for expression in ["A^", "A % % B", "2**4", "A\n+B", "alert(A)"] { XCTAssertThrowsError(try evaluate(expression)) }
    }

    func testDiagnosticReadShapesAndOilDefinitions() throws {
        for command in ["020C03", "050101", "0601", "0904", "1A90", "2112", "221470"] {
            let suffix = try XCTUnwrap(UInt8(command.suffix(2), radix: 16))
            let sensor = try CustomSensorDefinition(name: command, pid: suffix, extendedRequest: command)
            XCTAssertEqual(sensor.request, command)
            XCTAssertEqual(ELM327Session.consoleRead(command), command)
        }
        for command in ["AT @1", "AT @2", "AT IGN", "STI"] { XCTAssertNotNil(ELM327Session.consoleRead(command)) }
        for command in ["AT@3", "AT@2\r04", "ATSP6", "04", "0801", "05010104"] { XCTAssertNil(ELM327Session.consoleRead(command)) }
        for (preset, expected) in [(ManufacturerOilPreset.temperature, 60.0), (.pressure, 398.5), (.life, 100.0)] {
            let pid = try XCTUnwrap(UInt8(preset.command.suffix(2), radix: 16))
            let field = try CustomSensorDefinition(name: preset.title, pid: pid, unit: preset.unit, equation: preset.equation, extendedRequest: preset.command)
            XCTAssertEqual(try XCTUnwrap(field.decode([100])), expected, accuracy: 0.00001)
        }
    }

    func testOfflineTranscriptPreservesAllOccurrencesFailuresAndPrivacy() async throws {
        let stamp = Date(timeIntervalSince1970: 100)
        let doc = try AdapterCaptureDocument(entries: [
            .init(request: "04", response: "saved text", timestamp: stamp, duration: 0.2),
            .init(request: "04", response: "", timestamp: stamp, duration: 1.5, failure: .timedOut),
            .init(request: "AT@2", response: "adapter-id"), .init(request: "STI", response: "identity"),
            .init(request: "ST?FMT", response: "captured"), .init(request: "010D", response: "7E8 03 41 0D 29")
        ])
        let transcript = RecordedTranscript(doc)
        XCTAssertEqual(transcript.occurrences(of: "0 4"), Array(doc.entries.prefix(2)))
        XCTAssertEqual(transcript.matching("st"), ["ST?FMT","STI"])
        XCTAssertTrue(transcript.occurrences(of: "04\r").isEmpty)
        let privateExport = try AdapterCaptureDocument.importData(doc.exportData(format: .vector))
        XCTAssertFalse(privateExport.entries.contains(where: \.containsIdentifiers))
        let transport = try ReplayELMTransport(document: doc, mode: .looping)
        try await transport.open()
        do {
            _ = try await transport.exchange("04", timeout: .seconds(1))
            XCTFail("Transcript lookup must not grant transport access")
        } catch { XCTAssertEqual(error as? TransportError, .prohibitedCommand) }
        await transport.close()
    }
}
