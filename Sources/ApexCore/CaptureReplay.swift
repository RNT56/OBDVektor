import Foundation

private func captureText(_ key: String) -> String { L10n.text(key, table: "CaptureReplay") }

private func isCapturedCANAddress(_ ecu: String) -> Bool {
    guard let address = UInt32(ecu, radix: 16) else { return false }
    return (ecu.count == 3 && address <= 0x7FF) || (ecu.count == 8 && address <= 0x1FFF_FFFF)
}

public enum AdapterCaptureError: LocalizedError, Sendable {
    case oversized, malformed, unsupportedVersion, empty, invalidRecord, noReadableSignals
    public var errorDescription: String? {
        switch self {
        case .oversized: captureText("The capture exceeds the 16 MB file or 8 MB response limit.")
        case .malformed: captureText("Choose a OBDVektor capture or an OBDium requests.json file.")
        case .unsupportedVersion: captureText("This capture version is unsupported.")
        case .empty: captureText("The capture contains no adapter responses.")
        case .invalidRecord: captureText("The capture contains an invalid request or response.")
        case .noReadableSignals: captureText("The capture contains no readable standard OBD signals.")
        }
    }
}

/// File-level interoperability with the upstream authored OBDium example at
/// https://github.com/provrb/obdium/blob/main/backend/data/requests.json.
/// This implements its data schema independently without importing source code.
public enum AdapterExchangeFailure: String, Codable, Sendable {
    case timedOut, disconnected, notConnected, responseTooLarge, unavailable

    var transportError: TransportError {
        switch self {
        case .timedOut: .timedOut
        case .disconnected: .disconnected
        case .notConnected: .notConnected
        case .responseTooLarge: .responseTooLarge
        case .unavailable: .unavailable(captureText("Captured adapter failure"))
        }
    }
}

public enum AdapterReplayMode: String, CaseIterable, Sendable {
    case ordered, looping
}

public enum AdapterReplayError: LocalizedError, Sendable, Equatable {
    case completed, requestMismatch, missingInitialization

    public var errorDescription: String? {
        switch self {
        case .completed: captureText("The recorded adapter session has finished.")
        case .requestMismatch: captureText("The requested command differs from the next recorded command. Use looping replay to explore signals independently.")
        case .missingInitialization: captureText("This capture starts after connection setup. Choose looping replay to explore its signals.")
        }
    }
}

public struct AdapterExchange: Codable, Sendable, Equatable {
    public let request: String
    public let requestType: String
    public let response: String
    public let timestamp: Date?
    public let duration: TimeInterval?
    public let failure: AdapterExchangeFailure?

    enum CodingKeys: String, CodingKey {
        case request, response, timestamp, duration, failure
        case requestType = "request_type"
    }

    public init(request: String, response: String, timestamp: Date? = nil, requestType: String? = nil, duration: TimeInterval? = nil, failure: AdapterExchangeFailure? = nil) {
        self.request = request.uppercased().replacingOccurrences(of: " ", with: "")
        self.response = response
        self.timestamp = timestamp
        self.duration = duration
        self.failure = failure
        self.requestType = requestType ?? (self.request.hasPrefix("01") ? "PIDCommand" : "Arbitrary")
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(request: try fields.decode(String.self, forKey: .request),
                  response: try fields.decode(String.self, forKey: .response),
                  timestamp: try fields.decodeIfPresent(Date.self, forKey: .timestamp),
                  requestType: try fields.decodeIfPresent(String.self, forKey: .requestType),
                  duration: try fields.decodeIfPresent(TimeInterval.self, forKey: .duration),
                  failure: try fields.decodeIfPresent(AdapterExchangeFailure.self, forKey: .failure))
    }

    /// Vehicle information and adapter identity may contain VINs, serials, or
    /// calibration identifiers. The default capture policy omits these replies.
    public var containsIdentifiers: Bool {
        request.hasPrefix("09") || request.hasPrefix("22F1") || ["ATI", "ATZ", "ATWS"].contains(request)
    }
}

public enum AdapterCaptureFormat: String, CaseIterable, Sendable {
    case vector, obdium
}

public struct AdapterCaptureDocument: Codable, Sendable {
    public static let maximumFileBytes = 16 * 1024 * 1024
    public static let maximumResponseBytes = 8 * 1024 * 1024
    public static let maximumEntries = 20_000
    public static let maximumIndividualResponseBytes = 65_536

