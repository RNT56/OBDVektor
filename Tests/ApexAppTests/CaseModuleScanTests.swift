import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class CaseModuleScanTests: XCTestCase {
    private let vin = "WVWZZZ3DZ8E000001"

    private func caseWithScan() -> DiagnosticCase {
        let captured = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = VehicleSnapshot(identity: .init(vin: vin, protocolName: "CAN", adapterName: "ELM327", ecuAddresses: ["7E8"]), timestamp: captured)
        var visit = DiagnosticCaseVisit(capturedAt: captured, label: "Visit", origin: .vehicle, vehicleName: "Golf", identityOrigin: "VIN", snapshot: snapshot)
        visit.moduleScan = ModuleScanResult(
            modules: [ScannedModule(
                requestID: 0x714, responseID: "77E",
                identification: [.init(did: 0xF197, bytes: Array("KOMBI <1>".utf8)), .init(did: 0xF187, bytes: Array("5G1920741".utf8)),
                                 .init(did: 0xF190, bytes: Array(vin.utf8)), .init(did: 0xF18C, bytes: Array("SERIAL-0042".utf8))],
                faultMemory: .read, codes: [.init(raw: 0xC10087, status: 0x09)])],
            startedAt: captured.addingTimeInterval(-40), completedAt: captured, probedAddresses: 247, totalAddresses: 247, isComplete: true, flowControlConfigured: true)
        var diagnosticCase = DiagnosticCase(title: "Cluster", symptom: "Warning lamp")
        diagnosticCase.visits = [visit]
        return diagnosticCase
    }
    private func bundledEvidence(in html: String) throws -> String {
        let regex = try NSRegularExpression(pattern: #"href="data:application/json;base64,([A-Za-z0-9+/=]+)""#)
        let match = try XCTUnwrap(regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)))
        let data = try XCTUnwrap(Data(base64Encoded: String(html[try XCTUnwrap(Range(match.range(at: 1), in: html))])))
        return String(decoding: data, as: UTF8.self)
    }

    func testReportShowsTheSavedScanAndKeepsIdentifiersOutOfTheBundledEvidence() throws {
        let diagnosticCase = caseWithScan()
        let html = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(html.contains("All-module scan"))
        XCTAssertTrue(html.contains("KOMBI &lt;1&gt;"))
        XCTAssertTrue(html.contains("5G1920741"))
        XCTAssertTrue(html.contains("U0100-87"))
        XCTAssertFalse(html.contains(vin))
        XCTAssertFalse(html.contains("SERIAL-0042"))
        // Records are stored as byte arrays, so check the decoded evidence, not only its text.
        let evidence = try bundledEvidence(in: html)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let shared = try decoder.decode(DiagnosticCase.self, from: Data(evidence.utf8))
        let records = try XCTUnwrap(shared.visits.first?.moduleScan?.modules.first?.identification)
        XCTAssertEqual(Set(records.map(\.did)), [0xF197, 0xF187])
        XCTAssertEqual(shared.visits.first?.moduleScan?.modules.first?.codes.count, 1)

        // With identifiers explicitly included the saved scan is passed through unchanged.
        let identified = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english, includeIdentifiers: true)
        let full = try decoder.decode(DiagnosticCase.self, from: Data(try bundledEvidence(in: identified).utf8))
        XCTAssertEqual(full.visits.first?.moduleScan?.modules.first?.identification.count, 4)
    }

    func testCasesSavedBeforeTheScanExistedStillLoadAndSayNoScanWasTaken() throws {
        var diagnosticCase = caseWithScan()
        diagnosticCase.visits[0].moduleScan = nil
        let encoder = JSONEncoder()
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: try encoder.encode(diagnosticCase)) as? [String: Any])
        var visits = try XCTUnwrap(object["visits"] as? [[String: Any]])
        visits[0].removeValue(forKey: "moduleScan")
        object["visits"] = visits
        let legacy = try JSONDecoder().decode(DiagnosticCase.self, from: try JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.visits.first?.moduleScan)
        let html = try DiagnosticCaseHandoff.html(for: legacy, language: .german)
        XCTAssertTrue(html.contains("Beim Erfassen dieses Besuchs lag kein Steuergeräte-Scan vor."))
    }
}
