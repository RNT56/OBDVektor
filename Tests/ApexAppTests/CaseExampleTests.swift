import ApexCore
import XCTest
@testable import ApexApp

@MainActor
final class CaseExampleTests: XCTestCase {
    func testOptionalExamplePersistsSimulatedComparisonsAndGuidedWindowsWithoutAnAdapter() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VectorCaseExample-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        let before = try await archive.list()
        XCTAssertTrue(before.cases.isEmpty)
        let example = try await CaseExample.save(to: archive)
        XCTAssertEqual(example.exampleVersion, 1)
        XCTAssertEqual(example.visits.count, 2)
        XCTAssertTrue(example.visits.allSatisfy { $0.origin == .simulation && $0.snapshot.identity.vin == nil })
        XCTAssertTrue(example.visits.allSatisfy(\.sameVehicleConfirmed))
        let baseline = example.visits[0]
        let followUp = example.visits[1]
        XCTAssertEqual(Set(baseline.trace.map(\.ecu)), ["7E8", "7E9"])
        XCTAssertEqual(baseline.freezeFrame?.frames.first?.triggerCode, "P0171")
        XCTAssertTrue(followUp.trace.allSatisfy { $0.ecu == "7E8" })
        let changes = DiagnosticCaseComparison(baseline: baseline, followUp: followUp)
        XCTAssertEqual(changes.identity, .sameVehicle)
        XCTAssertEqual(changes.faultChanges.first { $0.code == "P0171" && $0.status == .stored }?.state, .noLongerReported)
        XCTAssertEqual(changes.faultChanges.first { $0.code == "P0171" && $0.status == .permanent }?.state, .stillReported)
        XCTAssertEqual(changes.faultChanges.first { $0.code == "P0562" }?.state, .notRechecked)
        XCTAssertEqual(changes.readinessChanges.first { $0.name == "Catalyst" && $0.ecu == "7E8" }?.state, .becameComplete)
        XCTAssertEqual(changes.readinessChanges.first { $0.ecu == "7E9" }?.state, .notRechecked)
        for visit in example.visits {
            let idle = try XCTUnwrap(visit.leanWindows.first { $0.condition == .idle })
            let load = try XCTUnwrap(visit.leanWindows.first { $0.condition == .steadyLoad })
            let comparison = try XCTUnwrap(CaseLeanGuideComparison(idle: idle, load: load, visit: visit))
            XCTAssertNotNil(comparison.meanChange(pid: 0x06))
            XCTAssertEqual(idle.ecu, "7E8")
            XCTAssertTrue(idle.prerequisitesConfirmed)
            XCTAssertTrue(visit.snapshot.readinessCoverage.contains { $0.ecu == "7E8" && $0.ignitionType == .spark })
            XCTAssertEqual(idle.samples(pid: 0x06).count, 21)
        }
        let report = try DiagnosticCaseHandoff.html(for: example, language: .english)
        XCTAssertTrue(report.contains("P0171"))
        XCTAssertTrue(report.contains("P0562"))
        XCTAssertTrue(report.contains("7E9"))
        XCTAssertTrue(report.contains("data:application/json;base64,"))
    }

    func testRepeatedOpeningKeepsCaseIdentityAndUserNotes() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VectorCaseExample-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        let first = try await CaseExample.save(to: archive)
        let edited = try await archive.addNote(DiagnosticCaseNote(text: "My learning notes"), to: first.id)
        let second = try await CaseExample.save(to: archive)
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(edited.revision, second.revision)
        XCTAssertEqual(second.notes.last?.text, "My learning notes")
        XCTAssertEqual(second.visits.map(\.id), first.visits.map(\.id))
        let reopenedArchive = DiagnosticCaseArchive(directory: directory)
        let reopened = try await CaseExample.save(to: reopenedArchive)
        XCTAssertEqual(reopened.id, first.id)
        let listing = try await reopenedArchive.list()
        XCTAssertEqual(listing.cases.count, 1)
    }

    func testReservedExampleIdentityNeverOverwritesAnExistingUserCase() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VectorCaseExample-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = DiagnosticCaseArchive(directory: directory)
        var existing = DiagnosticCase(title: "Owner case", symptom: "Owner observation")
        existing.id = CaseExample.id
        let saved = try await archive.save(existing)
        do {
            _ = try await CaseExample.save(to: archive)
            XCTFail("The worked example must preserve an existing user case")
        } catch DiagnosticCaseArchiveError.conflict {}
        let retained = try await archive.load(id: existing.id)
        XCTAssertEqual(retained.title, "Owner case")
        XCTAssertEqual(retained.revision, saved.revision)
        XCTAssertNil(retained.exampleVersion)
    }

    func testExampleCopyExistsInBothLanguages() {
        let keys = ["title", "symptom", "vehicle", "identity", "baseline", "followUp", "marker.idle", "marker.load", "missingECU", "note"]
        for key in keys {
            for language in AppLanguage.allCases {
                XCTAssertNotEqual(CaseExample.text(key, language: language), key)
            }
        }
    }
}