    public let version: Int
    public let createdAt: Date
    public let entries: [AdapterExchange]

    private enum CodingKeys: String, CodingKey { case version, createdAt, entries }

    private struct BoundedEntries: Decodable {
        let entries: [AdapterExchange]
        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var result: [AdapterExchange] = []
            while !container.isAtEnd {
                guard result.count < AdapterCaptureDocument.maximumEntries else { throw AdapterCaptureError.oversized }
                result.append(try container.decode(AdapterExchange.self))
            }
            entries = result
        }
    }

    public init(entries: [AdapterExchange], createdAt: Date = Date()) throws {
        version = entries.contains { $0.duration != nil || $0.failure != nil } ? 2 : 1
        self.createdAt = createdAt
        self.entries = entries
        try validate()
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let version = try fields.decode(Int.self, forKey: .version)
        guard (1...2).contains(version) else { throw AdapterCaptureError.unsupportedVersion }
        self.version = version
        createdAt = try fields.decode(Date.self, forKey: .createdAt)
        entries = try fields.decode(BoundedEntries.self, forKey: .entries).entries
        try validate()
    }

    public var includesIdentifiers: Bool { entries.contains(where: \.containsIdentifiers) }
    public var readableRequestCount: Int {
        Set(entries.filter { AdapterCommandPolicy.allows($0.request) }.map(\.request)).count
    }

    static let journalHeader = Data("{\"format\":\"obdvektor-journal-v1\"}\n".utf8)

    public static func workshopDemo() throws -> AdapterCaptureDocument {
        guard let url = Bundle.module.url(forResource: "WorkshopDemo", withExtension: "json") else { throw AdapterCaptureError.empty }
        return try importData(Data(contentsOf: url))
    }

    public static func importData(_ data: Data) throws -> AdapterCaptureDocument {
        guard data.count <= maximumFileBytes else { throw AdapterCaptureError.oversized }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return date }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        if data.starts(with: journalHeader) {
            var entries: [AdapterExchange] = []
            let body = data.dropFirst(journalHeader.count)
            // A process exit may leave one unfinished line. Validate every completed exchange.
            var start = body.startIndex
            while let end = body[start...].firstIndex(of: 10) {
                guard entries.count < maximumEntries else { throw AdapterCaptureError.oversized }
                guard let entry = try? decoder.decode(AdapterExchange.self, from: body[start..<end]) else { throw AdapterCaptureError.malformed }
                entries.append(entry)
                start = body.index(after: end)
            }
            return try AdapterCaptureDocument(entries: entries.sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) })
        }
        do {
            let first = data.first { ![9, 10, 13, 32].contains($0) }
            let document: AdapterCaptureDocument
            if first == 0x5B {
                document = try AdapterCaptureDocument(entries: decoder.decode(BoundedEntries.self, from: data).entries)
            } else {
                document = try decoder.decode(AdapterCaptureDocument.self, from: data)
                try document.validate()
            }
            return document
        } catch let error as AdapterCaptureError { throw error }
        catch { throw AdapterCaptureError.malformed }
    }

    public func exportData(format: AdapterCaptureFormat, includeIdentifiers: Bool = false) throws -> Data {
        let selected = entries.filter { includeIdentifiers || !$0.containsIdentifiers }
            .filter { format != .obdium || $0.failure == nil }
        guard !selected.isEmpty else { throw AdapterCaptureError.empty }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let result: Data
        switch format {
        case .vector: result = try encoder.encode(AdapterCaptureDocument(entries: selected, createdAt: createdAt))
        case .obdium:
            // OBDium's schema has exactly these three string fields.
            struct Record: Encodable {
                let request: String
                let request_type: String
                let response: String
            }
            result = try encoder.encode(selected.map {
                Record(request: $0.request, request_type: $0.requestType, response: $0.response)
            })
        }
        guard result.count <= Self.maximumFileBytes else { throw AdapterCaptureError.oversized }
        return result
    }

    private func validate() throws {
        guard (1...2).contains(version) else { throw AdapterCaptureError.unsupportedVersion }
        guard createdAt.timeIntervalSince1970.isFinite else { throw AdapterCaptureError.invalidRecord }
        guard !entries.isEmpty else { throw AdapterCaptureError.empty }
        guard entries.count <= Self.maximumEntries else { throw AdapterCaptureError.oversized }
        var total = 0
        var previousTimestamp: Date?
        for entry in entries {
            let request = entry.request
            guard !request.isEmpty, request.utf8.count <= 64,
                  request.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) }),
                  request == request.uppercased(),
                  request.hasPrefix("AT") || (request.count.isMultiple(of: 2) && request.allSatisfy(\.isHexDigit)),
                  !entry.requestType.isEmpty, entry.requestType.utf8.count <= 64,
                  entry.requestType.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 32 }),
                  entry.response.unicodeScalars.allSatisfy({ $0.isASCII && ($0.value >= 32 || [9, 10, 13].contains($0.value)) }),
                  entry.timestamp.map({ $0.timeIntervalSince1970.isFinite }) ?? true,
                  entry.duration.map({ $0.isFinite && $0 >= 0 && $0 <= 3_600 }) ?? true,
                  entry.failure == nil || entry.response.isEmpty else {
                throw AdapterCaptureError.invalidRecord
            }
            if version == 2, let timestamp = entry.timestamp {
                guard previousTimestamp.map({ timestamp >= $0 }) ?? true else { throw AdapterCaptureError.invalidRecord }
                previousTimestamp = timestamp
            }
            let size = entry.response.utf8.count
            guard size <= Self.maximumIndividualResponseBytes else { throw AdapterCaptureError.oversized }
            total += size + request.utf8.count + entry.requestType.utf8.count
            guard total <= Self.maximumResponseBytes else { throw AdapterCaptureError.oversized }
        }
    }
}

