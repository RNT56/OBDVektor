import Foundation

/// Returns the provider’s current chat lineup, in preference order, without account credentials.
public protocol AIModelGuideProviding: Sendable {
    func currentModelIDs(for provider: AIProvider) async throws -> [String]
}

extension AIProvider {
    var modelGuideURL: URL {
        switch self {
        case .openAI: URL(string: "https://developers.openai.com/api/docs/guides/latest-model.md")!
        case .anthropic: URL(string: "https://platform.claude.com/docs/en/models/overview.md")!
        case .gemini: URL(string: "https://aistudio.google.com/docs/latest-model.md")!
        }
    }
}

enum AIModelGuide {
    static let maximumBytes = 256 * 1024

    // Read only the provider's explicitly labeled recommendations. Examples, pricing,
    // migration notes and historical tables regularly mention older, still-callable IDs.
    static func currentModelIDs(for provider: AIProvider, in markdown: String) -> [String] {
        let lines = proseLines(markdown)
        switch provider {
        case .openAI:
            guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"),
                  let info = lines[1..<end].firstIndex(of: "latestModelInfo:") else { return [] }
            let fields = lines[(info + 1)..<end].prefix { $0.hasPrefix(" ") }
            let primary = fields.compactMap { line -> String? in
                guard line.hasPrefix("  model: ") else { return nil }
                return identifier(String(line.dropFirst("  model: ".count)))
            }
            guard primary.count == 1, let flagship = primary.first else { return [] }
            // The introduction may explicitly offer several variants of the same generation.
            let intro = lines.dropFirst(end + 1).prefix { !$0.hasPrefix("## ") }
            let parts = flagship.split(separator: "-")
            let version = parts.lastIndex { $0.first?.isNumber == true }
            let family = version.map { parts[...$0] } ?? parts.dropLast()
            guard family.count >= 2, let offer = intro.first(where: { $0.hasPrefix("Use [") }) else { return primary }
            let options = offer.components(separatedBy: " or [")
            let linkRoot = "](https://developers.openai.com/api/docs/models/"
            guard options.first?.contains(linkRoot + flagship + ") for ") == true else { return primary }
            var matches = primary
            for option in options.dropFirst() {
                let link = option.prefix { $0 != ")" }
                guard let start = link.range(of: linkRoot), let id = identifier(String(link[start.upperBound...])),
                      id.split(separator: "-").starts(with: family), !matches.contains(id) else { continue }
                matches.append(id)
            }
            return matches
        case .anthropic:
            let latest = section("Latest models", in: lines)
            let rows = latest.filter { $0.hasPrefix("| Claude API ID |") }
            guard rows.count == 1, let row = rows.first else { return [] }
            return row.split(separator: "|").dropFirst().compactMap { cell in
                let value = cell.trimmingCharacters(in: .whitespaces)
                guard value.first == "`", value.last == "`" else { return nil }
                return identifier(String(value.dropFirst().dropLast()))
            }
        case .gemini:
            let latest = section("Latest models across modalities", in: lines)
            guard let start = latest.firstIndex(where: { $0.contains("{% card ") && $0.contains("title=\"Text, code, and reasoning\"") }) else { return [] }
            let card = latest[(start + 1)...].prefix { !$0.contains("{% /card %}") && !$0.contains("{% card ") }
            return ["Default general-purpose", "Flagship reasoning"].flatMap { label -> [String] in
                guard let line = card.first(where: {
                    let bullet = $0.trimmingCharacters(in: .whitespaces)
                    return bullet.first == "*" && bullet.dropFirst().trimmingCharacters(in: .whitespaces).hasPrefix("*\(label)* ")
                }) else { return [] }
                return line.matches(of: /\[`([A-Za-z0-9._-]+)`\]\(\/docs\/models\/([A-Za-z0-9._-]+)\)/).compactMap { match in
                    guard match.1 == match.2, let id = identifier(String(match.1)) else { return nil }
                    return "models/" + id
                }
            }
        }
    }

    private static func section(_ title: String, in lines: [String]) -> ArraySlice<String> {
        let heading = "## " + title
        let starts = lines.indices.filter { lines[$0] == heading || lines[$0].hasPrefix(heading + "  {%") }
        guard starts.count == 1, let start = starts.first else { return [] }
        return lines[(start + 1)...].prefix { !$0.hasPrefix("## ") && !$0.hasPrefix("# ") }
    }

    private static func proseLines(_ markdown: String) -> [String] {
        var fence: Substring?
        return markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.drop(while: \.isWhitespace)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.dropFirst(open.count).allSatisfy({ $0 == open.first || $0.isWhitespace }) { fence = nil }
                return nil
            }
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix { $0 == marker }
                if run.count >= 3 { fence = run; return nil }
            }
            return String(line)
        }
    }

    private static func identifier(_ value: String) -> String? {
        guard !value.isEmpty, value.utf8.count <= 256, value.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0)
        }) else { return nil }
        return value
    }
}
