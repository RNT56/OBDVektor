import Foundation

public enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case openAI, anthropic, gemini
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        }
    }
    var host: String {
        switch self {
        case .openAI: "api.openai.com"
        case .anthropic: "api.anthropic.com"
        case .gemini: "generativelanguage.googleapis.com"
        }
    }
}

public struct AIModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let provider: AIProvider
    public let outputTokenLimit: Int?
    public let createdAt: Date?
    let endpoint: AIEndpoint
}

public struct AIModelCatalog: Sendable {
    public let models: [AIModel]
    public let validUntil: ContinuousClock.Instant
    public var automaticModel: AIModel? { models.first }
}

enum AIEndpoint: Sendable { case responses, chatCompletions, messages, generateContent }

public enum AIRole: String, Codable, Sendable { case system, user, assistant }

public struct AIMessage: Sendable, Equatable {
    public let role: AIRole
    public let text: String
    public init(role: AIRole, text: String) { self.role = role; self.text = text }
}

public struct AIToolDefinition: Sendable, Equatable {
    public let name: String
    public let description: String
    public let schemaJSON: String

    public init(name: String, description: String, schemaJSON: String) {
        self.name = name
        self.description = description
        self.schemaJSON = schemaJSON
    }
}

public struct AIToolCallRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let argumentsJSON: String
    public let outputJSON: String
    public let isError: Bool
    public let timestamp: Date

    public init(
        id: String, name: String, argumentsJSON: String, outputJSON: String,
        isError: Bool, timestamp: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.outputJSON = outputJSON
        self.isError = isError
        self.timestamp = timestamp
    }
}

public struct AIToolConversationResult: Sendable, Equatable {
    public let text: String
    public let toolCalls: [AIToolCallRecord]

    public init(text: String, toolCalls: [AIToolCallRecord]) {
        self.text = text
        self.toolCalls = toolCalls
    }
}

public enum AIError: Error, LocalizedError, Equatable, Sendable {
    case invalidCredential, authentication, permissionDenied, rateLimited, serviceUnavailable
    case network, timeout, redirectRejected, invalidResponse, responseTooLarge, discoveryLimit
    case modelGuideUnavailable, unsupportedModel, invalidConversation, contextTooLarge, emptyResponse, outputIncomplete, contentBlocked
    case keychain(Int32)

    public var errorDescription: String? {
        let key: String
        switch self {
        case .invalidCredential: key = "error.invalidCredential"
        case .authentication: key = "error.authentication"
        case .permissionDenied: key = "error.permissionDenied"
        case .rateLimited: key = "error.rateLimited"
        case .serviceUnavailable: key = "error.serviceUnavailable"
        case .network: key = "error.network"
        case .timeout: key = "error.timeout"
        case .redirectRejected: key = "error.redirectRejected"
        case .invalidResponse: key = "error.invalidResponse"
        case .responseTooLarge: key = "error.responseTooLarge"
        case .discoveryLimit: key = "error.discoveryLimit"
        case .modelGuideUnavailable: key = "error.modelGuideUnavailable"
        case .unsupportedModel: key = "error.unsupportedModel"
        case .invalidConversation: key = "error.invalidConversation"
        case .contextTooLarge: key = "error.contextLimit"
        case .emptyResponse: key = "error.emptyResponse"
        case .outputIncomplete: key = "error.outputIncomplete"
        case .contentBlocked: key = "error.contentBlocked"
        case .keychain: key = "error.keychain"
        }
        return L10n.text(key, table: "Assistant")
    }

}

func validatedAICredential(_ value: String) throws -> String {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
          trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else { throw AIError.invalidCredential }
    return trimmed
}

public struct AIHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let url: URL
    public init(statusCode: Int, data: Data, url: URL) {
        self.statusCode = statusCode; self.data = data; self.url = url
    }
}

/// The injectable transport keeps fixture tests independent of credentials and network access.
public protocol AIHTTPTransport: Sendable {
    func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse
}

private final class AIConnectionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

public protocol AIStreamingHTTPTransport: AIHTTPTransport {
    /// Delivers complete SSE data fields in order. A true return closes the request at the provider's terminal event.
    func consumeEvents(_ request: URLRequest, maximumBytes: Int,
                       receive: @Sendable (String) async throws -> Bool) async throws
}

public final class SecureAIHTTPTransport: AIStreamingHTTPTransport, AIModelGuideProviding, Sendable {
    private let session: URLSession
    private let guideSession: URLSession

    public convenience init() { self.init(protocolClasses: nil) }

