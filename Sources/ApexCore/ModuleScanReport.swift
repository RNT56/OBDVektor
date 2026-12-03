import Foundation

/// What changed between two scans of the same vehicle, module by module.
public struct ModuleScanComparison: Sendable, Equatable {
  public struct Module: Sendable, Equatable, Identifiable {
    public var id: UInt16 { requestID }
    public let requestID: UInt16
    public let responseID: String
    /// Present before and gone after.
    public let cleared: [ModuleDiagnosticCode]
    /// Present in both scans.
    public let remaining: [ModuleDiagnosticCode]
    /// Absent before and present after.
    public let new: [ModuleDiagnosticCode]
    /// False when either scan could not read this module's fault memory, so absence proves nothing.
    public let comparable: Bool
  }
  public let modules: [Module]
  /// Modules that answered before and not after.
  public let missing: [UInt16]
  /// Modules that answered only in the later scan.
  public let added: [UInt16]

  public init(before: ModuleScanResult, after: ModuleScanResult) {
    let earlier = Dictionary(uniqueKeysWithValues: before.modules.map { ($0.requestID, $0) })
    let later = Dictionary(uniqueKeysWithValues: after.modules.map { ($0.requestID, $0) })
    missing = earlier.keys.filter { later[$0] == nil }.sorted()
    added = later.keys.filter { earlier[$0] == nil }.sorted()
    modules = after.modules.compactMap { module in
      guard let previous = earlier[module.requestID] else { return nil }
      let old = Set(previous.codes.map(\.raw))
      let current = Set(module.codes.map(\.raw))
      return Module(
        requestID: module.requestID, responseID: module.responseID,
        cleared: previous.codes.filter { !current.contains($0.raw) },
        remaining: module.codes.filter { old.contains($0.raw) },
        new: module.codes.filter { !old.contains($0.raw) },
        comparable: previous.faultMemory == .read && module.faultMemory == .read)
    }
  }

  public var clearedCount: Int { modules.filter(\.comparable).reduce(0) { $0 + $1.cleared.count } }
  public var remainingCount: Int { modules.reduce(0) { $0 + $1.remaining.count } }
  public var newCount: Int { modules.filter(\.comparable).reduce(0) { $0 + $1.new.count } }
}

