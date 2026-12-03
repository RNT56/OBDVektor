import Foundation

/// Translates recognized labels in bundled vehicle definitions. Numbered cells, wheels and
/// cylinders share a translation, while their source identifiers retain their original digits.
enum BundledDefinitionNames {
  static let decoderKey = CodingUserInfoKey(rawValue: "localizeBundledDefinitionNames")!
  private static let digits = try! NSRegularExpression(pattern: "[0-9]+")

  static func german(_ source: String) -> String? {
    let name = source.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.hasPrefix("Module ") {
      let address = name.dropFirst("Module ".count)
      if !address.isEmpty && address.allSatisfy(\.isHexDigit) {
        return String(format: translation("Module %@"), String(address))
      }
    }

    let exact = translation(name)
    if exact != name { return exact }
    let range = NSRange(name.startIndex..., in: name)
    let matches = digits.matches(in: name, range: range)
    guard !matches.isEmpty else { return nil }
    let key = digits.stringByReplacingMatches(in: name, range: range, withTemplate: "%@")
    let template = translation(key)
    guard template != key else { return nil }
    let arguments = matches.map { (name as NSString).substring(with: $0.range) }
    return String(format: template, arguments: arguments)
  }

  private static func translation(_ key: String) -> String {
    L10n.text(key, table: "DefinitionLabels", language: .german)
  }
}