    init(protocolClasses: [AnyClass]?) {
        let configuration = URLSessionConfiguration.ephemeral
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: configuration, delegate: AIConnectionDelegate(), delegateQueue: nil)
        // A slow public guide must not hold up the account's manual model picker.
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        guideSession = URLSession(configuration: configuration, delegate: AIConnectionDelegate(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
        guideSession.invalidateAndCancel()
    }

    private func open(_ request: URLRequest, maximumBytes: Int, guideFor provider: AIProvider? = nil) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        guard maximumBytes > 0 else { throw AIError.responseTooLarge }
        guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { throw AIError.redirectRejected }
        let connection: URLSession
        if let provider {
            guard url == provider.modelGuideURL, request.httpMethod == "GET", request.httpBody == nil,
                  (request.allHTTPHeaderFields ?? [:]).keys.allSatisfy({ $0.lowercased() == "accept" }) else { throw AIError.redirectRejected }
            connection = guideSession
        } else {
            guard AIProvider.allCases.contains(where: { $0.host == url.host }) else { throw AIError.redirectRejected }
            connection = session
        }
        try Task.checkCancellation()
        let (bytes, response) = try await connection.bytes(for: request)
        do {
            guard let http = response as? HTTPURLResponse, http.url == url else { throw AIError.redirectRejected }
            if (300...399).contains(http.statusCode) { throw AIError.redirectRejected }
            guard http.expectedContentLength <= maximumBytes else { throw AIError.responseTooLarge }
            return (bytes, http)
        } catch {
            bytes.task.cancel()
            throw error
        }
    }

    public func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse {
        try await read(request, maximumBytes: maximumBytes)
    }

    public func currentModelIDs(for provider: AIProvider) async throws -> [String] {
        var request = URLRequest(url: provider.modelGuideURL)
        request.setValue("text/markdown", forHTTPHeaderField: "Accept")
        let response = try await read(request, maximumBytes: AIModelGuide.maximumBytes, guideFor: provider)
        try AIError.checkHTTPStatus(response.statusCode)
        guard let markdown = String(data: response.data, encoding: .utf8) else { throw AIError.invalidResponse }
        return AIModelGuide.currentModelIDs(for: provider, in: markdown)
    }

    private func read(_ request: URLRequest, maximumBytes: Int, guideFor provider: AIProvider? = nil) async throws -> AIHTTPResponse {
        do {
            let (bytes, http) = try await open(request, maximumBytes: maximumBytes, guideFor: provider)
            defer { bytes.task.cancel() }
            guard let url = http.url else { throw AIError.redirectRejected }
            if provider != nil {
                guard ["text/markdown", "text/plain", "text/x-markdown"].contains(http.mimeType?.lowercased() ?? "") else {
                    throw AIError.invalidResponse
                }
            }
            var data = Data()
            data.reserveCapacity(min(maximumBytes, max(0, Int(http.expectedContentLength))))
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < maximumBytes else { throw AIError.responseTooLarge }
                data.append(byte)
            }
            return AIHTTPResponse(statusCode: http.statusCode, data: data, url: url)
        } catch { throw AIError.transportError(error) }
    }

    public func consumeEvents(_ request: URLRequest, maximumBytes: Int,
                              receive: @Sendable (String) async throws -> Bool) async throws {
        do {
            let (bytes, response) = try await open(request, maximumBytes: maximumBytes)
            let task = bytes.task
            defer { task.cancel() }
            try AIError.checkHTTPStatus(response.statusCode)
            guard response.mimeType?.lowercased() == "text/event-stream" else { throw AIError.invalidResponse }
            try await withTaskCancellationHandler {
                var parser = AIEventStreamFramer()
                var count = 0
                for try await byte in bytes {
                    try Task.checkCancellation()
                    count += 1
                    guard count <= maximumBytes else { throw AIError.responseTooLarge }
                    if let event = try parser.append(byte), try await receive(event) { return }
                }
                try Task.checkCancellation()
                throw AIError.outputIncomplete
            } onCancel: { task.cancel() }
        } catch { throw AIError.transportError(error) }
    }
}

extension AIError {
    static func transportError(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if let known = error as? AIError { return known }
        if let url = error as? URLError {
            if url.code == .cancelled { return CancellationError() }
            if url.code == .timedOut { return AIError.timeout }
        }
        return AIError.network
    }

    static func checkHTTPStatus(_ status: Int) throws {
        switch status {
        case 200...299: return
        case 300...399: throw AIError.redirectRejected
        case 401: throw AIError.authentication
        case 403: throw AIError.permissionDenied
        case 408, 504: throw AIError.timeout
        case 429: throw AIError.rateLimited
        case 500...599: throw AIError.serviceUnavailable
        default: throw AIError.invalidResponse
        }
    }
}
