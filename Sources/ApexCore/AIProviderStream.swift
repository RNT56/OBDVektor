import Foundation

/// One instance per HTTP response. Only complete, validated provider messages reach the tool loop.
actor AIProviderStream {
    private typealias Object = [String: Any]
    private let endpoint: AIEndpoint
    private let update: AIResponseHandler
    private var completed: Object?
    private var text = ""
    private var finishReason: String?
    private var responseContentIndex = 0
    private var lastTextBlock: Int?
    private var lastPhase: AIResponseUpdate?
    private var calls: [Int: ChatCall] = [:]
    private var blocks: [Int: ClaudeBlock] = [:]
    private var geminiParts: [Object] = []
    private var geminiText = ""

    private struct ChatCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    private struct ClaudeBlock {
        var content: Object
        var fragments = ""
        var closed = false
    }

    init(endpoint: AIEndpoint, update: @escaping AIResponseHandler) {
        self.endpoint = endpoint
        self.update = update
    }

    func receive(_ data: String) async throws -> Bool {
        try Task.checkCancellation()
        if data == "[DONE]" {
            if endpoint == .chatCompletions { try finishChat() }
            guard completed != nil else { throw AIError.outputIncomplete }
            return true
        }
        guard let event = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? Object else { throw AIError.invalidResponse }
        if let error = event["error"] as? Object { throw Self.failure(error) }
        switch endpoint {
        case .responses: try await responses(event)
        case .chatCompletions: try await chat(event)
        case .messages: try await claude(event)
        case .generateContent: try await gemini(event)
        }
        return completed != nil
    }

    func result() throws -> Data {
        guard let completed else { throw AIError.outputIncomplete }
        return try JSONSerialization.data(withJSONObject: completed)
    }

    private func emit(_ delta: String) async {
        guard !delta.isEmpty else { return }
        lastPhase = nil
        await update(.textDelta(delta))
    }

    private func phase(_ value: AIResponseUpdate) async {
        if lastPhase != value {
            lastPhase = value
            await update(value)
        }
    }

    private func responses(_ event: Object) async throws {
        switch event["type"] as? String {
        case "response.output_text.delta":
            guard let delta = event["delta"] as? String else { throw AIError.invalidResponse }
            let index = event["output_index"] as? Int ?? 0
            let part = event["content_index"] as? Int ?? 0
            let separator = lastTextBlock != nil && (lastTextBlock != index || part != responseContentIndex)
            lastTextBlock = index
            responseContentIndex = part
            await emit((separator ? "\n" : "") + delta)
        case "response.output_item.added":
            switch (event["item"] as? Object)?["type"] as? String {
            case "reasoning": await phase(.thinking)
            case "function_call": await phase(.usingTools)
            default: break
            }
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta": await phase(.thinking)
        case "response.function_call_arguments.delta": await phase(.usingTools)
        case "response.refusal.delta", "response.refusal.done": throw AIError.contentBlocked
        case "response.completed":
            guard let response = event["response"] as? Object, response["status"] as? String == "completed",
                  let output = response["output"] as? [Object] else { throw AIError.invalidResponse }
            if output.contains(where: { item in
                (item["content"] as? [Object])?.contains { $0["type"] as? String == "refusal" } == true
            }) { throw AIError.contentBlocked }
            for item in output where item["type"] as? String == "function_call" {
                guard let id = item["call_id"] as? String, !id.isEmpty,
                      let name = item["name"] as? String, !name.isEmpty,
                      let arguments = item["arguments"] as? String, Self.arguments(arguments) != nil
                else { throw AIError.invalidResponse }
            }
            completed = response
        case "response.incomplete":
            let detail = (event["response"] as? Object)?["incomplete_details"] as? Object
            throw detail?["reason"] as? String == "content_filter" ? AIError.contentBlocked : AIError.outputIncomplete
        case "response.failed":
            throw Self.failure((event["response"] as? Object)?["error"] as? Object ?? [:])
        case "error": throw Self.failure(event)
        default: break
        }
    }

    private func chat(_ event: Object) async throws {
        guard let choices = event["choices"] as? [Object] else { throw AIError.invalidResponse }
        guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return }
        if choice["finish_reason"] as? String == "content_filter" { throw AIError.contentBlocked }
        let delta = choice["delta"] as? Object ?? [:]
        if let refusal = delta["refusal"] as? String, !refusal.isEmpty { throw AIError.contentBlocked }
        if let chunk = delta["content"] as? String {
            text += chunk
            await emit(chunk)
        }
        for item in delta["tool_calls"] as? [Object] ?? [] {
            guard let index = item["index"] as? Int, index >= 0 else { throw AIError.invalidResponse }
            let fn = item["function"] as? Object
            if let id = item["id"] as? String { calls[index, default: ChatCall()].id += id }
            if let name = fn?["name"] as? String { calls[index, default: ChatCall()].name += name }
            if let fragment = fn?["arguments"] as? String { calls[index, default: ChatCall()].arguments += fragment }
            await phase(.usingTools)
        }
        if let reason = choice["finish_reason"] as? String {
            if reason == "length" { throw AIError.outputIncomplete }
            finishReason = reason
        }
    }

    private func finishChat() throws {
        guard let finishReason else { throw AIError.outputIncomplete }
        guard finishReason == "stop" || finishReason == "tool_calls" else { throw AIError.invalidResponse }
        var message: Object = ["role": "assistant", "content": text]
        if !calls.isEmpty {
            message["tool_calls"] = try calls.sorted { $0.key < $1.key }.map { _, call -> Object in
                guard !call.id.isEmpty, !call.name.isEmpty, Self.arguments(call.arguments) != nil else { throw AIError.invalidResponse }
                return ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
            }
        }
        completed = ["choices": [["message": message, "finish_reason": finishReason]]]
    }

    private func claude(_ event: Object) async throws {
        let index = event["index"] as? Int ?? -1
        switch event["type"] as? String {
        case "content_block_start":
            guard index >= 0, blocks[index] == nil, let block = event["content_block"] as? Object else { throw AIError.invalidResponse }
            blocks[index] = ClaudeBlock(content: block)
            switch block["type"] as? String {
            case "thinking", "redacted_thinking": await phase(.thinking)
            case "tool_use": await phase(.usingTools)
            case "text":
                let prefix = lastTextBlock == nil ? "" : "\n"
                lastTextBlock = index
                await emit(prefix + (block["text"] as? String ?? ""))
            default: break
            }
        case "content_block_delta":
            guard blocks[index]?.closed == false, let delta = event["delta"] as? Object else { throw AIError.invalidResponse }
            switch delta["type"] as? String {
            case "text_delta":
                guard blocks[index]?.content["type"] as? String == "text", let chunk = delta["text"] as? String else { throw AIError.invalidResponse }
                blocks[index]?.fragments += chunk
                await emit(chunk)
            case "input_json_delta":
                guard blocks[index]?.content["type"] as? String == "tool_use", let chunk = delta["partial_json"] as? String else { throw AIError.invalidResponse }
                blocks[index]?.fragments += chunk
            case "thinking_delta":
                guard blocks[index]?.content["type"] as? String == "thinking",
                      let fragment = delta["thinking"] as? String else { throw AIError.invalidResponse }
                blocks[index]?.fragments += fragment
                await phase(.thinking)
            case "signature_delta":
                guard var block = blocks[index], block.content["type"] as? String == "thinking",
                      let signature = delta["signature"] as? String else { throw AIError.invalidResponse }
                block.content["signature"] = (block.content["signature"] as? String ?? "") + signature
                blocks[index] = block
            default: break
            }
        case "content_block_stop":
            guard var block = blocks[index], !block.closed else { throw AIError.invalidResponse }
            switch block.content["type"] as? String {
            case "text", "thinking":
                let key = block.content["type"] as? String == "text" ? "text" : "thinking"
                block.content[key] = (block.content[key] as? String ?? "") + block.fragments
            case "tool_use":
                guard let id = block.content["id"] as? String, !id.isEmpty,
                      let name = block.content["name"] as? String, !name.isEmpty else { throw AIError.invalidResponse }
                if !block.fragments.isEmpty {
                    guard let input = Self.arguments(block.fragments) else { throw AIError.invalidResponse }
                    block.content["input"] = input
                }
                guard block.content["input"] is Object else { throw AIError.invalidResponse }
            default: break
            }
            block.fragments = ""
            block.closed = true
            blocks[index] = block
        case "message_delta":
            if let reason = (event["delta"] as? Object)?["stop_reason"] as? String {
                if reason == "max_tokens" || reason == "model_context_window_exceeded" { throw AIError.outputIncomplete }
                if reason == "refusal" { throw AIError.contentBlocked }
                finishReason = reason
            }
        case "message_stop":
            guard let finishReason, blocks.values.allSatisfy(\.closed) else { throw AIError.outputIncomplete }
            completed = ["stop_reason": finishReason, "content": blocks.sorted { $0.key < $1.key }.map { $0.value.content }]
        case "error": throw AIError.invalidResponse
        default: break
        }
    }

    private func gemini(_ event: Object) async throws {
        if (event["promptFeedback"] as? Object)?["blockReason"] != nil { throw AIError.contentBlocked }
        let candidates = event["candidates"] as? [Object] ?? []
        guard let candidate = candidates.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return }
        let finish = candidate["finishReason"] as? String
        if let finish, !["STOP", "FINISH_REASON_UNSPECIFIED", "MAX_TOKENS"].contains(finish) { throw AIError.contentBlocked }
        for part in (candidate["content"] as? Object)?["parts"] as? [Object] ?? [] {
            let chunk = part["text"] as? String
            let thought = part["thought"] as? Bool == true
            if let chunk, !thought { text += chunk; await emit(chunk) }
            if thought { await phase(.thinking) }
            if let call = part["functionCall"] as? Object {
                guard let name = call["name"] as? String, !name.isEmpty,
                      call["args"] == nil || call["args"] is Object else { throw AIError.invalidResponse }
                await phase(.usingTools)
            }
            if let chunk, part.count == 1 { geminiText += chunk }
            else {
                flushGeminiText()
                geminiParts.append(part)
            }
        }
        guard let reason = finish, reason != "FINISH_REASON_UNSPECIFIED" else { return }
        if reason == "MAX_TOKENS" { throw AIError.outputIncomplete }
        flushGeminiText()
        let hasCalls = geminiParts.contains { $0["functionCall"] != nil }
        let parts: [Object] = hasCalls ? geminiParts : [["text": text]]
        completed = ["candidates": [["finishReason": reason, "content": ["role": "model", "parts": parts]]]]
    }

    private func flushGeminiText() {
        if !geminiText.isEmpty {
            geminiParts.append(["text": geminiText])
            geminiText = ""
        }
    }

    private static func arguments(_ string: String) -> Object? {
        try? JSONSerialization.jsonObject(with: Data(string.utf8)) as? Object
    }

    private static func failure(_ error: Object) -> AIError {
        if let status = error["code"] as? Int {
            do { try AIError.checkHTTPStatus(status) } catch let mapped as AIError { return mapped } catch {}
        }
        switch error["type"] as? String ?? error["code"] as? String {
        case "overloaded_error", "api_error", "server_error": return .serviceUnavailable
        case "rate_limit_error", "rate_limit_exceeded": return .rateLimited
        case "authentication_error", "invalid_api_key": return .authentication
        case "permission_error": return .permissionDenied
        default: return .invalidResponse
        }
    }
}
