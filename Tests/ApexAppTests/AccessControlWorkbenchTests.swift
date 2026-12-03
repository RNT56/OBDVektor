import ApexAgentCore
import Darwin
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

    func testDirectAgentEmissionsClearUsesOneWritePerTicketThroughMCP() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("Agent")
        let sharing = AgentAccessController(directory: directory, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        let store = Workbench(startInDemo: false, telemetryPreferences: defaults, auditLog: log, agentAccess: sharing)
        defer { store.shutdown() }
        let adapter = AccessAdapter(authorization: store.accessAuthorization)
        store.connect(using: adapter)
        try await wait { store.status == .live }
        sharing.setEnabled(true)
        XCTAssertTrue(sharing.isEnabled, sharing.error ?? "Agent access unavailable")
        let client = try EmissionsTestClient(directory: directory)
        try await client.initialize()
        store.setAgentEmissionPermission(true)
        XCTAssertNil(store.agentEmissionAccess)
        store.accessCeiling = .clear
        let session = store.caseConnectionID.uuidString
        let disabled = try await client.clear(session: session, ticket: UUID().uuidString)
        XCTAssertEqual(disabled["isError"], .bool(true))
        store.setAgentEmissionPermission(true)
        let status = try await client.call("vector_status")["structuredContent"]
        XCTAssertEqual(status["diagnostic_session"], .string(session))
        guard case let .string(ticket) = status["emissions_clear"]["ticket"] else { return XCTFail("Missing vehicle ticket") }
        let wrongVehicle = try await client.clear(session: UUID().uuidString, ticket: ticket)
        XCTAssertEqual(wrongVehicle["isError"], .bool(true))
        let first = try await client.clear(session: session, ticket: ticket)
        XCTAssertEqual(first["isError"], .bool(false))
        let receipt = first["structuredContent"]
        XCTAssertEqual(receipt["outcome"], .string("completed"))
        XCTAssertEqual(receipt["audit_recorded"], .bool(true))
        XCTAssertEqual(receipt["ecus"], .array([.object(["ecu": .string("7E8"), "outcome": .string("cleared")])]))
        guard case .array(let coverage) = receipt["rescan"]["coverage"] else { return XCTFail("Missing rescan") }
        XCTAssertFalse(coverage.isEmpty)
        let again = try await client.clear(session: session, ticket: ticket)
        XCTAssertEqual(again["structuredContent"], receipt)
        let next = try await client.call("vector_status")["structuredContent"]["emissions_clear"]["ticket"]
        guard case let .string(newTicket) = next else { return XCTFail("Missing next ticket") }
        XCTAssertNotEqual(newTicket, ticket)
        let sent = await adapter.sent
        XCTAssertEqual(sent.filter { $0 == "04" }.count, 1)
        let index = try XCTUnwrap(sent.firstIndex(of: "04"))
        XCTAssertTrue(["03", "07", "0A", "0101"].allSatisfy(sent[index...].contains))
        let records = await log.recent()
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(records.first?.detail?.contains("MCP · Emissions test") == true)

        await adapter.useClearReply("7E8 03 7F 04 22")
        let declined = try await client.clear(session: session, ticket: newTicket)["structuredContent"]
        XCTAssertEqual(declined["outcome"], .string("declined"))
        XCTAssertEqual(declined["ecus"], .array([.object(["ecu": .string("7E8"), "outcome": .string("declined"), "negative_response_code": .number(34)])]))
        let current = try await client.call("vector_status")["structuredContent"]["emissions_clear"]["ticket"]
        guard case let .string(thirdTicket) = current else { return XCTFail("Missing ticket after decline") }
        await adapter.useClearReply("NO DATA")
        let missing = try await client.clear(session: session, ticket: thirdTicket)["structuredContent"]
        XCTAssertEqual(missing["outcome"], .string("noResponse"))
        let duplicate = try await client.clear(session: session, ticket: thirdTicket)["structuredContent"]
        XCTAssertEqual(duplicate, missing)
        store.accessCeiling = .read
        XCTAssertNil(store.agentEmissionAccess)
        let revoked = try await client.clear(session: session, ticket: newTicket)
        XCTAssertEqual(revoked["isError"], .bool(true))
        store.accessCeiling = .clear
        store.setAgentEmissionPermission(true)
        sharing.stopAccess()
        XCTAssertNil(store.agentEmissionAccess)
        sharing.setEnabled(true)
        store.setAgentEmissionPermission(true)
        store.disconnect()
        XCTAssertNil(store.agentEmissionAccess)
        let finalWrites = await adapter.sent.filter { $0 == "04" }
        XCTAssertEqual(finalWrites.count, 3)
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
    private var clearReply: String
    func useClearReply(_ reply: String) { clearReply = reply }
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
            case "0100": return "7E8 06 41 00 80 10 00 00"
            case "0101": return "7E8 06 41 01 00 77 01 01"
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

private actor EmissionsTestClient {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle

    init(directory: URL) throws {
        let products = Bundle(for: AccessControlWorkbenchTests.self).bundleURL.deletingLastPathComponent()
        let packaged = ProcessInfo.processInfo.environment["OBDVEKTOR_TEST_AGENT_BRIDGE"]
        process.executableURL = packaged.map { URL(fileURLWithPath: $0) } ?? products.appendingPathComponent("OBDVektorAgentBridge")
        process.arguments = ["--snapshot-directory", directory.path]
        let stdin = Pipe(), stdout = Pipe()
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
    }

    deinit { try? input.close() }

    func initialize() throws {
        _ = try rpc("initialize", ["protocolVersion":"2025-11-25","capabilities":[:],"clientInfo":["name":"Emissions test","version":"1"]])
        try send(["jsonrpc":"2.0","method":"notifications/initialized"])
    }
    func clear(session: String, ticket: String) throws -> AgentJSON {
        try call("vector_clear_emissions", ["session":session, "ticket":ticket])
    }
    func call(_ name: String, _ arguments: [String: String] = [:]) throws -> AgentJSON {
        try rpc("tools/call", ["name":name,"arguments":arguments])
    }
    private func rpc(_ method: String, _ params: [String: Any]) throws -> AgentJSON {
        try send(["jsonrpc":"2.0","id":1,"method":method,"params":params])
        var line = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while line.last != 10 {
            let count = Darwin.read(output.fileDescriptor, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CocoaError(.fileReadUnknown) }
            line.append(contentsOf: bytes.prefix(count))
        }
        return try JSONDecoder().decode(AgentJSON.self, from: line)["result"]
    }
    private func send(_ message: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(10)
        try input.write(contentsOf: line)
    }
}
