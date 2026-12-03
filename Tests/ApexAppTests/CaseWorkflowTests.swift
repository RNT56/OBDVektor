import ApexCore
import XCTest
@testable import ApexApp

@MainActor
final class CaseWorkflowTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let directory: URL
        let preferences: UserDefaults
        let suite: String
        let archive: DiagnosticCaseArchive

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("VectorCaseWorkflow-\(UUID().uuidString)")
            suite = "VectorCaseWorkflow.\(UUID().uuidString)"
            preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
            archive = DiagnosticCaseArchive(directory: directory.appendingPathComponent("Cases"))
        }

        func workbench() -> Workbench {
            Workbench(startInDemo: false,
                recordingArchive: RecordingArchive(directory: directory.appendingPathComponent("Recordings")),
                telemetryPreferences: preferences, caseArchive: archive)
        }

        func cleanUp() {
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "The diagnostic workflow did not complete within its bounded deadline")
    }

    private func exportedEvidence(in report: String) throws -> DiagnosticCase {
        let pattern = #"href="data:application/json;base64,([A-Za-z0-9+/=]+)""#
        let expression = try NSRegularExpression(pattern: pattern)
        let matches = expression.matches(in: report, range: NSRange(report.startIndex..., in: report))
        XCTAssertEqual(matches.count, 1)
        let match = try XCTUnwrap(matches.first)
        let range = try XCTUnwrap(Range(match.range(at: 1), in: report))
        let data = try XCTUnwrap(Data(base64Encoded: String(report[range])))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(DiagnosticCase.self, from: data)
    }

    func testScanReopenFollowUpAndMechanicHandoffPreservePartialECUEvidence() async throws {
        let fixture = try Fixture()
        let first = fixture.workbench()
        defer { first.shutdown(); fixture.cleanUp() }
        first.connect(using: CaseWorkflowTransport(), replay: true)
        try await waitUntil { first.status == .live && !first.rawReadings.isEmpty }
        await first.createDiagnosticCase(title: "Intermittent warning", symptom: "Rough idle & occasional warning <observed>")
        let id = try XCTUnwrap(first.selectedCaseID)
        await first.captureCaseVisit(caseID: id, label: "Before workshop")
        let baseline = try XCTUnwrap(first.diagnosticCases.first { $0.id == id }?.visits.first)
        XCTAssertEqual(baseline.origin, .replay)
        XCTAssertEqual(baseline.snapshot.identity.vin, "1HGCM82633A004352")
        XCTAssertEqual(Set(baseline.snapshot.codes.map(\.code)), ["P0171", "P0420"])
        XCTAssertEqual(baseline.freezeFrame?.frames.first?.triggerCode, "P0171")
        XCTAssertTrue(baseline.trace.contains { $0.pid == 0x0C && $0.ecu == "7E8" })
        await first.addCaseNote(caseID: id, text: "Workshop checked the intake. Owner reports an improvement.")
        first.disconnect()
        XCTAssertTrue(first.faults.isEmpty)

        let reopened = fixture.workbench()
        defer { reopened.shutdown() }
        await reopened.loadDiagnosticCases()
        let saved = try XCTUnwrap(reopened.diagnosticCases.first { $0.id == id })
        XCTAssertEqual(saved.visits.count, 1)
        XCTAssertEqual(saved.notes.last?.text, "Workshop checked the intake. Owner reports an improvement.")
        XCTAssertEqual(saved.visits.first?.freezeFrame?.frames.first?.readings.first?.value, 1726)
        reopened.selectedCaseID = id
        reopened.connect(using: CaseWorkflowTransport(followUp: true), replay: true)
        try await waitUntil { reopened.status == .live && !reopened.rawReadings.isEmpty }
        await reopened.captureCaseVisit(caseID: id, label: "After workshop")
        let result = try XCTUnwrap(reopened.diagnosticCases.first { $0.id == id })
        XCTAssertEqual(result.visits.count, 2)
        let comparison = DiagnosticCaseComparison(baseline: result.visits[0], followUp: result.visits[1])
        XCTAssertEqual(comparison.identity, .sameVehicle)
        XCTAssertEqual(comparison.faultChanges.first { $0.code == "P0171" }?.state, .noLongerReported)
        XCTAssertEqual(comparison.faultChanges.first { $0.code == "P0420" }?.state, .notRechecked)
        XCTAssertTrue(result.visits[1].snapshot.diagnosticCoverage.contains {
            $0.ecu == "7E9" && $0.service == .stored && $0.state == .noResponse
        })

        let destination = fixture.directory.appendingPathComponent("Mechanic handoff.html")
        await reopened.exportDiagnosticCase(caseID: id, to: destination)
        let report = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(report.contains("P0171"))
        XCTAssertTrue(report.contains("P0420"))
        XCTAssertTrue(report.contains("Rough idle &amp; occasional warning &lt;observed&gt;"))
        XCTAssertTrue(report.contains("data:application/json;base64,"))
        XCTAssertFalse(report.contains("1HGCM82633A004352"))
        XCTAssertFalse(report.contains("<script"))
        let durable = try await fixture.archive.load(id: id)
        XCTAssertEqual(durable.visits.count, 2)
        XCTAssertEqual(durable.visits.first?.snapshot.identity.vin, "1HGCM82633A004352")
    }

    func testVINLessFollowUpRequiresOwnerConfirmationBeforeAppending() async throws {
        let fixture = try Fixture()
        let store = fixture.workbench()
        defer { store.shutdown(); fixture.cleanUp() }
        store.connect(using: CaseWorkflowTransport(omitVIN: true), replay: true)
        try await waitUntil { store.status == .live }
        await store.createDiagnosticCase(title: "Unknown VIN", symptom: "Warning light")
        let id = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: id, label: "Baseline")
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        store.disconnect()
        store.connect(using: CaseWorkflowTransport(followUp: true, omitVIN: true), replay: true)
        try await waitUntil { store.status == .live }
        XCTAssertTrue(store.caseNeedsIdentityConfirmation(caseID: id))
        await store.captureCaseVisit(caseID: id, label: "Follow-up")
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        await store.captureCaseVisit(caseID: id, label: "Follow-up", confirmVehicle: true)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 2)
    }

    func testDifferentVehicleCannotBeAddedEvenWithOwnerConfirmation() async throws {
        let fixture = try Fixture()
        let store = fixture.workbench()
        defer { store.shutdown(); fixture.cleanUp() }
        store.connect(using: CaseWorkflowTransport(), replay: true)
        try await waitUntil { store.status == .live }
        await store.createDiagnosticCase(title: "First vehicle", symptom: "Warning light")
        let id = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: id, label: "Baseline")
        store.disconnect()
        store.connect(using: CaseWorkflowTransport(differentVIN: true), replay: true)
        try await waitUntil { store.status == .live }
        await store.captureCaseVisit(caseID: id, label: "Wrong vehicle", confirmVehicle: true)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        XCTAssertNotNil(store.caseStatusMessage)
        let durable = try await fixture.archive.load(id: id)
        XCTAssertEqual(durable.visits.count, 1)
    }

    func testFreezeFrameFailureKeepsTheCompletedDiagnosticScan() async throws {
        let fixture = try Fixture()
        let store = fixture.workbench()
        defer { store.shutdown(); fixture.cleanUp() }
        store.connect(using: CaseWorkflowTransport(failFreezeFrame: true), replay: true)
        try await waitUntil { store.status == .live }
        await store.createDiagnosticCase(title: "Interrupted capture", symptom: "Warning light")
        let id = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: id, label: "Partial baseline")
        let visit = try XCTUnwrap(store.diagnosticCases.first { $0.id == id }?.visits.first)
        XCTAssertTrue(visit.snapshot.codes.contains { $0.code == "P0171" })
        XCTAssertTrue(visit.hasDiagnosticResponse)
        XCTAssertFalse(visit.errors.isEmpty)
        XCTAssertNil(visit.freezeFrame)
        XCTAssertFalse(store.caseCaptureInProgress)
        let durable = try await fixture.archive.load(id: id)
        XCTAssertEqual(durable.visits.count, 1)
        XCTAssertFalse(durable.visits[0].errors.isEmpty)
    }

    func testMarkedLeanWindowKeepsItsECUAndVisitAcrossExportAndReopen() async throws {
        let fixture = try Fixture()
        let store = fixture.workbench()
        defer { store.shutdown(); fixture.cleanUp() }
        store.connect(using: CaseWorkflowTransport(guideSignals: true), replay: true)
        try await waitUntil {
            store.status == .live && !(store.signalHistory["7E8:6"] ?? []).isEmpty
                && !(store.signalHistory["7E8:7"] ?? []).isEmpty
        }
        await store.createDiagnosticCase(title: "Marked observation", symptom: "Rough idle")
        let caseID = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: caseID, label: "Baseline")
        let visitID = try XCTUnwrap(store.diagnosticCases.first { $0.id == caseID }?.visits.last?.id)
        XCTAssertTrue(store.canCaptureLeanWindow(caseID: caseID, visitID: visitID))
        await store.captureLeanWindow(caseID: caseID, visitID: visitID, condition: .idle,
            ecu: "7E8", prerequisitesConfirmed: true)
        let savedCase = try XCTUnwrap(store.diagnosticCases.first { $0.id == caseID })
        let window = try XCTUnwrap(savedCase.visits.last?.leanWindows.first)
        XCTAssertEqual(window.ecu, "7E8")
        XCTAssertEqual(window.condition, .idle)
        XCTAssertTrue(window.prerequisitesConfirmed)
        XCTAssertTrue(window.hasBankOneTrims)
        XCTAssertTrue(window.measurements.allSatisfy {
            $0.ecu == "7E8" && $0.timestamp >= window.startedAt && $0.timestamp <= window.endedAt
        })
        XCTAssertEqual(window.samples(pid: 0x06).last?.value, 20.3125)
        let count = window.measurements.count

        await store.captureLeanWindow(caseID: caseID, visitID: visitID, condition: .idle,
            ecu: "7E9", prerequisitesConfirmed: true, engineApplicabilityConfirmed: true)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == caseID }?.visits.last?.leanWindows.count, 1)
        await store.createDiagnosticCase(title: "Separate investigation", symptom: "Different question")
        let otherCaseID = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: otherCaseID, label: "Separate baseline")
        let otherVisitID = try XCTUnwrap(store.diagnosticCases.first { $0.id == otherCaseID }?.visits.last?.id)
        XCTAssertFalse(store.canCaptureLeanWindow(caseID: caseID, visitID: otherVisitID))
        await store.captureLeanWindow(caseID: caseID, visitID: otherVisitID, condition: .idle,
            ecu: "7E8", prerequisitesConfirmed: true)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == caseID }?.visits.last?.leanWindows.count, 1)

        let destination = fixture.directory.appendingPathComponent("Marked window.html")
        await store.exportDiagnosticCase(caseID: caseID, to: destination)
        let report = try String(contentsOf: destination, encoding: .utf8)
        let exported = try exportedEvidence(in: report)
        let exportedWindow = try XCTUnwrap(exported.visits.first { $0.id == visitID }?.leanWindows.first)
        XCTAssertEqual(exported.id, caseID)
        XCTAssertEqual(exportedWindow.id, window.id)
        XCTAssertEqual(exportedWindow.ecu, "7E8")
        XCTAssertEqual(exportedWindow.measurements.count, count)
        XCTAssertEqual(exportedWindow.samples(pid: 0x06).last?.value, 20.3125)
        XCTAssertTrue(exportedWindow.prerequisitesConfirmed)
        XCTAssertNil(exported.visits.first?.snapshot.identity.vin)
        store.disconnect()
        XCTAssertFalse(store.canCaptureLeanWindow(caseID: caseID, visitID: visitID))
        await store.captureLeanWindow(caseID: caseID, visitID: visitID, condition: .steadyLoad,
            ecu: "7E8", prerequisitesConfirmed: true)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == caseID }?.visits.last?.leanWindows.count, 1)

        let reopened = fixture.workbench()
        defer { reopened.shutdown() }
        await reopened.loadDiagnosticCases()
        let persisted = try XCTUnwrap(reopened.diagnosticCases.first { $0.id == caseID }?.visits.last?.leanWindows.first)
        XCTAssertEqual(persisted.id, window.id)
        XCTAssertEqual(persisted.measurements.count, count)
        XCTAssertEqual(persisted.samples(pid: 0x06).last?.value, 20.3125)
        XCTAssertFalse(reopened.canCaptureLeanWindow(caseID: caseID, visitID: visitID))
    }
}