/// A self-contained HTML report of one scan, or of a scan before and after work on the vehicle.
public enum ModuleScanReport {
  private static func text(_ key: String) -> String { L10n.text(key, table: "ScanReport") }
  private static func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: text(key), locale: L10n.locale, arguments: arguments)
  }
  static func escape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
  }

  /// - Parameters:
  ///   - before: The scan taken before work began, when there is one.
  ///   - names: Module names by request identifier, for modules that do not report their own.
  ///   - vin: Included only when the caller decided to share it.
  public static func html(
    before: ModuleScanResult?, after: ModuleScanResult, vehicle: String?, vin: String?, names: [UInt16: String] = [:]
  ) -> String {
    let comparison = before.map { ModuleScanComparison(before: $0, after: after) }
    func name(_ module: ScannedModule) -> String {
      module.record(0xF197)?.text ?? names[module.requestID] ?? text("module.unnamed")
    }
    func status(_ code: ModuleDiagnosticCode) -> String {
      var parts: [String] = []
      if code.testFailed { parts.append(text("status.active")) }
      if code.isConfirmed { parts.append(text("status.confirmed")) }
      if code.isPending { parts.append(text("status.pending")) }
      return parts.joined(separator: ", ")
    }
    func memory(_ module: ScannedModule) -> String {
      switch module.faultMemory {
      case .read: module.codes.isEmpty ? text("memory.empty") : format("memory.codes", module.codes.count)
      case .unsupported: text("memory.unsupported")
      case .refused: text("memory.refused")
      case .noResponse: text("memory.noResponse")
      }
    }
    func codeRows(_ codes: [ModuleDiagnosticCode], _ mark: String, _ css: String) -> String {
      codes.map { code in
        "<tr class=\"\(css)\"><td>\(escape(mark))</td><td class=\"mono\">\(escape(code.display))</td><td>\(escape(FaultReference.shared.title(code: code.code) ?? text("code.noReference")))</td><td>\(escape(status(code)))</td></tr>"
      }.joined()
    }

    var body = "<h1>\(escape(text(before == nil ? "title.single" : "title.compare")))</h1>"
    var facts: [(String, String)] = []
    if let vehicle, !vehicle.isEmpty { facts.append((text("fact.vehicle"), vehicle)) }
    if let vin, !vin.isEmpty { facts.append((text("fact.vin"), vin)) }
    if let before { facts.append((text("fact.before"), L10n.date(before.completedAt, timeStyle: .standard))) }
    facts.append((text(before == nil ? "fact.scanned" : "fact.after"), L10n.date(after.completedAt, timeStyle: .standard)))
    facts.append((text("fact.modules"), L10n.integer(after.modules.count)))
    facts.append((text("fact.codes"), L10n.integer(after.codeCount)))
    body += "<dl>" + facts.map { "<dt>\(escape($0.0))</dt><dd>\(escape($0.1))</dd>" }.joined() + "</dl>"

    if let comparison {
      body += "<div class=\"summary\"><span class=\"cleared\">\(escape(format("summary.cleared", comparison.clearedCount)))</span>"
      body += "<span class=\"remaining\">\(escape(format("summary.remaining", comparison.remainingCount)))</span>"
      body += "<span class=\"new\">\(escape(format("summary.new", comparison.newCount)))</span></div>"
      if !comparison.missing.isEmpty {
        body += "<p class=\"note\">\(escape(format("note.missing", comparison.missing.map { String(format: "%03X", $0) }.joined(separator: ", "))))</p>"
      }
      if !comparison.added.isEmpty {
        body += "<p class=\"note\">\(escape(format("note.added", comparison.added.map { String(format: "%03X", $0) }.joined(separator: ", "))))</p>"
      }
    }
    if !after.isComplete {
      body += "<p class=\"note\">\(escape(format("note.incomplete", after.probedAddresses, after.totalAddresses)))</p>"
    }

    for module in after.modules {
      body += "<section><h2>\(escape(name(module))) <span class=\"mono\">\(escape(module.requestAddress)) → \(escape(module.responseID))</span></h2>"
      let identification = module.identification.filter { $0.did != 0xF197 && $0.did != 0xF190 && $0.did != 0xF18C }
      if !identification.isEmpty {
        body += "<p class=\"ident\">" + identification.map {
          "\(escape(text(String(format: "did.%04X", $0.did)))): <span class=\"mono\">\(escape($0.text ?? $0.hex))</span>"
        }.joined(separator: " · ") + "</p>"
      }
      body += "<p>\(escape(memory(module)))</p>"
      if let entry = comparison?.modules.first(where: { $0.requestID == module.requestID }) {
        if !entry.comparable { body += "<p class=\"note\">\(escape(text("note.notComparable")))</p>" }
        let rows = codeRows(entry.new, text("mark.new"), "new") + codeRows(entry.remaining, text("mark.remaining"), "remaining")
          + codeRows(entry.cleared, text("mark.cleared"), "cleared")
        if !rows.isEmpty { body += "<table>\(rows)</table>" }
      } else if !module.codes.isEmpty {
        body += "<table>\(codeRows(module.codes, "", ""))</table>"
      }
      body += "</section>"
    }
    body += "<footer>\(escape(text("footer")))</footer>"

    let style = """
      body{font:14px -apple-system,Helvetica,Arial,sans-serif;color:#1c1f20;margin:36px;max-width:860px}
      h1{font-size:24px;font-weight:600;margin:0 0 14px}h2{font-size:16px;margin:0 0 4px}
      dl{display:grid;grid-template-columns:max-content 1fr;gap:4px 16px;margin:0 0 18px}dt{color:#667}dd{margin:0}
      section{border-top:1px solid #d8dcdd;padding:14px 0}.mono{font-family:ui-monospace,Menlo,monospace;font-size:12px;color:#556}
      table{border-collapse:collapse;width:100%;margin-top:6px}td{padding:4px 10px 4px 0;vertical-align:top;border-top:1px solid #eef0f0}
      .summary span{display:inline-block;margin:0 18px 14px 0;font-weight:600}.cleared{color:#2c7a3f}.new{color:#b3261e}.remaining{color:#9a6700}
      tr.cleared td{color:#2c7a3f;text-decoration:line-through}tr.new td{color:#b3261e}.note{color:#9a6700}.ident{color:#445}
      footer{margin-top:22px;color:#778;font-size:12px}@media print{body{margin:12mm}}
      """
    return "<!doctype html><html lang=\"\(L10n.language.rawValue)\"><head><meta charset=\"utf-8\"><title>\(escape(text(before == nil ? "title.single" : "title.compare")))</title><style>\(style)</style></head><body>\(body)</body></html>"
  }
}
