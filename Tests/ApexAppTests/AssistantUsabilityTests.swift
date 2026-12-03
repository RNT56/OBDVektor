import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AssistantUsabilityTests: XCTestCase {
    func testQuestionShortcutsUseOnlyTheAvailableEvidenceAndSelectedECUSignal() throws {
        XCTAssertTrue(AssistantQuestions.shortcuts(.init()).isEmpty)
        let definition = try XCTUnwrap(MetricDefinition.catalog.first { $0.id == 0x0C })
        let measuredAt = Date(timeIntervalSince1970: 1_700_000_000)
        let option = AssistantDetailedSignalOption(selection: .standard("7E8:12"), channelID: "7E8:12",
            name: "Engine speed", ecu: "7E8", unit: "rpm", pid: 0x0C, sampleCount: 48)
        let data = AssistantQuestionEvidence(
            faults: [.init(id: "fault", code: "P0302", title: "Cylinder 2 misfire", status: "Pending", ecu: "7E9", detail: "")],
            readiness: [.init(id: "ready", name: "Catalyst", complete: false, ecu: "7E8")],
            readings: [.init(definition: definition, value: 1726, timestamp: measuredAt, ecu: "7E8"),
                       .init(definition: definition, value: 1800, timestamp: measuredAt.addingTimeInterval(2), ecu: "7E9")],
            selectedPID: 0x0C, detailedOptions: [option])
        let shortcuts = AssistantQuestions.shortcuts(data)
        XCTAssertEqual(Set(shortcuts.map(\.id)), ["faults", "signal", "ecus", "readiness", "timing"])
        let faults = try XCTUnwrap(shortcuts.first { $0.id == "faults" })
        XCTAssertTrue(faults.prompt.contains("P0302"))
        XCTAssertFalse(faults.prompt.contains("P0171"))
        XCTAssertTrue(faults.prompt.contains("7E9"))
        let comparison = try XCTUnwrap(shortcuts.first { $0.id == "ecus" })
        XCTAssertTrue(comparison.prompt.contains("7E8, 7E9"))
        XCTAssertEqual(shortcuts.first { $0.id == "timing" }?.detailedSignal, .standard("7E8:12"))
        let single = AssistantQuestionEvidence(readings: Array(data.readings.prefix(1)))
        XCTAssertFalse(AssistantQuestions.shortcuts(single).contains { $0.id == "ecus" || $0.id == "faults" || $0.id == "readiness" })
    }

    func testQuestionShortcutsLocalizeAndPartialCoverageHasAnEvidenceBasedQuestion() throws {
        let previous = L10n.language
        defer { L10n.language = previous }
        let coverage = ECUDiagnosticCoverage(ecu: "7E9", service: .stored, state: .noResponse, lastAttemptAt: Date())
        let data = AssistantQuestionEvidence(diagnosticCoverage: [coverage])
        L10n.language = .german
        let german = try XCTUnwrap(AssistantQuestions.shortcuts(data).first)
        L10n.language = .english
        let english = try XCTUnwrap(AssistantQuestions.shortcuts(data).first)
        XCTAssertEqual(german.id, "coverage")
        XCTAssertEqual(english.id, "coverage")
        XCTAssertNotEqual(german.title, english.title)
        XCTAssertFalse(german.title.hasPrefix("question."))
        XCTAssertTrue(AssistantQuestions.shortcuts(.init()).isEmpty)
    }

    func testReplyParserPreservesCodeTablesAndUnclosedFencesAsInertContent() {
        let text = "# Findings\n\n**Engine** measurement\n\n```sh\nrm -rf /example-only\n```\n\n| Signal | Value |\n| --- | ---: |\n| bank\\|sensor | `12` |\n\n4. Check timestamp\n5. Compare ECU"
        let blocks = AssistantReplyParser.parse(text)
        XCTAssertTrue(blocks.contains(.heading("Findings", 1)))
        XCTAssertTrue(blocks.contains(.code("rm -rf /example-only", "sh")))
        XCTAssertTrue(blocks.contains(.table(["Signal", "Value"], [["bank|sensor", "`12`"]])))
        XCTAssertTrue(blocks.contains(.list([.init(marker: "4.", text: "Check timestamp"), .init(marker: "5.", text: "Compare ECU")])))
        XCTAssertEqual(AssistantReplyParser.parse("```swift\nlet value = 12"), [.code("let value = 12", "swift")])
        XCTAssertEqual(AssistantReplyParser.parse("```swift\nlet value = 12\n````"), [.code("let value = 12", "swift")])
    }

    func testReplyLinksAndImageURLsAreVisiblePlainTextWithNoActiveURLAttributes() {
        let value = AssistantReplyParser.inertInline("**Value** [reference](https://example.invalid/ref) ![diagram](https://example.invalid/image.png)")
        let text = String(value.characters)
        XCTAssertTrue(text.contains("Value"))
        XCTAssertTrue(text.contains("https://example.invalid/ref"))
        XCTAssertTrue(text.contains("https://example.invalid/image.png"))
        XCTAssertTrue(value.runs.allSatisfy { $0.link == nil })
    }

    func testLargeTablesPreserveEveryRowWithoutCreatingAnUnboundedGrid() {
        let rows = (0..<201).map { "| row \($0) | \($0) |" }.joined(separator: "\n")
        let blocks = AssistantReplyParser.parse("| Key | Value |\n| --- | --- |\n" + rows)
        guard let block = blocks.first, case .code(let text, nil) = block else {
            return XCTFail("Large tables should retain a selectable plain representation")
        }
        XCTAssertTrue(text.contains("row 0"))
        XCTAssertTrue(text.contains("row 200"))
    }

    func testAnswerEvidenceKeepsOriginalTimesAndRedactsStoredVINsIncludingRawBytes() throws {
        let vin = "1HGCM82633A004352"
        AssistantPrivacy.registerVIN(vin)
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        let measured = captured.addingTimeInterval(-5)
        let hex = vin.utf8.map { String(format: "%02X", $0) }.joined(separator: " ")
        let object: [String: Any] = ["vehicle": ["vin": vin], "note": "VIN 1HG-CM826-33A-004352",
                                     "raw": ["hex": hex], "numeric_measurement": 12_345_678_901_234_567 as Int64]
        let json = String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        let snapshot = AssistantContextSnapshot(json: json, capturedAt: captured, measurementCount: 1, historySignalCount: 1,
            includesVIN: true, source: "adapter_replay", latestMeasurementAt: measured, acquisitionPaused: true,
            diagnosticsScannedAt: captured.addingTimeInterval(-20))
        var evidence = AssistantAnswerEvidence(snapshot: snapshot, providerName: "Provider", modelName: "Model", vinSharingEnabled: true)
        XCTAssertFalse(evidence.hasNewerMeasurements(measured))
        XCTAssertTrue(evidence.hasNewerMeasurements(measured.addingTimeInterval(1)))
        XCTAssertTrue(evidence.hasNewerDiagnostics(captured))
        try evidence.removeVINs(knownVINs: [vin])
        XCTAssertEqual(evidence.snapshot.capturedAt, captured)
        XCTAssertEqual(evidence.snapshot.latestMeasurementAt, measured)
        XCTAssertEqual(evidence.snapshot.source, "adapter_replay")
        XCTAssertFalse(evidence.snapshot.json.contains(vin))
        XCTAssertFalse(evidence.snapshot.json.contains("1HG-CM826-33A-004352"))
        XCTAssertFalse(evidence.snapshot.json.contains(hex))
        let redacted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(evidence.snapshot.json.utf8)) as? [String: Any])
        XCTAssertNil((redacted["vehicle"] as? [String: Any])?["vin"])
        XCTAssertEqual(redacted["numeric_measurement"] as? Int64, 12_345_678_901_234_567)
        XCTAssertTrue(evidence.identifiersRemoved)
    }
}
