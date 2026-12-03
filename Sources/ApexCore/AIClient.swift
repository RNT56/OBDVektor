import CryptoKit
import Foundation

/// Exposes current chat models that the provider also lists for this credential.
public actor AIClient {
    private let transport: any AIHTTPTransport
    private var directories: [AIProvider: ModelDirectory] = [:]
    private var generations: [AIProvider: UUID] = [:]
    private let maximumResponseBytes = 4 * 1_024 * 1_024
    // Each SSE delta repeats provider metadata around a much smaller piece of model output.
    private let maximumStreamBytes = 16 * 1_024 * 1_024
    private let maximumPages = 50
    private let maximumModels = 10_000

    private struct ModelDirectory {
        let credentialDigest: Data
        let catalog: AIModelCatalog
    }

    public init() { transport = SecureAIHTTPTransport() }
    public init(transport: any AIHTTPTransport) { self.transport = transport }

    public func invalidate(provider: AIProvider) {
        directories[provider] = nil
        generations[provider] = UUID()
    }

    public func listModels(provider: AIProvider, credential: String) async throws -> [AIModel] {
        try await modelCatalog(provider: provider, credential: credential).models
    }

    public func modelCatalog(provider: AIProvider, credential: String) async throws -> AIModelCatalog {
        let key = try validatedAICredential(credential)
        try Task.checkCancellation()
        let token = UUID()
        generations[provider] = token
        directories[provider] = nil
        var cursor: String?
        var seenCursors = Set<String>()
        var available: [String: AIModel] = [:]
        var rawCount = 0
        for _ in 0..<maximumPages {
            try Task.checkCancellation()
            guard generations[provider] == token else { throw CancellationError() }
            var query: [URLQueryItem] = []
            switch provider {
            case .openAI:
                if let cursor { query.append(URLQueryItem(name: "after", value: cursor)) }
            case .anthropic:
                query.append(URLQueryItem(name: "limit", value: "1000"))
                if let cursor { query.append(URLQueryItem(name: "after_id", value: cursor)) }
            case .gemini:
                query.append(URLQueryItem(name: "pageSize", value: "1000"))
                if let cursor { query.append(URLQueryItem(name: "pageToken", value: cursor)) }
            }
            let path = provider == .gemini ? "/v1beta/models" : "/v1/models"
            let response = try await request(provider: provider, key: key, path: path, query: query)
            guard generations[provider] == token else { throw CancellationError() }
            let field = provider == .gemini ? "models" : "data"
            let entries: [[String: Any]]
            if let returned = response[field] as? [[String: Any]] { entries = returned }
            else if provider == .gemini, response[field] == nil, response["nextPageToken"] == nil { entries = [] }
            else { throw AIError.invalidResponse }
            rawCount += entries.count
            guard rawCount <= maximumModels else { throw AIError.discoveryLimit }
            for entry in entries {
                if let model = conversationalModel(entry, provider: provider), available[model.id] == nil {
                    available[model.id] = model
                }
            }
            let next: String?
            switch provider {
            case .gemini:
                next = response["nextPageToken"] as? String
            case .anthropic, .openAI:
                if response["has_more"] as? Bool == true {
                    guard let last = (response["last_id"] as? String) ?? (entries.last?["id"] as? String), !last.isEmpty else { throw AIError.invalidResponse }
                    next = last
                } else { next = nil }
            }
            guard let next, !next.isEmpty else {
                let currentIDs: [String]
                if available.isEmpty {
                    currentIDs = []
                } else {
                    guard let guide = transport as? any AIModelGuideProviding else { throw AIError.modelGuideUnavailable }
                    do {
                        currentIDs = try await guide.currentModelIDs(for: provider)
                    } catch {
                        try Task.checkCancellation()
                        guard generations[provider] == token, !(error is CancellationError) else { throw CancellationError() }
                        throw AIError.modelGuideUnavailable
                    }
                }
                try Task.checkCancellation()
                guard generations[provider] == token else { throw CancellationError() }
                guard available.isEmpty || !currentIDs.isEmpty else { throw AIError.modelGuideUnavailable }
                // Provider order determines Auto. Removing each match also deduplicates guide entries.
                let current = currentIDs.compactMap { available.removeValue(forKey: $0) }
                let catalog = AIModelCatalog(models: current, validUntil: ContinuousClock.now.advanced(by: .seconds(86_400)))
                directories[provider] = ModelDirectory(credentialDigest: digest(key), catalog: catalog)
                return catalog
            }
            guard next.utf8.count <= 4096, !next.contains(key), seenCursors.insert(next).inserted, !entries.isEmpty else { throw AIError.discoveryLimit }
            cursor = next
        }
        throw AIError.discoveryLimit
    }

    public func send(messages: [AIMessage], model: AIModel, credential: String, onUpdate: AIResponseHandler? = nil) async throws -> String {
        let key = try validatedAICredential(credential)
        try validate(messages)
        let instructions = messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        let conversation = messages.filter { $0.role != .system }
        let defaultOutputLimit = model.endpoint == .chatCompletions ? 4096 : 8192
        let outputLimit = min(defaultOutputLimit, max(1, model.outputTokenLimit ?? defaultOutputLimit))
        var body: [String: Any]
        let path: String
        switch model.endpoint {
        case .responses:
            path = "/v1/responses"
            body = ["model": model.id, "store": false, "max_output_tokens": outputLimit,
                    "input": conversation.map { ["role": $0.role.rawValue, "content": $0.text] }]
            if !instructions.isEmpty { body["instructions"] = instructions }
        case .chatCompletions:
            path = "/v1/chat/completions"
            body = ["model": model.id, "max_tokens": outputLimit,
                    "messages": messages.map { ["role": $0.role.rawValue, "content": $0.text] }]
        case .messages:
            path = "/v1/messages"
            body = ["model": model.id, "max_tokens": outputLimit,
                    "messages": mergedConversation(conversation).map { ["role": $0.role.rawValue, "content": $0.text] }]
            if !instructions.isEmpty { body["system"] = instructions }
        case .generateContent:
            guard model.id.hasPrefix("models/"), validIdentifier(String(model.id.dropFirst(7))) else { throw AIError.unsupportedModel }
            path = "/v1beta/\(model.id):generateContent"
            body = ["contents": mergedConversation(conversation).map {
                ["role": $0.role == .assistant ? "model" : "user", "parts": [["text": $0.text]]] as [String: Any]
            }, "generationConfig": ["maxOutputTokens": outputLimit]]
            if !instructions.isEmpty { body["systemInstruction"] = ["parts": [["text": instructions]]] }
        }
        let response = try await request(provider: model.provider, key: key, path: path, body: body, model: model, onUpdate: onUpdate)
        try Task.checkCancellation()
        return try responseText(response, endpoint: model.endpoint)
    }

    /// Runs a bounded multi-turn tool-calling conversation across OpenAI (Responses & Chat Completions),
    /// Anthropic Messages, and Google Gemini. Tool execution is delegated via `onToolCall`.
    public func sendWithTools(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        model: AIModel,
        credential: String,
        maxRounds: Int = 8,
        onUpdate: AIResponseHandler? = nil,
        onToolCall: @Sendable (_ name: String, _ argumentsJSON: String) async -> (output: String, isError: Bool)
    ) async throws -> AIToolConversationResult {
        guard !tools.isEmpty else {
            let text = try await send(messages: messages, model: model, credential: credential, onUpdate: onUpdate)
            return AIToolConversationResult(text: text, toolCalls: [])
        }
        let key = try validatedAICredential(credential)
        try validate(messages)

        let instructions = messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        let conversation = messages.filter { $0.role != .system }
        let defaultOutputLimit = model.endpoint == .chatCompletions ? 4096 : 8192
        let outputLimit = min(defaultOutputLimit, max(1, model.outputTokenLimit ?? defaultOutputLimit))
        let rounds = min(max(maxRounds, 1), 12)
        var records: [AIToolCallRecord] = []
        var preambles: [String] = []
        let maxToolOutputBytes = 49_152

        func boundedOutput(_ raw: String) -> String {
            if raw.utf8.count <= maxToolOutputBytes { return raw }
            return String(raw.prefix(maxToolOutputBytes / 2)) + "\n[Truncated for context budget]"
        }

        func completedTool(id: String, name: String, arguments: String, output: String, isError: Bool) async -> AIToolCallRecord {
            let record = AIToolCallRecord(id: id, name: name, argumentsJSON: arguments, outputJSON: output, isError: isError)
            await onUpdate?(.toolCompleted(record))
            return record
        }

        switch model.endpoint {
        case .responses:
            var input: [[String: Any]] = conversation.map { ["role": $0.role.rawValue, "content": $0.text] }
            let toolDefs: [[String: Any]] = tools.map { tool in
                ["type": "function", "name": tool.name, "description": tool.description,
                 "parameters": Self.schemaDictionary(tool.schemaJSON)]
            }
            for round in 0..<rounds {
                try Task.checkCancellation()
                var body: [String: Any] = ["model": model.id, "store": false, "max_output_tokens": outputLimit, "input": input]
                if round + 1 < rounds { body["tools"] = toolDefs }
                if !instructions.isEmpty { body["instructions"] = instructions }
                let response = try await request(provider: model.provider, key: key, path: "/v1/responses", body: body, model: model, onUpdate: onUpdate)
                try Task.checkCancellation()
                let status = response["status"] as? String
                if status == "incomplete" { throw AIError.outputIncomplete }
                guard status == nil || status == "completed" else { throw AIError.invalidResponse }
                let output = response["output"] as? [[String: Any]] ?? []
                let calls = output.filter { $0["type"] as? String == "function_call" }
                if calls.isEmpty || round + 1 == rounds {
                    let text = try responseText(response, endpoint: .responses)
                    return AIToolConversationResult(text: (preambles + [text]).joined(separator: "\n\n"), toolCalls: records)
                }
                if let preamble = await toolPreamble(response, endpoint: .responses, update: onUpdate) { preambles.append(preamble) }
                input.append(contentsOf: output)
                for call in calls {
                    try Task.checkCancellation()
                    let callID = (call["call_id"] as? String) ?? (call["id"] as? String) ?? UUID().uuidString
                    let name = call["name"] as? String ?? ""
                    let args = call["arguments"] as? String ?? "{}"
                    let outcome = await onToolCall(name, args)
                    let safeOut = boundedOutput(outcome.output)
                    let record = await completedTool(id: callID, name: name, arguments: args, output: safeOut, isError: outcome.isError)
                    records.append(record)
                    input.append(["type": "function_call_output", "call_id": callID, "output": safeOut])
                }
            }
            throw AIError.emptyResponse

        case .chatCompletions:
            var wireMessages: [[String: Any]] = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
            let toolDefs: [[String: Any]] = tools.map { tool in
                ["type": "function", "function": ["name": tool.name, "description": tool.description,
                                                  "parameters": Self.schemaDictionary(tool.schemaJSON)]]
            }
            for round in 0..<rounds {
                try Task.checkCancellation()
                var body: [String: Any] = ["model": model.id, "max_tokens": outputLimit, "messages": wireMessages]
                if round + 1 < rounds { body["tools"] = toolDefs }
                let response = try await request(provider: model.provider, key: key, path: "/v1/chat/completions", body: body, model: model, onUpdate: onUpdate)
                try Task.checkCancellation()
                guard let choice = (response["choices"] as? [[String: Any]])?.first else { throw AIError.emptyResponse }
                if choice["finish_reason"] as? String == "length" { throw AIError.outputIncomplete }
                if choice["finish_reason"] as? String == "content_filter" { throw AIError.contentBlocked }
                let message = choice["message"] as? [String: Any] ?? [:]
                let calls = message["tool_calls"] as? [[String: Any]] ?? []
                if calls.isEmpty || round + 1 == rounds {
                    let text = try responseText(response, endpoint: .chatCompletions)
                    return AIToolConversationResult(text: (preambles + [text]).joined(separator: "\n\n"), toolCalls: records)
                }
                if let preamble = await toolPreamble(response, endpoint: .chatCompletions, update: onUpdate) { preambles.append(preamble) }
                var assistantEntry: [String: Any] = ["role": "assistant", "tool_calls": calls]
                if let content = message["content"] as? String { assistantEntry["content"] = content } else { assistantEntry["content"] = NSNull() }
                wireMessages.append(assistantEntry)
                for call in calls {
                    try Task.checkCancellation()
                    let callID = call["id"] as? String ?? UUID().uuidString
                    let fn = call["function"] as? [String: Any] ?? [:]
                    let name = fn["name"] as? String ?? ""
                    let args = fn["arguments"] as? String ?? "{}"
                    let outcome = await onToolCall(name, args)
                    let safeOut = boundedOutput(outcome.output)
                    let record = await completedTool(id: callID, name: name, arguments: args, output: safeOut, isError: outcome.isError)
                    records.append(record)
                    wireMessages.append(["role": "tool", "tool_call_id": callID, "content": safeOut])
                }
            }
            throw AIError.emptyResponse

        case .messages:
            var wireMessages: [[String: Any]] = mergedConversation(conversation).map { ["role": $0.role.rawValue, "content": $0.text] }
            let toolDefs: [[String: Any]] = tools.map { tool in
                ["name": tool.name, "description": tool.description, "input_schema": Self.schemaDictionary(tool.schemaJSON)]
            }
            for round in 0..<rounds {
                try Task.checkCancellation()
                var body: [String: Any] = ["model": model.id, "max_tokens": outputLimit, "messages": wireMessages]
                if !instructions.isEmpty { body["system"] = instructions }
                if round + 1 < rounds { body["tools"] = toolDefs }
                let response = try await request(provider: model.provider, key: key, path: "/v1/messages", body: body, model: model, onUpdate: onUpdate)
                try Task.checkCancellation()
                if response["stop_reason"] as? String == "max_tokens" { throw AIError.outputIncomplete }
                if response["stop_reason"] as? String == "refusal" { throw AIError.contentBlocked }
                let blocks = response["content"] as? [[String: Any]] ?? []
                let toolUses = blocks.filter { $0["type"] as? String == "tool_use" }
                if toolUses.isEmpty || round + 1 == rounds {
                    let text = try responseText(response, endpoint: .messages)
                    return AIToolConversationResult(text: (preambles + [text]).joined(separator: "\n\n"), toolCalls: records)
                }
                if let preamble = await toolPreamble(response, endpoint: .messages, update: onUpdate) { preambles.append(preamble) }
                wireMessages.append(["role": "assistant", "content": blocks])
                var resultsBlock: [[String: Any]] = []
                for use in toolUses {
                    try Task.checkCancellation()
                    let callID = use["id"] as? String ?? UUID().uuidString
                    let name = use["name"] as? String ?? ""
                    let inputDict = use["input"] as? [String: Any] ?? [:]
                    let argsData = (try? JSONSerialization.data(withJSONObject: inputDict, options: [.sortedKeys])) ?? Data("{}".utf8)
                    let args = String(decoding: argsData, as: UTF8.self)
                    let outcome = await onToolCall(name, args)
                    let safeOut = boundedOutput(outcome.output)
                    let record = await completedTool(id: callID, name: name, arguments: args, output: safeOut, isError: outcome.isError)
                    records.append(record)
                    resultsBlock.append(["type": "tool_result", "tool_use_id": callID, "content": safeOut, "is_error": outcome.isError])
                }
                wireMessages.append(["role": "user", "content": resultsBlock])
            }
            throw AIError.emptyResponse

        case .generateContent:
            guard model.id.hasPrefix("models/"), validIdentifier(String(model.id.dropFirst(7))) else { throw AIError.unsupportedModel }
            let path = "/v1beta/\(model.id):generateContent"
            var contents: [[String: Any]] = mergedConversation(conversation).map {
                ["role": $0.role == .assistant ? "model" : "user", "parts": [["text": $0.text]]]
            }
            let declarations: [[String: Any]] = tools.map { tool in
                ["name": tool.name, "description": tool.description,
                 "parameters": Self.sanitizedGeminiSchema(Self.schemaDictionary(tool.schemaJSON))]
            }
            for round in 0..<rounds {
                try Task.checkCancellation()
                var body: [String: Any] = ["contents": contents, "generationConfig": ["maxOutputTokens": outputLimit]]
                if !instructions.isEmpty { body["systemInstruction"] = ["parts": [["text": instructions]]] }
                if round + 1 < rounds { body["tools"] = [["functionDeclarations": declarations]] }
                let response = try await request(provider: model.provider, key: key, path: path, body: body, model: model, onUpdate: onUpdate)
                try Task.checkCancellation()
                if let feedback = response["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil { throw AIError.contentBlocked }
                guard let candidate = (response["candidates"] as? [[String: Any]])?.first else { throw AIError.emptyResponse }
                let finish = candidate["finishReason"] as? String
                if finish == "MAX_TOKENS" { throw AIError.outputIncomplete }
                let content = candidate["content"] as? [String: Any]
                let parts = content?["parts"] as? [[String: Any]] ?? []
                let fnCalls = parts.compactMap { $0["functionCall"] as? [String: Any] }
                if fnCalls.isEmpty || round + 1 == rounds {
                    let text = try responseText(response, endpoint: .generateContent)
                    return AIToolConversationResult(text: (preambles + [text]).joined(separator: "\n\n"), toolCalls: records)
                }
                if let preamble = await toolPreamble(response, endpoint: .generateContent, update: onUpdate) { preambles.append(preamble) }
                contents.append(["role": "model", "parts": parts])
                var responseParts: [[String: Any]] = []
                for call in fnCalls {
                    try Task.checkCancellation()
                    let callID = call["id"] as? String ?? UUID().uuidString
                    let name = call["name"] as? String ?? ""
                    let argsObj = call["args"] as? [String: Any] ?? [:]
                    let argsData = (try? JSONSerialization.data(withJSONObject: argsObj, options: [.sortedKeys])) ?? Data("{}".utf8)
                    let args = String(decoding: argsData, as: UTF8.self)
                    let outcome = await onToolCall(name, args)
                    let safeOut = boundedOutput(outcome.output)
                    let record = await completedTool(id: callID, name: name, arguments: args, output: safeOut, isError: outcome.isError)
                    records.append(record)
                    let parsed = (try? JSONSerialization.jsonObject(with: Data(safeOut.utf8))) as? [String: Any]
                    let responsePayload: [String: Any] = parsed ?? ["text": safeOut]
                    var functionResponse: [String: Any] = ["name": name, "response": ["ok": !outcome.isError, "result": responsePayload]]
                    if let id = call["id"] as? String { functionResponse["id"] = id }
                    responseParts.append(["functionResponse": functionResponse])
                }
                contents.append(["role": "user", "parts": responseParts])
            }
            throw AIError.emptyResponse
        }
    }

    private func toolPreamble(_ response: [String: Any], endpoint: AIEndpoint, update: AIResponseHandler?) async -> String? {
        guard let update else { return nil }
        let text = (try? responseText(response, endpoint: endpoint, streamed: transport is any AIStreamingHTTPTransport)) ?? ""
        await update(.toolRound(text))
        return text.isEmpty ? nil : text
    }

    private static func schemaDictionary(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            ?? ["type": "object", "properties": [:] as [String: Any]]
    }

    /// Removes `additionalProperties` recursively because Gemini's OpenAPI subset rejects it.
    private static func sanitizedGeminiSchema(_ value: Any) -> Any {
        if var dict = value as? [String: Any] {
            dict.removeValue(forKey: "additionalProperties")
            for (k, v) in dict { dict[k] = sanitizedGeminiSchema(v) }
            return dict
        }
        if let array = value as? [Any] {
            return array.map(sanitizedGeminiSchema)
        }
        return value
    }

    private func request(provider: AIProvider, key: String, path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil,
                         model: AIModel? = nil, onUpdate: AIResponseHandler? = nil) async throws -> [String: Any] {
        if let model {
            guard let directory = directories[provider], directory.credentialDigest == digest(key),
                  directory.catalog.validUntil > .now, directory.catalog.models.contains(model) else { throw AIError.unsupportedModel }
        }
        let endpoint = model?.endpoint
        let stream = onUpdate == nil ? nil : transport as? any AIStreamingHTTPTransport
        var body = body
        var components = URLComponents()
        components.scheme = "https"
        components.host = provider.host
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        if stream != nil {
            if endpoint == .generateContent {
                components.path = path.replacingOccurrences(of: ":generateContent", with: ":streamGenerateContent")
                components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            } else {
                body?["stream"] = true
                if endpoint == .responses, body?["tools"] != nil {
                    body?["include"] = ["reasoning.encrypted_content"]
                }
            }
        }
        guard let url = components.url else { throw AIError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: body == nil ? 30 : 120)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.setValue(stream == nil ? "application/json" : "text/event-stream", forHTTPHeaderField: "Accept")
        switch provider {
        case .openAI: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let response: AIHTTPResponse
        do {
            try Task.checkCancellation()
            if let stream, let endpoint, let onUpdate {
                await onUpdate(.waiting)
                let decoder = AIProviderStream(endpoint: endpoint, update: onUpdate)
                try await stream.consumeEvents(request, maximumBytes: maximumStreamBytes) { try await decoder.receive($0) }
                response = AIHTTPResponse(statusCode: 200, data: try await decoder.result(), url: url)
            } else {
                response = try await transport.execute(request, maximumBytes: maximumResponseBytes)
            }
            try Task.checkCancellation()
        } catch { throw AIError.transportError(error) }
        guard response.url == url else { throw AIError.redirectRejected }
        guard response.data.count <= maximumResponseBytes else { throw AIError.responseTooLarge }
        try AIError.checkHTTPStatus(response.statusCode)
        do {
            guard let object = try JSONSerialization.jsonObject(with: response.data) as? [String: Any] else { throw AIError.invalidResponse }
            if let error = object["error"], !(error is NSNull) { throw AIError.invalidResponse }
            return object
        } catch { throw AIError.invalidResponse }
    }

    private func conversationalModel(_ entry: [String: Any], provider: AIProvider) -> AIModel? {
        let id = provider == .gemini ? entry["name"] as? String : entry["id"] as? String
        guard let id, id.utf8.count <= 256 else { return nil }
        let output = (entry["output_modalities"] as? [String]) ?? (entry["outputModalities"] as? [String]) ?? []
        let input = (entry["input_modalities"] as? [String]) ?? (entry["inputModalities"] as? [String]) ?? []
        let declaresText = output.contains { $0.lowercased() == "text" }
        guard output.isEmpty || declaresText,
              input.isEmpty || input.contains(where: { $0.lowercased() == "text" }) else { return nil }
        let endpoint: AIEndpoint
        switch provider {
        case .openAI:
            guard validIdentifier(id, allowingColons: true) else { return nil }
            // Fine-tune suffixes are arbitrary account names. Only the base identifies the transport.
            let base = id.hasPrefix("ft:") ? String(id.dropFirst(3).prefix { $0 != ":" }) : id
            guard declaresText || !isSpecialist(base) else { return nil }
            if let endpoints = entry["supported_endpoints"] as? [String] {
                if endpoints.contains("responses") || endpoints.contains("/v1/responses") { endpoint = .responses }
                else if endpoints.contains("chat.completions") || endpoints.contains("/v1/chat/completions") { endpoint = .chatCompletions }
                else { return nil }
            } else {
                // Older API deployments expose Chat Completions only. Unfamiliar IDs use Responses.
                let legacy = base.hasPrefix("gpt-3.5-") || base == "gpt-4" || base.hasPrefix("gpt-4-") || base.hasPrefix("chatgpt-4o-")
                endpoint = legacy ? .chatCompletions : .responses
            }
        case .anthropic:
            guard validIdentifier(id) else { return nil }
            endpoint = .messages
        case .gemini:
            guard id.hasPrefix("models/"), validIdentifier(String(id.dropFirst(7))) else { return nil }
            let methods = (entry["supportedGenerationMethods"] as? [String]) ?? (entry["supportedActions"] as? [String]) ?? []
            guard methods.contains("generateContent"), declaresText || !isSpecialist(String(id.dropFirst(7))) else { return nil }
            endpoint = .generateContent
        }
        let label = (entry["display_name"] as? String) ?? (entry["displayName"] as? String) ?? id
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = (entry["outputTokenLimit"] as? Int) ?? (entry["max_tokens"] as? Int)
        if let limit, limit <= 0 { return nil }
        let lifecycle = (entry["lifecycle"] as? String)?.lowercased()
        let windingDown = ["shutdown_date", "deprecated_at", "retires_at"].contains { field in
            guard let value = entry[field] else { return false }
            return !(value is NSNull)
        }
        guard lifecycle == nil || lifecycle == "active", !windingDown else { return nil }
        return AIModel(id: id, displayName: String((name.isEmpty ? id : name).prefix(160)), provider: provider,
                       outputTokenLimit: limit, createdAt: modelDate(entry), endpoint: endpoint)
    }

    private func modelDate(_ entry: [String: Any]) -> Date? {
        if let seconds = entry["created"] as? Double, seconds > 0 { return Date(timeIntervalSince1970: seconds) }
        guard let stamp = (entry["created_at"] as? String) ?? (entry["createTime"] as? String) else { return nil }
        let date = (try? Date(stamp, strategy: .iso8601))
            ?? (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        return date.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    private static let specialistTasks: Set<Substring> = ["image", "imagen", "dall", "video", "veo", "sora", "audio", "tts", "speech",
        "transcribe", "transcription", "whisper", "realtime", "embed", "embedding", "embeddings", "moderation",
        "rerank", "deepresearch", "search", "robotics", "aqa", "lyria", "babbage", "davinci"]

    /// The basic OpenAI and Gemini listings can omit output modalities. Recognize known
    /// incompatible tasks without requiring a current generation, brand or release name.
    private func isSpecialist(_ identifier: String) -> Bool {
        let id = identifier.lowercased()
        let words = id.split { !$0.isLetter && !$0.isNumber }
        return !Self.specialistTasks.isDisjoint(with: words) || id.contains("deep-research") || id.contains("computer-use")
            || id.hasPrefix("gpt-3.5-turbo-instruct") || id.hasPrefix("text-curie-") || id.hasPrefix("text-ada-")
    }

    private func validIdentifier(_ id: String, allowingColons: Bool = false) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || "-_.".unicodeScalars.contains($0) || allowingColons && $0 == ":"
        }
    }

    private func digest(_ key: String) -> Data { Data(SHA256.hash(data: Data(key.utf8))) }

    private func validate(_ messages: [AIMessage]) throws {
        guard !messages.isEmpty, messages.last?.role == .user,
              messages.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              messages.first(where: { $0.role != .system })?.role == .user else { throw AIError.invalidConversation }
        guard messages.count <= 128, messages.allSatisfy({ $0.text.utf8.count <= 131_072 }),
              messages.reduce(0, { $0 + $1.text.utf8.count }) <= 524_288 else { throw AIError.contextTooLarge }
        var sawConversation = false
        for message in messages {
            if message.role == .system, sawConversation { throw AIError.invalidConversation }
            if message.role != .system { sawConversation = true }
        }
    }

    private func mergedConversation(_ messages: [AIMessage]) -> [AIMessage] {
        var result: [AIMessage] = []
        for message in messages {
            if result.last?.role == message.role, let previous = result.popLast() {
                result.append(AIMessage(role: message.role, text: previous.text + "\n\n" + message.text))
            } else { result.append(message) }
        }
        return result
    }

    private func responseText(_ response: [String: Any], endpoint: AIEndpoint, streamed: Bool = false) throws -> String {
        let text: String
        switch endpoint {
        case .responses:
            let status = response["status"] as? String
            if status == "incomplete" { throw AIError.outputIncomplete }
            guard status == nil || status == "completed" else { throw AIError.invalidResponse }
            let output = response["output"] as? [[String: Any]] ?? []
            let blocks = output.filter { $0["type"] as? String == "message" && $0["role"] as? String == "assistant" }
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            if blocks.contains(where: { $0["type"] as? String == "refusal" }) { throw AIError.contentBlocked }
            text = blocks.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        case .chatCompletions:
            guard let choice = (response["choices"] as? [[String: Any]])?.first else { throw AIError.emptyResponse }
            if choice["finish_reason"] as? String == "length" { throw AIError.outputIncomplete }
            if choice["finish_reason"] as? String == "content_filter" { throw AIError.contentBlocked }
            let message = choice["message"] as? [String: Any]
            if let refusal = message?["refusal"] as? String, !refusal.isEmpty { throw AIError.contentBlocked }
            text = message?["content"] as? String ?? ""
        case .messages:
            if response["stop_reason"] as? String == "max_tokens" { throw AIError.outputIncomplete }
            if response["stop_reason"] as? String == "refusal" { throw AIError.contentBlocked }
            text = (response["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined(separator: "\n")
        case .generateContent:
            if let feedback = response["promptFeedback"] as? [String: Any], feedback["blockReason"] != nil { throw AIError.contentBlocked }
            guard let candidate = (response["candidates"] as? [[String: Any]])?.first else { throw AIError.emptyResponse }
            let finish = candidate["finishReason"] as? String
            if finish == "MAX_TOKENS" { throw AIError.outputIncomplete }
            if let finish, finish != "STOP", finish != "FINISH_REASON_UNSPECIFIED" { throw AIError.contentBlocked }
            let content = candidate["content"] as? [String: Any]
            text = (content?["parts"] as? [[String: Any]] ?? []).filter { $0["thought"] as? Bool != true }
                .compactMap { $0["text"] as? String }.joined(separator: streamed ? "" : "\n")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError.emptyResponse }
        return text
    }
}
