import ApexCore
import XCTest
@testable import ApexApp

@MainActor
final class CaseHandoffTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let vin = "WVWZZZ3DZ8E000001"

    private func visit(codes: [DiagnosticCode], state: DiagnosticAvailabilityState = .success,
                       at offset: TimeInterval = 0) -> DiagnosticCaseVisit {
        let captured = start.addingTimeInterval(offset)
        let identity = VehicleIdentity(vin: vin, protocolName: "CAN", adapterName: "ELM327", ecuAddresses: ["7E8"],
                                      information: [.init(kind: .calibrationID, value: "PRIVATE-CALIBRATION", ecu: "7E8")])
        let snapshot = VehicleSnapshot(identity: identity, codes: codes, timestamp: captured,
                                       diagnosticsScannedAt: captured,
                                       diagnosticCoverage: [.init(ecu: "7E8", service: .stored, state: state,
                                                                  lastAttemptAt: captured, lastSuccessAt: state == .success ? captured : nil)])
        return DiagnosticCaseVisit(capturedAt: captured, label: "Visit", origin: .vehicle,
                                   vehicleName: "Golf", identityOrigin: "VIN", snapshot: snapshot)
    }

    private func evidence(in html: String) throws -> DiagnosticCase {
        let pattern = #"href="data:application/json;base64,([A-Za-z0-9+/=]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try XCTUnwrap(regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)))
        let range = try XCTUnwrap(Range(match.range(at: 1), in: html))
        let data = try XCTUnwrap(Data(base64Encoded: String(html[range])))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(DiagnosticCase.self, from: data)
    }

    func testSharedReportRedactsIdentifiersAndEscapesUserContentInBothVisibleAndBundledEvidence() throws {
        var diagnosticCase = DiagnosticCase(title: "<script>alert('case')</script>", symptom: "VIN \(vin)")
        diagnosticCase.visits = [visit(codes: [])]
        diagnosticCase.notes = [.init(text: "<img src=x onerror=alert(1)> \(vin)")]
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<img src=x"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
        XCTAssertFalse(html.contains(vin))
        XCTAssertFalse(html.contains("PRIVATE-CALIBRATION"))
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        let exported = try evidence(in: html)
        XCTAssertNil(exported.visits.first?.snapshot.identity.vin)
        XCTAssertEqual(exported.visits.first?.snapshot.identity.information.count, 0)
        XCTAssertFalse(exported.symptom.contains(vin))
        XCTAssertFalse(exported.notes.first?.text.contains(vin) ?? true)
        XCTAssertEqual(diagnosticCase.visits.first?.snapshot.identity.vin, vin)

        let identified = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english, includeIdentifiers: true)
        XCTAssertEqual(try evidence(in: identified).visits.first?.snapshot.identity.vin, vin)
    }

    func testExportUsesReportLanguageForStandardSignalsAndPreservesCustomLabels() throws {
        var diagnosticCase = DiagnosticCase(title: "Service", symptom: "")
        var captured = visit(codes: [])
        let rpm = RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: 875.5, unit: "rpm", ecu: "7E8", timestamp: start)
        var custom = rpm
        custom.customSensorID = UUID()
        custom.name = "My reference"
        captured.trace = [rpm, custom]
        diagnosticCase.visits = [captured]
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .german)
        XCTAssertTrue(html.contains("Motordrehzahl · 7E8 · U/min"))
        XCTAssertTrue(html.contains("My reference · 7E8 · rpm"))
        XCTAssertTrue(html.contains("875,5"))
        XCTAssertEqual(try evidence(in: html).visits.first?.trace.first?.name, "Engine speed")
    }

    func testComparisonSurvivesDefaultIdentifierRedactionAndMissingRepliesRemainUnverified() throws {
        let fault = DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8")
        let baseline = visit(codes: [fault])
        var diagnosticCase = DiagnosticCase(title: "Lean condition", symptom: "Warning light")
        diagnosticCase.visits = [baseline, visit(codes: [], state: .noResponse, at: 60)]
        let cachedMonitor = ReadinessMonitor(name: "Misfire", complete: true, ecu: "7E8")
        diagnosticCase.visits[1].snapshot.readinessCoverage = [
            .init(ecu: "7E8", state: .noResponse, lastAttemptAt: start, monitors: [cachedMonitor])
        ]
        let partial = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(partial.contains("Could not recheck"))
        XCTAssertTrue(partial.contains("No readiness monitor results were available for this visit."))
        XCTAssertFalse(partial.contains("No longer reported by this ECU and service"))

        diagnosticCase.visits[1] = visit(codes: [], at: 60)
        diagnosticCase.visits[1].snapshot.readinessCoverage = [
            .init(ecu: "7E8", state: .success, lastAttemptAt: start, monitors: [cachedMonitor])
        ]
        let answered = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(answered.contains("No longer reported by this ECU and service"))
        XCTAssertTrue(answered.contains("Readiness monitors from responding ECUs · 1 / 1 Complete"))
        XCTAssertFalse(answered.contains(vin))
    }

    func testReportPreservesAppendedVisitOrderWhenTheSystemClockMovesBack() throws {
        let baseline = visit(codes: [.init(code: "P0171", status: .stored, ecu: "7E8")], at: 3600)
        let followUp = visit(codes: [], at: 0)
        let diagnosticCase = DiagnosticCase(title: "Clock-adjusted visits", symptom: "Warning", visits: [baseline, followUp])
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(html.contains("No longer reported by this ECU and service"))
        XCTAssertFalse(html.contains("Newly reported"))
        XCTAssertEqual(try evidence(in: html).visits.map(\.id), [baseline.id, followUp.id])
    }

    func testDifferentOriginsBlockComparisonAndGermanReportRetainsSource() throws {
        var diagnosticCase = DiagnosticCase(title: "Test", symptom: "Observation")
        var replay = visit(codes: [], at: 60)
        replay.origin = .replay
        diagnosticCase.visits = [visit(codes: [.init(code: "P0171", status: .stored, ecu: "7E8")]), replay]
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .german)
        XCTAssertTrue(html.contains("Die Besuche verwenden unterschiedliche Datenquellen."))
        XCTAssertTrue(html.contains("Wiedergabe einer Adapteraufzeichnung"))
        XCTAssertTrue(html.contains("<html lang=\"de\">"))
        XCTAssertFalse(html.contains("change.noLongerReported"))
    }

    func testPlotsKeepAcquisitionGapsAndEmbeddedBundleContainsEverySample() throws {
        var captured = visit(codes: [])
        captured.trace = [0.125, 1.125, 30.125, 31.125].map { offset in
            RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: 1000 + offset,
                                unit: "rpm", ecu: "7E8", timestamp: start.addingTimeInterval(offset))
        }
        var diagnosticCase = DiagnosticCase(title: "Interrupted capture", symptom: "Rough idle")
        diagnosticCase.visits = [captured]
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertEqual(html.components(separatedBy: "<polyline ").count - 1, 2)
        let bundle = try evidence(in: html)
        XCTAssertEqual(bundle.visits[0].trace.map(\.timestamp), captured.trace.map(\.timestamp))
        XCTAssertEqual(bundle.visits[0].trace.map(\.value), captured.trace.map(\.value))
    }

    func testPrintableReportWritesOfflineWithHistoricalFreezeFrameTime() throws {
        var captured = visit(codes: [])
        captured.freezeFrame = .init(state: .captured, frames: [
            .init(ecu: "7E8", triggerCode: "P0171", readings: [
                .init(definition: MetricDefinition.catalog[0], value: 1250, timestamp: start, ecu: "7E8")
            ], supportedPIDs: [0x0C])
        ], timestamp: start)
        let diagnosticCase = DiagnosticCase(title: "Saved case", symptom: "Warning", visits: [captured])
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: path) }
        try DiagnosticCaseHandoff.write(diagnosticCase, to: path, language: .english)
        let html = try String(contentsOf: path, encoding: .utf8)
        XCTAssertTrue(html.contains("The event time is unknown."))
        XCTAssertTrue(html.contains("@media print"))
        XCTAssertTrue(html.contains("main>section:not(.summary),footer,.screen-only{display:none}"))
        XCTAssertTrue(html.contains(".summary-faults tbody tr:nth-child(n+4)"))
        XCTAssertTrue(html.contains(".summary-readiness tbody tr:nth-child(n+3)"))
        XCTAssertTrue(html.contains("Printed summary. Open the HTML file"))
        XCTAssertTrue(html.contains("<section class=supporting>"))
        XCTAssertFalse(html.contains("break-after:page"))
        let saved = try evidence(in: html)
        XCTAssertEqual(saved.visits[0].freezeFrame?.frames[0].readings[0].value, 1250)
        XCTAssertEqual(saved.id, diagnosticCase.id)
    }

    func testVisibleSampleLimitKeepsCompleteEvidenceAndSavedReferenceTitles() throws {
        var captured = visit(codes: [.init(code: "P0171", status: .stored, ecu: "7E8")])
        captured.faultReferences = [.init(code: "P0171", titleEN: "Saved reference title", titleDE: "Gespeicherter Titel",
                                          sources: [URL(string: "https://example.com/saved?x=1&y=2")!])]
        captured.trace = (0..<1005).map { index in
            RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: Double(index), unit: "rpm",
                                ecu: "7E8", timestamp: start.addingTimeInterval(Double(index) / 10))
        }
        let diagnosticCase = DiagnosticCase(title: "Long recording", symptom: "Observation", visits: [captured])
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(html.contains("The table shows the first 1,000 samples."))
        XCTAssertTrue(html.contains("Saved reference title"))
        XCTAssertTrue(html.contains("https://example.com/saved?x=1&amp;y=2"))
        XCTAssertEqual(try evidence(in: html).visits[0].trace.count, 1005)
    }

    func testFuelTrimReportSeparatesSavedIgnitionScopeFromOperatorConfirmations() throws {
        var captured = visit(codes: [.init(code: "P0171", status: .stored, ecu: "7E8")])
        captured.snapshot.readinessCoverage = [.init(ecu: "7E8", state: .success,
            lastAttemptAt: start, lastSuccessAt: start, ignitionType: .compression)]
        let measurements = [UInt8(0x06), UInt8(0x07)].map { pid in
            RecordedMeasurement(pid: pid, name: "Bank 1 fuel trim", value: 12, unit: "%",
                                ecu: "7E8", timestamp: start.addingTimeInterval(3))
        }
        captured.leanWindows = [.init(condition: .idle, ecu: "7E8", startedAt: start,
                                     endedAt: start.addingTimeInterval(20), measurements: measurements,
                                     prerequisitesConfirmed: true)]
        var diagnosticCase = DiagnosticCase(title: "Stored observations", symptom: "Warning", visits: [captured])
        let compression = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(compression.contains(L10n.text("applicability.compression", table: "LeanGuide", language: .english)))
        XCTAssertTrue(compression.contains("Operator confirmation of engine applicability was not recorded."))
        XCTAssertTrue(compression.contains("Operator confirmed warm-up and closed-loop control for this period."))
        XCTAssertEqual(try evidence(in: compression).visits[0].leanWindows[0].measurements.count, 2)

        diagnosticCase.visits[0].snapshot.readinessCoverage = []
        diagnosticCase.visits[0].leanWindows[0].engineApplicabilityConfirmed = true
        let unreported = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .german)
        XCTAssertTrue(unreported.contains(L10n.text("applicability.unconfirmed", table: "LeanGuide", language: .german)))
        XCTAssertTrue(unreported.contains("Der Benutzer hat die Anwendbarkeit für einen Ottomotor bestätigt."))
    }

    func testAsyncExportPreservesPriorMonitorReadTimesWithOneCompleteMachineBundle() async throws {
        var captured = visit(codes: [], at: 3600)
        captured.monitorDiscovery = .init(state: .available, monitorIDs: [1])
        captured.monitorDiscoveryReadAt = start
        captured.monitorResultsReadAt = start.addingTimeInterval(30)
        captured.monitorResults = [.init(ecu: "7E8", mid: 1, testID: 1, scalingID: 1,
                                         rawValue: 10, rawMinimum: 0, rawMaximum: 20)]
        let diagnosticCase = DiagnosticCase(title: "Prior monitor evidence", symptom: "Warning", visits: [captured])
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await DiagnosticCaseHandoff.writeAsync(diagnosticCase, to: destination, language: .english)
        let html = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(html.contains("Monitor results previously read"))
        XCTAssertTrue(html.contains("2027-01-15T08:00:30.000Z"))
        XCTAssertEqual(html.components(separatedBy: "data:application/json;base64,").count - 1, 1)
        XCTAssertFalse(html.contains("<pre>"))
        let saved = try evidence(in: html)
        XCTAssertEqual(saved.visits[0].monitorDiscoveryReadAt, start)
        XCTAssertEqual(saved.visits[0].monitorResultsReadAt, start.addingTimeInterval(30))
        XCTAssertNil(saved.visits[0].snapshot.identity.vin)

        var unknown = diagnosticCase
        unknown.visits[0].monitorResultsReadAt = nil
        let unknownHTML = try DiagnosticCaseHandoff.html(for: unknown, language: .english)
        XCTAssertTrue(unknownHTML.contains("<dt>Monitor results previously read</dt><dd>Unknown</dd>"))
    }
}
