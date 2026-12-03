import Foundation
import XCTest
@testable import ApexCore

private actor StreamTransportFixture: AIStreamingHTTPTransport, AIModelGuideProviding {
    func currentModelIDs(for provider: AIProvider) -> [String] { [provider == .gemini ? "models/fixture-chat" : "fixture-chat"] }
    let directory: String
    var rounds: [[String]]
    private(set) var requests: [URLRequest] = []

    init(directory: String, rounds: [[String]]) {
        self.directory = directory
        self.rounds = rounds
    }

    func execute(_ request: URLRequest, maximumBytes: Int) throws -> AIHTTPResponse {
        guard request.httpMethod == "GET", let url = request.url else { throw AIError.invalidResponse }
        return AIHTTPResponse(statusCode: 200, data: Data(directory.utf8), url: url)
    }

    func consumeEvents(_ request: URLRequest, maximumBytes: Int,
                       receive: @Sendable (String) async throws -> Bool) async throws {
        requests.append(request)
        guard !rounds.isEmpty else { throw AIError.invalidResponse }
        for event in rounds.removeFirst() {
            if try await receive(event) { return }
        }
        throw AIError.outputIncomplete
    }
}

private actor StreamUpdates {
    var values: [AIResponseUpdate] = []
    var calls: [String] = []
    func add(_ value: AIResponseUpdate) { values.append(value) }
    func call(_ name: String, _ arguments: String) { calls.append(name + arguments) }
}

private struct StreamExample {
    let provider: AIProvider
    let directory: String
    let path: String
    let answer: [String]
    let tool: [String]
    let continuationFields: [String]

    static let all: [Self] = [
        .init(provider: .openAI, directory: #"{"data":[{"id":"fixture-chat"}]}"#, path: "/v1/responses", answer: [
            #"{"type":"response.output_item.added","item":{"type":"reasoning"}}"#,
            #"{"type":"response.reasoning_summary_text.delta","delta":"private reasoning"}"#,
            #"{"type":"response.output_text.delta","delta":"First"}"#,
            #"{"type":"response.output_text.delta","delta":" answer."}"#,
            #"{"type":"response.output_text.done","text":"First answer."}"#,
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"First answer."}]}]}}"#
        ], tool: [
            #"{"type":"response.output_text.delta","delta":"Checking."}"#,
            #"{"type":"response.output_item.added","item":{"type":"function_call"}}"#,
            #"{"type":"response.function_call_arguments.delta","delta":"{\"k\":"}"#,
            #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"reasoning","encrypted_content":"opaque-signature"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Checking."}]},{"type":"function_call","call_id":"call-1","name":"read","arguments":"{\"k\":1}"}]}}"#
        ], continuationFields: ["opaque-signature", "function_call_output", "call-1"]),
        .init(provider: .openAI, directory: #"{"data":[{"id":"fixture-chat","supported_endpoints":["chat.completions"]}]}"#, path: "/v1/chat/completions", answer: [
            #"{"choices":[{"index":1,"delta":{"content":"other choice"}},{"index":0,"delta":{"content":"First"}}]}"#,
            #"{"choices":[{"index":0,"delta":{"content":" answer."},"finish_reason":"stop"}]}"#,
            #"{"choices":[],"usage":{}}"#, "[DONE]"
        ], tool: [
            #"{"choices":[{"delta":{"content":"Checking."}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-1","function":{"name":"read","arguments":"{\"k\":"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"1}"}}]},"finish_reason":"tool_calls"}]}"#,
            "[DONE]"
        ], continuationFields: ["tool_call_id", "call-1"]),
        .init(provider: .anthropic, directory: #"{"data":[{"id":"fixture-chat"}],"has_more":false}"#, path: "/v1/messages", answer: [
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"private reasoning"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"First"}}"#,
            #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":" answer."}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#, #"{"type":"message_stop"}"#
        ], tool: [
            #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"opaque-"}}"#,
            #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"signature"}}"#,
            #"{"type":"content_block_stop","index":0}"#,
            #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":"Checking."}}"#,
            #"{"type":"content_block_stop","index":1}"#,
            #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"call-1","name":"read","input":{}}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"k\":"}}"#,
            #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"1}"}}"#,
            #"{"type":"content_block_stop","index":2}"#,
            #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#, #"{"type":"message_stop"}"#
        ], continuationFields: ["opaque-signature", "tool_use_id", "call-1"]),
        .init(provider: .gemini, directory: #"{"models":[{"name":"models/fixture-chat","supportedGenerationMethods":["generateContent"]}]}"#,
              path: "/v1beta/models/fixture-chat:streamGenerateContent", answer: [
            #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"private reasoning"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"text":"First"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"text":" answer.","thoughtSignature":"opaque-signature"}]},"finishReason":"STOP"}]}"#
        ], tool: [
            #"{"candidates":[{"content":{"parts":[{"text":"Check"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"text":"ing.","thoughtSignature":"preamble-signature"}]}}]}"#,
            #"{"candidates":[{"content":{"parts":[{"functionCall":{"id":"call-1","name":"read","args":{"k":1}},"thoughtSignature":"opaque-signature"}]},"finishReason":"STOP"}]}"#
        ], continuationFields: ["opaque-signature", "functionResponse", "call-1"])
    ]
}

