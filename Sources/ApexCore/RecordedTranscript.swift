import Foundation

/// A searchable index of the actual exchanges in a capture. Occurrences stay in file order.
public struct RecordedTranscript: Sendable {
    private let entries: [String: [AdapterExchange]]
    public let requests: [String]

    public init(_ document: AdapterCaptureDocument) {
        entries = Dictionary(grouping: document.entries, by: \.request)
        requests = entries.keys.sorted()
    }

    private func key(_ query: String) -> String? {
        guard query.utf8.count <= 160, query.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return query.uppercased().replacingOccurrences(of: " ", with: "")
    }

    public func occurrences(of query: String) -> [AdapterExchange] {
        guard let key = key(query) else { return [] }
        return entries[key] ?? []
    }

    public func matching(_ query: String, limit: Int = 20) -> [String] {
        guard let prefix = key(query), limit > 0 else { return [] }
        return Array(requests.lazy.filter { $0.hasPrefix(prefix) }.prefix(limit))
    }
}
