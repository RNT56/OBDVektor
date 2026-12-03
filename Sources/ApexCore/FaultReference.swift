import CSQLite
import Foundation

public struct FaultReferenceEntry: Sendable, Identifiable {
    public var id: String { code }
    public let code: String
    public let title: String
    public let explanation: String
    public let sources: [URL]
}

/// The bundled reference is immutable. FULLMUTEX serializes SQLite operations;
/// each call creates and finalizes an independent, parameter-bound statement.
public final class FaultReference: @unchecked Sendable {
    public static let shared = FaultReference()
    private let database: OpaquePointer?
    private let titles = NSCache<NSString, NSString>()

    /// Upstream content digest recorded by the bundled importer.
    public var contentRevision: String? {
        guard let database else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT value FROM metadata WHERE key = 'sha256'", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    private init() {
        titles.countLimit = 384
        var handle: OpaquePointer?
        if let url = Bundle.module.url(forResource: "fault-reference", withExtension: "sqlite"),
           sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK {
            database = handle
        } else {
            sqlite3_close(handle)
            database = nil
        }
    }

    deinit { sqlite3_close(database) }

    public func title(code: String, language: AppLanguage = L10n.language) -> String? {
        guard code.utf8.count == 5 else { return nil }
        let normalized = code.uppercased()
        let key = "\(language.rawValue).\(normalized)" as NSString
        if let cached = titles.object(forKey: key) { return cached as String }
        guard let value = query(condition: "code = ?", term: normalized, language: language, detail: false).first?.title else { return nil }
        titles.setObject(value as NSString, forKey: key)
        return value
    }

    public func entry(code: String, language: AppLanguage = L10n.language) -> FaultReferenceEntry? {
        guard code.utf8.count == 5 else { return nil }
        return query(condition: "code = ?", term: code.uppercased(), language: language, detail: true).first
    }

    public func search(_ input: String, language: AppLanguage = L10n.language) -> [FaultReferenceEntry] {
        let term = String(input.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        let column = language == .german ? "de" : "en"
        if term.isEmpty {
            return query(condition: "code IN ('P0101','P0171','P0300','P0420','P0562','P0700')",
                         term: nil, language: language, detail: false)
        }
        let escaped = term.replacingOccurrences(of: "!", with: "!!")
            .replacingOccurrences(of: "%", with: "!%").replacingOccurrences(of: "_", with: "!_")
        return query(condition: "(code LIKE ?1 ESCAPE '!' OR \(column) LIKE ?1 ESCAPE '!')",
                     term: "%\(escaped)%", language: language, detail: false)
    }

    private func query(condition: String, term: String?, language: AppLanguage, detail: Bool) -> [FaultReferenceEntry] {
        guard let database else { return [] }
        let column = language == .german ? "de" : "en"
        let content = detail ? "explanation_\(column), sources" : "'', '[]'"
        let sql = "SELECT code, \(column), \(content) FROM fault WHERE \(condition) ORDER BY code LIMIT 80"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }
        if let term {
            sqlite3_bind_text(statement, 1, term, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        func string(_ index: Int32) -> String {
            sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        }
        var entries: [FaultReferenceEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let links = detail ? ((try? JSONDecoder().decode([String].self, from: Data(string(3).utf8))) ?? []) : []
            entries.append(FaultReferenceEntry(code: string(0), title: string(1), explanation: string(2),
                                               sources: links.compactMap(URL.init(string:)).filter { $0.scheme == "https" }))
        }
        return entries
    }
}
