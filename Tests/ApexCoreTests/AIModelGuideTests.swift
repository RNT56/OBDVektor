import Foundation
import XCTest
@testable import ApexCore

@MainActor
final class AIModelGuideTests: XCTestCase {
    func testOpenAIReadsTheCurrentFamilyAndIgnoresMigrationExamples() {
        let guide = """
        ---
        latestModelInfo:
          model: test-19-primary
        ---
        # Using the newest family
        Use [Primary](https://developers.openai.com/api/docs/models/test-19-primary) for difficult work or [Fast](https://developers.openai.com/api/docs/models/test-19-fast) for faster replies.
        ## Migrate from a previous model
        Use [Older](https://developers.openai.com/api/docs/models/gpt-4.1) for compatibility.
        """
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .openAI, in: guide), ["test-19-primary", "test-19-fast"])
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .openAI, in: guide.replacingOccurrences(of: "test-19-fast", with: "gpt-4.1")), ["test-19-primary"])
        let future = guide.replacingOccurrences(of: "test-19-primary", with: "gpt-71")
            .replacingOccurrences(of: "test-19-fast", with: "gpt-71-fast")
            .replacingOccurrences(of: "for faster replies.", with: "or [Small](https://developers.openai.com/api/docs/models/gpt-71-small) for speed.")
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .openAI, in: future), ["gpt-71", "gpt-71-fast", "gpt-71-small"])
        let older = future.replacingOccurrences(of: "gpt-71-fast", with: "gpt-4.1")
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .openAI, in: older), ["gpt-71", "gpt-71-small"])
        XCTAssertTrue(AIModelGuide.currentModelIDs(for: .openAI, in: guide.replacingOccurrences(of: "latestModelInfo:", with: "historicalModelInfo:")).isEmpty)
    }

    func testAnthropicReadsOnlyTheCurrentTableAndDirectAPIIDs() {
        let guide = """
        ## Latest models
        | Claude API ID | `brand-new-model` | `second-current-model` |
        | Amazon Bedrock ID | `other-platform` |
        ## All models
        | Claude API ID | `legacy-model` |
        """
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .anthropic, in: guide), ["brand-new-model", "second-current-model"])
        XCTAssertTrue(AIModelGuide.currentModelIDs(for: .anthropic, in: guide.replacingOccurrences(of: "## Latest models", with: "## Past models")).isEmpty)
        XCTAssertTrue(AIModelGuide.currentModelIDs(for: .anthropic, in: "~~~markdown\n" + guide + "\n~~~").isEmpty)
        XCTAssertTrue(AIModelGuide.currentModelIDs(for: .anthropic, in: guide + "\n" + guide).isEmpty)
    }

    func testGeminiReadsOnlyTextRecommendationsAndChecksEachLinkID() {
        let guide = """
        ## Latest models across modalities  {% id="latest-by-modality" %}
        {% card title="Text, code, and reasoning" %}
        *   *Flagship reasoning* **[`next-thinker`](/docs/models/next-thinker), [`mismatch`](/docs/models/other-id)**
        *   *Default general-purpose* **[`new-general`](/docs/models/new-general)**
        *   *High-volume and low-cost* **[`older-lite`](/docs/models/older-lite)**
        {% /card %}
        {% card title="Images" %}
        *   *Default general-purpose* **[`image-only`](/docs/models/image-only)**
        {% /card %}
        ## Previous releases
        *   *Default general-purpose* **[`previous-latest`](/docs/models/previous-latest)**
        """
        XCTAssertEqual(AIModelGuide.currentModelIDs(for: .gemini, in: guide), ["models/new-general", "models/next-thinker"])
        XCTAssertTrue(AIModelGuide.currentModelIDs(for: .gemini, in: guide.replacingOccurrences(of: "Text, code, and reasoning", with: "Images")).isEmpty)
    }

    func testOnlyVerifiedCurrentAccountModelsCanBeListedOrUsedToSend() async throws {
        let directory = #"{"data":[{"id":"gpt-4.1","created":9999999999},{"id":"winding-down","shutdown_date":"2028-01-01"},{"id":"new-but-deprecated","lifecycle":"deprecated"},{"id":"old-line-latest","deprecated_at":"2026-01-01"},{"id":"renamed-old-line","retires_at":"2028-01-01"},{"id":"current","shutdown_date":null},{"id":"successor"}]}"#
        let fixture = GuideFixture(directory: directory)
        let client = AIClient(transport: fixture)
        let excluded = ["not-entitled", "winding-down", "new-but-deprecated", "old-line-latest", "renamed-old-line"]
        await fixture.recommend(excluded)
        let unavailable = try await client.modelCatalog(provider: .openAI, credential: "fixture")
        XCTAssertTrue(unavailable.models.isEmpty)
        XCTAssertNil(unavailable.automaticModel)

        await fixture.recommend(excluded + ["current", "current"])
        let first = try await client.modelCatalog(provider: .openAI, credential: "fixture")
        XCTAssertEqual(first.models.map(\.id), ["current"])
        let old = try XCTUnwrap(first.automaticModel)
        await fixture.recommend(["successor"])
        let next = try await client.listModels(provider: .openAI, credential: "fixture")
        XCTAssertEqual(next.map(\.id), ["successor"])
        try await assertCannotSend(old, using: client)

        for recommendations: [String]? in [nil, []] {
            await fixture.recommend(recommendations)
            do {
                _ = try await client.listModels(provider: .openAI, credential: "fixture")
                XCTFail("An unavailable or unrecognized guide produced a directory")
            } catch { XCTAssertEqual(error as? AIError, .modelGuideUnavailable) }
            try await assertCannotSend(XCTUnwrap(next.first), using: client)
        }
        let posts = await fixture.postCount
        XCTAssertEqual(posts, 0)
    }

    private func assertCannotSend(_ model: AIModel, using client: AIClient) async throws {
        let input = [AIMessage(role: .user, text: "Check")]
        do {
            _ = try await client.send(messages: input, model: model, credential: "fixture")
            XCTFail("A superseded model was sent")
        } catch { XCTAssertEqual(error as? AIError, .unsupportedModel) }
        do {
            _ = try await client.sendWithTools(messages: input, tools: [.init(name: "read", description: "", schemaJSON: "{}")],
                                               model: model, credential: "fixture") { _, _ in ("{}", false) }
            XCTFail("A tool call used a superseded model")
        } catch { XCTAssertEqual(error as? AIError, .unsupportedModel) }
    }

    func testPublicGuideNeverReceivesAPIHeadersOrRequestData() async throws {
        let transport = SecureAIHTTPTransport(protocolClasses: [GuideRequestProtocol.self])
        let ids = try await transport.currentModelIDs(for: .openAI)
        XCTAssertEqual(ids, ["fixture-current"])
        var credentialled = URLRequest(url: AIProvider.openAI.modelGuideURL)
        credentialled.setValue("Bearer private-test-value", forHTTPHeaderField: "Authorization")
        do {
            _ = try await transport.execute(credentialled, maximumBytes: 1024)
            XCTFail("The authenticated transport accepted the documentation origin")
        } catch { XCTAssertEqual(error as? AIError, .redirectRejected) }
    }

    func testLateRecommendationCannotReplaceAnotherKeysDirectory() async throws {
        let fixtures = GuideFixture(directory: #"{"data":[{"id":"older-account"},{"id":"new-account"}]}"#)
        let client = AIClient(transport: fixtures)
        await fixtures.holdNextGuide()
        let first = Task { try await client.modelCatalog(provider: .openAI, credential: "first-key") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await !fixtures.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = await fixtures.isWaiting
        guard waiting else { first.cancel(); return XCTFail("First recommendation request never started") }
        await fixtures.recommend(["new-account"])
        let second = try await client.modelCatalog(provider: .openAI, credential: "replacement-key")
        await fixtures.resumeGuide(with: ["older-account"])
        XCTAssertEqual(second.automaticModel?.id, "new-account")
        do {
            _ = try await first.value
            XCTFail("An older request supplied the automatic model")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}

private actor GuideFixture: AIHTTPTransport, AIModelGuideProviding {
    let directory: String
    private(set) var postCount = 0
    var current: [String]?
    private var hold = false
    private var pending: CheckedContinuation<[String], Never>?
    var isWaiting: Bool { pending != nil }
    init(directory: String) { self.directory = directory }
    func recommend(_ ids: [String]?) { current = ids }
    func holdNextGuide() { hold = true }
    func resumeGuide(with ids: [String]) {
        pending?.resume(returning: ids)
        pending = nil
    }
    func currentModelIDs(for provider: AIProvider) async throws -> [String] {
        if hold {
            hold = false
            return await withCheckedContinuation { pending = $0 }
        }
        guard let current else { throw AIError.timeout }
        return current
    }
    func execute(_ request: URLRequest, maximumBytes: Int) throws -> AIHTTPResponse {
        if request.httpMethod == "POST" { postCount += 1 }
        return AIHTTPResponse(statusCode: 200, data: Data(directory.utf8), url: try XCTUnwrap(request.url))
    }
}

private final class GuideRequestProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = AIProvider.openAI.modelGuideURL
        guard request.url == url, request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              ["Authorization", "x-api-key", "x-goog-api-key", "Cookie"].allSatisfy({ request.value(forHTTPHeaderField: $0) == nil }) else {
            client?.urlProtocol(self, didFailWithError: AIError.redirectRejected)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"text/markdown"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("---\nlatestModelInfo:\n  model: fixture-current\n---".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
