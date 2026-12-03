import XCTest
@testable import ApexCore
import Foundation

private struct AIReply: Sendable {
    var data: Data
    var status = 200
    var url: URL?
    var delay: Duration = .zero
    var failure: URLError.Code?
}

private actor FixtureAITransport: AIHTTPTransport, AIModelGuideProviding {
    let recommended: [String]
    var replies: [AIReply]
    var requests: [URLRequest] = []
    init(_ replies: [AIReply], recommended: [String] = ["fixture-chat"]) {
        self.replies = replies
        self.recommended = recommended
    }
    func currentModelIDs(for provider: AIProvider) -> [String] { recommended }
    func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse {
        requests.append(request)
        guard !replies.isEmpty else { throw AIError.invalidResponse }
        let reply = replies.removeFirst()
        if reply.delay > .zero { try await Task.sleep(for: reply.delay) }
        if let failure = reply.failure { throw URLError(failure, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://example.invalid/secret-must-not-escape"]) }
        return AIHTTPResponse(statusCode: reply.status, data: reply.data, url: reply.url ?? request.url!)
    }
    func captured() -> [URLRequest] { requests }
}

@MainActor
final class AIClientTests: XCTestCase {
    private let key = "fixture-provider-key"
    private func reply(_ object: [String: Any], status: Int = 200) throws -> AIReply {
        AIReply(data: try JSONSerialization.data(withJSONObject: object), status: status)
    }
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
    private func expect(_ expected: AIError, operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("Expected \(expected)", file: file, line: line) }
        catch let error as AIError { XCTAssertEqual(error, expected, file: file, line: line) }
        catch { XCTFail("Unexpected error \(error)", file: file, line: line) }
    }

    func testOpenAIDiscoveryFiltersSpecialtiesAndUsesAccountModelsOnly() async throws {
        let ids = ["gpt-4.1", "gpt-6.2-sol", "gpt-6.2-astra", "o3", "gpt-4o-mini-tts", "gpt-image-1", "gpt-4o-audio-preview", "gpt-realtime", "text-embedding-3-small", "omni-moderation-latest", "gpt-3.5-turbo-instruct", "gpt-4o-search-preview", "gpt-5-codex", "babbage-002", "sora-2"]
        let transport = FixtureAITransport([try reply(["data": ids.map { ["id": $0] }])],
                                         recommended: ["gpt-6.2-astra", "not-entitled", "gpt-image-1", "gpt-6.2-sol", "gpt-6.2-astra"])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .openAI, credential: key)
        XCTAssertEqual(models.map(\.id), ["gpt-6.2-astra", "gpt-6.2-sol"])
        let requests = await transport.captured()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url?.absoluteString, "https://api.openai.com/v1/models")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
        XCTAssertFalse(requests[0].url!.absoluteString.contains(key))
    }

    func testExplicitEndpointAndOutputCapabilitiesOverrideFamilyInference() async throws {
        let transport = FixtureAITransport([try reply(["data": [
            ["id": "account-conversation-model", "supported_endpoints": ["responses"], "output_modalities": ["text"]],
            ["id": "gpt-4.1", "supported_endpoints": ["embeddings"]],
            ["id": "gpt-4o", "output_modalities": ["audio"]],
            ["id": "account-image-model", "supported_endpoints": ["responses"]]
        ]])], recommended: ["gpt-4.1", "gpt-4o", "account-image-model", "account-conversation-model"])
        let models = try await AIClient(transport: transport).listModels(provider: .openAI, credential: key)
        XCTAssertEqual(models.map(\.id), ["account-conversation-model"])
    }

    func testUnfamiliarOpenAIModelsAreOrderedAcrossPagesAndUsedVerbatim() async throws {
        let directory = FixtureAITransport([
            try reply(["data": [["id": "early-chat", "created": 10], ["id": "undated-z"]],
                       "has_more": true, "last_id": "page-one"]),
            try reply(["data": [["id": "undated-z"], ["id": "undated-a"], ["id": "new-architecture", "created": 30],
                                ["id": "same-day", "created": 30], ["id": "ft:new-architecture:org:image-research:tune", "created": 20],
                                ["id": "multimodal-image", "output_modalities": ["image", "text"], "supported_endpoints": ["responses"]]]]),
            try reply(["output": [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "OK"]]]]])
        ], recommended: ["new-architecture", "undated-a", "new-architecture", "multimodal-image", "undated-z"])
        let client = AIClient(transport: directory)
        let models = try await client.listModels(provider: .openAI, credential: key)
        XCTAssertEqual(models.map(\.id), ["new-architecture", "undated-a", "multimodal-image", "undated-z"])
        let answer = try await client.send(messages: [.init(role: .user, text: "Hello")], model: try XCTUnwrap(models.first), credential: key)
        XCTAssertEqual(answer, "OK")
        let requests = await directory.captured()
        XCTAssertEqual(requests[2].url?.path, "/v1/responses")
        XCTAssertEqual(try body(requests[2])["model"] as? String, "new-architecture")
    }

    func testAnthropicAndGeminiAcceptNewFamiliesAndRespectProviderMetadata() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "unfamiliar-early", "created_at": "2025-03-01T10:00:00Z"]],
                       "has_more": true, "last_id": "unfamiliar-early"]),
            try reply(["data": [["id": "new-line", "display_name": "New Line", "created_at": "2026-03-01T10:00:00.500Z"],
                                ["id": "retired-line", "lifecycle": "retired"]]]),
            try reply(["models": [["name": "models/unknown-z", "supportedGenerationMethods": ["generateContent"]],
                                  ["name": "models/unknown-a", "supportedGenerationMethods": ["generateContent"]],
                                  ["name": "models/unfamiliar-latest", "supportedGenerationMethods": ["generateContent"]],
                                  ["name": "models/input-audio", "supportedGenerationMethods": ["generateContent"], "inputModalities": ["AUDIO"], "outputModalities": ["TEXT"]],
                                  ["name": "models/next-image", "supportedGenerationMethods": ["generateContent"], "outputModalities": ["TEXT", "IMAGE"]],
                                  ["name": "models/only-sound", "supportedGenerationMethods": ["generateContent"], "outputModalities": ["AUDIO"]],
                                  ["name": "models/other-method", "supportedGenerationMethods": ["embedContent"]]]])
        ], recommended: ["retired-line", "new-line", "models/unknown-z", "models/input-audio",
                         "models/next-image", "models/only-sound", "models/other-method"])
        let client = AIClient(transport: transport)
        let anthropic = try await client.listModels(provider: .anthropic, credential: key)
        XCTAssertEqual(anthropic.map(\.id), ["new-line"])
        XCTAssertEqual(anthropic.first?.displayName, "New Line")
        XCTAssertEqual(anthropic.first?.endpoint, .messages)
        let google = try await client.listModels(provider: .gemini, credential: key)
        XCTAssertEqual(google.map(\.id), ["models/unknown-z", "models/next-image"])
        XCTAssertEqual(google.first?.endpoint, .generateContent)
    }

    func testOpenAIResponsesUsesStatelessTextConversationAndIgnoresReasoningBlocks() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "fixture-chat"]]]),
            try reply(["status": "completed", "error": NSNull(), "output": [
                ["type": "reasoning", "summary": [["text": "private reasoning"]]],
                ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Measured coolant is stable."]]]
            ]])
        ])
        let client = AIClient(transport: transport)
        let discovered = try await client.listModels(provider: .openAI, credential: key)
        let model = try XCTUnwrap(discovered.first)
        let text = try await client.send(messages: [.init(role: .system, text: "Use measured data."), .init(role: .user, text: "Check coolant")], model: model, credential: key)
        XCTAssertEqual(text, "Measured coolant is stable.")
        let requests = await transport.captured()
        let sent = try body(requests[1])
        XCTAssertEqual(requests[1].url?.path, "/v1/responses")
        XCTAssertEqual(sent["store"] as? Bool, false)
        XCTAssertEqual(sent["instructions"] as? String, "Use measured data.")
        XCTAssertEqual(sent["max_output_tokens"] as? Int, 8192)
        XCTAssertEqual((sent["input"] as? [[String: String]])?.first?["content"], "Check coolant")
    }

    func testExplicitChatCompletionsEndpointIsUsedForCurrentModel() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "fixture-chat", "supported_endpoints": ["chat.completions"]]]]),
            try reply(["choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": "Ready."]]]])
        ])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .openAI, credential: key)
        let text = try await client.send(messages: [.init(role: .user, text: "Status?")], model: try XCTUnwrap(models.first), credential: key)
        XCTAssertEqual(text, "Ready.")
        let requests = await transport.captured()
        XCTAssertEqual(requests.last?.url?.path, "/v1/chat/completions")
        XCTAssertEqual(try body(requests[1])["max_tokens"] as? Int, 4096)
    }

    func testAnthropicPaginationAndMessagesPreserveRolesAndSystemInstruction() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "fixture-messages", "display_name": "Fixture Messages", "max_tokens": 64000]], "has_more": true, "last_id": "fixture-messages"]),
            try reply(["data": [["id": "fixture-fast", "display_name": "Fixture Fast"], ["id": "claude-opus-4-1", "lifecycle": "retired"]], "has_more": false]),
            try reply(["content": [["type": "thinking", "thinking": "hidden"], ["type": "text", "text": "No stored codes reported."]], "stop_reason": "end_turn"])
        ], recommended: ["fixture-messages", "fixture-fast", "claude-opus-4-1"])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .anthropic, credential: key)
        XCTAssertEqual(Set(models.map(\.id)), ["fixture-messages", "fixture-fast"])
        let text = try await client.send(messages: [.init(role: .system, text: "Analyze actual codes."), .init(role: .user, text: "First question"), .init(role: .user, text: "Any codes?")], model: try XCTUnwrap(models.first), credential: key)
        XCTAssertEqual(text, "No stored codes reported.")
        let requests = await transport.captured()
        let query = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "after_id" }?.value, "fixture-messages")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "x-api-key"), key)
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let sent = try body(requests[2])
        XCTAssertEqual(sent["system"] as? String, "Analyze actual codes.")
        let messages = try XCTUnwrap(sent["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["content"], "First question\n\nAny codes?")
    }

    func testGeminiDiscoveryUsesActionsAndFiltersNonConversationalGeneration() async throws {
        let entries: [[String: Any]] = [
            ["name": "models/fixture-generator", "displayName": "Fixture Generator", "supportedGenerationMethods": ["generateContent"], "outputTokenLimit": 65536],
            ["name": "models/gemma-3-27b-it", "supportedActions": ["generateContent"]],
            ["name": "models/gemini-2.5-flash-preview-tts", "supportedGenerationMethods": ["generateContent"]],
            ["name": "models/gemini-2.0-flash-preview-image-generation", "supportedGenerationMethods": ["generateContent"]],
            ["name": "models/gemini-2.0-flash-live-001", "supportedGenerationMethods": ["bidiGenerateContent"]],
            ["name": "models/embedding-001", "supportedGenerationMethods": ["embedContent"]],
            ["name": "models/veo-3.0-generate-001", "supportedGenerationMethods": ["generateContent"]]
        ]
        let transport = FixtureAITransport([
            try reply(["models": entries, "nextPageToken": "opaque+/cursor=="]),
            try reply(["models": [["name": "models/fixture-pro", "supportedGenerationMethods": ["generateContent"]]]]),
            try reply(["candidates": [["finishReason": "STOP", "content": ["role": "model", "parts": [["text": "hidden", "thought": true], ["text": "Fuel trim is within the recorded range."]]]]]])
        ], recommended: ["models/fixture-generator", "models/fixture-pro"] + entries.compactMap { $0["name"] as? String }.filter { $0 != "models/gemma-3-27b-it" })
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .gemini, credential: key)
        XCTAssertEqual(Set(models.map(\.id)), ["models/fixture-generator", "models/fixture-pro"])
        let text = try await client.send(messages: [.init(role: .system, text: "Use SI units."), .init(role: .user, text: "Check fuel trim")], model: try XCTUnwrap(models.first { $0.id == "models/fixture-generator" }), credential: key)
        XCTAssertEqual(text, "Fuel trim is within the recorded range.")
        let requests = await transport.captured()
        XCTAssertTrue(requests.allSatisfy { !($0.url?.absoluteString.contains(key) ?? true) })
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "x-goog-api-key"), key)
        let query = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "pageToken" }?.value, "opaque+/cursor==")
        XCTAssertEqual(requests[2].url?.path, "/v1beta/models/fixture-generator:generateContent")
        let sent = try body(requests[2])
        XCTAssertNotNil(sent["systemInstruction"])
    }

    func testPaginationCycleAndCredentialEchoAreRejected() async throws {
        let repeated = try reply(["data": [["id": "fixture-messages"]], "has_more": true, "last_id": "same"])
        let client = AIClient(transport: FixtureAITransport([repeated, repeated]))
        await expect(.discoveryLimit) { _ = try await client.listModels(provider: .anthropic, credential: key) }
        let transport = FixtureAITransport([try reply(["models": [["name": "models/fixture-generator", "supportedGenerationMethods": ["generateContent"]]], "nextPageToken": key])])
        await expect(.discoveryLimit) { _ = try await AIClient(transport: transport).listModels(provider: .gemini, credential: key) }
        let requests = await transport.captured()
        XCTAssertEqual(requests.count, 1)
    }

    func testChatRequiresSuccessfulDiscoveryForSameCredentialAndInvalidatesOnRefreshFailure() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "fixture-chat"]]]),
            try reply(["error": ["message": "secret payload must never escape"]], status: 401)
        ])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .openAI, credential: key)
        await expect(.unsupportedModel) { _ = try await client.send(messages: [.init(role: .user, text: "Hi")], model: try XCTUnwrap(models.first), credential: "other-fixture-key") }
        await expect(.authentication) { _ = try await client.listModels(provider: .openAI, credential: key) }
        await expect(.unsupportedModel) { _ = try await client.send(messages: [.init(role: .user, text: "Hi")], model: try XCTUnwrap(models.first), credential: key) }
    }

    func testToolFollowUpRechecksTheModelsAuthorizationBeforeItsNextRequest() async throws {
        let transport = FixtureAITransport([
            try reply(["data": [["id": "fixture-chat"]]]),
            try reply(["output": [["type": "function_call", "call_id": "read-1", "name": "read", "arguments": "{}"]]])
        ])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .openAI, credential: key)
        let model = try XCTUnwrap(models.first)
        await expect(.unsupportedModel) {
            _ = try await client.sendWithTools(messages: [.init(role: .user, text: "Check")],
                tools: [.init(name: "read", description: "", schemaJSON: "{}")], model: model, credential: key) { _, _ in
                    await client.invalidate(provider: .openAI)
                    return ("{}", false)
                }
        }
        let requests = await transport.captured()
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "POST"])
    }

    func testErrorsAreBoundedSanitizedAndStatusAware() async throws {
        let cases: [(Int, AIError)] = [(401, .authentication), (403, .permissionDenied), (429, .rateLimited), (503, .serviceUnavailable), (504, .timeout), (302, .redirectRejected), (400, .invalidResponse)]
        for (status, expected) in cases {
            let transport = FixtureAITransport([try reply(["error": ["message": "\(key) private payload"]], status: status)])
            await expect(expected) { _ = try await AIClient(transport: transport).listModels(provider: .openAI, credential: key) }
            XCTAssertFalse(expected.localizedDescription.contains(key))
        }
        let oversized = FixtureAITransport([AIReply(data: Data(repeating: 0x20, count: 4 * 1_024 * 1_024 + 1))])
        await expect(.responseTooLarge) { _ = try await AIClient(transport: oversized).listModels(provider: .openAI, credential: key) }
        let redirected = FixtureAITransport([AIReply(data: Data(), url: URL(string: "https://example.invalid/models"))])
        await expect(.redirectRejected) { _ = try await AIClient(transport: redirected).listModels(provider: .openAI, credential: key) }
        let malformed = FixtureAITransport([AIReply(data: Data("broken JSON".utf8))])
        await expect(.invalidResponse) { _ = try await AIClient(transport: malformed).listModels(provider: .openAI, credential: key) }
    }

    func testCancellationAndNetworkErrorsDoNotLeakURLs() async throws {
        let transport = FixtureAITransport([AIReply(data: Data(), delay: .seconds(30))])
        let client = AIClient(transport: transport)
        let task = Task { try await client.listModels(provider: .openAI, credential: key) }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled discovery should stop") }
        catch is CancellationError { }
        catch { XCTFail("Expected cancellation") }
        let failing = AIClient(transport: FixtureAITransport([AIReply(data: Data(), failure: .cannotFindHost)]))
        await expect(.network) { _ = try await failing.listModels(provider: .openAI, credential: key) }
        let timeout = AIClient(transport: FixtureAITransport([AIReply(data: Data(), failure: .timedOut)]))
        await expect(.timeout) { _ = try await timeout.listModels(provider: .openAI, credential: key) }
    }

    func testIncompleteAndBlockedOutputsAreReportedExplicitly() async throws {
        for (response, expected) in [(["status": "incomplete"] as [String: Any], AIError.outputIncomplete),
                                     (["status": "completed", "output": [["type": "message", "role": "assistant", "content": [["type": "refusal", "refusal": "Declined"]]]]], .contentBlocked)] {
            let transport = FixtureAITransport([try reply(["data": [["id": "fixture-chat"]]]), try reply(response)])
            let client = AIClient(transport: transport)
            let models = try await client.listModels(provider: .openAI, credential: key)
            await expect(expected) { _ = try await client.send(messages: [.init(role: .user, text: "Analyze")], model: try XCTUnwrap(models.first), credential: key) }
        }
    }

    func testConversationLimitsAndInvalidationRejectBeforeChatRequest() async throws {
        let transport = FixtureAITransport([try reply(["data": [["id": "fixture-chat"]]])])
        let client = AIClient(transport: transport)
        let models = try await client.listModels(provider: .openAI, credential: key)
        await expect(.invalidConversation) { _ = try await client.send(messages: [.init(role: .assistant, text: "Invalid first turn")], model: try XCTUnwrap(models.first), credential: key) }
        await expect(.contextTooLarge) { _ = try await client.send(messages: [.init(role: .user, text: String(repeating: "a", count: 131_073))], model: try XCTUnwrap(models.first), credential: key) }
        await client.invalidate(provider: .openAI)
        await expect(.unsupportedModel) { _ = try await client.send(messages: [.init(role: .user, text: "Status?")], model: try XCTUnwrap(models.first), credential: key) }
        let requests = await transport.captured()
        XCTAssertEqual(requests.count, 1)
    }

    func testPaginationAndDirectorySizeLimitsRejectPartialDirectories() async throws {
        let pages = try (0..<50).map { index in
            try reply(["data": [["id": "fixture-messages"]], "has_more": true, "last_id": "opaque-cursor-\(index)"])
        }
        let paginated = FixtureAITransport(pages)
        await expect(.discoveryLimit) { _ = try await AIClient(transport: paginated).listModels(provider: .anthropic, credential: key) }
        let requests = await paginated.captured()
        XCTAssertEqual(requests.count, 50)
        let oversized = try reply(["data": Array(repeating: ["id": "fixture-chat"], count: 10_001)])
        await expect(.discoveryLimit) { _ = try await AIClient(transport: FixtureAITransport([oversized])).listModels(provider: .openAI, credential: key) }
        let empty = try await AIClient(transport: FixtureAITransport([try reply([:])])).listModels(provider: .gemini, credential: key)
        XCTAssertTrue(empty.isEmpty)
    }

    func testKeychainRoundTripUsesAnIsolatedThrowawayService() throws {
        let store = KeychainCredentialStore(service: "com.vector.diagnostics.tests.\(UUID().uuidString)")
        defer { for provider in AIProvider.allCases { try? store.delete(for: provider) } }
        let dummy = "fixture-\(UUID().uuidString)"
        XCTAssertNil(try store.credential(for: .openAI))
        try store.save(dummy, for: .openAI)
        XCTAssertEqual(try store.credential(for: .openAI), dummy)
        XCTAssertThrowsError(try store.save("invalid\r\ncredential", for: .openAI))
        XCTAssertEqual(try store.credential(for: .openAI), dummy)
        try store.save("replacement-\(dummy)", for: .openAI)
        XCTAssertEqual(try store.credential(for: .openAI), "replacement-\(dummy)")
        XCTAssertNil(try store.credential(for: .anthropic))
        try store.delete(for: .openAI)
        XCTAssertNil(try store.credential(for: .openAI))
        try store.delete(for: .openAI)
    }

    func testInvalidCredentialsConversationAndInsecureOriginsNeverReachNetwork() async throws {
        let transport = FixtureAITransport([])
        let client = AIClient(transport: transport)
        await expect(.invalidCredential) { _ = try await client.listModels(provider: .openAI, credential: "key\r\nInjected: yes") }
        let requests = await transport.captured()
        XCTAssertTrue(requests.isEmpty)
        let secure = SecureAIHTTPTransport()
        await expect(.responseTooLarge) { _ = try await secure.execute(URLRequest(url: URL(string: "https://api.openai.com/v1/models")!), maximumBytes: 0) }
        for url in ["http://api.openai.com/v1/models", "https://example.invalid/v1/models", "https://user:password@api.openai.com/v1/models", "https://api.openai.com:444/v1/models"] {
            await expect(.redirectRejected) { _ = try await secure.execute(URLRequest(url: URL(string: url)!), maximumBytes: 100) }
        }
    }
}
