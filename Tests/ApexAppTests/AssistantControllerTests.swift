import ApexCore
import Foundation
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class AssistantControllerTests: XCTestCase {
    func testAssistantBrandIconRendersTheBundledPulseAndTransparentCorners() throws {
        let renderer = ImageRenderer(content: OBDVektorIcon().frame(width: 64, height: 64))
        renderer.scale = 1
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let pulse = try XCTUnwrap(image.colorAt(x: 18, y: 32)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pulse.greenComponent, 0.75)
        XCTAssertLessThan(pulse.blueComponent, 0.65)
        XCTAssertGreaterThan(pulse.alphaComponent, 0.95)
        XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: 0, y: 0)).alphaComponent, 0.02)
    }

    func testDiscoveryRefreshDisablesSendingAndDropsModelsAfterFailure() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Describe the recorded evidence."
        XCTAssertTrue(assistant.canSend)
        assistant.preview(store)
        XCTAssertNotNil(assistant.outgoingPreview)
        assistant.draft = "Describe the latest recorded evidence."
        XCTAssertNil(assistant.outgoingPreview)

        await transport.setModelFailure(true)
        assistant.refreshModels(invalidate: true)
        XCTAssertTrue(assistant.isLoadingModels)
        XCTAssertFalse(assistant.canSend)
        XCTAssertFalse(assistant.canRetry)
        assistant.send(store, language: "en")
        XCTAssertFalse(assistant.isSending)
        XCTAssertTrue(assistant.turns.isEmpty)
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertTrue(assistant.models.isEmpty)
        XCTAssertNotNil(assistant.settingsIssue)
        XCTAssertFalse(assistant.canSend)

        await transport.setModelFailure(false)
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertTrue(assistant.canSend)
    }

    func testModelRefreshPreservesAnActiveAnswer() async throws {
        let transport = AssistantFixtureTransport(delayChat: true)
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Describe the recorded evidence."
        assistant.send(store, language: "en")
        assistant.refreshModels(invalidate: true)
        XCTAssertFalse(assistant.isLoadingModels)
        XCTAssertNotNil(assistant.selectedModel)
        try await waitUntil { !assistant.isSending }
        XCTAssertEqual(assistant.turns.map(\.role), [.user, .assistant])
    }

    func testSavingAndReplacingKeysLoadsEachProvidersOwnCatalog() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let cases: [(AIProvider, String, String, String, String)] = [
            (.openAI, #"{"data":[{"id":"account-open-model"}]}"#, "account-open-model", "api.openai.com", "Authorization"),
            (.anthropic, #"{"data":[{"id":"account-message-model"}]}"#, "account-message-model", "api.anthropic.com", "x-api-key"),
            (.gemini, #"{"models":[{"name":"models/account-generator","supportedGenerationMethods":["generateContent"]}]}"#,
             "models/account-generator", "generativelanguage.googleapis.com", "x-goog-api-key")
        ]
        for (provider, response, id, host, header) in cases {
            assistant.selectProvider(provider)
            await transport.setDirectory(response)
            await transport.setRecommendations([id])
            for credential in ["fixture-first", "fixture-replacement"] {
                XCTAssertTrue(assistant.saveKey(credential))
                assistant.loadModelsIfNeeded()
                try await waitUntil { !assistant.isLoadingModels }
                XCTAssertEqual(assistant.selectedModel?.id, id)
                let requests = await transport.directoryRequests
                let request = try XCTUnwrap(requests.last)
                XCTAssertEqual(request.url?.host, host)
                XCTAssertEqual(request.value(forHTTPHeaderField: header), provider == .openAI ? "Bearer " + credential : credential)
                XCTAssertNil(request.httpBody)
            }
        }
        let requests = await transport.directoryRequests
        XCTAssertEqual(requests.count, 6)
    }

    func testAutomaticChoiceFollowsRefreshAndExplicitChoicesSurviveRelaunch() async throws {
        let transport = AssistantFixtureTransport()
        let credentials = AssistantFixtureCredentials()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        await transport.setDirectory(#"{"data":[{"id":"old","created":1},{"id":"new","created":2}]}"#)
        await transport.setRecommendations(["new"])
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: credentials, defaults: preferences.defaults)
        assistant.loadModelsIfNeeded()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertEqual(assistant.selectedModel?.id, "new")
        XCTAssertTrue(assistant.selectedModelID.isEmpty)
        await transport.setDirectory(#"{"data":[{"id":"next","created":3},{"id":"new","created":2}]}"#)
        await transport.setRecommendations(["next", "new"])
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertEqual(assistant.selectedModel?.id, "next")
        assistant.selectModel("new")
        let reopened = AssistantController(client: AIClient(transport: transport), credentials: credentials, defaults: preferences.defaults)
        reopened.loadModelsIfNeeded()
        try await waitUntil { !reopened.isLoadingModels }
        XCTAssertEqual(reopened.selectedModel?.id, "new")
        await transport.setDirectory(#"{"data":[{"id":"next"},{"id":"new"},{"id":"successor","created":4}]}"#)
        await transport.setRecommendations(["successor"])
        reopened.refreshModels()
        try await waitUntil { !reopened.isLoadingModels }
        XCTAssertTrue(reopened.selectedModelID.isEmpty)
        XCTAssertEqual(reopened.selectedModel?.id, "successor")
        XCTAssertEqual(reopened.modelOptions.map(\.value), ["", "successor"])
        XCTAssertNil(preferences.defaults.string(forKey: "assistant.pinnedModel.openAI"))
    }

    func testUnverifiedGuideHidesPinnedModelAndAllowsRecovery() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(),
                                            defaults: preferences.defaults)
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.selectModel("fixture-chat-model")
        assistant.draft = "Check coolant"
        await transport.setRecommendations([])
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertFalse(assistant.canSend)
        XCTAssertNil(assistant.selectedModel)
        XCTAssertTrue(assistant.modelOptions.isEmpty)
        if case .provider(.modelGuideUnavailable)? = assistant.settingsIssue {} else { XCTFail("Missing guide status") }

        await transport.setRecommendations(["fixture-chat-model"])
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertTrue(assistant.canSend)
        XCTAssertEqual(assistant.selectedModel?.id, "fixture-chat-model")
        XCTAssertEqual(assistant.selectedModelID, "fixture-chat-model")
        XCTAssertEqual(assistant.draft, "Check coolant")
    }

    func testOpeningSettingsAndChoosingProviderMakeNoNetworkRequests() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        assistant.selectProvider(.anthropic)
        assistant.selectProvider(.openAI)
        try await Task.sleep(for: .milliseconds(50))
        let count = await transport.requestCount
        XCTAssertEqual(count, 0)
        XCTAssertTrue(assistant.hasKey)
        XCTAssertTrue(assistant.models.isEmpty)
    }

    func testUpgradesAndReplacementKeysExcludeLegacyModelsFromBothPickersForEveryProvider() async throws {
        let transport = AssistantFixtureTransport()
        let credentials = AssistantFixtureCredentials()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        let catalogs: [(AIProvider, String, String, String)] = [
            (.openAI, "gpt-4.1", "unknown-successor", #"{"data":[{"id":"gpt-4.1","created":9999999999},{"id":"unknown-successor","created":1}]}"#),
            (.anthropic, "claude-3-5-sonnet-latest", "new-message-line", #"{"data":[{"id":"claude-3-5-sonnet-latest"},{"id":"new-message-line"}]}"#),
            (.gemini, "models/gemini-1.5-pro-latest", "models/new-generator", #"{"models":[{"name":"models/gemini-1.5-pro-latest","supportedGenerationMethods":["generateContent"]},{"name":"models/new-generator","supportedGenerationMethods":["generateContent"]}]}"#)
        ]
        for (provider, legacy, _, _) in catalogs {
            preferences.defaults.set(legacy, forKey: "assistant.model." + provider.rawValue)
            preferences.defaults.set(legacy, forKey: "assistant.pinnedModel." + provider.rawValue)
            try credentials.save("account-key", for: provider)
        }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: credentials, defaults: preferences.defaults)
        for (provider, legacy, current, directory) in catalogs {
            assistant.selectProvider(provider)
            await transport.setDirectory(directory)
            await transport.setRecommendations([current])
            assistant.loadModelsIfNeeded()
            try await waitUntil { !assistant.isLoadingModels }
            XCTAssertEqual(assistant.models.map(\.id), [current])
            XCTAssertEqual(assistant.modelOptions.map(\.value), ["", current])
            XCTAssertNil(preferences.defaults.string(forKey: "assistant.pinnedModel." + provider.rawValue))
            XCTAssertEqual(assistant.selectedModel?.id, current)
            XCTAssertTrue(assistant.selectedModelID.isEmpty)

            assistant.selectModel(legacy)
            XCTAssertEqual(assistant.selectedModel?.id, current)
            XCTAssertTrue(assistant.selectedModelID.isEmpty)
            let field = provider == .gemini ? "models" : "data"
            let contents = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(directory.utf8)) as? [String: [[String: Any]]])
            let oldOnly = try XCTUnwrap(contents[field]?.first)
            let oldDirectory = try JSONSerialization.data(withJSONObject: [field: [oldOnly]])
            await transport.setDirectory(String(decoding: oldDirectory, as: UTF8.self))
            await transport.setRecommendations(["unavailable-current-model"])
            XCTAssertTrue(assistant.saveKey("replacement-key"))
            try await waitUntil { !assistant.isLoadingModels }
            XCTAssertNil(assistant.automaticModel)
            XCTAssertNil(assistant.selectedModel)
            XCTAssertTrue(assistant.models.isEmpty)
            if case .emptyModels? = assistant.settingsIssue {} else { XCTFail("Missing account access message") }
            XCTAssertTrue(assistant.selectedModelID.isEmpty)
            XCTAssertEqual(assistant.automaticModelTitle, AssistantCopy.text("provider.chooseModel"))
            XCTAssertTrue(assistant.modelOptions.isEmpty)
            assistant.draft = "Summarize these readings."
            XCTAssertFalse(assistant.canSend)
            assistant.send(store, language: "en")
            XCTAssertTrue(assistant.turns.isEmpty)
            let body = await transport.lastChatBody
            XCTAssertNil(body)

            assistant.selectModel("unlisted-id")
            XCTAssertNil(assistant.selectedModel)
            assistant.modelSelection.wrappedValue = legacy
            XCTAssertFalse(assistant.canSend)
            XCTAssertTrue(assistant.selectedModelID.isEmpty)
            assistant.selectModel("")
            XCTAssertNil(assistant.selectedModel)
        }
    }

    func testExpiredPinIsHiddenAndRecheckedBeforeSendingAndPreservesTheDraft() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        var now = ContinuousClock.now
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(),
                                            defaults: preferences.defaults, modelTime: { now })
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.loadModelsIfNeeded()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.selectModel("fixture-chat-model")
        XCTAssertEqual(assistant.selectedModelID, "fixture-chat-model")
        assistant.draft = "Summarize these readings."
        XCTAssertTrue(assistant.canSend)
        await transport.setRecommendations(["future-model"])
        now = now.advanced(by: .seconds(86_401))
        XCTAssertNil(assistant.automaticModel)
        XCTAssertNil(assistant.selectedModel)
        XCTAssertTrue(assistant.modelOptions.isEmpty)
        XCTAssertFalse(assistant.canSend)
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertEqual(assistant.draft, "Summarize these readings.")
        XCTAssertTrue(assistant.turns.isEmpty)
        let requests = await transport.directoryRequests
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(assistant.selectedModel)
    }

    func testExplicitDiscoveryChatAndVehicleSwitchIsolation() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        XCTAssertEqual(assistant.models.map(\.id), ["fixture-chat-model"])
        assistant.draft = "Describe the observed coolant temperature."
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }
        XCTAssertEqual(assistant.turns.map(\.role), [.user, .assistant])
        XCTAssertEqual(assistant.turns.last?.text, "Fixture answer")
        let evidence = try XCTUnwrap(assistant.turns.last?.evidence)
        XCTAssertEqual(evidence.snapshot.capturedAt, assistant.context?.capturedAt)
        XCTAssertEqual(evidence.providerName, "OpenAI")
        XCTAssertEqual(evidence.modelName, "fixture-chat-model")
        XCTAssertEqual(evidence.snapshot.source, "simulated")
        assistant.preview(store)
        XCTAssertEqual(assistant.turns.last?.evidence?.snapshot.capturedAt, evidence.snapshot.capturedAt)
        let capturedBody = await transport.lastChatBody
        let requestBody = try XCTUnwrap(capturedBody)
        XCTAssertTrue(requestBody.contains("current_measurements"))
        if let vin = store.vehicle.vin { XCTAssertFalse(requestBody.contains(vin)) }
        assistant.includeVIN = true
        assistant.draft = "Pending question"
        store.disconnect()
        assistant.synchronizeVehicle(store)
        XCTAssertTrue(assistant.turns.isEmpty)
        XCTAssertEqual(assistant.context?.measurementCount, 0)
        XCTAssertTrue(assistant.context?.json.contains("\"source\":\"disconnected\"") == true)
        XCTAssertFalse(assistant.includeVIN)
        XCTAssertEqual(assistant.draft, "Pending question")
    }

    func testStoppingAndRetryingKeepsTheQuestionAndUnsentDraftSeparate() async throws {
        let transport = AssistantFixtureTransport(delayChat: true)
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = String(repeating: "x", count: AssistantController.promptCharacterLimit + 1)
        XCTAssertFalse(assistant.canSend)
        assistant.draft = "Compare the reported coolant measurements."
        XCTAssertTrue(assistant.canSend)
        assistant.send(store, language: "en")
        assistant.stopResponse()
        XCTAssertTrue(assistant.canRetry)
        let turnID = try XCTUnwrap(assistant.turns.first?.id)
        assistant.draft = "A separate question for later."
        assistant.preview(store)
        XCTAssertTrue(assistant.canRetry)
        XCTAssertNotNil(assistant.chatIssue)
        await transport.setChatDelay(false)
        assistant.send(store, language: "en", retry: true)
        try await waitUntil { !assistant.isSending }
        XCTAssertEqual(assistant.turns.map(\.role), [.user, .assistant])
        XCTAssertEqual(assistant.turns.first?.id, turnID)
        XCTAssertEqual(assistant.draft, "A separate question for later.")
        XCTAssertFalse(assistant.canRetry)
        assistant.send(store, language: "en", retry: true)
        XCTAssertFalse(assistant.isSending)
    }

    func testSwitchingProviderDuringAnAnswerPreservesExplicitRetryAndInvalidatesPreview() async throws {
        let transport = AssistantFixtureTransport(delayChat: true)
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Summarize this readout."
        assistant.preview(store)
        XCTAssertNotNil(assistant.outgoingPreview)
        assistant.send(store, language: "en")
        assistant.selectProvider(.anthropic)
        XCTAssertNil(assistant.outgoingPreview)
        XCTAssertFalse(assistant.isSending)
        XCTAssertEqual(assistant.turns.map(\.role), [.user])
        assistant.selectProvider(.openAI)
        XCTAssertTrue(assistant.canRetry)
        guard case .stopped = assistant.chatIssue else { return XCTFail("The interrupted question should visibly offer retry.") }
        await transport.setChatDelay(false)
        assistant.send(store, language: "en", retry: true)
        try await waitUntil { !assistant.isSending }
        XCTAssertEqual(assistant.turns.map(\.role), [.user, .assistant])
    }

    func testCancellationPreventsLateChatUpdatesAndKeyDeletionClearsSelection() async throws {
        let transport = AssistantFixtureTransport(delayChat: true)
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Analyze this snapshot."
        assistant.send(store, language: "en")
        XCTAssertTrue(assistant.isSending)
        assistant.clear()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(assistant.turns.isEmpty)
        XCTAssertNil(assistant.chatIssue)
        XCTAssertFalse(assistant.isSending)
        assistant.deleteKey()
        XCTAssertFalse(assistant.hasKey)
        XCTAssertTrue(assistant.models.isEmpty)
        XCTAssertTrue(assistant.selectedModelID.isEmpty)
    }

    func testRevokingVINConsentScrubsRepliesDraftAndFutureRequestsAndCancelsInFlightSend() async throws {
        let vin = "1HGCM82633A004352"
        let formattedVIN = "1HG-CM826-33A-004352"
        AssistantPrivacy.registerVIN(vin)
        let transport = AssistantFixtureTransport(reply: "The shared VIN is " + vin + " (" + formattedVIN + ")")
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.includeVIN = true
        assistant.draft = "Explain VIN " + vin
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }
        XCTAssertTrue(assistant.turns.last?.text.contains(vin) == true)

        await transport.setChatDelay(true)
        let previousCount = await transport.requestCount
        assistant.draft = "Check " + vin
        assistant.send(store, language: "en")
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await transport.requestCount == previousCount, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(assistant.isSending)
        assistant.draft = "My VIN is " + formattedVIN.lowercased()
        assistant.includeVIN = false
        XCTAssertFalse(assistant.isSending)
        XCTAssertTrue(assistant.turns.allSatisfy { !$0.text.localizedCaseInsensitiveContains(vin) })
        XCTAssertTrue(assistant.turns.allSatisfy { !$0.text.localizedCaseInsensitiveContains(formattedVIN) })
        XCTAssertFalse(assistant.draft.localizedCaseInsensitiveContains(vin))
        XCTAssertFalse(assistant.draft.localizedCaseInsensitiveContains(formattedVIN))
        assistant.preview(store)
        XCTAssertFalse(assistant.outgoingPreview?.localizedCaseInsensitiveContains(vin) ?? true)
        XCTAssertFalse(assistant.outgoingPreview?.localizedCaseInsensitiveContains(formattedVIN) ?? true)
        let retainedCount = assistant.turns.count
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(assistant.turns.count, retainedCount)

        await transport.setChatDelay(false)
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }
        let body = await transport.lastChatBody
        XCTAssertFalse(body?.localizedCaseInsensitiveContains(vin) ?? true)
        XCTAssertFalse(body?.localizedCaseInsensitiveContains(formattedVIN) ?? true)
        XCTAssertFalse(assistant.turns.last?.text.contains(vin) ?? true)
    }

    func testRevokingVINConsentAlsoScrubsRetainedToolArguments() async throws {
        let vin = "1HGCM82633A004352"
        let arguments = "{\"vin\":\"\(vin)\",\"note\":\"VIN \(vin)\"}"
        let transport = AssistantFixtureTransport(toolArguments: arguments)
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.includeVIN = true
        assistant.draft = "Describe the vehicle fingerprint."
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }
        let original = try XCTUnwrap(assistant.turns.last?.toolCalls.first)
        XCTAssertTrue(original.argumentsJSON.contains(vin))
        assistant.includeVIN = false
        let scrubbed = try XCTUnwrap(assistant.turns.last?.toolCalls.first)
        XCTAssertEqual(scrubbed.id, original.id)
        XCTAssertFalse(scrubbed.argumentsJSON.contains(vin))
        XCTAssertFalse(scrubbed.outputJSON.contains(vin))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(scrubbed.argumentsJSON.utf8)) as? [String: Any])
        XCTAssertNil(object["vin"])
    }

    func testVINLikeTextIsRedactedWithoutAConnectedVINAndBinaryPayloadDetectionWorks() {
        let vin = "1HGCM82633A004352"
        AssistantPrivacy.registerVIN(vin)
        XCTAssertEqual(AssistantPrivacy.redact("Stabiler Temperaturverlauf"), "Stabiler Temperaturverlauf")
        XCTAssertFalse(AssistantPrivacy.containsVINBytes(Array("Temperaturverlauf".utf8)))
        XCTAssertEqual(AssistantPrivacy.redact("Before " + vin.lowercased() + " after"), "Before [VIN omitted] after")
        XCTAssertEqual(AssistantPrivacy.redact("Before 1HG CM826-33A-004352 after"), "Before [VIN omitted] after")
        XCTAssertTrue(AssistantPrivacy.containsVINBytes([0xFF] + Array(vin.utf8) + [0x00]))
        XCTAssertFalse(AssistantPrivacy.containsVINBytes([0xFF, 0x41, 0x0C, 0x1A, 0xF8]))
    }

    func testDetailedECUSignalSendsEveryRetainedPointAndResetsAcrossSessions() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        store.connect(using: AssistantHistoryFixture(), replay: true)
        let key = "7E8:12"
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while (store.signalHistory[key]?.count ?? 0) < 32 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        store.togglePause()
        try await Task.sleep(for: .milliseconds(200))
        let samples = try XCTUnwrap(store.signalHistory[key])
        XCTAssertGreaterThan(samples.count, 24)
        assistant.synchronizeVehicle(store)
        assistant.detailedSignal = .standard(key)
        assistant.draft = "Analyze the timing of this complete engine-speed series."
        assistant.preview(store)
        XCTAssertTrue(assistant.outgoingPreview?.contains("detailed_signal") == true)
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }

        let capturedBody = await transport.lastChatBody
        let body = try XCTUnwrap(capturedBody)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let instructions = try XCTUnwrap(request["instructions"] as? String)
        let jsonStart = try XCTUnwrap(instructions.firstIndex(of: "{"))
        let context = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(instructions[jsonStart...].utf8)) as? [String: Any])
        let detail = try XCTUnwrap(context["detailed_signal"] as? [String: Any])
        let points = try XCTUnwrap(detail["points"] as? [[Double]])
        XCTAssertEqual(detail["ecu"] as? String, "7E8")
        XCTAssertEqual(detail["unit"] as? String, "rpm")
        XCTAssertEqual(detail["omitted_point_count"] as? Int, 0)
        XCTAssertEqual(points.count, samples.count)
        for (point, sample) in zip(points, samples) {
            XCTAssertEqual(point[0], sample.timestamp.timeIntervalSince1970, accuracy: 0.000001)
            XCTAssertEqual(point[1], sample.value)
        }
        let bounded = try AssistantContextBuilder.capture(store, includeVIN: false)
        XCTAssertFalse(bounded.json.contains("detailed_signal"))
        store.disconnect()
        assistant.synchronizeVehicle(store)
        XCTAssertNil(assistant.detailedSignal)
    }

    func testLiveReplyRendersBeforeCompletionAndRetryReplacesOnlyTheStoppedAnswer() async throws {
        let first = AsyncStream<String>.makeStream()
        let retry = AsyncStream<String>.makeStream()
        let transport = AssistantLiveTransport(rounds: [first.stream, retry.stream])
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown(); assistant.clear(); first.continuation.finish(); retry.continuation.finish() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Summarize the available evidence."
        assistant.send(store, language: "en")
        let questionID = try XCTUnwrap(assistant.turns.first?.id)
        let firstID = try XCTUnwrap(assistant.liveReply?.id)
        XCTAssertEqual(assistant.generationPhase, .waiting)
        first.continuation.yield(#"{"type":"response.output_item.added","item":{"type":"reasoning"}}"#)
        try await waitUntil { assistant.generationPhase == .thinking }
        XCTAssertEqual(assistant.liveReply?.text, "")
        first.continuation.yield(#"{"type":"response.output_text.delta","delta":"The available evidence "}"#)
        try await waitUntil { assistant.liveReply?.text == "The available evidence " }
        XCTAssertTrue(assistant.isSending)
        XCTAssertEqual(assistant.generationPhase, .writing)
        if let directory = ProcessInfo.processInfo.environment["VECTOR_RENDER"] {
            try renderStreamingChat(assistant, store: store, directory: directory)
        }
        assistant.draft = "A different question."
        assistant.stopResponse()
        XCTAssertTrue(assistant.canRetry)
        XCTAssertEqual(assistant.turns.last?.id, firstID)
        XCTAssertEqual(assistant.turns.last?.text, "The available evidence ")
        XCTAssertEqual(assistant.turns.last?.isPartial, true)
        assistant.preview(store)
        XCTAssertTrue(assistant.outgoingPreview?.contains("The available evidence") == true)
        first.continuation.yield(#"{"type":"response.output_text.delta","delta":"stale update"}"#)
        assistant.send(store, language: "en", retry: true)
        let finalID = try XCTUnwrap(assistant.liveReply?.id)
        XCTAssertNotEqual(firstID, finalID)
        retry.continuation.yield(#"{"type":"response.output_text.delta","delta":"Fresh answer."}"#)
        try await waitUntil { assistant.liveReply?.text == "Fresh answer." }
        retry.continuation.yield(#"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Fresh answer."}]}]}}"#)
        try await waitUntil { !assistant.isSending }
        XCTAssertNil(assistant.liveReply)
        XCTAssertEqual(assistant.turns.map(\.id), [questionID, finalID])
        XCTAssertEqual(assistant.turns.last?.isPartial, false)
        XCTAssertEqual(assistant.turns.last?.text, "Fresh answer.")
        XCTAssertEqual(assistant.draft, "A different question.")
        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count, 2)
        XCTAssertFalse(bodies[1].contains("The available evidence"))
        XCTAssertFalse(bodies[1].contains("A different question."))
    }

    func testLongStreamFollowsNewLinesAndKeepsPositionWhenReadingEarlierText() async throws {
        let stream = AsyncStream<String>.makeStream()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: AssistantLiveTransport(rounds: [stream.stream])),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown(); assistant.clear(); stream.continuation.finish() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        let page = AssistantPage(assistant: assistant).environmentObject(store).frame(width: 720, height: 600)
        let host = NSHostingView(rootView: page)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        assistant.draft = "Summarize the observations."
        assistant.send(store, language: "en")

        func sendLines(_ range: Range<Int>) throws {
            let text = range.map { "Observation \($0). The reading is unchanged.\n\n" }.joined()
            let data = try JSONSerialization.data(withJSONObject: ["type": "response.output_text.delta", "delta": text])
            stream.continuation.yield(String(decoding: data, as: UTF8.self))
        }

        func transcript(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.height > 150 { return scroll }
            return view.subviews.lazy.compactMap { transcript(in: $0) }.first
        }

        try sendLines(0..<40)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            guard let scroll = transcript(in: host), let doc = scroll.documentView else { return false }
            return doc.bounds.height > 800 && abs(doc.bounds.maxY - scroll.documentVisibleRect.maxY) < 70
        }
        let scroll = try XCTUnwrap(transcript(in: host))
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertTrue(document.isFlipped)
        XCTAssertLessThan(abs(document.bounds.maxY - scroll.documentVisibleRect.maxY), 70,
                          "Initial viewport \(scroll.documentVisibleRect) in \(document.bounds), streamed \(assistant.liveReply?.text.count ?? -1) characters")
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(100))
        let readingAt = scroll.documentVisibleRect.minY
        XCTAssertEqual(readingAt, 40, accuracy: 3)
        try sendLines(40..<65)
        try await waitUntil { assistant.liveReply?.text.contains("Observation 64.") == true }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(scroll.documentVisibleRect.minY, readingAt, accuracy: 3)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try sendLines(65..<85)
        try await waitUntil {
            host.layoutSubtreeIfNeeded()
            return assistant.liveReply?.text.contains("Observation 84.") == true &&
                abs(document.bounds.maxY - scroll.documentVisibleRect.maxY) < 70
        }
    }

    private func renderStreamingChat(_ assistant: AssistantController, store: Workbench, directory: String) throws {
        let previous = L10n.language
        defer { L10n.language = previous }
        for (language, width): (AppLanguage, CGFloat) in [(.english, 860), (.german, 620)] {
            L10n.language = language
            let page = AssistantPage(assistant: assistant).environmentObject(store)
                .frame(width: width, height: 600).preferredColorScheme(.dark)
            let view = NSHostingView(rootView: page)
            let frame = NSRect(x: 0, y: 0, width: width, height: 600)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            view.frame = frame
            view.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(png.count, 4_000)
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("chat-stream-\(language.rawValue).png"))
        }
    }

    func testCompletedToolTraceStaysWithThePartialReplyWhileTheNextRoundWaits() async throws {
        let first = AsyncStream<String>.makeStream()
        let next = AsyncStream<String>.makeStream()
        let transport = AssistantLiveTransport(rounds: [first.stream, next.stream])
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown(); assistant.clear(); first.continuation.finish(); next.continuation.finish() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.draft = "Summarize the fingerprint."
        assistant.send(store, language: "en")
        let answerID = try XCTUnwrap(assistant.liveReply?.id)
        first.continuation.yield(#"{"type":"response.output_item.added","item":{"type":"function_call"}}"#)
        try await waitUntil { assistant.generationPhase == .usingTools }
        first.continuation.yield(#"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"read-1","name":"vector_profile_fingerprint","arguments":"{}"}]}}"#)
        try await waitUntil { assistant.generationPhase == .waiting && assistant.liveReply?.toolCalls.count == 1 }
        XCTAssertEqual(assistant.liveReply?.text, "")
        assistant.stopResponse()
        XCTAssertTrue(assistant.canRetry)
        XCTAssertEqual(assistant.turns.last?.id, answerID)
        XCTAssertEqual(assistant.turns.last?.toolCalls.map(\.id), ["read-1"])
        XCTAssertEqual(assistant.turns.last?.isPartial, true)
    }

    func testSplitVINNeverAppearsInLiveOrInterruptedTextAndBlockedRepliesAreRemoved() async throws {
        let first = AsyncStream<String>.makeStream()
        let retry = AsyncStream<String>.makeStream()
        let transport = AssistantLiveTransport(rounds: [first.stream, retry.stream])
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport),
            credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences.defaults)
        defer { store.shutdown(); assistant.clear(); first.continuation.finish(); retry.continuation.finish() }
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        AssistantPrivacy.registerVIN("1HGCM82633A004352")
        assistant.draft = "Check identity."
        assistant.send(store, language: "en")
        first.continuation.yield(#"{"type":"response.output_text.delta","delta":"Vehicle VIN: 1HG-"}"#)
        try await waitUntil { assistant.liveReply?.text == "Vehicle VIN: " }
        first.continuation.yield(#"{"type":"response.output_text.delta","delta":"CM8 2633A004352. "}"#)
        let redacted = "Vehicle VIN: " + AssistantCopy.text("context.vinRemoved") + ". "
        try await waitUntil { assistant.liveReply?.text == redacted }
        first.continuation.finish()
        try await waitUntil { !assistant.isSending }
        guard case .provider(.outputIncomplete) = assistant.chatIssue else { return XCTFail("Missing truncation status") }
        XCTAssertEqual(assistant.turns.last?.text, redacted)
        XCTAssertTrue(assistant.canRetry)
        assistant.send(store, language: "en", retry: true)
        retry.continuation.yield(#"{"type":"response.output_text.delta","delta":"An interim response."}"#)
        try await waitUntil { assistant.liveReply?.text == "An interim response." }
        retry.continuation.yield(#"{"type":"response.refusal.delta","delta":"private refusal"}"#)
        try await waitUntil { !assistant.isSending }
        guard case .provider(.contentBlocked) = assistant.chatIssue else { return XCTFail("Missing refusal status") }
        XCTAssertNil(assistant.liveReply)
        XCTAssertEqual(assistant.turns.map(\.role), [.user])
    }

    private func testPreferences() -> (name: String, defaults: UserDefaults) {
        let name = "VectorAssistantTests-\(UUID().uuidString)"
        return (name, UserDefaults(suiteName: name)!)
    }

    func testSavedVisitPreviewAndSendStayHistoricalWhileLiveVehicleChanges() async throws {
        let transport = AssistantFixtureTransport()
        let preferences = testPreferences()
        defer { UserDefaults.standard.removePersistentDomain(forName: preferences.name) }
        let assistant = AssistantController(client: AIClient(transport: transport), credentials: AssistantFixtureCredentials(), defaults: preferences.defaults)
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences.defaults)
        defer { store.shutdown() }
        assistant.synchronizeVehicle(store)
        let saved = savedCase()
        let visit = try XCTUnwrap(saved.visits.first)
        store.diagnosticCases = [saved]
        store.askAboutCaseVisit(caseID: saved.id, visitID: visit.id)
        XCTAssertEqual(store.selectedPage, .assistant)
        XCTAssertTrue(AssistantController.shared.turns.isEmpty)
        XCTAssertFalse(AssistantController.shared.isSending)
        assistant.synchronizeVehicle(store)
        assistant.draft = "Explain this saved visit."
        assistant.preview(store)
        XCTAssertNil(assistant.chatIssue)
        let before = try XCTUnwrap(assistant.context)
        XCTAssertEqual(before.source, "archived_vehicle")
        XCTAssertEqual(before.latestMeasurementAt, visit.snapshot.readings.first?.timestamp)
        XCTAssertEqual(before.diagnosticsScannedAt, visit.snapshot.diagnosticsScannedAt)
        XCTAssertFalse(before.json.contains("1HGCM82633A004352"))
        XCTAssertFalse(before.json.contains("secret-adapter-path"))
        XCTAssertFalse(before.json.contains("simulated_vehicle"))
        XCTAssertTrue(before.json.contains("saved_diagnostic_visit"))
        let previewRequests = await transport.requestCount
        XCTAssertEqual(previewRequests, 0)
        store.disconnect()
        assistant.synchronizeVehicle(store)
        XCTAssertEqual(assistant.draft, "Explain this saved visit.")
        assistant.refreshModels()
        try await waitUntil { !assistant.isLoadingModels }
        assistant.send(store, language: "en")
        try await waitUntil { !assistant.isSending }
        XCTAssertEqual(assistant.turns.last?.evidence?.snapshot.source, "archived_vehicle")
        let capturedBody = await transport.lastChatBody
        let body = try XCTUnwrap(capturedBody)
        XCTAssertTrue(body.contains("saved_diagnostic_visit"))
        XCTAssertFalse(body.contains("secret-adapter-path"))
        XCTAssertFalse(body.contains("simulated_vehicle"))
        assistant.includeVIN = true
        assistant.preview(store)
        XCTAssertTrue(assistant.outgoingPreview?.contains("1HGCM82633A004352") == true)
        assistant.includeVIN = false
        XCTAssertFalse(assistant.outgoingPreview?.contains("1HGCM82633A004352") ?? false)
        XCTAssertFalse(assistant.context?.json.contains("1HGCM82633A004352") ?? true)
        store.returnToLiveAssistant()
        assistant.synchronizeVehicle(store)
        XCTAssertNil(store.assistantSavedVisit)
        XCTAssertTrue(assistant.turns.isEmpty)
        XCTAssertFalse(assistant.includeVIN)
        assistant.preview(store)
        XCTAssertEqual(assistant.context?.source, "disconnected")
        XCTAssertFalse(assistant.context?.json.contains("saved_diagnostic_visit") ?? true)
    }

    func testSavedVisitContextUsesOriginalAgeBoundedTraceSummariesAndScopedGuidance() throws {
        let saved = savedCase()
        var visit = try XCTUnwrap(saved.visits.first)
        let measuredAt = try XCTUnwrap(visit.snapshot.readings.first?.timestamp)
        visit.trace = (0..<5000).map { offset in
            RecordedMeasurement(pid: 0x0C, name: "Engine speed", value: Double(offset), unit: "rpm", ecu: "7E8",
                timestamp: measuredAt.addingTimeInterval(Double(offset)))
        }
        let scope = AssistantSavedVisitScope(caseID: saved.id, caseTitle: saved.title, symptom: saved.symptom, visit: visit)
        let now = visit.capturedAt.addingTimeInterval(100_000)
        let context = try AssistantContextBuilder.captureSavedVisit(scope, includeVIN: false, now: now)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(context.json.utf8)) as? [String: Any])
        let stored = try XCTUnwrap(root["saved_visit"] as? [String: Any])
        XCTAssertEqual(stored["age_seconds"] as? Double, 100_000)
        XCTAssertEqual(root["connection_state"] as? String, "archived")
        XCTAssertEqual(root["acquisition_paused"] as? Bool, true)
        let summaries = try XCTUnwrap(root["per_ecu_history"] as? [[String: Any]])
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0]["sample_count"] as? Int, 5000)
        XCTAssertEqual(summaries[0]["maximum"] as? Double, 4999)
        XCTAssertNil(summaries[0]["points"])
        let measurements = try XCTUnwrap(root["current_measurements"] as? [[String: Any]])
        XCTAssertEqual(measurements[0]["age_seconds"] as? Double, 100_010)
        XCTAssertEqual(measurements[0]["value"] as? Double, 321)
        let diagnostics = try XCTUnwrap(root["diagnostics"] as? [String: Any])
        let guidance = try XCTUnwrap(diagnostics["reference_guidance"] as? [String: Any])
        let perECU = try XCTUnwrap(guidance["per_ecu"] as? [[String: Any]])
        XCTAssertEqual(perECU[0]["scope"] as? String, "compression")
        XCTAssertNil(perECU[0]["steps"])
        XCTAssertLessThan(context.json.utf8.count, AssistantController.contextByteLimit)
        let included = try AssistantContextBuilder.captureSavedVisit(scope, includeVIN: true, now: now)
        XCTAssertTrue(included.json.contains("1HGCM82633A004352"))
        XCTAssertFalse(included.json.contains("secret-adapter-path"))
        for origin in DiagnosticCaseOrigin.allCases {
            var sourcedVisit = visit
            sourcedVisit.origin = origin
            let sourced = AssistantSavedVisitScope(caseID: saved.id, caseTitle: saved.title, symptom: saved.symptom, visit: sourcedVisit)
            let context = try AssistantContextBuilder.captureSavedVisit(sourced, includeVIN: false, now: now)
            XCTAssertEqual(context.source, "archived_" + origin.rawValue)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(context.json.utf8)) as? [String: Any])
            XCTAssertEqual(payload["adapter_replay"] as? Bool, origin == .replay)
        }
    }

    private func savedCase() -> DiagnosticCase {
        let captured = Date(timeIntervalSince1970: 1_700_000_000)
        let definition = MetricDefinition.catalog.first { $0.id == 0x0C }!
        let reading = MetricReading(definition: definition, value: 321, timestamp: captured.addingTimeInterval(-10), ecu: "7E8")
        let snapshot = VehicleSnapshot(identity: VehicleIdentity(vin: "1HGCM82633A004352", protocolName: "CAN",
            adapterName: "secret-adapter-path", ecuAddresses: ["7E8"]), supportedPIDs: [0x0C], readings: [reading],
            codes: [DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8")], timestamp: captured,
            diagnosticsScannedAt: captured.addingTimeInterval(-5),
            readinessCoverage: [ECUReadinessStatus(ecu: "7E8", state: .success, lastAttemptAt: captured,
                ignitionType: .compression)])
        let visit = DiagnosticCaseVisit(capturedAt: captured, label: "Baseline", origin: .vehicle,
            vehicleName: "Saved vehicle", identityOrigin: "Observed", snapshot: snapshot)
        return DiagnosticCase(title: "Saved case", symptom: "VIN 1HG-CM826-33A-004352 intermittently stalls", visits: [visit])
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            guard ContinuousClock.now < deadline else { XCTFail("Assistant operation timed out"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private actor AssistantHistoryFixture: ELMTransport {
    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        switch command {
        case "ATZ": return "ELM327"
        case "ATE0", "ATL0", "ATS1", "ATH1", "ATSP0": return "OK"
        case "ATDP": return "ISO 15765-4 CAN"
        case "0100": return "7E8 06 41 00 00 10 00 00"
        case "010C": return "7E8 04 41 0C 1A F8"
        default: return "NO DATA"
        }
    }
}

@MainActor
private final class AssistantFixtureCredentials: AssistantCredentialAccess {
    private var keys: [AIProvider: String] = [.openAI: "test-key-only"]
    func credential(for provider: AIProvider) throws -> String? { keys[provider] }
    func save(_ credential: String, for provider: AIProvider) throws { keys[provider] = credential }
    func delete(for provider: AIProvider) throws { keys[provider] = nil }
}

private actor AssistantFixtureTransport: AIHTTPTransport, AIModelGuideProviding {
    var recommendedIDs = ["fixture-chat-model"]
    func setRecommendations(_ ids: [String]) { recommendedIDs = ids }
    func currentModelIDs(for provider: AIProvider) -> [String] { recommendedIDs }

    var requestCount = 0
    var lastChatBody: String?
    var delayChat: Bool
    var directoryRequests: [URLRequest] = []
    private var directory = #"{"data":[{"id":"fixture-chat-model"}],"has_more":false}"#
    var failModels = false
    var pendingToolArguments: String?
    let reply: String
    init(delayChat: Bool = false, reply: String = "Fixture answer", toolArguments: String? = nil) {
        self.delayChat = delayChat
        self.reply = reply
        self.pendingToolArguments = toolArguments
    }
    func setChatDelay(_ value: Bool) { delayChat = value }
    func setDirectory(_ response: String) { directory = response }
    func setModelFailure(_ value: Bool) { failModels = value }

    func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse {
        requestCount += 1
        let url = request.url!
        let response: String
        if request.httpMethod == "GET" {
            if failModels { throw AIError.network }
            directoryRequests.append(request)
            response = directory
        } else {
            lastChatBody = request.httpBody.flatMap { String(data: $0, encoding: .utf8) }
            if delayChat { try await Task.sleep(for: .seconds(1)) }
            let object: [String: Any]
            if let arguments = pendingToolArguments {
                pendingToolArguments = nil
                object = ["status": "completed", "output": [["type": "function_call", "call_id": "fixture-tool",
                    "name": "vector_profile_fingerprint", "arguments": arguments]]]
            } else {
                object = ["status": "completed", "output": [["type": "message", "role": "assistant",
                    "content": [["type": "output_text", "text": reply]]]]]
            }
            response = String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        return AIHTTPResponse(statusCode: 200, data: Data(response.utf8), url: url)
    }
}

private actor AssistantLiveTransport: AIStreamingHTTPTransport, AIModelGuideProviding {
    func currentModelIDs(for provider: AIProvider) -> [String] { ["fixture-chat-model"] }

    var rounds: [AsyncStream<String>]
    var bodies: [String] = []
    init(rounds: [AsyncStream<String>]) { self.rounds = rounds }

    func execute(_ request: URLRequest, maximumBytes: Int) throws -> AIHTTPResponse {
        guard request.httpMethod == "GET", let url = request.url else { throw AIError.invalidResponse }
        return AIHTTPResponse(statusCode: 200, data: Data(#"{"data":[{"id":"fixture-chat-model"}]}"#.utf8), url: url)
    }

    func consumeEvents(_ request: URLRequest, maximumBytes: Int,
                       receive: @Sendable (String) async throws -> Bool) async throws {
        guard !rounds.isEmpty else { throw AIError.invalidResponse }
        bodies.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self))
        let round = rounds.removeFirst()
        for await event in round {
            if try await receive(event) { return }
        }
        try Task.checkCancellation()
        throw AIError.outputIncomplete
    }
}
