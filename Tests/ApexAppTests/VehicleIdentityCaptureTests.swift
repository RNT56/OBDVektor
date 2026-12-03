import XCTest
import ApexCore
@testable import ApexApp

@MainActor
final class VehicleIdentityCaptureTests: XCTestCase {
    func testChangedVINOnAuthenticatedConnectionAbortsVisitBeforeDiagnosticRead() async throws {
        let fixture = try IdentityCaptureFixture()
        let store = fixture.store
        defer { fixture.cleanUp() }
        store.connect(using: fixture.transport)
        try await waitUntil { store.status == .live && store.diagnosticsChecked }
        await store.createDiagnosticCase(title: "Vehicle identity", symptom: "Warning light")
        let id = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: id, label: "Baseline")
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        let before = await fixture.transport.commands
        await fixture.transport.setVIN(.different)
        await store.captureCaseVisit(caseID: id, label: "Changed vehicle", confirmVehicle: true)
        try await waitUntil { store.status == .failed }
        let after = await fixture.transport.commands
        XCTAssertEqual(after.filter { $0 == "03" }.count, before.filter { $0 == "03" }.count)
        XCTAssertEqual(after.filter { $0 == "0902" }.count, before.filter { $0 == "0902" }.count + 1)
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        let saved = try await fixture.archive.load(id: id)
        XCTAssertEqual(saved.visits.count, 1)
        XCTAssertEqual(store.caseStatusMessage, L10n.error(DiagnosticError.vehicleIdentityChanged))
    }

    func testMissingFreshVINRequiresConfirmationAndDoesNotReuseKnownIdentity() async throws {
        let fixture = try IdentityCaptureFixture()
        let store = fixture.store
        defer { fixture.cleanUp() }
        store.connect(using: fixture.transport)
        try await waitUntil { store.status == .live && store.diagnosticsChecked }
        await store.createDiagnosticCase(title: "VIN availability", symptom: "Warning light")
        let id = try XCTUnwrap(store.selectedCaseID)
        await store.captureCaseVisit(caseID: id, label: "Known baseline")
        await fixture.transport.setVIN(.missing)
        await store.captureCaseVisit(caseID: id, label: "Missing VIN")
        XCTAssertEqual(store.diagnosticCases.first { $0.id == id }?.visits.count, 1)
        XCTAssertNil(store.vehicle.vin)
        XCTAssertTrue(store.caseNeedsIdentityConfirmation(caseID: id))
        await store.captureCaseVisit(caseID: id, label: "Confirmed follow-up", confirmVehicle: true)
        let saved = try await fixture.archive.load(id: id)
        XCTAssertEqual(saved.visits.count, 2)
        XCTAssertNil(saved.visits.last?.snapshot.identity.vin)
        XCTAssertEqual(saved.visits.last?.sameVehicleConfirmed, true)
        // Missing replies do not erase the identity authenticated for this connection.
        await fixture.transport.setVIN(.different)
        await store.captureCaseVisit(caseID: id, label: "Changed after missing VIN", confirmVehicle: true)
        try await waitUntil { store.status == .failed }
        let unchanged = try await fixture.archive.load(id: id)
        XCTAssertEqual(unchanged.visits.count, 2)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "The identity capture did not reach its expected state")
    }
}

@MainActor
private struct IdentityCaptureFixture {
    let directory: URL
    let suite: String
    let preferences: UserDefaults
    let archive: DiagnosticCaseArchive
    let transport = IdentityCaptureTransport()
    let store: Workbench

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = "VectorIdentityCaptureTests.\(UUID().uuidString)"
        preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        archive = DiagnosticCaseArchive(directory: directory.appendingPathComponent("Cases"))
        store = Workbench(startInDemo: false,
            recordingArchive: RecordingArchive(directory: directory.appendingPathComponent("Recordings")),
            telemetryPreferences: preferences, caseArchive: archive)
    }
    func cleanUp() {
        store.shutdown()
        preferences.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

private actor IdentityCaptureTransport: ELMTransport {
    enum VIN: Equatable { case original, missing, different }
    private var vin: VIN = .original
    private(set) var commands: [String] = []
    func setVIN(_ vin: VIN) { self.vin = vin }
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        commands.append(command)
        switch command {
        case "ATZ": return "ELM327 identity fixture"
        case "ATDP": return "CAN"
        case "0100": return "7E8 06 41 00 80 10 00 00"
        case "0101": return "7E8 06 41 01 81 07 00 00"
        case "010C": return "7E8 04 41 0C 1A F8"
        case "03": return "7E8 03 43 01 71"
        case "07": return "7E8 03 47 00 00"
        case "0A": return "7E8 03 4A 00 00"
        case "0902":
            if vin == .missing { return "NO DATA" }
            let finalByte = vin == .different ? "33" : "32"
            return "7E8 10 14 49 02 01 31 48 47\r7E8 21 43 4D 38 32 36 33 33\r7E8 22 41 30 30 34 33 35 \(finalByte)"
        default: return command.hasPrefix("AT") ? "OK" : "NO DATA"
        }
    }
}