@MainActor
final class AIStreamingTests: XCTestCase {
    func testEveryDiscoveredEndpointStreamsOnlyVisibleDeltasAndFinalizesOnce() async throws {
        for example in StreamExample.all {
            let fixture = StreamTransportFixture(directory: example.directory, rounds: [example.answer])
            let client = AIClient(transport: fixture)
            let updates = StreamUpdates()
            let models = try await client.listModels(provider: example.provider, credential: "test-key")
            let answer = try await client.send(messages: [.init(role: .user, text: "Question")],
                model: XCTUnwrap(models.first), credential: "test-key", onUpdate: { await updates.add($0) })
            XCTAssertEqual(answer, "First answer.")
            let values = await updates.values
            let expected: [AIResponseUpdate] = [.textDelta("First"), .textDelta(" answer.")]
            XCTAssertEqual(values, [.waiting] + (example.path.contains("completions") ? expected : [.thinking] + expected), example.path)
            let requests = await fixture.requests
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.url?.path, example.path)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            if example.provider == .gemini {
                XCTAssertEqual(request.url?.query, "alt=sse")
                XCTAssertNil(body["stream"])
            } else {
                XCTAssertEqual(body["stream"] as? Bool, true)
            }
        }
    }

    func testToolRoundAcrossEveryProviderRetainsPreambleArgumentsAndSignatures() async throws {
        for example in StreamExample.all {
            let fixture = StreamTransportFixture(directory: example.directory, rounds: [example.tool, example.answer])
            let client = AIClient(transport: fixture)
            let updates = StreamUpdates()
            let models = try await client.listModels(provider: example.provider, credential: "test-key")
            let result = try await client.sendWithTools(messages: [.init(role: .user, text: "Question")],
                tools: [.init(name: "read", description: "Test", schemaJSON: #"{"type":"object"}"#)],
                model: XCTUnwrap(models.first), credential: "test-key", onUpdate: { await updates.add($0) },
                onToolCall: { name, args in await updates.call(name, args); return ("{}", false) })
            XCTAssertEqual(result.text, "Checking.\n\nFirst answer.")
            XCTAssertEqual(result.toolCalls.map(\.id), ["call-1"])
            let calls = await updates.calls
            XCTAssertEqual(calls, [#"read{"k":1}"#])
            let values = await updates.values
            XCTAssertTrue(values.contains(.usingTools))
            XCTAssertEqual(values.compactMap { update -> String? in
                if case .toolCompleted(let call) = update { return call.id }
                return nil
            }, ["call-1"])
            XCTAssertEqual(values.filter { $0 == .toolRound("Checking.") }.count, 1)
            let requests = await fixture.requests
            XCTAssertEqual(requests.count, 2)
            let continuation = String(decoding: try XCTUnwrap(requests.last?.httpBody), as: UTF8.self)
            for field in example.continuationFields { XCTAssertTrue(continuation.contains(field), example.path + " " + field) }
        }
    }

    func testInterleavedCallsAssembleByIndexAndRequireACompletedStream() async throws {
        let example = StreamExample.all[1]
        let events = [
            #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"read","arguments":"{\"k\":"}},{"index":0,"id":"a","function":{"name":"read","arguments":"{\"k\":"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"1}"}},{"index":1,"function":{"arguments":"2}"}}]},"finish_reason":"tool_calls"}]}"#
        ]
        for hasTerminator in [true, false] {
            let fixture = StreamTransportFixture(directory: example.directory, rounds: [events + (hasTerminator ? ["[DONE]"] : []), example.answer])
            let client = AIClient(transport: fixture)
            let updates = StreamUpdates()
            let models = try await client.listModels(provider: .openAI, credential: "test-key")
            do {
                let result = try await client.sendWithTools(messages: [.init(role: .user, text: "Question")],
                    tools: [.init(name: "read", description: "Test", schemaJSON: "{}")], model: XCTUnwrap(models.first),
                    credential: "test-key", onUpdate: { await updates.add($0) }, onToolCall: { name, args in
                        await updates.call(name, args); return ("{}", false)
                    })
                XCTAssertTrue(hasTerminator)
                XCTAssertEqual(result.toolCalls.map(\.id), ["a", "b"])
            } catch let error as AIError {
                XCTAssertFalse(hasTerminator)
                XCTAssertEqual(error, .outputIncomplete)
            }
            let calls = await updates.calls
            XCTAssertEqual(calls, hasTerminator ? [#"read{"k":1}"#, #"read{"k":2}"#] : [])
        }
    }

    func testRefusalsTruncationAndProviderErrorsStayDistinct() async throws {
        let cases: [(AIEndpoint, String, AIError)] = [
            (.responses, #"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#, .outputIncomplete),
            (.responses, #"{"type":"response.refusal.delta","delta":"refusal"}"#, .contentBlocked),
            (.responses, #"{"type":"response.failed","response":{"error":{"code":"server_error"}}}"#, .serviceUnavailable),
            (.chatCompletions, #"{"choices":[{"delta":{"content":"blocked text"},"finish_reason":"content_filter"}]}"#, .contentBlocked),
            (.messages, #"{"type":"error","error":{"type":"overloaded_error","message":"private detail"}}"#, .serviceUnavailable),
            (.messages, #"{"type":"message_stop"}"#, .outputIncomplete),
            (.generateContent, #"{"candidates":[{"content":{"parts":[{"text":"blocked text"}]},"finishReason":"SAFETY"}]}"#, .contentBlocked),
            (.generateContent, #"{"error":{"code":429}}"#, .rateLimited)
        ]
        for (endpoint, event, expected) in cases {
            let updates = StreamUpdates()
            let stream = AIProviderStream(endpoint: endpoint) { await updates.add($0) }
            do { _ = try await stream.receive(event); XCTFail("Expected failure") }
            catch let error as AIError { XCTAssertEqual(error, expected) }
            let values = await updates.values
            XCTAssertEqual(values, [])
        }
    }

    func testSSEFramingHandlesSplitUnicodeBOMCommentsAndMixedLineEndings() throws {
        let wire = "\u{FEFF}: keep-alive\r\nevent: update\rdata: Grüße 🚗\r\ndata: second line\n\nid: 4\r\rdata: final\r\rdata: unfinished"
        var framer = AIEventStreamFramer()
        let received = try wire.utf8.compactMap { try framer.append($0) }
        XCTAssertEqual(received, ["Grüße 🚗\nsecond line", "final"])
    }
}
