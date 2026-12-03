import XCTest
import ApexCore
@testable import ApexApp

@MainActor
final class ConnectionStudioTests: XCTestCase {
    private func fixture() throws -> (UserDefaults, String, URL, Workbench) {
        let suite = "VectorConnectionTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory), telemetryPreferences: preferences)
        return (preferences, suite, directory, store)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), "The bounded connection operation did not reach its expected state")
    }

    func testEndpointValidationRejectsURLsTraversalAndInvalidSpeeds() throws {
        for endpoint: SavedAdapterConnection.Endpoint in [
            .serial(path: "/dev/cu.test/../../etc/passwd", baud: 0),
            .serial(path: "/dev/cu.", baud: 0),
            .serial(path: "/dev/tty.test", baud: 0),
            .serial(path: "/dev/cu.test", baud: 12345),
            .wifi(host: "https://user:secret@example.com", port: 35000),
            .wifi(host: "adapter.example", port: 35000),
            .wifi(host: "192.168.0.10", port: 0)
        ] { XCTAssertThrowsError(try SavedAdapterConnection(endpoint: endpoint)) }
        XCTAssertNoThrow(try SavedAdapterConnection(endpoint: .wifi(host: "::1", port: 35000)))
        XCTAssertNoThrow(try SavedAdapterConnection(endpoint: .wifi(host: "fe80::1%VectorOfflineInterface", port: 35000)))
        XCTAssertThrowsError(try SavedAdapterConnection(endpoint: .wifi(host: "fe80::1%", port: 35000)))
        XCTAssertThrowsError(try SavedAdapterConnection(endpoint: .wifi(host: "127.0.0.1%en0", port: 35000)))
        XCTAssertNoThrow(try SavedAdapterConnection(endpoint: .serial(path: "/dev/cu.OBDII-SPP", baud: 0)))
    }

    func testSavedTargetsRoundTripWithBoundedSchemaAndNoVehicleData() throws {
        let (preferences, suite, directory, store) = try fixture()
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        for endpoint: SavedAdapterConnection.Endpoint in [
            .serial(path: "/dev/cu.test", baud: 115200),
            .wifi(host: "192.168.0.10", port: 35000),
            .bluetooth(id: UUID())
        ] {
            let target = try SavedAdapterConnection(endpoint: endpoint, protocolSelection: .can11_500)
            AdapterConnectionPreferences.save(target, to: preferences)
            XCTAssertEqual(AdapterConnectionPreferences.load(from: preferences), target)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(preferences.data(forKey: AdapterConnectionPreferences.key))) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["version", "endpoint", "protocolSelection"])
        }
        preferences.set(Data(repeating: 32, count: 4097), forKey: AdapterConnectionPreferences.key)
        XCTAssertNil(AdapterConnectionPreferences.load(from: preferences))
        preferences.set(Data("{}".utf8), forKey: AdapterConnectionPreferences.key)
        XCTAssertNil(AdapterConnectionPreferences.load(from: preferences))
        AdapterConnectionPreferences.forget(from: preferences)
        XCTAssertNil(preferences.object(forKey: AdapterConnectionPreferences.key))
    }

    func testLoadingSavedAdapterIsPassiveAndLeavesConnectionSelectionUntouched() async throws {
        let suite = "VectorConnectionTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = try SavedAdapterConnection(endpoint: .bluetooth(id: UUID()))
        AdapterConnectionPreferences.save(target, to: preferences)
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory), telemetryPreferences: preferences)
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        for _ in 0..<4 { await Task.yield() }
        XCTAssertEqual(store.lastSuccessfulConnection, target)
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertEqual(store.connectionMethod, .serial)
        XCTAssertNil(store.selectedBluetoothID)
        XCTAssertNil(store.connectionStartedAt)
    }

    func testMissingSavedSerialAdapterCannotReconnectToAnotherPort() throws {
        let (preferences, suite, directory, store) = try fixture()
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let target = try SavedAdapterConnection(endpoint: .serial(path: "/dev/cu.VectorMissing-\(UUID().uuidString)", baud: 0))
        AdapterConnectionPreferences.save(target, to: preferences)
        // A new workbench loads the saved target without applying it.
        let restored = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory), telemetryPreferences: preferences)
        defer { restored.shutdown() }
        let originalSelection = restored.selectedSerialPath
        restored.reconnectLastAdapter()
        XCTAssertEqual(restored.status, .disconnected)
        XCTAssertEqual(restored.selectedSerialPath, originalSelection)
        XCTAssertNotNil(restored.connectionError)
        XCTAssertEqual(AdapterConnectionPreferences.load(from: preferences), target)
    }

    func testReconnectingSavedAdapterRestoresELMRouteAfterDirectInterfaceSelection() throws {
        let suite = "VectorConnectionTests.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = try SavedAdapterConnection(endpoint: .wifi(host: "127.0.0.1", port: 35000), protocolSelection: .can11_500)
        AdapterConnectionPreferences.save(target, to: preferences)
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory), telemetryPreferences: preferences)
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        store.directInterface = true
        store.selectedProtocol = .can29_250
        store.tcpHost = "192.168.1.1"
        store.tcpPort = "13400"

        // Inspect the restored route synchronously, before its connection task can open a socket.
        store.reconnectLastAdapter()
        XCTAssertFalse(store.directInterface)
        XCTAssertEqual(store.connectionMethod, .wifi)
        XCTAssertEqual(store.selectedProtocol, target.protocolSelection)
        XCTAssertEqual(try store.connectionSelection(), target)
        store.disconnect()
    }

    func testOnlySuccessfulPhysicalInitializationRemembersItsExactTarget() async throws {
        let (preferences, suite, directory, store) = try fixture()
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let target = try SavedAdapterConnection(endpoint: .wifi(host: "127.0.0.1", port: 35000), protocolSelection: .can11_500)
        let transport = ConnectionPreferenceFixture()
        store.connect(using: transport, rememberedTarget: target)
        XCTAssertNil(AdapterConnectionPreferences.load(from: preferences))
        store.selectedProtocol = .can29_250
        try await waitUntil { store.status == .live }
        XCTAssertEqual(store.lastSuccessfulConnection, target)
        XCTAssertEqual(AdapterConnectionPreferences.load(from: preferences), target)
        let commands = await transport.commands
        XCTAssertTrue(commands.contains("ATSP6"))
        XCTAssertFalse(commands.contains("ATSP9"))
        store.disconnect()

        let different = try SavedAdapterConnection(endpoint: .bluetooth(id: UUID()))
        store.connect(using: ConnectionPreferenceFixture(fails: true), rememberedTarget: different)
        try await waitUntil { store.status == .failed }
        XCTAssertEqual(AdapterConnectionPreferences.load(from: preferences), target)
        store.connect(using: ConnectionPreferenceFixture(), replay: true, rememberedTarget: different)
        try await waitUntil { store.status == .live }
        XCTAssertTrue(store.isReplay)
        XCTAssertEqual(AdapterConnectionPreferences.load(from: preferences), target)
        store.forgetLastAdapter()
        XCTAssertNil(store.lastSuccessfulConnection)
        XCTAssertNil(AdapterConnectionPreferences.load(from: preferences))
        XCTAssertEqual(store.status, .live)
    }

    func testCancellingInitializationLeavesSavedTargetUnchanged() async throws {
        let (preferences, suite, directory, store) = try fixture()
        defer { store.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: directory) }
        let target = try SavedAdapterConnection(endpoint: .wifi(host: "127.0.0.1", port: 35000))
        store.connect(using: ConnectionPreferenceFixture(delayed: true), rememberedTarget: target)
        XCTAssertEqual(store.status, .connecting)
        store.disconnect()
        for _ in 0..<4 { await Task.yield() }
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertNil(store.lastSuccessfulConnection)
        XCTAssertNil(AdapterConnectionPreferences.load(from: preferences))
    }
}

private actor ConnectionPreferenceFixture: ELMTransport {
    let fails: Bool
    let delayed: Bool
    private(set) var commands: [String] = []
    init(fails: Bool = false, delayed: Bool = false) {
        self.fails = fails
        self.delayed = delayed
    }
    func open() async throws {
        if fails { throw TransportError.disconnected }
        if delayed { try await Task.sleep(for: .seconds(5)) }
    }
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        commands.append(command)
        switch command {
        case "ATZ": return "ELM327 test fixture"
        case "ATDP": return "ISO 15765-4 CAN"
        case "0100": return "7E8 06 41 00 00 10 00 00"
        case "010C": return "7E8 04 41 0C 0F A0"
        default: return command.hasPrefix("AT") ? "OK" : "NO DATA"
        }
    }
}
