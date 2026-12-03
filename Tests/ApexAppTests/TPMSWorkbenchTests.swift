@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class TPMSWorkbenchTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var log: WriteAuditLog!
    private var coding: CodingBackupStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-tpms-workbench-\(UUID().uuidString)")
        suiteName = "vector.tests.tpms.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        log = WriteAuditLog(directory: root.appendingPathComponent("Audit"))
        coding = CodingBackupStore(directory: root.appendingPathComponent("Coding"))
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func openDemoTPMS() async throws -> (Workbench, ModuleCapabilities.Sourced<TPMSDefinition>) {
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
                              telemetryPreferences: defaults, auditLog: log, codingStore: coding, definitionsDirectory: nil)
        store.startDemo()
        store.startModuleScan()
        XCTAssertEqual(store.tpmsModules.map(\.requestID), [0x716])
        store.openModule(try XCTUnwrap(store.tpmsModules.first))
        try await wait { !store.moduleBusy }
        let tpms = try XCTUnwrap(store.moduleWorkspace?.capabilities.tpms)
        store.requestModuleOperation(.readTPMS(tpms))
        try await wait { store.moduleWorkspace?.tpms != nil && !store.moduleBusy }
        return (store, tpms)
    }
    private func wait(_ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for the workbench", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    private func id(_ text: String) -> TPMSSensorID { .init(bytes: HexBytes(text: text)!.bytes) }

    func testDemoModuleReadsFourSensorsWithoutAnyWriteAction() async throws {
        let (store, tpms) = try await openDemoTPMS()
        defer { store.shutdown() }
        XCTAssertEqual(tpms.item.type, .obdWrite)
        let snapshot = try XCTUnwrap(store.moduleWorkspace?.tpms?.snapshot)
        XCTAssertEqual(snapshot.ids, [.frontLeft: id("5A100001"), .frontRight: id("5A100002"), .rearLeft: id("5A100003"), .rearRight: id("5A100004")])
        XCTAssertEqual(try XCTUnwrap(snapshot.wheel(.frontLeft)?.pressure?.value), 2.4, accuracy: 0.0001)
        XCTAssertEqual(snapshot.wheel(.frontLeft)?.temperature?.value, 22)
        XCTAssertEqual(snapshot.wheel(.rearRight)?.battery?.value, 18)
        XCTAssertNil(store.moduleWorkspace?.message)
        let records = await log.recent()
        XCTAssertTrue(records.isEmpty, "Reads are not write actions")
    }

    func testWritingSensorIDsNeedsTheCodingLevelAConfirmationAndIsLogged() async throws {
        let (store, tpms) = try await openDemoTPMS()
        defer { store.shutdown() }
        let write = ModuleOperation.writeTPMS(tpms, [.frontLeft: id("7B200099")])
        XCTAssertEqual(write.tier, .code)
        for tier in [AccessTier.read, .clear, .actuate] {
            store.accessCeiling = tier
            XCTAssertEqual(store.blocker(for: write), "blocked.tier")
            store.requestModuleOperation(write)
            XCTAssertNil(store.pendingModuleAction)
        }
        store.accessCeiling = .code
        store.requestModuleOperation(write)
        XCTAssertNotNil(store.pendingModuleAction)
        XCTAssertFalse(store.moduleBusy, "Nothing runs before the confirmation")
        XCTAssertTrue(write.tpmsConfirmation(in: store.moduleWorkspace).contains("5A100001 → 7B200099"))
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        XCTAssertNotNil(store.moduleWorkspace?.result)
        var state = try XCTUnwrap(store.moduleWorkspace?.tpms)
        XCTAssertEqual(state.snapshot.ids[.frontLeft], id("7B200099"))
        XCTAssertEqual(state.backups[.frontLeft]?.map(\.bytes), [[0x5A, 0x10, 0x00, 0x01]])
        var records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.writeCoding"])
        XCTAssertEqual(records.map(\.tier), [.code])
        XCTAssertEqual(records.map(\.outcome), [.completed])
        XCTAssertEqual(records[0].commands, ["2E 30 01 7B 20 00 99"])
        XCTAssertEqual(records[0].target, "716")
        XCTAssertEqual(records[0].detail?.contains("FL: 5A100001 → 7B200099"), true)
        let grant = await store.accessAuthorization.activeGrant
        XCTAssertNil(grant)

        // An ID another wheel already holds is refused, logged as failed, and nothing changes.
        store.requestModuleOperation(.writeTPMS(tpms, [.rearLeft: id("5A100002")]))
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNotNil(store.moduleWorkspace?.message)
        XCTAssertEqual(store.moduleWorkspace?.tpms?.snapshot.ids[.rearLeft], id("5A100003"))

        // The backup puts the old sensor back.
        let backup = try XCTUnwrap(state.backups[.frontLeft]?.first)
        store.requestModuleOperation(.restoreTPMS(tpms, .frontLeft, backup))
        XCTAssertNotNil(store.pendingModuleAction)
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        state = try XCTUnwrap(store.moduleWorkspace?.tpms)
        XCTAssertEqual(state.snapshot.ids[.frontLeft], id("5A100001"))
        records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.restoreCoding", "uds.writeCoding", "uds.writeCoding"])
        XCTAssertEqual(records.map(\.outcome), [.completed, .failed, .completed])
    }

    func testRotationWritesAllFourWheels() async throws {
        let (store, tpms) = try await openDemoTPMS()
        defer { store.shutdown() }
        store.accessCeiling = .code
        let current = try XCTUnwrap(store.moduleWorkspace?.tpms?.snapshot.ids)
        store.requestModuleOperation(.writeTPMS(tpms, TPMS.rotate(current, .cross)))
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        XCTAssertEqual(store.moduleWorkspace?.tpms?.snapshot.ids,
                       [.frontLeft: id("5A100004"), .frontRight: id("5A100003"), .rearLeft: id("5A100002"), .rearRight: id("5A100001")])
        let records = await log.recent()
        XCTAssertEqual(records.first?.commands.first?.components(separatedBy: " · ").count, 4)
    }

    func testRelearnRunsAtTheActuationLevelAndReportsTheModuleResult() async throws {
        let (store, tpms) = try await openDemoTPMS()
        defer { store.shutdown() }
        let relearn = ModuleOperation.relearnTPMS(tpms)
        XCTAssertEqual(relearn.tier, .actuate)
        store.accessCeiling = .clear
        XCTAssertEqual(store.blocker(for: relearn), "blocked.tier")
        store.accessCeiling = .actuate
        store.requestModuleOperation(relearn)
        XCTAssertNotNil(store.pendingModuleAction)
        store.confirmModuleAction()
        // The simulated module finishes on the third result, two seconds after the start.
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        XCTAssertEqual(store.moduleWorkspace?.result?.contains("02"), true)
        let records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.routine"])
        XCTAssertEqual(records.map(\.tier), [.actuate])
        XCTAssertEqual(records[0].commands, ["31 01 03 10"])
        XCTAssertEqual(records.map(\.outcome), [.completed])
    }

    func testModulesWithoutATPMSDefinitionOfferNone() async throws {
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
                              telemetryPreferences: defaults, auditLog: log, codingStore: coding, definitionsDirectory: nil)
        defer { store.shutdown() }
        XCTAssertTrue(store.tpmsModules.isEmpty, "Nothing scanned, nothing claimed")
        store.startDemo()
        store.startModuleScan()
        store.openModule(try XCTUnwrap(store.moduleScan?.modules.first { $0.requestID == 0x710 }))
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.capabilities.tpms)
    }
}
