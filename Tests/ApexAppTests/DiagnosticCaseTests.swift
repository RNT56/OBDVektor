import ApexCore
import XCTest
@testable import ApexApp

final class DiagnosticCaseTests: XCTestCase {
    private let vin = "WVWZZZ3DZDE000001"

    private func visit(vin: String? = "WVWZZZ3DZDE000001", reported: Bool = true,
                       coverage: DiagnosticAvailabilityState = .success) -> DiagnosticCaseVisit {
        let time = Date(timeIntervalSince1970: 1_800_000_000.123456)
        let snapshot = VehicleSnapshot(identity: VehicleIdentity(vin: vin, ecuAddresses: ["7E8"]),
            codes: reported ? [DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8")] : [],
            timestamp: time, diagnosticsScannedAt: time,
            diagnosticCoverage: [ECUDiagnosticCoverage(ecu: "7E8", service: .stored,
                state: coverage, lastAttemptAt: time, lastSuccessAt: coverage == .success ? time : nil)])
        return DiagnosticCaseVisit(origin: .vehicle, vehicleName: "Test car", identityOrigin: "vin", snapshot: snapshot)
    }

    func testMissingFollowUpResponseCannotResolvePreviouslyReportedFault() {
        let missing = DiagnosticCaseComparison(baseline: visit(), followUp: visit(reported: false, coverage: .noResponse))
        XCTAssertEqual(missing.faultChanges.first?.state, .notRechecked)
        let answered = DiagnosticCaseComparison(baseline: visit(), followUp: visit(reported: false))
        XCTAssertEqual(answered.faultChanges.first?.state, .noLongerReported)
    }

    func testCapturedReferencesRetainBothLanguagesAndContentDigest() throws {
        var savedVisit = visit()
        savedVisit.captureReferences()
        let reference = try XCTUnwrap(savedVisit.faultReferences.first)
        XCTAssertEqual(reference.code, "P0171")
        XCTAssertEqual(reference.titleEN, FaultReference.shared.title(code: "P0171", language: .english))
        XCTAssertEqual(reference.titleDE, FaultReference.shared.title(code: "P0171", language: .german))
        XCTAssertFalse(reference.sources.isEmpty)
        XCTAssertEqual(savedVisit.contentVersion?.count, 64)
        XCTAssertEqual(savedVisit.faultTitle(code: "P0171", language: .english), reference.titleEN)
    }

    func testUnknownBaselineDoesNotEstablishThatAFaultIsNew() {
        let comparison = DiagnosticCaseComparison(baseline: visit(reported: false, coverage: .noResponse), followUp: visit())
        XCTAssertEqual(comparison.faultChanges.first?.state, .reportedWithUnknownBaseline)
    }

    func testReadinessDisappearingFromSuccessfulReplyIsNotRechecked() {
        var first = visit()
        let now = Date()
        first.snapshot.readinessCoverage = [ECUReadinessStatus(ecu: "7E8", state: .success,
            lastAttemptAt: now, monitors: [ReadinessMonitor(name: "Catalyst", complete: false, ecu: "7E8")])]
        let comparison = DiagnosticCaseComparison(baseline: first, followUp: visit())
        XCTAssertEqual(comparison.readinessChanges.first?.state, .notRechecked)
    }

    func testDifferentVehicleAndSourceNeverProduceFaultChanges() {
        let wrongVIN = DiagnosticCaseComparison(baseline: visit(), followUp: visit(vin: "WVWZZZ3DZDE000002"), confirmedSameVehicle: true)
        XCTAssertEqual(wrongVIN.identity, .differentVehicle)
        XCTAssertTrue(wrongVIN.faultChanges.isEmpty)
        var replay = visit()
        replay.origin = .replay
        XCTAssertEqual(DiagnosticCaseComparison(baseline: visit(), followUp: replay).identity, .differentSource)
    }

    func testArchiveRejectsStaleRevisionAndPreservesConcurrentNotes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = DiagnosticCaseArchive(directory: directory)
        let second = DiagnosticCaseArchive(directory: directory)
        let original = try await first.save(DiagnosticCase(title: "Warning", symptom: "Rough idle", visits: [visit()]))
        let note = DiagnosticCaseNote(text: "Observed after cold start")
        _ = try await second.addNote(note, to: original.id)
        do {
            _ = try await first.save(original)
            XCTFail("A stale window must reload before replacing metadata")
        } catch DiagnosticCaseArchiveError.conflict { }
        let repeated = try await second.addNote(note, to: original.id)
        XCTAssertEqual(repeated.notes.count, 1)
        XCTAssertEqual(repeated.revision, original.revision + 1)
        let loaded = try await DiagnosticCaseArchive(directory: directory).load(id: original.id)
        XCTAssertEqual(loaded.visits.first?.snapshot.timestamp.timeIntervalSince1970 ?? 0,
                       original.visits[0].snapshot.timestamp.timeIntervalSince1970, accuracy: 0.000001)
    }