public struct AdapterJournalSummary: Sendable {
    public let isRecording: Bool
    public let count: Int
    public let bytes: Int
    public let limitReached: Bool
    public let includesIdentifiers: Bool
    public var fileError: String? = nil
}

/// Opt-in, bounded in-memory journal. Outcomes are appended after each exchange.
/// Failure records use typed outcomes without potentially identifying error text.
public actor AdapterJournal {
    private var entries: [AdapterExchange] = []
    private var enabled = false
    private var includeIdentifiers = false
    private var bytes = 0
    private var limitReached = false
    private var file: FileHandle?
    private var scopedFile: URL?
    private var fileBytes = 0
    private var fileError: String?
    private var createdAt = Date()

    public init() {}

    public func start(includeIdentifiers: Bool = false) {
        closeFile()
        fileError = nil
        entries = []
        bytes = 0
        limitReached = false
        createdAt = Date()
        self.includeIdentifiers = includeIdentifiers
        enabled = true
    }
    public func startFile(at url: URL, includeIdentifiers: Bool = false) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            try AdapterCaptureDocument.journalHeader.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            start(includeIdentifiers: includeIdentifiers)
            file = handle
            scopedFile = scoped ? url : nil
            fileBytes = AdapterCaptureDocument.journalHeader.count
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    private func closeFile() {
        do { try file?.synchronize(); try file?.close() } catch { fileError = error.localizedDescription }
        file = nil
        scopedFile?.stopAccessingSecurityScopedResource()
        scopedFile = nil
    }

    public func stop() { enabled = false; closeFile() }
    public func summary() -> AdapterJournalSummary {
        .init(isRecording: enabled, count: entries.count, bytes: bytes, limitReached: limitReached,
              includesIdentifiers: entries.contains(where: \.containsIdentifiers), fileError: fileError)
    }

    public func append(request: String, response: String, timestamp: Date = Date(), duration: TimeInterval? = nil, failure: AdapterExchangeFailure? = nil) {
        guard enabled, AdapterCommandPolicy.allows(request) else { return }
        let entry = AdapterExchange(request: request, response: response, timestamp: timestamp, duration: duration, failure: failure)
        guard includeIdentifiers || !entry.containsIdentifiers else { return }
        let size = entry.request.utf8.count + entry.response.utf8.count + entry.requestType.utf8.count
        guard entries.count < AdapterCaptureDocument.maximumEntries,
              size + bytes <= AdapterCaptureDocument.maximumResponseBytes,
              entry.response.utf8.count <= AdapterCaptureDocument.maximumIndividualResponseBytes else {
            enabled = false
            limitReached = true
            closeFile()
            return
        }
        entries.append(entry)
        bytes += size
        if let file {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .custom { date, encoder in
                    var c = encoder.singleValueContainer()
                    try c.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                }
                var line = try encoder.encode(entry)
                line.append(10)
                guard fileBytes + line.count <= AdapterCaptureDocument.maximumFileBytes else { throw AdapterCaptureError.oversized }
                try file.write(contentsOf: line)
                fileBytes += line.count
                if entries.count.isMultiple(of: 32) { try file.synchronize() }
            } catch {
                closeFile()
                fileError = error.localizedDescription
            }
        }
    }

    public func exportData(format: AdapterCaptureFormat, includeIdentifiers: Bool = false) throws -> Data {
        let ordered = entries.sorted { ($0.timestamp ?? createdAt) < ($1.timestamp ?? createdAt) }
        return try AdapterCaptureDocument(entries: ordered, createdAt: createdAt)
            .exportData(format: format, includeIdentifiers: includeIdentifiers)
    }
}

