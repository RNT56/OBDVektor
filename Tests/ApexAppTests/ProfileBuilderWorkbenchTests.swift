import ApexAgentCore
@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class ProfileBuilderWorkbenchTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var profileStore: VehicleProfileStore!
    private var auditLog: WriteAuditLog!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-profile-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "vector.tests.profile.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        profileStore = VehicleProfileStore(directory: root.appendingPathComponent("Profiles"))
        auditLog = WriteAuditLog(directory: root.appendingPathComponent("Audit"))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeStore() -> Workbench {
        Workbench(
            startInDemo: false,
            recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
            telemetryPreferences: defaults,
            auditLog: auditLog,
            codingStore: CodingBackupStore(directory: root.appendingPathComponent("Coding")),
            definitionsDirectory: nil,
            profileStore: profileStore
        )
    }

    func testDemoEndToEndSweepCorrelateStimulusAndSaveScopedProfile() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        store.startDemo()
        try await wait { store.profileBuilder.fingerprint != nil }

        // New vehicle connect banner reflects discovered demo modules
        if case .newVehicle(let total, _)? = store.profileBuilder.matchStatus {
            XCTAssertEqual(total, 6)
        } else {
            XCTFail("Expected newVehicle matchStatus on fresh demo profile")
        }

        // Quick sweep discovers live records on 0x7E0 and auto-correlates
        let engine = ModuleAddress(request: 0x7E0, response: 0x7E8)
        store.runProfileSweep(moduleAddress: engine, deep: false)
        try await wait { !store.profileBuilder.isSweeping && !store.profileBuilder.discoveredRecords.isEmpty }
        XCTAssertNotNil(store.profileBuilder.record(for: engine, did: HexBytes([0x01, 0x00])))
        XCTAssertNotNil(store.profileBuilder.record(for: engine, did: HexBytes([0x01, 0x04])))
        XCTAssertFalse(store.profileBuilder.candidates.isEmpty)

        // Submit a custom bitfield parameter & run a simulated headlight stimulus
        let headlightParam = ParameterDefinition(
            id: "headlights", name: LocalizedName(en: "Headlights", de: "Scheinwerfer"),
            did: HexBytes([0x01, 0x04]), offset: 0, length: 1, bitOffset: 2, bitLength: 1,
            values: ["0": LocalizedName(en: "Off"), "1": LocalizedName(en: "On")]
        )
        let drafted = store.profileBuilder.submitParameterDraft(headlightParam, moduleAddress: engine, proposedBy: "ai") {
            store.profileReferenceSeries(for: $0)
        }
        XCTAssertEqual(drafted.trust, .answered)

        store.profileBuilder.queueStimulus(
            prompt: "Switch on the headlights now",
            moduleAddress: engine,
            dids: [HexBytes([0x01, 0x04])],
            expectedDirection: .toggle,
            durationSeconds: 2
        )
        store.startProfileStimulus()
        try await wait(timeout: 15) { store.profileBuilder.activeStimulus == nil && !store.profileBuilder.completedStimuli.isEmpty }

        let updatedHeadlights = try XCTUnwrap(store.profileBuilder.candidates.first { $0.definitionID == "headlights" })
        XCTAssertEqual(updatedHeadlights.validation?.stimulusMatched, true)
        XCTAssertEqual(updatedHeadlights.trust, .validated)

        // Accept and save fingerprint-scoped profile
        store.profileBuilder.acceptCandidate(updatedHeadlights.id)
        let savedPack = try await store.profileBuilder.saveProfile(name: "Demo Car Profile")
        XCTAssertNotNil(savedPack.fingerprint)
        XCTAssertEqual(store.profileBuilder.activeProfilePack?.id, savedPack.id)
        XCTAssertTrue(store.activeLibrary.packs.contains { $0.id == savedPack.id })

        // Verify a changed software version on 0x7E0 prevents loading the saved profile!
        let mutatedScan = DemoModuleScan.result()
        var mutatedModules = mutatedScan.modules
        if let idx = mutatedModules.firstIndex(where: { $0.requestID == 0x7E0 }) {
            mutatedModules[idx].identification.removeAll { $0.did == 0xF189 }
            mutatedModules[idx].identification.append(.init(did: 0xF189, bytes: Array("9999".utf8)))
        }
        let changedScan = ModuleScanResult(
            modules: mutatedModules, startedAt: mutatedScan.startedAt, completedAt: mutatedScan.completedAt,
            probedAddresses: mutatedScan.probedAddresses, totalAddresses: mutatedScan.totalAddresses,
            isComplete: true, flowControlConfigured: true
        )
        await store.evaluateProfileFingerprint(from: changedScan)
        if case .softwareMismatch(let held, _)? = store.profileBuilder.matchStatus {
            XCTAssertEqual(held.id, savedPack.id)
            XCTAssertNil(store.profileBuilder.activeProfilePack)
        } else {
            XCTFail("Expected software mismatch when 0x7E0 SW changed")
        }
    }

    func testOptInAIWriteDraftsAndExperimentalProbesGateAndAudit() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        store.startDemo()
        try await wait { store.profileBuilder.fingerprint != nil }

        XCTAssertFalse(store.allowAIWriteDrafts)
        XCTAssertFalse(store.allowExperimentalWriteDiscovery)

        // 1. AI write draft rejected by default
        let citedRes = await ProfileToolExecutor.execute(
            tool: "vector_submit_draft",
            arguments: [
                "kind": "actuator", "module_request": "0710", "id": "ai-horn",
                "name_en": "Horn test", "did": "1234", "state": "01", "seconds": 3,
                "cited_source": "https://example.org/spec"
            ],
            workbench: store, includeVIN: false, source: "ai"
        )
        XCTAssertTrue(citedRes.isError)

        // 2. Opt into AI write drafts -> cited draft succeeds, uncited draft still requires experimental opt-in
        store.allowAIWriteDrafts = true
        let citedAllowed = await ProfileToolExecutor.execute(
            tool: "vector_submit_draft",
            arguments: [
                "kind": "actuator", "module_request": "0710", "id": "ai-horn",
                "name_en": "Horn test", "did": "1234", "state": "01", "seconds": 3,
                "cited_source": "https://example.org/spec"
            ],
            workbench: store, includeVIN: false, source: "ai"
        )
        XCTAssertFalse(citedAllowed.isError)

        let uncitedBlocked = await ProfileToolExecutor.execute(
            tool: "vector_submit_draft",
            arguments: [
                "kind": "actuator", "module_request": "0710", "id": "ai-guess",
                "name_en": "Unsourced test", "did": "1234", "state": "01", "seconds": 3
            ],
            workbench: store, includeVIN: false, source: "ai"
        )
        XCTAssertTrue(uncitedBlocked.isError)

        // 3. Opt into experimental write discovery -> uncited hypothesis enters pending review & capability probe runs with audit!
        store.allowExperimentalWriteDiscovery = true
        let uncitedAllowed = await ProfileToolExecutor.execute(
            tool: "vector_submit_draft",
            arguments: [
                "kind": "actuator", "module_request": "0710", "id": "ai-guess",
                "name_en": "Unsourced test", "did": "1234", "state": "01", "seconds": 3
            ],
            workbench: store, includeVIN: false, source: "ai"
        )
        XCTAssertFalse(uncitedAllowed.isError)

        let gw = ModuleAddress(request: 0x710, response: 0x77A)
        store.accessCeiling = .actuate
        store.profileBuilder.requestExperimentalProbe(
            address: gw, kind: .extendedSession,
            allowExperimentalWriteDiscovery: store.allowExperimentalWriteDiscovery,
            accessCeiling: store.accessCeiling
        )
        XCTAssertNotNil(store.profileBuilder.pendingWriteProbe)
        store.confirmExperimentalWriteProbe()
        try await wait { !store.profileBuilder.writeProbeResults.isEmpty }
        XCTAssertEqual(store.profileBuilder.writeProbeResults.first?.supported, true)
        let records = await auditLog.recent()
        XCTAssertEqual(records.first?.operation, "profile.experimentalProbe")
    }

    func testInAppChatToolCallingAndMCPInboxUseSameExecutor() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        store.startDemo()
        try await wait { store.profileBuilder.fingerprint != nil }

        // 1. In-app chat invokes vector_profile_fingerprint + vector_knowledge_lookup
        let transport = ChatToolFixtureTransport()
        let assistant = AssistantController(
            client: AIClient(transport: transport),
            credentials: ProfileFixtureCredentials(),
            defaults: defaults
        )
        assistant.refreshModels()
        try await wait { !assistant.isLoadingModels }
        assistant.selectModel("fixture-chat-model")
        assistant.draft = "Inspect the fingerprint and knowledge base."
        assistant.send(store, language: "en")
        try await wait { !assistant.isSending }
        XCTAssertEqual(assistant.turns.last?.toolCalls.map(\.name), ["vector_profile_fingerprint", "vector_knowledge_lookup"])
        XCTAssertEqual(assistant.turns.last?.text, "Analysis complete.")

        // 2. MCP inbox routes through AgentAccessController -> ProfileToolExecutor
        let agentDir = root.appendingPathComponent("agent-inbox")
        let agentCtrl = AgentAccessController(directory: agentDir, helperURL: URL(fileURLWithPath: "/usr/bin/true"))
        agentCtrl.setProvider { _ in "{\"vehicle\":{\"source\":\"simulated\"}}" }
        agentCtrl.setInboxHandler { req, includeVIN in
            let args = (try? JSONEncoder().encode(req.arguments)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let res = await ProfileToolExecutor.execute(tool: req.tool, arguments: args, workbench: store, includeVIN: includeVIN, source: "mcp")
            let payload = (try? JSONDecoder().decode(AgentJSON.self, from: Data(res.json.utf8))) ?? .string(res.json)
            return AgentInboxResponse(id: req.id, ok: !res.isError, payload: payload, error: res.isError ? res.json : nil)
        }
        agentCtrl.setEnabled(true)
        defer { agentCtrl.stopAccess() }
        let snapStore = try AgentSnapshotStore(directory: agentDir)
        let snap = try snapStore.read()
        let req = AgentInboxRequest(sessionID: snap.sessionID, client: "TestMCP", tool: "vector_profile_fingerprint")
        try snapStore.enqueueRequest(req)
        await agentCtrl.pollInbox()
        let reply = try XCTUnwrap(try snapStore.readResponse(id: req.id))
        XCTAssertTrue(reply.ok)
        XCTAssertEqual(reply.payload["is_demo"], .bool(true))
    }

    func testProfileBuilderLocalizationParityAndCoverage() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func keys(_ lang: String) throws -> Set<String> {
            let url = project.appendingPathComponent("Sources/ApexCore/Resources/\(lang).lproj/ProfileBuilder.strings")
            return Set(try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String]).keys)
        }
        let en = try keys("en")
        let de = try keys("de")
        XCTAssertEqual(en, de, "English and German ProfileBuilder.strings keys must match exactly")

        let regex = try NSRegularExpression(pattern: #"ProfileCopy\.(?:text|format)\(\"([a-zA-Z0-9.]+)\""#)
        for file in ["ProfileBuilderView.swift", "ProfileConnectBanner.swift", "ProfileOverlayPlot.swift", "ProfileBuilderController.swift", "Design.swift"] {
            let source = try String(contentsOf: project.appendingPathComponent("Sources/ApexApp/\(file)"), encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let key = String(source[try XCTUnwrap(Range(match.range(at: 1), in: source))])
                if key.hasSuffix(".") { continue }
                XCTAssertTrue(en.contains(key), "Missing ProfileBuilder key '\(key)' in \(file)")
            }
        }
    }

    private func wait(timeout: TimeInterval = 8, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for condition") }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}

@MainActor
private final class ProfileFixtureCredentials: AssistantCredentialAccess {
    func credential(for provider: AIProvider) throws -> String? { provider == .openAI ? "fixture-key" : nil }
    func save(_ credential: String, for provider: AIProvider) throws {}
    func delete(for provider: AIProvider) throws {}
}

private actor ChatToolFixtureTransport: AIHTTPTransport, AIModelGuideProviding {
    func currentModelIDs(for provider: AIProvider) -> [String] { ["fixture-chat-model"] }
    private var postStep = 0
    func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse {
        let url = request.url!
        if request.httpMethod == "GET" {
            let data = Data("{\"data\":[{\"id\":\"fixture-chat-model\"}],\"has_more\":false}".utf8)
            return AIHTTPResponse(statusCode: 200, data: data, url: url)
        }
        postStep += 1
        let obj: [String: Any]
        if postStep == 1 {
            obj = [
                "status": "completed",
                "output": [
                    ["type": "function_call", "call_id": "c1", "name": "vector_profile_fingerprint", "arguments": "{}"],
                    ["type": "function_call", "call_id": "c2", "name": "vector_knowledge_lookup", "arguments": "{\"query\":\"volkswagen\"}"]
                ]
            ]
        } else {
            obj = [
                "status": "completed",
                "output": [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Analysis complete."]]]]
            ]
        }
        return AIHTTPResponse(statusCode: 200, data: try JSONSerialization.data(withJSONObject: obj), url: url)
    }
}
