import Foundation
import XCTest
import ApexAgentCore
@testable import ApexApp

@MainActor
final class AgentAccessControllerTests: XCTestCase {
    func testSharingIsExplicitVINIsOptInAndStoppingRevokesImmediately() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-agent-ui-\(UUID().uuidString)")
        defer { if FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: directory) } }
        let controller = AgentAccessController(directory: directory, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        controller.setProvider { includeVIN in includeVIN ? "{\"vin\":\"EXPLICITLY-SHARED\"}" : "{}" }
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        let store = try AgentSnapshotStore(directory: directory)
        XCTAssertEqual(try store.read().context["vin"], .null)
        controller.includeVIN = true
        XCTAssertEqual(try store.read().context["vin"], .string("EXPLICITLY-SHARED"))
        controller.includeVIN = false
        XCTAssertEqual(try store.read().context["vin"], .null)
        controller.stopAccess()
        XCTAssertFalse(controller.isEnabled)
        XCTAssertThrowsError(try store.read())
    }

    func testCaptureFailureRevokesPreviouslyPublishedContext() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-agent-ui-\(UUID().uuidString)")
        defer { if FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: directory) } }
        let controller = AgentAccessController(directory: directory, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        controller.setProvider { _ in "{}" }
        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        let store = try AgentSnapshotStore(directory: directory)
        _ = try store.read()
        controller.setProvider { _ in throw CocoaError(.coderInvalidValue) }
        controller.includeVIN = true
        XCTAssertFalse(controller.isEnabled)
        XCTAssertNotNil(controller.error)
        XCTAssertThrowsError(try store.read())
    }

    func testFreshScanIsPublishedBeforeTheClientReceivesCompletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let controller = AgentAccessController(directory: directory, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        defer {
            controller.stopAccess()
            try? FileManager.default.removeItem(at: directory)
        }
        var observed = false
        controller.setProvider { _ in observed ? #"{"code":"P0301"}"# : "{}" }
        controller.setInboxHandler { request, _ in
            observed = true
            return .init(id: request.id, ok: true, payload: .object([:]))
        }
        controller.setEnabled(true)
        let store = try AgentSnapshotStore(directory: directory)
        let before = try store.read()
        XCTAssertEqual(before.context["code"], .null)
        let request = AgentInboxRequest(sessionID: before.sessionID, client: "Workshop", tool: "vector_scan_faults")
        try store.enqueueRequest(request)
        await controller.pollInbox()
        XCTAssertEqual(try store.readResponse(id: request.id)?.ok, true)
        XCTAssertEqual(try store.read().context["code"], .string("P0301"))
    }

    func testClientConfigurationPreservesAbsolutePathsAndDoesNotEnableSharing() async throws {
        let helper = URL(fileURLWithPath: "/Applications/OBDVektor App.app/Contents/Helpers/OBDVektorAgentBridge")
        let controller = AgentAccessController(helperURL: helper)
        for client in [AgentClient.claude, .claudeCode, .cursor, .vscode, .gemini] {
            controller.selectedClient = client
            let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(controller.configuration.utf8)) as? [String: Any])
            let server = try XCTUnwrap((config[client == .vscode ? "servers" : "mcpServers"] as? [String: Any])?["vector"] as? [String: Any])
            XCTAssertEqual(server["command"] as? String, helper.path)
            XCTAssertEqual((server["args"] as? [String])?.first, "--snapshot-directory")
        }
        controller.selectedClient = .codex
        XCTAssertTrue(controller.configuration.contains("[mcp_servers.vector]"))
        XCTAssertTrue(controller.configuration.contains("command = \"/Applications/OBDVektor App.app/Contents/Helpers/OBDVektorAgentBridge\""))
        XCTAssertFalse(controller.isEnabled)
    }
}
