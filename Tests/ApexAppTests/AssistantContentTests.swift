import ApexCore
import Foundation
import XCTest

@testable import ApexApp

@MainActor
final class AssistantContentTests: XCTestCase {
  func testEvidenceCountsUseTrueSingularAndPluralInBothLanguages() {
    let previous = L10n.language
    defer { L10n.language = previous }
    L10n.language = .english
    XCTAssertEqual(
      AssistantContentCopy.countSummary(measurements: 1, historySeries: 0),
      "1 measurement · 0 history series")
    XCTAssertEqual(
      AssistantContentCopy.countSummary(measurements: 2, historySeries: 1),
      "2 measurements · 1 history series")
    L10n.language = .german
    XCTAssertEqual(
      AssistantContentCopy.countSummary(measurements: 1, historySeries: 1),
      "1 Messwert · 1 Verlaufsreihe")
    XCTAssertEqual(
      AssistantContentCopy.countSummary(measurements: 0, historySeries: 2),
      "0 Messwerte · 2 Verlaufsreihen")
  }

  func testEvidenceDocumentRetainsExactOriginalAndEveryStructuredSection() throws {
    let source =
      #"{"schema":"test","captured_at":"2026-12-01T10:01:02.123Z","saved_visit":{"visit_id":"visit-a","case_id":"case-a"},"vehicle":{"name":"Example"},"large_integer":12345678901234567,"unknown_section":{"value":"<script>example</script>"},"current_measurements":[{"ecu":"7E8","value":14.25}]}"#
    let document = AssistantEvidenceDocument(json: source)
    XCTAssertEqual(document.rawJSON, source)
    XCTAssertEqual(document.sections.first?.id, "saved_visit")
    XCTAssertEqual(
      Set(document.sections.map(\.id)),
      ["saved_visit", "vehicle", "unknown_section", "current_measurements", "$metadata"])
    let metadata = try XCTUnwrap(document.sections.first { $0.id == "$metadata" })
    let decoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(metadata.json.utf8)) as? [String: Any])
    XCTAssertEqual(decoded["large_integer"] as? Int64, 12_345_678_901_234_567)
    XCTAssertTrue(
      document.sections.first { $0.id == "unknown_section" }?.json.contains(
        "<script>example</script>") == true)
  }

  func testUnexpectedEvidenceFormatStillRetainsItsCompleteText() {
    let source = "raw evidence <img src='https://example.invalid/image'>"
    let document = AssistantEvidenceDocument(json: source)
    XCTAssertEqual(document.rawJSON, source)
    XCTAssertEqual(document.sections.first?.json, source)
  }

  func testEvidencePagingAndSearchNeverTruncateTheRetainedSection() {
    let lines = (0..<1000).map { "evidence line \($0)" }
    let text = lines.joined(separator: "\n")
    let section = AssistantEvidenceSection(id: "history", json: text, count: 1000, lines: lines)
    let pages = (0..<9).map { section.page($0) }
    XCTAssertEqual(pages.joined(separator: "\n"), text)
    XCTAssertEqual(section.firstMatchingPage("line 999"), 8)
    XCTAssertTrue(section.page(8).contains("line 999"))
    XCTAssertEqual(section.page(-1), section.page(0))
    XCTAssertNoThrow(section.page(Int.max))
    XCTAssertEqual(section.page(0, lineLimit: 0), "evidence line 0")
  }

  func testTableCopyPreservesAllCellsAndOrderAsPlainText() {
    let headers = ["Signal", "Value", "Source"]
    let rows = [
      ["bank|sensor", "`12`", "https://example.invalid/source"], ["=literal", "14.25", "7E8"],
    ]
    let copied = AssistantContentCopy.table(headers: headers, rows: rows)
    XCTAssertEqual(
      copied,
      "Signal\tValue\tSource\nbank|sensor\t`12`\thttps://example.invalid/source\n=literal\t14.25\t7E8"
    )
  }

  func testExactEvidenceTimestampIncludesFractionalSecondsAndUTC() {
    XCTAssertEqual(
      AssistantContentCopy.timestamp(Date(timeIntervalSince1970: 1_700_000_000.125)),
      "2023-11-14T22:13:20.125Z")
  }

  func testEvidenceModelIdentifierDefaultsCompatiblyAndCanBePreserved() {
    let snapshot = AssistantContextSnapshot(
      json: "{}", capturedAt: Date(), measurementCount: 0, historySignalCount: 0,
      includesVIN: false, source: "archived_simulation", latestMeasurementAt: nil,
      acquisitionPaused: true, diagnosticsScannedAt: nil)
    let oldCall = AssistantAnswerEvidence(
      snapshot: snapshot, providerName: "Provider", modelName: "Model", vinSharingEnabled: false)
    XCTAssertNil(oldCall.modelID)
    let precise = AssistantAnswerEvidence(
      snapshot: snapshot, providerName: "Provider", modelName: "Model",
      modelID: "provider-model-2026", vinSharingEnabled: false)
    XCTAssertEqual(precise.modelID, "provider-model-2026")
  }
}