public struct JournaledELMTransport: ELMTransport {
    private let base: any ELMTransport
    private let journal: AdapterJournal
    /// The transport whose exchanges are journaled.
    var journaled: any ELMTransport { base }
    public init(base: any ELMTransport, journal: AdapterJournal) {
        self.base = base
        self.journal = journal
    }
    public func open() async throws { try await base.open() }
    public func close() async { await base.close() }
    public func exchange(_ command: String, timeout: Duration) async throws -> String {
        // The wrapped hardware transport decides whether a tiered request is granted.
        // Captures keep reads only, so a replay can never repeat a write.
        guard AdapterCommandPolicy.tier(for: command) != nil else { throw TransportError.prohibitedCommand }
        let startedAt = Date()
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let response = try await base.exchange(command, timeout: timeout)
            await journal.append(request: command, response: response, timestamp: startedAt,
                                 duration: Self.seconds(started.duration(to: clock.now)))
            return response
        } catch {
            if !(error is CancellationError), (error as? TransportError) != .busy {
                let failure: AdapterExchangeFailure
                switch error as? TransportError {
                case .timedOut: failure = .timedOut
                case .disconnected: failure = .disconnected
                case .notConnected: failure = .notConnected
                case .responseTooLarge: failure = .responseTooLarge
                default: failure = .unavailable
                }
                await journal.append(request: command, response: "", timestamp: startedAt,
                                     duration: Self.seconds(started.duration(to: clock.now)), failure: failure)
            }
            throw error
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// An isolated offline adapter. It has no hardware transport or file handles.
/// OBDVektor v2 captures default to finite, ordered replay with recorded timing.
/// Legacy captures loop independently per request. Missing support pages are inferred
/// exclusively from positively recorded Mode 01 responses.
public actor ReplayELMTransport: ELMTransport {
    private let responses: [String: [AdapterExchange]]
    private let orderedEntries: [AdapterExchange]
    public nonisolated let mode: AdapterReplayMode
    public nonisolated let includesInitialization: Bool
    private var position = 0
    private var replayOrigin: ContinuousClock.Instant?
    private var generation = UUID()
    private var busy = false
    private var pendingDelay: Task<Void, any Error>?
    private let inferredPIDs: Set<UInt8>
    private let inferredByECU: [String: Set<UInt8>]
    private let protocolDescription: String
    private var indices: [String: Int] = [:]
    private var opened = false

    public init(document: AdapterCaptureDocument, mode: AdapterReplayMode? = nil) throws {
        let mode = mode ?? (document.version >= 2 ? .ordered : .looping)
        self.mode = mode
        includesInitialization = document.entries.contains { $0.request == "ATE0" }
        orderedEntries = document.entries.filter { AdapterCommandPolicy.allows($0.request) }
        var responses: [String: [AdapterExchange]] = [:]
        var supported: Set<UInt8> = []
        var supportedByECU: [String: Set<UInt8>] = [:]
        var usesCAN = false
        for entry in document.entries where AdapterCommandPolicy.allows(entry.request) {
            responses[entry.request, default: []].append(entry)
            if entry.request.hasPrefix("01"), entry.request.count == 4,
               let pid = UInt8(entry.request.suffix(2), radix: 16) {
                let messages = OBDDecoder.messages(entry.response)
                if messages.contains(where: { $0.bytes.count > 2 && $0.bytes[0] == 0x41 && $0.bytes[1] == pid }) {
                    if !pid.isMultiple(of: 0x20) {
                        supported.insert(pid)
                        for message in messages where message.bytes.count > 2 && message.bytes[0] == 0x41 && message.bytes[1] == pid {
                            supportedByECU[message.ecu, default: []].insert(pid)
                        }
                    }
                    usesCAN = usesCAN || messages.contains { isCapturedCANAddress($0.ecu) }
                }
            }
        }
        guard !supported.isEmpty || responses["0100"] != nil || (mode == .ordered && !orderedEntries.isEmpty) else { throw AdapterCaptureError.noReadableSignals }
        self.responses = responses
        inferredPIDs = supported
        inferredByECU = supportedByECU
        protocolDescription = usesCAN ? "Offline replay · CAN frames" : "Offline replay"
    }

    public func open() async throws {
        try Task.checkCancellation()
        opened = true
        indices = [:]
        position = 0
        replayOrigin = nil
        generation = UUID()
    }
    public func close() async {
        opened = false
        generation = UUID()
        pendingDelay?.cancel()
    }

    public func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        guard opened else { throw TransportError.notConnected }
        guard AdapterCommandPolicy.allows(command) else { throw TransportError.prohibitedCommand }
        let key = command.uppercased().replacingOccurrences(of: " ", with: "")
        guard !busy else { throw TransportError.busy }
        if mode == .ordered, position >= orderedEntries.count { throw AdapterReplayError.completed }
        if mode == .ordered, responses[key] != nil {
            guard position < orderedEntries.count else { throw AdapterReplayError.completed }
            let entry = orderedEntries[position]
            guard entry.request == key else { throw AdapterReplayError.requestMismatch }
            busy = true
            defer {
                busy = false
                pendingDelay = nil
            }
            let token = generation
            let clock = ContinuousClock()
            let origin = replayOrigin ?? clock.now
            replayOrigin = origin
            let firstTimestamp = orderedEntries[0].timestamp
            let relativeStart = max(0, firstTimestamp.flatMap { start in
                entry.timestamp?.timeIntervalSince(start)
            } ?? 0)
            let deadline = origin.advanced(by: .seconds(relativeStart + (entry.duration ?? 0)))
            let timeoutDeadline = clock.now.advanced(by: timeout)
            let delay = Task { try await clock.sleep(until: min(deadline, timeoutDeadline)) }
            pendingDelay = delay
            do {
                try await withTaskCancellationHandler {
                    try await delay.value
                } onCancel: {
                    delay.cancel()
                }
            } catch {
                guard opened, token == generation else { throw TransportError.disconnected }
                throw error
            }
            try Task.checkCancellation()
            guard opened, token == generation else { throw TransportError.disconnected }
            position += 1
            guard deadline <= timeoutDeadline else { throw TransportError.timedOut }
            if let failure = entry.failure { throw failure.transportError }
            return entry.response
        }
        if let options = responses[key], !options.isEmpty {
            let index = indices[key, default: 0]
            indices[key] = (index + 1) % options.count
            if let failure = options[index].failure { throw failure.transportError }
            return options[index].response
        }
        if key == "ATZ" || key == "ATI" { return "OBDVektor offline replay" }
        if key == "ATDP" { return protocolDescription }
        if key.hasPrefix("AT") { return "OK" }
        if key.count == 4, key.hasPrefix("01"), let base = UInt8(key.suffix(2), radix: 16), base.isMultiple(of: 0x20) {
            let supported = inferredByECU.isEmpty ? ["ECU": inferredPIDs] : inferredByECU
            return supported.keys.sorted().map { ecu in
                let pids = supported[ecu, default: []]
                var mask: UInt32 = 0
                for offset in 1...32 {
                    let candidate = Int(base) + offset
                    guard candidate <= 255 else { continue }
                    let isContinuation = offset == 32 && pids.contains { Int($0) > candidate }
                    if pids.contains(UInt8(candidate)) || isContinuation {
                        mask |= UInt32(1) << (32 - offset)
                    }
                }
                let payload = String(format: "41 %02X %02X %02X %02X %02X", base,
                                     (mask >> 24) & 255, (mask >> 16) & 255, (mask >> 8) & 255, mask & 255)
                return isCapturedCANAddress(ecu) ? "\(ecu) 06 \(payload)" : payload
            }.joined(separator: "\r")
        }
        return "NO DATA"
    }
}
