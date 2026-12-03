import Foundation

@MainActor
enum AssistantPrivacy {
    private static var observedVINs = Set<String>()
    private static var formattedVINPatterns: [String: NSRegularExpression] = [:]
    // Numeric serial positions are required by 49 CFR 565.15 and EU 2021/535 Annex II.
    // Keep detection broader than validation: any digit suffices, with no checksum/year restriction.
    private static let vinPattern = try! NSRegularExpression(
        pattern: "(?<![A-Z0-9])(?=[A-HJ-NPR-Z0-9]{0,16}[0-9])[A-HJ-NPR-Z0-9]{17}(?![A-Z0-9])",
        options: [.caseInsensitive]
    )

    private static let labeledVINPattern = try! NSRegularExpression(
        pattern: #"\b(?:VIN|FIN)\b[\t ]*(?:[:=#][\t ]*|[\t ]+)([A-Z0-9]{17})(?![A-Z0-9])"#,
        options: [.caseInsensitive]
    )

    static func registerVIN(_ value: String?) {
        guard let value, value.count == 17 else { return }
        let vin = value.uppercased()
        observedVINs.insert(vin)
        cacheFormattedPattern(vin)
    }

    static func redact(_ text: String, knownVINs: Set<String> = [], marker: String = "[VIN omitted]") -> String {
        var result = text
        for vin in observedVINs.union(knownVINs) where !vin.isEmpty {
            result = result.replacingOccurrences(of: vin, with: marker, options: .caseInsensitive)
            cacheFormattedPattern(vin)
            if let pattern = formattedVINPatterns[vin.uppercased()] {
                result = pattern.stringByReplacingMatches(in: result,
                    range: NSRange(result.startIndex..., in: result),
                    withTemplate: NSRegularExpression.escapedTemplate(for: marker))
            }
        }
        // An explicitly labeled identifier remains private even if malformed or all letters.
        for match in labeledVINPattern.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            if let range = Range(match.range(at: 1), in: result) { result.replaceSubrange(range, with: marker) }
        }
        let range = NSRange(result.startIndex..., in: result)
        return vinPattern.stringByReplacingMatches(in: result, range: range,
                                                   withTemplate: NSRegularExpression.escapedTemplate(for: marker))
    }

    // Providers can split an identifier anywhere, including after a formatting separator.
    // Hold its unfinished suffix until a delimiter or the complete (redacted) value arrives.
    private static let pendingIdentifier = try! NSRegularExpression(
        pattern: #"(?i:\b(?:VIN|FIN)\b[\t ]*(?:[:=#][\t ]*|[\t ]+))([A-Za-z0-9]{1,16})\z|\b((?=[A-HJ-NPR-Za-hj-npr-z0-9]*[0-9])[A-HJ-NPR-Za-hj-npr-z0-9]{1,16}|[A-HJ-NPR-Z]{1,16})\z"#)

    static func streamingText(_ text: String, knownVINs: Set<String>, marker: String) -> String {
        let safe = redact(text, knownVINs: knownVINs, marker: marker)
        var cut = safe.endIndex
        let tail = safe.index(safe.endIndex, offsetBy: -64, limitedBy: safe.startIndex) ?? safe.startIndex
        if let match = pendingIdentifier.firstMatch(in: safe, range: NSRange(tail..., in: safe)) {
            let group = match.range(at: 1).location == NSNotFound ? 2 : 1
            if let range = Range(match.range(at: group), in: safe) { cut = range.lowerBound }
        }
        let vins = observedVINs.union(knownVINs)
        if !vins.isEmpty {
            var index = safe.endIndex
            var suffix = ""
            while index > safe.startIndex, suffix.count < 17 {
                safe.formIndex(before: &index)
                let char = safe[index]
                if char.isWhitespace || char == "-" { continue }
                guard char.isASCII, char.isLetter || char.isNumber else { break }
                suffix = char.uppercased() + suffix
                if vins.contains(where: { $0.hasPrefix(suffix) }) { cut = min(cut, index) }
            }
        }
        return cut == safe.endIndex ? safe : String(safe[..<cut])
    }

    static func containsVINBytes(_ bytes: [UInt8]) -> Bool {
        guard let text = String(bytes: bytes.map { $0 < 128 ? $0 : 0x20 }, encoding: .ascii) else { return false }
        if observedVINs.contains(where: { text.localizedCaseInsensitiveContains($0) }) { return true }
        let range = NSRange(text.startIndex..., in: text)
        if formattedVINPatterns.values.contains(where: { $0.firstMatch(in: text, range: range) != nil }) { return true }
        return vinPattern.firstMatch(in: text, range: range) != nil
            || labeledVINPattern.firstMatch(in: text, range: range) != nil
    }

    static func redactJSON(_ text: String, knownVINs: Set<String>) throws -> String {
        func scrub(_ value: Any) -> Any {
            if let text = value as? String { return redact(text, knownVINs: knownVINs) }
            if let array = value as? [Any] { return array.map(scrub) }
            guard let dictionary = value as? [String: Any] else { return value }
            var result: [String: Any] = [:]
            for (key, value) in dictionary where !["vin", "fin"].contains(key.lowercased()) { result[key] = scrub(value) }
            if let hex = dictionary["hex"] as? String {
                let tokens = hex.split(whereSeparator: \.isWhitespace)
                let bytes = tokens.compactMap { UInt8($0, radix: 16) }
                if !bytes.isEmpty, bytes.count == tokens.count, containsVINBytes(bytes) {
                    result["hex"] = "[VIN-like payload omitted]"
                    result["identifier_redacted"] = true
                    result["omitted_bytes"] = bytes.count
                }
            }
            return result
        }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let data = try JSONSerialization.data(withJSONObject: scrub(object), options: [.sortedKeys, .withoutEscapingSlashes])
        guard let result = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return result
    }

    private static func cacheFormattedPattern(_ value: String) {
        let vin = value.uppercased()
        guard vin.count == 17, formattedVINPatterns[vin] == nil else { return }
        let pattern = vin.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s-]*")
        formattedVINPatterns[vin] = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}
