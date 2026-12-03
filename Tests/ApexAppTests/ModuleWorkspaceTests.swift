@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class ModuleWorkspaceTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var log: WriteAuditLog!
    private var coding: CodingBackupStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-workspace-\(UUID().uuidString)")
        suiteName = "vector.tests.workspace.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        log = WriteAuditLog(directory: root.appendingPathComponent("Audit"))
        coding = CodingBackupStore(directory: root.appendingPathComponent("Coding"))
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore(definitions: URL? = nil) -> Workbench {
        Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
                  telemetryPreferences: defaults, auditLog: log, codingStore: coding, definitionsDirectory: definitions)
    }
    private func openDemoModule(_ store: Workbench, _ requestID: UInt16) throws {
        if store.status != .demo { store.startDemo() }
        store.startModuleScan()
        store.openModule(try XCTUnwrap(store.moduleScan?.modules.first { $0.requestID == requestID }))
    }
    private func wait(_ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for the workbench", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testOpeningAModuleReadsItsLiveValues() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        try openDemoModule(store, 0x7E0)
        try await wait { !store.moduleBusy }
        let workspace = try XCTUnwrap(store.moduleWorkspace)
        XCTAssertEqual(workspace.address, .init(request: 0x7E0, response: 0x7E8))
        XCTAssertEqual(workspace.readings.first { $0.definition.id == "rpm" }?.value, 800)
        XCTAssertEqual(workspace.readings.first { $0.definition.id == "coolant" }?.value, 82)
        XCTAssertNil(workspace.message)
        let records = await log.recent()
        XCTAssertTrue(records.isEmpty, "Reads are not write actions")
    }

    func testActionsNeedTheirTierAndAConfirmation() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        try openDemoModule(store, 0x710)
        try await wait { !store.moduleBusy }
        let capabilities = try XCTUnwrap(store.moduleWorkspace?.capabilities)
        let actuator = ModuleOperation.actuator(try XCTUnwrap(capabilities.actuators.first))
        let routine = ModuleOperation.routine(try XCTUnwrap(capabilities.routines.first))

        // Read-only and clear levels offer no actuation.
        for tier in [AccessTier.read, .clear] {
            store.accessCeiling = tier
            XCTAssertEqual(store.blocker(for: actuator), "blocked.tier")
            store.requestModuleOperation(actuator)
            XCTAssertNil(store.pendingModuleAction)
        }
        store.accessCeiling = .actuate
        XCTAssertNil(store.blocker(for: actuator))
        store.requestModuleOperation(actuator)
        XCTAssertNotNil(store.pendingModuleAction)
        XCTAssertFalse(store.moduleBusy)
        store.cancelModuleAction()
        try await Task.sleep(for: .milliseconds(150))
        var records = await log.recent()
        XCTAssertTrue(records.isEmpty)

        store.requestModuleOperation(actuator)
        store.confirmModuleAction()
        XCTAssertTrue(store.moduleBusy)
        try await wait { store.moduleProgress != nil }
        store.stopModuleOperation()
        try await wait { !store.moduleBusy }
        XCTAssertNotNil(store.moduleWorkspace?.result)
        XCTAssertNil(store.moduleWorkspace?.message)
        let grant = await store.accessAuthorization.activeGrant
        XCTAssertNil(grant)

        store.requestModuleOperation(routine)
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.routine", "uds.actuator"])
        XCTAssertEqual(records.map(\.tier), [.actuate, .actuate])
        XCTAssertEqual(records.map(\.outcome), [.completed, .completed])
        XCTAssertEqual(records[1].commands, ["2F 12 34 03 01"])
        XCTAssertEqual(records[1].target, "710")
    }

    func testProtectedRoutineNeedsTheCodingTier() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        try openDemoModule(store, 0x713)
        try await wait { !store.moduleBusy }
        let bleed = ModuleOperation.routine(try XCTUnwrap(store.moduleWorkspace?.capabilities.routines.first))
        XCTAssertEqual(bleed.tier, .code)
        store.accessCeiling = .actuate
        XCTAssertEqual(store.blocker(for: bleed), "blocked.tier")
        store.accessCeiling = .code
        store.requestModuleOperation(bleed)
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        let records = await log.recent()
        XCTAssertEqual(records.map(\.tier), [.code])
    }

    func testCodingIsBackedUpWrittenVerifiedAndRestored() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        try openDemoModule(store, 0x710)
        try await wait { !store.moduleBusy }
        store.accessCeiling = .code
        let definition = try XCTUnwrap(store.moduleWorkspace?.capabilities.codings.first)
        store.requestModuleOperation(.readCoding(definition))
        try await wait { store.moduleWorkspace?.codings["simulation:coding"] != nil && !store.moduleBusy }
        let original = try XCTUnwrap(store.moduleWorkspace?.codings["simulation:coding"]?.current.bytes)
        XCTAssertEqual(original, [0x01, 0x1F, 0x00, 0xA4])
        XCTAssertEqual(store.moduleWorkspace?.codings["simulation:coding"]?.backups.count, 0)

        store.requestModuleOperation(.writeCoding(definition, [0x01, 0x1F, 0x00, 0xA5], restoring: nil))
        XCTAssertNotNil(store.pendingModuleAction)
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        var state = try XCTUnwrap(store.moduleWorkspace?.codings["simulation:coding"])
        XCTAssertEqual(state.current.bytes, [0x01, 0x1F, 0x00, 0xA5])
        XCTAssertEqual(state.backups.map(\.bytes), [original])

        // A value of another length is refused by the engine and nothing changes.
        store.requestModuleOperation(.writeCoding(definition, [0x01], restoring: nil))
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNotNil(store.moduleWorkspace?.message)

        store.requestModuleOperation(.writeCoding(definition, original, restoring: state.backups[0]))
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        state = try XCTUnwrap(store.moduleWorkspace?.codings["simulation:coding"])
        XCTAssertEqual(state.current.bytes, original)
        let records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.restoreCoding", "uds.writeCoding", "uds.writeCoding"])
        XCTAssertEqual(records.map(\.outcome), [.completed, .failed, .completed])
    }

    func testUserDefinitionsRunOverTheAdapterOnlyWhenUnverifiedOnesAreAllowed() async throws {
        let definitions = root.appendingPathComponent("Definitions")
        try FileManager.default.createDirectory(at: definitions, withIntermediateDirectories: true)
        let pack = #"{"id":"mine","name":"Mine","version":1,"verified":true,"modules":[{"id":"cluster","name":{"en":"Cluster"},"request":"0714","response":"077E","routines":[{"id":"needle","name":{"en":"Needle sweep"},"rid":"0210"}]}]}"#
        try Data(pack.utf8).write(to: definitions.appendingPathComponent("mine.json"))
        let store = makeStore(definitions: definitions)
        defer { store.shutdown() }
        XCTAssertTrue(store.packLibrary.packs.contains { $0.id == "mine" && !$0.verified })
        let adapter = WorkspaceAdapter(authorization: store.accessAuthorization)
        store.connect(using: adapter)
        try await wait { store.status == .live }
        store.accessCeiling = .code
        store.startModuleScan()
        try await wait { store.moduleScan != nil }
        store.openModule(try XCTUnwrap(store.moduleScan?.modules.first { $0.requestID == 0x714 }))
        try await wait { !store.moduleBusy }
        let routine = ModuleOperation.routine(try XCTUnwrap(store.moduleWorkspace?.capabilities.routines.first))
        XCTAssertEqual(store.blocker(for: routine), "blocked.unverified")
        store.requestModuleOperation(routine)
        XCTAssertNil(store.pendingModuleAction)

        store.allowUnverifiedDefinitions = true
        store.requestModuleOperation(routine)
        store.confirmModuleAction()
        try await wait { !store.moduleBusy }
        XCTAssertNil(store.moduleWorkspace?.message)
        let writes = await adapter.writes
        XCTAssertEqual(writes.map(\.command), ["1003", "31010210", "1001"])
        XCTAssertTrue(writes.allSatisfy { $0.header == 0x714 })
        try await wait { await adapter.header == 0x7DF }
        let denied = await adapter.denied
        XCTAssertTrue(denied.isEmpty)
        XCTAssertEqual(store.status, .live)
    }
}

private actor WorkspaceAdapter: ELMTransport {
    private let authorization: AccessAuthorization
    var denied: [String] = []
    var writes: [(command: String, header: UInt16)] = []
    var header: UInt16 = 0x7DF
    init(authorization: AccessAuthorization) { self.authorization = authorization }
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        do { try await AdapterCommandPolicy.authorize(command, with: authorization) } catch {
            denied.append(command)
            throw error
        }
        if !AdapterCommandPolicy.allows(command) { writes.append((command, header)) }
        if command == "ATZ" { return "ELM327 v1.5" }
        if command == "ATDPN" { return "A6" }
        if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
        if command.hasPrefix("AT") { return "OK" }
        if header == 0x7DF { return command == "0100" ? "7E8 06 41 00 00 10 00 00" : "NO DATA" }
        guard header == 0x714 else { return "NO DATA" }
        switch command {
        case "22F186": return "77E 04 62 F1 86 01"
        case "19020D": return "77E 03 59 02 FF"
        case "1003": return "77E 06 50 03 00 32 01 F4"
        case "1001": return "77E 06 50 01 00 32 01 F4"
        case "31010210": return "77E 05 71 01 02 10 00"
        default: return "NO DATA"
        }
    }
}
