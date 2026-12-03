import Foundation
import XCTest
import Darwin
import ApexAgentCore

final class AgentAccessTests: XCTestCase {
    func testJSONRPCDistinguishesParseRequestAndParameterErrors() throws {
        let server = AgentMCPServer()
        for (request, code) in [("{", -32700), ("[]", -32600), ("null", -32600), ("{\"jsonrpc\":\"2.0\",\"id\":true,\"method\":\"ping\"}", -32600), ("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\",\"params\":\"invalid\"}", -32602)] {
            let response = try XCTUnwrap(server.handle(Data(request.utf8)))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
            XCTAssertEqual((json["error"] as? [String: Any])?["code"] as? Int, code)
        }
    }

    func testSnapshotPermissionsExpiryAndImmediateRevocation() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        let now = Date()
        let snapshot = AgentSnapshot(sessionID: UUID(), context: context(), now: now)
        try store.publish(snapshot)
        XCTAssertEqual(try store.read(now: now), snapshot)
        XCTAssertEqual(try permissions(directory), 0o700)
        XCTAssertEqual(try permissions(directory.appendingPathComponent("snapshot.json")), 0o600)
        XCTAssertThrowsError(try store.read(now: now.addingTimeInterval(4.1))) { error in
            guard case AgentStoreError.expired = error else { return XCTFail("Expected crash expiry") }
        }
        try store.revoke()
        XCTAssertThrowsError(try store.read(now: now))
        try store.revoke()
    }

    func testRejectsSharedDirectoryAndUnsafeSnapshotFilePermissions() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        try store.publish(.init(sessionID: UUID(), context: context()))
        let file = directory.appendingPathComponent("snapshot.json")
        XCTAssertEqual(chmod(file.path, 0o644), 0)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.publish(.init(sessionID: UUID(), context: context())))
        XCTAssertEqual(chmod(directory.path, 0o755), 0)
        XCTAssertThrowsError(try AgentSnapshotStore(directory: directory))
    }

    func testRejectsSnapshotSymlinksHardlinksAndDirectorySymlinks() throws {
        let directory = temporaryDirectory()
        let alias = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer {
            removeTemporaryDirectory(alias)
            removeTemporaryDirectory(directory)
        }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        let target = directory.appendingPathComponent("target")
        let snapshot = directory.appendingPathComponent("snapshot.json")
        let original = Data("private target".utf8)
        try original.write(to: target)
        XCTAssertEqual(chmod(target.path, 0o600), 0)
        XCTAssertEqual(symlink(target.path, snapshot.path), 0)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.publish(.init(sessionID: UUID(), context: context())))
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(unlink(snapshot.path), 0)
        XCTAssertEqual(link(target.path, snapshot.path), 0)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.publish(.init(sessionID: UUID(), context: context())))
        XCTAssertEqual(symlink(directory.path, alias.path), 0)
        XCTAssertThrowsError(try AgentSnapshotStore(directory: alias))
    }

    func testRejectsExtendedACLsThatOverridePrivateModeBits() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        try store.publish(.init(sessionID: UUID(), context: context()))
        let file = directory.appendingPathComponent("snapshot.json")
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow read", file.path]
        try chmod.run()
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)
        XCTAssertEqual(try permissions(file), 0o600)
        XCTAssertThrowsError(try store.read())
        XCTAssertThrowsError(try store.publish(.init(sessionID: UUID(), context: context())))
    }

    func testMCPHandshakeToolsAndAllReadoutSectionsArePassive() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        try store.publish(.init(sessionID: UUID(), context: context()))
        let server = AgentMCPServer(directory: directory)
        XCTAssertEqual(try response(server, method: "tools/list")["error"].flatMap { $0 as? [String: Any] }?["code"] as? Int, -32002)
        try initialize(server)
        let listed = try response(server, method: "tools/list")
        let tools = try XCTUnwrap((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, AgentToolCatalog.all.count)
        let passiveTools = tools.filter { AgentToolCatalog.passiveToolNames.contains(($0["name"] as? String) ?? "") }
        XCTAssertEqual(passiveTools.count, 6)
        for tool in passiveTools {
            XCTAssertEqual((tool["annotations"] as? [String: Bool])?["readOnlyHint"], true)
            let name = try XCTUnwrap(tool["name"] as? String)
            let call = try response(server, method: "tools/call", params: ["name": name, "arguments": [:]])
            let result = try XCTUnwrap(call["result"] as? [String: Any])
            XCTAssertEqual(result["isError"] as? Bool, false)
            let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
            XCTAssertNotNil(structured["captured_at"])
            XCTAssertNotNil(structured["expires_at_unix"])
            XCTAssertNotNil(structured["session_id"] as? String)
            XCTAssertEqual(structured["vehicle_source"] as? String, "simulated")
            XCTAssertEqual(structured["connection_state"] as? String, "demo")
            XCTAssertEqual(structured["acquisition_paused"] as? Bool, false)
            XCTAssertTrue(structured["latest_measurement_at"] is NSNull)
            XCTAssertTrue(structured["diagnostics_scanned_at"] is NSNull)
            XCTAssertNotNil(structured["freshness_policy"] as? String)
        }
        let writeAttempt = try response(server, method: "tools/call", params: ["name": "clear_codes", "arguments": [:]])
        XCTAssertEqual((writeAttempt["error"] as? [String: Any])?["code"] as? Int, -32602)
        let rawCommand = try response(server, method: "tools/call", params: ["name": "vector_signals", "arguments": ["command": "04"]])
        XCTAssertEqual((rawCommand["error"] as? [String: Any])?["code"] as? Int, -32602)
        // Typed analyst tools also reject invalid CAN IDs, oversized sweeps, and unexpected raw command arguments.
        let badSweep = try response(server, method: "tools/call", params: [
            "name": "vector_request_sweep",
            "arguments": ["module_request": "07DF", "start_did": "F400", "end_did": "F40F"]
        ])
        XCTAssertEqual((badSweep["error"] as? [String: Any])?["code"] as? Int, -32602)
        let hugeSweep = try response(server, method: "tools/call", params: [
            "name": "vector_request_sweep",
            "arguments": ["module_request": "07E0", "start_did": "0000", "end_did": "0200"]
        ])
        XCTAssertEqual((hugeSweep["error"] as? [String: Any])?["code"] as? Int, -32602)
        let events = try store.activities()
        XCTAssertEqual(events.filter { $0.outcome == "served" }.count, 7)
        XCTAssertEqual(events.filter { $0.outcome == "rejected" }.count, 4)
        XCTAssertEqual(try permissions(directory.appendingPathComponent("activity.jsonl")), 0o600)
        try store.revoke()
        let disabled = try response(server, method: "tools/call", params: ["name": "vector_context"])
        XCTAssertEqual((disabled["result"] as? [String: Any])?["isError"] as? Bool, true)
    }

    func testMCPInboxRoundTripEnforcesOwnerPermissionsAndCleansUpOnRevoke() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        let sessionID = UUID()
        try store.publish(.init(sessionID: sessionID, context: context()))

        // Background responder simulating the running OBDVektor app polling the inbox.
        let done = XCTestExpectation(description: "inbox handled")
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if let pending = try? store.pendingRequests(), let req = pending.first {
                    XCTAssertEqual(req.tool, "vector_request_sweep")
                    XCTAssertEqual(req.sessionID, sessionID)
                    let reply = AgentInboxResponse(
                        id: req.id, ok: true,
                        payload: .object(["responded_count": .number(2), "module_request": .string("07E0")])
                    )
                    try? store.completeRequest(id: req.id, response: reply)
                    done.fulfill()
                    return
                }
                usleep(10_000)
            }
        }

        let server = AgentMCPServer(directory: directory, requestTimeout: 3.0)
        try initialize(server)
        let call = try response(server, method: "tools/call", params: [
            "name": "vector_request_sweep",
            "arguments": ["module_request": "07E0", "start_did": "F400", "end_did": "F40F", "samples_per_did": 2]
        ])
        wait(for: [done], timeout: 3.0)
        let result = try XCTUnwrap(call["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, false)
        let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["responded_count"] as? Int, 2)
        XCTAssertEqual(structured["module_request"] as? String, "07E0")

        // Enqueue an unhandled request and verify revoke() wipes inbox files immediately.
        try store.enqueueRequest(AgentInboxRequest(sessionID: sessionID, client: "Test", tool: "vector_profile_fingerprint"))
        XCTAssertEqual(try store.pendingRequests().count, 1)
        try store.revoke()
        XCTAssertTrue(try store.pendingRequests().isEmpty)
    }

    func testActivityLogConcurrentWritersAndBoundedRetention() async throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<80 {
                group.addTask { try store.appendActivity(.init(client: "client \(index)", method: "vector_status", outcome: "served")) }
            }
            try await group.waitForAll()
        }
        let events = try store.activities()
        XCTAssertEqual(events.count, 50)
        XCTAssertEqual(Set(events.map(\.id)).count, 50)
    }

    func testBundledHelperStdioEndToEndAndOversizedMessageRecovery() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        let captured = context()
        let sessionID = UUID()
        try store.publish(.init(sessionID: sessionID, context: captured))
        let heartbeat = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        heartbeat.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        heartbeat.setEventHandler { try? store.publish(.init(sessionID: sessionID, context: captured)) }
        heartbeat.resume()
        defer { heartbeat.cancel() }
        let helper = try helperURL()
        let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "E2E test", "version": "1"]]]
        let requests: [[String: Any]] = [initialize,
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "vector_signals", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "vehicle_write", "arguments": [:]]]]
        var input = Data()
        for request in requests {
            input.append(try JSONSerialization.data(withJSONObject: request))
            input.append(10)
        }
        input.append(Data(repeating: 65, count: 70_000))
        input.append(10)
        input.append(try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 5, "method": "ping"]))
        input.append(10)
        let process = Process()
        process.executableURL = helper
        process.arguments = ["--snapshot-directory", directory.path]
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let responses = try output.split(separator: 10).map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]) }
        XCTAssertEqual(responses.count, 6)
        let signals = try XCTUnwrap(responses.first { $0["id"] as? Int == 3 }?["result"] as? [String: Any])
        XCTAssertEqual(signals["isError"] as? Bool, false)
        XCTAssertEqual((signals["structuredContent"] as? [String: Any])?["current_measurements"] as? [[String: String]], [["ecu": "7E8", "pid": "0C"]])
        XCTAssertEqual((responses.first { $0["id"] as? Int == 4 }?["error"] as? [String: Any])?["code"] as? Int, -32602)
        XCTAssertTrue(responses.contains { ($0["error"] as? [String: Any])?["code"] as? Int == -32700 })
        XCTAssertNotNil(responses.first { $0["id"] as? Int == 5 }?["result"])
        XCTAssertEqual(try store.activities().filter { $0.method == "vector_signals" }.count, 1)
    }

    private func initialize(_ server: AgentMCPServer) throws {
        let handshake = try response(server, method: "initialize", params: ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "Tests", "version": "1"]])
        XCTAssertNotNil(handshake["result"])
        let notification = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertNil(server.handle(notification))
    }

    private func response(_ server: AgentMCPServer, method: String, params: [String: Any] = [:]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(server.handle(data))) as? [String: Any])
    }

    private func removeTemporaryDirectory(_ directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("vector-agent-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func permissions(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    func testEveryMCPReadoutRetainsHistoricalPausedReplayProvenance() throws {
        let directory = temporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try AgentSnapshotStore(directory: directory, create: true)
        let sessionID = UUID()
        let measuredAt = "2025-01-01T10:00:00Z"
        let scannedAt = "2025-01-01T10:01:00Z"
        let snapshot = AgentJSON.object([
            "captured_at": .string("2026-12-01T00:00:00Z"),
            "vehicle": .object(["source": .string("adapter_replay")]),
            "connection_state": .string("live"), "acquisition_paused": .bool(true),
            "adapter_replay": .bool(true), "latest_measurement_at": .string(measuredAt),
            "diagnostics": .object(["scanned_at": .string(scannedAt)])
        ])
        try store.publish(.init(sessionID: sessionID, context: snapshot))
        let server = AgentMCPServer(directory: directory)
        try initialize(server)
        let listed = try response(server, method: "tools/list")
        let tools = try XCTUnwrap((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        for tool in tools where AgentToolCatalog.passiveToolNames.contains((tool["name"] as? String) ?? "") {
            let name = try XCTUnwrap(tool["name"] as? String)
            let call = try response(server, method: "tools/call", params: ["name": name, "arguments": [:]])
            let result = try XCTUnwrap(call["result"] as? [String: Any])
            let structured = try XCTUnwrap(result["structuredContent"] as? [String: Any])
            XCTAssertEqual(structured["session_id"] as? String, sessionID.uuidString, name)
            XCTAssertEqual(structured["vehicle_source"] as? String, "adapter_replay", name)
            XCTAssertEqual(structured["acquisition_paused"] as? Bool, true, name)
            XCTAssertEqual(structured["adapter_replay"] as? Bool, true, name)
            XCTAssertEqual(structured["latest_measurement_at"] as? String, measuredAt, name)
            XCTAssertEqual(structured["diagnostics_scanned_at"] as? String, scannedAt, name)
        }
    }

    private func helperURL() throws -> URL {
        let products = Bundle(for: AgentAccessTests.self).bundleURL.deletingLastPathComponent()
        let helper = products.appendingPathComponent("OBDVektorAgentBridge")
        return try XCTUnwrap(FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil,
                             "Missing OBDVektorAgentBridge in the current test build.")
    }

    private func context() -> AgentJSON {
        .object(["captured_at": .string("2026-12-01T00:00:00Z"), "connection_state": .string("demo"), "acquisition_paused": .bool(false),
                 "vehicle": .object(["source": .string("simulated")]), "current_measurements": .array([.object(["ecu": .string("7E8"), "pid": .string("0C")])]),
                 "history": .array([]), "supported_pids": .array([.string("0C")]), "decoded_catalog_pids": .array([.string("0C")]),
                 "diagnostics": .object(["checked": .bool(true)]), "freeze_frame": .object(["state": .string("not_requested")]),
                 "onboard_monitor_tests": .object([:]), "raw_parameter": .object([:]), "bounds": .object([:])])
    }
}