private actor CaseWorkflowTransport: ELMTransport {
    let followUp: Bool
    let omitVIN: Bool
    let differentVIN: Bool
    let failFreezeFrame: Bool
    let guideSignals: Bool

    init(followUp: Bool = false, omitVIN: Bool = false, differentVIN: Bool = false, failFreezeFrame: Bool = false, guideSignals: Bool = false) {
        self.followUp = followUp
        self.omitVIN = omitVIN
        self.differentVIN = differentVIN
        self.failFreezeFrame = failFreezeFrame
        self.guideSignals = guideSignals
    }

    func open() async throws {}
    func close() async {}

    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        switch command {
        case "ATZ": return "ELM327 workflow fixture"
        case "ATDP": return "ISO 15765-4 CAN"
        case "0100":
            let bitmap = guideSignals ? "9E 18 00 00" : "80 10 00 00"
            return "7E8 06 41 00 \(bitmap)\r7E9 06 41 00 \(bitmap)"
        case "0101":
            let first = "7E8 06 41 01 \(followUp ? "00" : "81") 07 00 00"
            return followUp ? first : first + "\r7E9 06 41 01 81 07 00 00"
        case "010C": return "7E8 04 41 0C 1A F8\r7E9 04 41 0C 1A F8"
        case "0104": return "7E8 03 41 04 40"
        case "0105": return "7E8 03 41 05 80"
        case "0106": return "7E8 03 41 06 9A"
        case "0107": return "7E8 03 41 07 98"
        case "010D": return "7E8 03 41 0D 00"
        case "03": return followUp ? "7E8 03 43 00 00" : "7E8 03 43 01 71\r7E9 03 43 04 20"
        case "07": return "7E8 03 47 00 00\r7E9 03 47 00 00"
        case "0A": return "7E8 03 4A 00 00\r7E9 03 4A 00 00"
        case "020000":
            if failFreezeFrame { throw TransportError.disconnected }
            return "7E8 07 42 00 00 00 10 00 00"
        case "020200": return "7E8 05 42 02 00 01 71"
        case "020C00": return "7E8 05 42 0C 00 1A F8"
        case "0902":
            if omitVIN { return "NO DATA" }
            let suffix = differentVIN ? "33" : "32"
            return "7E8 10 14 49 02 01 31 48 47\r7E8 21 43 4D 38 32 36 33 33\r7E8 22 41 30 30 34 33 35 \(suffix)"
        default: return command.hasPrefix("AT") ? "OK" : "NO DATA"
        }
    }
}
