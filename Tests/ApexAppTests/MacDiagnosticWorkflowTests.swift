import ApexAgentCore
import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class MacDiagnosticWorkflowTests: XCTestCase {
    func testFreshReadScanPromptAndAttributedExportThroughMCP() async throws {
        // Fix one occurrence per command so both diagnostic engines receive identical bytes.
        var seen = Set<String>()
        let fixture = try AdapterCaptureDocument.workshopDemo()
        let fixed = try AdapterCaptureDocument(entries: fixture.entries.filter { seen.insert($0.request).inserted })
        XCTAssertEqual(fixture.entries.count, 1127)
        XCTAssertEqual(fixed.entries.count, 88)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sharing = AgentAccessController(directory: folder, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        let suite = "MacDiagnosticWorkflow-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let bench = Workbench(startInDemo: false, telemetryPreferences: preferences, agentAccess: sharing)
        defer { bench.shutdown(); preferences.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        bench.connect(using: try ReplayELMTransport(document: fixed, mode: .looping), replay: true)
        let deadline = Date().addingTimeInterval(12)
        while bench.status == .connecting, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(bench.status, .live)
        sharing.setEnabled(true)
        XCTAssertTrue(sharing.isEnabled)
        bench.accessCeiling = .clear
        bench.setAgentEmissionPermission(true)
        XCTAssertNil(bench.agentEmissionAccess, "A replay cannot receive direct emissions permission")
        let session = bench.caseConnectionID.uuidString
        try await Task.detached {
            let server = AgentMCPServer(directory: folder, requestTimeout: 12)
            func rpc(_ method: String, _ params: [String: Any], notify: Bool = false) throws -> [String: Any] {
                var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
                if !notify { message["id"] = 1 }
                let reply = server.handle(try JSONSerialization.data(withJSONObject: message))
                guard !notify else { return [:] }
                let result = try JSONSerialization.jsonObject(with: XCTUnwrap(reply)) as? [String: Any]
                return try XCTUnwrap(result?["result"] as? [String: Any], String(describing: result?["error"]))
            }
            func tool(_ name: String, _ args: [String: Any] = [:]) throws -> [String: Any] {
                try rpc("tools/call", ["name": name, "arguments": args])
            }
            _ = try rpc("initialize", ["protocolVersion":"2025-11-25","capabilities":[:],"clientInfo":["name":"Workshop Test","version":"1"]])
            _ = try rpc("notifications/initialized", [:], notify: true)
            let sensors = try tool("vector_read_sensors", ["pids":["0C","0D","05"]])
            let sensorData = try XCTUnwrap(sensors["structuredContent"] as? [String: Any], String(describing: sensors["content"]))
            XCTAssertEqual(sensorData["source"] as? String, "replay")
            let rows = try XCTUnwrap(sensorData["sensors"] as? [[String: Any]])
            XCTAssertEqual(rows.compactMap { ($0["responses"] as? [[String: Any]])?.first?["value"] as? Double }, [3787.5, 41, 26])
            let scan = try tool("vector_scan_faults")
            let scanData = try XCTUnwrap(scan["structuredContent"] as? [String: Any], String(describing: scan["content"]))
            XCTAssertEqual(scanData["session"] as? String, session)
            let findings = try XCTUnwrap(scanData["findings"] as? [[String: Any]])
            let storedCodes = findings.filter { ($0["status"] as? String)?.lowercased() == "stored" }.compactMap { $0["code"] as? String }
            XCTAssertEqual(Set(storedCodes), ["P0301","P0171","P0420","U0100","P0730"])
            let pending = findings.filter { ($0["status"] as? String)?.lowercased() == "pending" }.compactMap { $0["code"] as? String }
            let permanent = findings.filter { ($0["status"] as? String)?.lowercased() == "permanent" }.compactMap { $0["code"] as? String }
            XCTAssertEqual(Set(pending), ["P0128", "C0035"])
            XCTAssertEqual(permanent, ["P0420"])
            XCTAssertFalse((scanData["coverage"] as? [[String: Any]] ?? []).isEmpty)
            let prompt = try rpc("prompts/get", ["name":"explain_code", "arguments":["code":"P0301"]])
            let messages = try XCTUnwrap(prompt["messages"] as? [[String: Any]])
            let text = try XCTUnwrap((messages.first?["content"] as? [String: Any])?["text"] as? String)
            XCTAssertTrue(text.contains(session))
            XCTAssertTrue(text.contains("P0301"))
            var explanation: [String: Any] = ["session":session, "code":"P0301", "ecu":"7E8",
                "summary":"Misfire observed on cylinder one.", "severity":"moderate", "drivingAdvice":"Review the misfire with a technician.",
                "confidence":"moderate", "possibleCauses":["Ignition fault"], "nextChecks":["Check the captured freeze frame."]]
            XCTAssertEqual(try tool("vector_show_code_explanation", explanation)["isError"] as? Bool, false)
            explanation["session"] = UUID().uuidString
            XCTAssertEqual(try tool("vector_show_code_explanation", explanation)["isError"] as? Bool, true)
            XCTAssertEqual(try tool("vector_read_sensors", ["pids":["FE"]])["isError"] as? Bool, true)
        }.value
        bench.readFreezeFrame()
        let frameDeadline = Date().addingTimeInterval(10)
        while bench.freezeFrame == nil, Date() < frameDeadline { try await Task.sleep(for: .milliseconds(50)) }
        let frame = try XCTUnwrap(bench.freezeFrame?.frames.first { $0.ecu == "7E8" && $0.triggerCode == "P0301" })
        XCTAssertEqual(frame.readings.first { $0.definition.id == 0x0C }?.value, 2150)
        XCTAssertEqual(frame.readings.first { $0.definition.id == 0x0D }?.value, 72)
        XCTAssertEqual(frame.readings.first { $0.definition.id == 0x05 }?.value, 89)
        XCTAssertEqual(frame.fuelSystems.first?.state, .closed)
        let found = try XCTUnwrap(bench.faults.first { $0.code == "P0301" })
        let saved = try XCTUnwrap(bench.explanation(for: found))
        XCTAssertEqual(saved.model, "MCP · Workshop Test")
        XCTAssertEqual(saved.explanation.confidence, "moderate")
        let exports = DiagnosticExports.faultRows(bench)
        XCTAssertTrue(exports.contains { ($0["explanation"] as? [String: Any])?["from"] as? String == saved.model })
        sharing.stopAccess()
        XCTAssertThrowsError(try AgentSnapshotStore(directory: folder).read())
    }

    func testInstalledProviderReplySurvivesCacheAndReportWithoutVIN() throws {
        let reply = Data(#"{"summary":"P0301 on 1HGCM82633A004352","severity":"moderate","drive_advice":"Arrange inspection.","likely_causes":[{"cause":"Ignition","detail":"Check the coil."}],"checks":["Inspect freeze frame"],"vehicle_notes":"Cylinder one","confidence":"high"}"#.utf8)
        let result = try InstalledFindingRunner.explanation(reply, vin: "1HGCM82633A004352")
        XCTAssertFalse(result.summary.contains("1HGCM82633A004352"))
        XCTAssertEqual(result.possibleCauses, ["Ignition — Check the coil."])
        let cached = SavedFindingExplanation(explanation: result, model:"Codex CLI", date:Date())
        let restored = try JSONDecoder().decode(SavedFindingExplanation.self, from: JSONEncoder().encode(cached))
        XCTAssertEqual(restored.export["confidence"] as? String, "high")
        XCTAssertEqual(restored.export["vehicleNotes"] as? String, "Cylinder one")
    }
}
