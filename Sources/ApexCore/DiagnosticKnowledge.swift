import Foundation

/// Bundled reference material for building definitions for vehicles without a pack:
/// per-manufacturer addressing conventions, the standard records, and every record the Open
/// Vehicle Monitoring System polls, including individually attributed decoder excerpts.
///
/// It is reference text and data. Nothing in it is executed, and nothing in it has been
/// confirmed on a vehicle by this project.
public struct DiagnosticKnowledge: Sendable {
  public struct Manufacturer: Codable, Sendable, Equatable, Identifiable {
    public struct Record: Codable, Sendable, Equatable {
      public let did: String
      public let meaning: String
    }
    public let id: String
    public let name: String
    public let wmiHints: [String]
    public let addressing: String
    public var services: String?
    public var records: [Record]?
    public var packs: [String]?
    public var notes: [String]?
    public let basis: String
  }

  public struct OVMSRecord: Codable, Sendable, Equatable {
    public let request: String
    public let response: String
    public let service: String
    public let identifier: String
    public var symbol: String?
    public var module: String?
    public let comment: String
    /// C++ source text from OVMS that decodes this record. For a reader, never executed.
    public var decode: String?
    public var sourceURL: String?
  }

  public struct OVMSVehicle: Codable, Sendable, Equatable {
    public let title: String
    /// False when none of the vehicle's records can be requested with this app's transports.
    public let reachable: Bool
    public var reason: String?
    public var skipped: [String: Int]?
    public let records: [OVMSRecord]
  }

  private struct General: Codable {
    struct App: Codable {
      let reachable: [String]
      let notReachable: [String]
      let definitionLimits: [String]
    }
    struct Standard: Codable {
      let did: String
      let meaning: String
    }
    struct Negative: Codable {
      let code: String
      let meaning: String
    }
    let about: String
    let app: App
    let method: [String]
    let standardRecords: [Standard]
    let negativeResponses: [Negative]
    let manufacturers: [Manufacturer]
  }
  private struct OVMS: Codable {
    let notice: String
    let about: String
    let vehicles: [String: OVMSVehicle]
  }

  public static let shared = DiagnosticKnowledge()

  public let manufacturers: [Manufacturer]
  public let ovmsVehicles: [String: OVMSVehicle]
  /// The licence text that must accompany the OVMS material.
  public let ovmsNotice: String
  /// The definition format and the evidence rules, as Markdown.
  public let authoringGuide: String
  private let generalJSON: String

  init() {
    func data(_ name: String, _ ext: String) -> Data {
      Bundle.module.url(forResource: name, withExtension: ext).flatMap { try? Data(contentsOf: $0) } ?? Data()
    }
    let generalData = data("knowledge-diagnostics", "json")
    let general = try? JSONDecoder().decode(General.self, from: generalData)
    let ovms = try? JSONDecoder().decode(OVMS.self, from: data("knowledge-ovms", "json"))
    manufacturers = general?.manufacturers ?? []
    ovmsVehicles = ovms?.vehicles ?? [:]
    ovmsNotice = ovms?.notice ?? ""
    authoringGuide = String(decoding: data("knowledge-authoring", "md"), as: UTF8.self)
    generalJSON = String(decoding: generalData, as: UTF8.self)
  }

  /// Conventions for the make a VIN belongs to, by its first three characters.
  public func manufacturers(forVIN vin: String) -> [Manufacturer] {
    let wmi = String(vin.uppercased().prefix(3))
    guard wmi.count == 3 else { return [] }
    return manufacturers.filter { $0.wmiHints.contains(wmi) }
  }

  /// Manufacturers and OVMS vehicles whose name contains every word of the query.
  public func search(_ query: String) -> (manufacturers: [Manufacturer], vehicles: [(key: String, vehicle: OVMSVehicle)]) {
    let words = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    guard !words.isEmpty else { return ([], []) }
    func matches(_ text: String) -> Bool { words.allSatisfy { text.lowercased().contains($0) } }
    return (
      manufacturers.filter { matches($0.name + " " + $0.id) },
      ovmsVehicles.filter { matches($0.value.title + " " + $0.key) }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    )
  }

  /// OVMS records polled from one CAN request identifier on any vehicle. A new car that
  /// shares a supplier often shares record numbers, so these are candidates to try reading.
  public func ovmsRecords(request: UInt16) -> [(vehicle: String, record: OVMSRecord)] {
    let key = String(format: "%X", request)
    return ovmsVehicles.sorted { $0.key < $1.key }.flatMap { entry in
      entry.value.records.filter { $0.request == key }.map { (entry.value.title, $0) }
    }
  }

  /// Everything an assistant needs to draft read definitions for one vehicle, as one JSON
  /// document: the general reference, the matching manufacturer conventions, the matching
  /// OVMS vehicles with decode code, and the authoring guide. Bounded to about `limit` bytes.
  public func briefing(vin: String?, query: String?, limit: Int = 120_000) -> String {
    var makes = vin.map(manufacturers(forVIN:)) ?? []
    var vehicles: [(key: String, vehicle: OVMSVehicle)] = []
    if let query, !query.isEmpty {
      let found = search(query)
      for make in found.manufacturers where !makes.contains(make) { makes.append(make) }
      vehicles = found.vehicles
    }
    // The make's own packs point at the OVMS modules behind them.
    for make in makes {
      for pack in make.packs ?? [] where pack.hasPrefix("ovms-") {
        let key = String(pack.dropFirst(5)).replacingOccurrences(of: "-", with: "_")
        if let vehicle = ovmsVehicles[key], !vehicles.contains(where: { $0.key == key }) { vehicles.append((key, vehicle)) }
      }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    func json<T: Encodable>(_ value: T) -> String { (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
    var parts = [
      "\"reference\":" + (generalJSON.isEmpty ? "null" : generalJSON),
      "\"matchedManufacturers\":" + json(makes),
      "\"authoringGuide\":" + json(authoringGuide),
      "\"ovmsNotice\":" + json(ovmsNotice),
    ]
    var used = parts.reduce(0) { $0 + $1.utf8.count }
    var included: [String] = []
    var omitted: [String] = []
    for (key, vehicle) in vehicles {
      let text = "\"\(key)\":" + json(vehicle)
      if used + text.utf8.count <= limit {
        included.append(text)
        used += text.utf8.count
      } else {
        omitted.append(key)
      }
    }
    parts.append("\"ovmsVehicles\":{" + included.joined(separator: ",") + "}")
    parts.append("\"ovmsVehiclesOmittedForSize\":" + json(omitted))
    return "{" + parts.joined(separator: ",") + "}"
  }
}
