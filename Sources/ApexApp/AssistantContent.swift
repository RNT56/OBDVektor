import ApexCore
import Foundation

func assistantContent(_ key: String) -> String { L10n.text(key, table: "AssistantContent") }
func assistantContentFormat(_ key: String, _ arguments: CVarArg...) -> String {
  String(format: assistantContent(key), locale: L10n.locale, arguments: arguments)
}

enum AssistantContentCopy {
  static func countSummary(measurements: Int, historySeries: Int) -> String {
    let measurementKey = measurements == 1 ? "counts.measurement.one" : "counts.measurement.many"
    let historyKey = historySeries == 1 ? "counts.history.one" : "counts.history.many"
    return assistantContentFormat(measurementKey, measurements) + " · "
      + assistantContentFormat(historyKey, historySeries)
  }

  static func table(headers: [String], rows: [[String]]) -> String {
    ([headers] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")
  }
  static func timestamp(_ value: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return formatter.string(from: value)
  }
}

struct AssistantEvidenceSection: Identifiable, Sendable {
  let id: String
  let json: String
  let count: Int
  let lines: [String]
  var title: String {
    let known = [
      "saved_visit", "vehicle", "diagnostics", "freeze_frame", "current_measurements", "history",
      "per_ecu_history", "custom_sensor_definitions", "custom_sensor_readings",
      "custom_sensor_history",
      "raw_parameter", "onboard_monitor_tests", "detailed_signal", "bounds", "$metadata",
    ]
    return known.contains(id) ? assistantContent("section." + id) : id
  }
  func page(_ index: Int, lineLimit: Int = 120) -> String {
    let pageSize = max(1, lineLimit)
    let boundedPage = min(max(0, index), lines.count / pageSize)
    let lower = boundedPage * pageSize
    return lines[lower..<min(lines.count, lower + pageSize)].joined(separator: "\n")
  }
  func firstMatchingPage(_ query: String, lineLimit: Int = 120) -> Int {
    guard !query.isEmpty,
      let line = lines.firstIndex(where: { $0.localizedCaseInsensitiveContains(query) })
    else { return 0 }
    return line / max(1, lineLimit)
  }
}

struct AssistantEvidenceDocument: Sendable {
  let rawJSON: String
  let sections: [AssistantEvidenceSection]

  init(json: String) {
    rawJSON = json
    guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
      let dictionary = object as? [String: Any]
    else {
      sections = [
        .init(id: "$metadata", json: json, count: 1, lines: json.components(separatedBy: "\n"))
      ]
      return
    }
    let order = [
      "saved_visit", "vehicle", "diagnostics", "freeze_frame", "current_measurements",
      "detailed_signal",
      "history", "per_ecu_history", "onboard_monitor_tests", "raw_parameter",
    ]
    var metadata: [String: Any] = [:]
    var result: [AssistantEvidenceSection] = []
    for (key, value) in dictionary.sorted(by: { $0.key < $1.key }) {
      guard value is [String: Any] || value is [Any] else {
        metadata[key] = value
        continue
      }
      let text = Self.formatted(value)
      result.append(
        .init(
          id: key, json: text,
          count: (value as? [Any])?.count ?? (value as? [String: Any])?.count ?? 1,
          lines: text.components(separatedBy: "\n")))
    }
    result.sort {
      let left = order.firstIndex(of: $0.id) ?? order.count
      let right = order.firstIndex(of: $1.id) ?? order.count
      return left == right ? $0.id < $1.id : left < right
    }
    if !metadata.isEmpty {
      let text = Self.formatted(metadata)
      result.append(
        .init(
          id: "$metadata", json: text, count: metadata.count,
          lines: text.components(separatedBy: "\n")))
    }
    sections = result
  }

  private static func formatted(_ value: Any) -> String {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
      let text = String(data: data, encoding: .utf8)
    else { return String(describing: value) }
    return text
  }
}

extension AssistantAnswerEvidence {
  var contentSourceLabel: String {
    switch snapshot.source {
    case "archived_vehicle": assistantContent("origin.savedVehicle")
    case "archived_simulation": assistantContent("origin.savedSimulation")
    case "archived_replay": assistantContent("origin.savedReplay")
    default: sourceLabel
    }
  }
}
