@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AccessControlWorkbenchTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var log: WriteAuditLog!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-access-\(UUID().uuidString)")
        suiteName = "vector.tests.access.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        log = WriteAuditLog(directory: root.appendingPathComponent("Audit"))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore() -> Workbench {
        Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
                  telemetryPreferences: defaults, auditLog: log, codingStore: CodingBackupStore(directory: root.appendingPathComponent("Coding")), definitionsDirectory: nil)
    }

    func testReadOnlyIsTheDefaultAndUngrantableStoredTiersFallBack() {
        let store = makeStore()
        defer { store.shutdown() }
        XCTAssertEqual(store.accessCeiling, .read)
        XCTAssertFalse(store.canClearFaults)
        store.accessCeiling = .clear
        store.shutdown()

        let reopened = makeStore()
        XCTAssertEqual(reopened.accessCeiling, .clear)
        // Enabled, but there is no live vehicle, and the simulator has nothing to erase.
        XCTAssertFalse(reopened.canClearFaults)
        reopened.startDemo()
        XCTAssertFalse(reopened.canClearFaults)
        reopened.requestFaultClear(.emission)
        XCTAssertNil(reopened.pendingClearRequest)
        reopened.shutdown()

        defaults.set(9, forKey: "vector.accessTier")
        let tampered = makeStore()
        XCTAssertEqual(tampered.accessCeiling, .read)
        tampered.shutdown()
    }

    func testNothingIsSentWithoutTheTierAndAConfirmation() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        let adapter = AccessAdapter(authorization: store.accessAuthorization)
        store.connect(using: adapter)
        try await wait { store.status == .live }

        // Read-only: the request is not even raised.
        store.requestFaultClear(.emission)
        XCTAssertNil(store.pendingClearRequest)

        store.accessCeiling = .clear
        XCTAssertTrue(store.canClearFaults)
        store.requestFaultClear(.emission)
        XCTAssertEqual(store.pendingClearRequest, .emission)
        store.cancelFaultClear()
        XCTAssertNil(store.pendingClearRequest)
        store.confirmFaultClear()
        XCTAssertFalse(store.clearInProgress)

        try await Task.sleep(for: .milliseconds(400))
        let sent = await adapter.sent
        XCTAssertFalse(sent.contains("04"))
        let grant = await store.accessAuthorization.activeGrant
        XCTAssertNil(grant)
        let records = await log.recent()
        XCTAssertTrue(records.isEmpty)
    }

    func testConfirmedEmissionClearSendsOnceLogsAndReadsAgain() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        let adapter = AccessAdapter(authorization: store.accessAuthorization)
        store.connect(using: adapter)
        try await wait { store.status == .live }
        store.accessCeiling = .clear

        store.requestFaultClear(.emission)
        store.confirmFaultClear()
        XCTAssertTrue(store.clearInProgress)
        XCTAssertFalse(store.canClearFaults)
        try await wait { !store.clearInProgress }
        try await wait { await adapter.sent.last(where: { $0 == "03" || $0 == "04" }) == "03" }

        let sent = await adapter.sent
        XCTAssertEqual(sent.filter { $0 == "04" }.count, 1)
        let clearIndex = try XCTUnwrap(sent.firstIndex(of: "04"))
        XCTAssertTrue(sent[clearIndex...].contains("03"), "Fault memory is read again after the clear")
        let denied = await adapter.denied
        XCTAssertTrue(denied.isEmpty)

        // The grant ends with the action; a second erase needs a new confirmation.
        let grant = await store.accessAuthorization.activeGrant
        XCTAssertNil(grant)
        let trail = await store.accessAuthorization.trail
        XCTAssertEqual(trail.map(\.command), ["04"])
        XCTAssertEqual(trail.first?.operation, "obd.clearFaultMemory")

        let records = await log.recent()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].operation, "obd.clearFaultMemory")
        XCTAssertEqual(records[0].tier, .clear)
        XCTAssertEqual(records[0].commands, ["04"])
        XCTAssertEqual(records[0].outcome, .completed)
        XCTAssertEqual(records[0].target, "7E8")
        try await wait { store.auditRecords.count == 1 }
        XCTAssertEqual(store.notification, L10n.text("Fault memory cleared"))
    }

    func testDeclinedClearIsLoggedAsDeclined() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        let adapter = AccessAdapter(authorization: store.accessAuthorization, clearReply: "7E8 03 7F 04 22")
        store.connect(using: adapter)
        try await wait { store.status == .live }
        store.accessCeiling = .clear
        store.requestFaultClear(.emission)
        store.confirmFaultClear()
        try await wait { !store.clearInProgress }
        let records = await log.recent()
        XCTAssertEqual(records.map(\.outcome), [.declined])
        XCTAssertEqual(records.first?.detail, "7E8 declined 0x22")
        XCTAssertEqual(store.notification, L10n.text("The vehicle declined to clear fault memory"))
    }

    func testConfirmedModuleClearAddressesOnlyThatModule() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        let adapter = AccessAdapter(authorization: store.accessAuthorization)
        store.connect(using: adapter)
        try await wait { store.status == .live }
        store.accessCeiling = .clear
        store.startModuleScan()
        try await wait { store.moduleScan != nil }
        let module = try XCTUnwrap(store.moduleScan?.modules.first { $0.requestID == 0x714 })
        XCTAssertEqual(module.codes.count, 1)

        let request = FaultClearRequest.module(requestID: module.requestID, responseID: module.responseID, name: module.displayName)
        store.requestFaultClear(request)
        XCTAssertEqual(store.pendingClearRequest, request)
        store.confirmFaultClear()
        try await wait { store.moduleClearResults[0x714] != nil }
        XCTAssertEqual(store.moduleClearResults[0x714], .init(ecu: "77E", outcome: .cleared))

        let writes = await adapter.writes
        XCTAssertEqual(writes.map(\.command), ["14FFFFFF"])
        XCTAssertEqual(writes.first?.header, 0x714)
        let sent = await adapter.sent
        XCTAssertFalse(sent.contains("04"))
        try await wait { await adapter.header == 0x7DF }
        let records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["uds.clearFaultMemory"])
        XCTAssertEqual(records.first?.target, "714 → 77E")
        XCTAssertEqual(store.status, .live)
    }

    func testAccessTableHasTheSameKeysInBothLanguagesAndCoversTheViews() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func keys(_ language: String) throws -> Set<String> {
            let url = project.appendingPathComponent("Sources/ApexCore/Resources/\(language).lproj/AccessControl.strings")
            return Set(try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String]).keys)
        }
        let english = try keys("en")
        XCTAssertEqual(english, try keys("de"))
        let regex = try NSRegularExpression(pattern: #"access(?:Text|Format)\(\"([a-zA-Z.]+)\""#)
        for file in ["AccessControlViews.swift", "DiagnosticsPage.swift", "ModuleScanView.swift", "ModuleWorkspaceView.swift", "ConnectionSheet.swift", "Workbench.swift"] {
            let source = try String(contentsOf: project.appendingPathComponent("Sources/ApexApp/\(file)"), encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let key = String(source[try XCTUnwrap(Range(match.range(at: 1), in: source))])
                if key.hasSuffix(".") { continue }
                XCTAssertTrue(english.contains(key), "Missing AccessControl key \(key) in \(file)")
            }
        }
        for tier in AccessTier.allCases { XCTAssertFalse(tier.title.hasPrefix("tier.")) }
        for operation in ["obd.clearFaultMemory", "uds.clearFaultMemory"] { XCTAssertTrue(english.contains("operation." + operation)) }
        for outcome in ["completed", "declined", "unconfirmed", "noResponse", "failed"] { XCTAssertTrue(english.contains("outcome." + outcome)) }
    }

    private func wait(_ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for the workbench", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Applies the hardware-boundary check with the store's own authorization, like a real transport.
private actor AccessAdapter: ELMTransport {
    private let authorization: AccessAuthorization
    private let clearReply: String
    var sent: [String] = []
    var denied: [String] = []
    var writes: [(command: String, header: UInt16)] = []
    var header: UInt16 = 0x7DF

    init(authorization: AccessAuthorization, clearReply: String = "7E8 01 44") {
        self.authorization = authorization
        self.clearReply = clearReply
    }
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        do {
            try await AdapterCommandPolicy.authorize(command, with: authorization)
        } catch {
            denied.append(command)
            throw error
        }
        sent.append(command)
        if !AdapterCommandPolicy.allows(command) { writes.append((command, header)) }
        if command == "ATZ" { return "ELM327 v1.5" }
        if command == "ATDPN" { return "A6" }
        if command == "ATDP" { return "AUTO, ISO 15765-4 (CAN 11/500)" }
        if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
        if command.hasPrefix("AT") { return "OK" }
        if header == 0x7DF {
            switch command {
            case "0100": return "7E8 06 41 00 00 10 00 00"
            case "04": return clearReply
            case "03": return "7E8 02 43 00"
            default: return "NO DATA"
            }
        }
        if header == 0x714 {
            switch command {
            case "22F186": return "77E 04 62 F1 86 01"
            case "19020D": return "77E 07 59 02 FF C1 00 87 09"
            case "14FFFFFF": return "77E 01 54"
            default: return "NO DATA"
            }
        }
        return "NO DATA"
    }
}