    func testArchiveRequiresAndPersistsMissingVINConfirmationAndRejectsLaterConflict() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        let original = try await archive.save(DiagnosticCase(title: "Warning", symptom: "", visits: [visit(vin: nil)]))
        let followUp = visit()
        do {
            _ = try await archive.appendVisit(followUp, to: original.id)
            XCTFail("VIN-less baseline needs explicit identity confirmation")
        } catch DiagnosticCaseArchiveError.identityConfirmationRequired { }
        let saved = try await archive.appendVisit(followUp, to: original.id, confirmedSameVehicle: true)
        XCTAssertTrue(saved.visits[1].sameVehicleConfirmed)
        XCTAssertEqual(DiagnosticCaseComparison(baseline: saved.visits[0], followUp: saved.visits[1]).identity, .sameVehicle)
        let repeated = try await archive.appendVisit(followUp, to: original.id)
        XCTAssertEqual(repeated.visits.count, 2)
        do {
            _ = try await archive.appendVisit(visit(vin: "WVWZZZ3DZDE000002"), to: original.id, confirmedSameVehicle: true)
            XCTFail("Confirmation cannot override a conflicting observed VIN")
        } catch DiagnosticCaseArchiveError.identityMismatch { }
    }

    func testCorruptArchiveIsVisibleAndCannotBeOverwritten() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        let original = try await archive.save(DiagnosticCase(title: "Warning", symptom: "", visits: [visit()]))
        let url = directory.appendingPathComponent(original.id.uuidString + ".vectorcase")
        try Data("broken record".utf8).write(to: url)
        let listing = try await archive.list()
        XCTAssertTrue(listing.cases.isEmpty)
        XCTAssertEqual(listing.issues.first?.filename, url.lastPathComponent)
        do { _ = try await archive.save(original); XCTFail("Corrupt evidence must remain available for recovery") }
        catch { }
        XCTAssertEqual(try Data(contentsOf: url), Data("broken record".utf8))
    }

    func testOutcomeUsesRevisionCheckAndCanBeRetried() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        let original = try await archive.save(DiagnosticCase(title: "Warning", symptom: "", visits: [visit()]))
        let saved = try await archive.setOutcome("Rechecked after repair", for: original.id, expectedRevision: original.revision)
        let repeated = try await archive.setOutcome(saved.outcome, for: original.id, expectedRevision: original.revision)
        XCTAssertEqual(repeated.revision, saved.revision)
        do {
            _ = try await archive.setOutcome("Stale edit", for: original.id, expectedRevision: original.revision)
            XCTFail("A stale outcome edit must not overwrite another window")
        } catch DiagnosticCaseArchiveError.conflict { }
    }

    func testOptionalFreezeCompletionIsDurableIdempotentAndDoesNotReplaceEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        var pending = visit()
        pending.freezeFramePending = true
        let original = try await archive.save(DiagnosticCase(title: "Warning", symptom: "", visits: [pending]))
        let saved = try await archive.finishFreeze(caseID: original.id, visitID: pending.id, result: nil, error: "Connection interrupted")
        XCTAssertTrue(saved.visits[0].freezeFrameAttempted)
        XCTAssertFalse(saved.visits[0].freezeFramePending)
        XCTAssertEqual(saved.visits[0].snapshot.codes.first?.code, "P0171")
        let repeated = try await archive.finishFreeze(caseID: original.id, visitID: pending.id, result: nil, error: "Connection interrupted")
        XCTAssertEqual(repeated.revision, saved.revision)
        do {
            _ = try await archive.finishFreeze(caseID: original.id, visitID: pending.id, result: FreezeFrameResult(state: .empty), error: nil)
            XCTFail("A completed visit must retain its original optional-read outcome")
        } catch DiagnosticCaseArchiveError.conflict { }
    }

    @MainActor
    func testSharedCopyRedactsIdentifiersAndRetainsSubsecondEvidence() throws {
        var baseline = visit()
        let measured = baseline.snapshot.timestamp
        baseline.trace = [RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: 900, unit: "rpm", ecu: "7E8", timestamp: measured)]
        baseline.snapshot.identity.information = [VehicleInformationRecord(kind: .calibrationID, value: "private-calibration", ecu: "7E8")]
        let original = DiagnosticCase(title: "Warning \(vin)", symptom: vin, visits: [baseline], notes: [DiagnosticCaseNote(text: vin)])
        let exported = try original.redactedForExport()
        XCTAssertNil(exported.visits[0].snapshot.identity.vin)
        XCTAssertTrue(exported.visits[0].snapshot.identity.information.isEmpty)
        XCTAssertFalse(exported.title.contains(vin))
        XCTAssertFalse(exported.notes[0].text.contains(vin))
        XCTAssertEqual(exported.visits[0].trace[0].timestamp.timeIntervalSince1970, measured.timeIntervalSince1970, accuracy: 0.000001)
        XCTAssertEqual(original.visits[0].snapshot.identity.vin, vin)
    }
}
