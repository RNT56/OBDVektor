import Foundation

public enum AIResponseUpdate: Sendable, Equatable {
    case textDelta(String)
    case waiting
    case thinking
    case usingTools
    case toolCompleted(AIToolCallRecord)
    /// The provider completed its visible preamble and requested a tool round.
    case toolRound(String)
}

public typealias AIResponseHandler = @Sendable (AIResponseUpdate) async -> Void

/// The caller bounds the entire byte stream, including comments and unfinished lines.
struct AIEventStreamFramer {
    private var line = Data()
    private var fields: [String] = []
    private var afterCR = false
    private var firstLine = true

    mutating func append(_ byte: UInt8) throws -> String? {
        if afterCR {
            afterCR = false
            if byte == 10 { return nil }
        }
        guard byte == 13 || byte == 10 else {
            line.append(byte)
            return nil
        }
        afterCR = byte == 13
        defer { line.removeAll(keepingCapacity: true); firstLine = false }
        let bytes = firstLine && line.starts(with: [0xef, 0xbb, 0xbf]) ? line.dropFirst(3) : line[...]
        if bytes.isEmpty {
            guard !fields.isEmpty else { return nil }
            defer { fields.removeAll(keepingCapacity: true) }
            return fields.joined(separator: "\n")
        }
        guard bytes.starts(with: "data".utf8) else { return nil }
        var value = bytes.dropFirst(4)
        if !value.isEmpty {
            guard value.first == 58 else { return nil }
            value = value.dropFirst()
            if value.first == 32 { value = value.dropFirst() }
        }
        guard let string = String(bytes: value, encoding: .utf8) else { throw AIError.invalidResponse }
        fields.append(string)
        return nil
    }
}
