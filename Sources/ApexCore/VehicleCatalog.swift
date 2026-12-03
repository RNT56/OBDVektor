import CSQLite
import Foundation

public enum CatalogYearBasis: String, Codable, CaseIterable, Sendable {
  case modelYear
  case productionYear
  case marketListing

  public var label: String { L10n.text("yearBasis." + rawValue, table: "VehicleCatalog") }
}

public struct CatalogVehicle: Identifiable, Codable, Hashable, Sendable {
  public let id: String
  public let make: String
  public let model: String
  public let year: Int
  public let engine: String
  public let fuel: String
  public let transmission: String
  public let drive: String
  /// The source's actual body class. EPA size classes do not imply a particular body shape.
  public let bodyStyle: String
  public let source: String
  public let qualifiers: [String]
  public let generation: String?
  public let region: String
  public var sourceName: String {
    if id.hasPrefix("epa:") { return "US EPA / FuelEconomy.gov" }
    if id.hasPrefix("ademe:") { return "ADEME / UTAC · France" }
    return "Volkswagen Classic"
  }
  public var yearBasis: CatalogYearBasis {
    if id.hasPrefix("ademe:") { return .marketListing }
    if id.hasPrefix("vw:") { return .productionYear }
    return .modelYear
  }
  public var yearLabel: String {
    yearBasis == .modelYear ? String(year) : "\(year) · \(yearBasis.label)"
  }
  public var referenceDate: String? {
    guard yearBasis == .marketListing else { return nil }
    let components = id.split(separator: ":")
    return components.count > 1 ? String(components[1]) : nil
  }
}

public enum VINConfidence: String, Codable, Sendable {
  case exactModel
  case manufacturer
  case unknown
}

public struct VINDecodedVehicle: Identifiable, Codable, Equatable, Sendable {
  public var id: String { "\(year):\(make ?? ""): \(model ?? "")" }
  public let year: Int
  public let make: String?
  public let model: String?
  public let engine: String?
  public let fuel: String?
  public let bodyStyle: String?
  public let metadata: [String: String]
}

public struct VINIdentification: Codable, Sendable {
  public let vin: String
  public let isValid: Bool
  public let checksum: String
  public let manufacturer: String?
  public let country: String?
  public let possibleYears: [Int]
  public let modelHint: String?
  public let confidence: VINConfidence
  public let matches: [VINDecodedVehicle]
  public let candidates: [CatalogVehicle]
  public let notes: [String]
}

public struct VehicleCatalogStatistics: Sendable {
  public let vehicles: Int
  public let makes: Int
  public let models: Int
  public let worldManufacturerIdentifiers: Int
  public let identityPatterns: Int
  public let firstYear: Int?
  public let lastYear: Int?
}

/// Immutable bundled vehicle facts and local VIN identification. This API never sends a VIN over a network.
public final class VehicleCatalog: @unchecked Sendable {
  public static let shared = VehicleCatalog()
  public let vehicles: [CatalogVehicle]
  public let makes: [String]
  public let years: [Int]
  public let statistics: VehicleCatalogStatistics
  public let loadError: String?
  public let provenance: String
  private let databaseURL: URL?
  private let searchLock = NSLock()
  private var cachedSearchText: [String]?
  private let indicesByID: [String: Int]
  private let indicesByYear: [Int: [Int]]

  public init(databaseURL: URL? = nil) {
    let resourceURL =
      databaseURL ?? Bundle.module.url(forResource: "VehicleCatalog", withExtension: "sqlite")
    self.databaseURL = resourceURL
    var loaded: [CatalogVehicle] = []
    var error: String?
    var wmiCount = 0
    var patternCount = 0
    var provenance = ""
    do {
      guard let resourceURL else { throw CatalogDatabaseError.unavailable }
      let database = try CatalogDatabase(url: resourceURL)
      var qualifiers: [String: [String]] = [:]
      let decoder = JSONDecoder()
      loaded = try database.rows(
        "SELECT * FROM vehicle ORDER BY make, model, year DESC, engine, id"
      ) { Self.vehicleRow($0, qualifiers: &qualifiers, decoder: decoder) }
      wmiCount =
        Int(try database.rows("SELECT count(*) AS count FROM vin_wmi").first?["count"] ?? "") ?? 0
      patternCount =
        Int(try database.rows("SELECT count(*) AS count FROM vin_pattern").first?["count"] ?? "")
        ?? 0
      provenance =
        try database.rows("SELECT value FROM metadata WHERE key='provenance'").first?["value"] ?? ""
    } catch let failure {
      error = failure.localizedDescription
    }
    vehicles = loaded
    makes = Array(Set(loaded.map(\.make))).sorted {
      $0.localizedStandardCompare($1) == .orderedAscending
    }
    years = Array(Set(loaded.map(\.year))).sorted(by: >)
    indicesByID = Dictionary(uniqueKeysWithValues: loaded.indices.map { (loaded[$0].id, $0) })
    indicesByYear = Dictionary(grouping: loaded.indices, by: { loaded[$0].year })
    loadError = error
    self.provenance = provenance
    statistics = .init(
      vehicles: loaded.count, makes: makes.count,
      models: Set(loaded.map { "\($0.make)|\($0.model)" }).count,
      worldManufacturerIdentifiers: wmiCount, identityPatterns: patternCount,
      firstYear: years.last, lastYear: years.first)
  }

  public func vehicle(id: String) -> CatalogVehicle? { indicesByID[id].map { vehicles[$0] } }

  private func searchableText() -> [String] {
    searchLock.withLock {
      if let cachedSearchText { return cachedSearchText }
      let text = vehicles.map {
        Self.normalized([$0.make, $0.model, String($0.year), $0.engine, $0.fuel, $0.bodyStyle,
                         $0.generation ?? "", $0.qualifiers.joined(separator: " ")].joined(separator: " "))
      }
      cachedSearchText = text
      return text
    }
  }

  public func search(
    query: String = "", make: String? = nil, model: String? = nil, year: Int? = nil,
    limit: Int = 100
  ) -> [CatalogVehicle] {
    guard limit > 0 else { return [] }
    let terms = Self.normalized(query).split(whereSeparator: \.isWhitespace).map(String.init)
    let searchable = terms.isEmpty ? [] : searchableText()
    let makeKey = make.map(Self.normalized)
    let modelKey = model.map(Self.normalized)
    var result: [CatalogVehicle] = []
    let yearIndices = year.map { indicesByYear[$0] ?? [] }
    for offset in 0..<(yearIndices?.count ?? vehicles.count) {
      let index = yearIndices?[offset] ?? offset
      let vehicle = vehicles[index]
      if let makeKey, Self.normalized(vehicle.make) != makeKey { continue }
      if let modelKey, Self.normalized(vehicle.model) != modelKey { continue }
      if !terms.allSatisfy({ searchable[index].contains($0) }) { continue }
      result.append(vehicle)
      if result.count >= limit { break }
    }
    return result
  }

  public func identify(
    vin input: String, referenceYear: Int = Calendar.current.component(.year, from: Date())
  ) -> VINIdentification {
    let vin = input.uppercased().filter { !$0.isWhitespace }
    let characters = Array(vin)
    guard characters.count == 17,
      characters.allSatisfy({ "ABCDEFGHJKLMNPRSTUVWXYZ0123456789".contains($0) })
    else {
      return identification(vin: vin, valid: false, notes: [catalogText("vin.invalid")])
    }
    let yearCodes = Array("ABCDEFGHJKLMNPRSTVWXY123456789")
    guard let yearOffset = yearCodes.firstIndex(of: characters[9]) else {
      return identification(vin: vin, valid: false, notes: [catalogText("vin.invalidYear")])
    }
    let checksumValid = Self.validChecksum(characters)
    let europeanFiller = String(characters[3...5]) == "ZZZ"
    let northAmericanWMI = "12345".contains(characters[0])
    if northAmericanWMI && !checksumValid {
      return identification(
        vin: vin, valid: false, checksum: catalogText("vin.checksumMismatch"),
        notes: [catalogText("vin.checksumMismatch")])
    }
    let checksum =
      europeanFiller
      ? catalogText("vin.checksumNotEncoded")
      : checksumValid ? catalogText("vin.checksumValid") : catalogText("vin.checksumNotVerified")
    let horizon = max(1980, min(9998, referenceYear)) + 1
    var possibleYears = stride(from: 1980 + yearOffset, through: horizon, by: 30).map { $0 }
    let wmi = String(characters.prefix(3))
    let extendedWMI = characters[2] == "9" ? wmi + String(characters[11...13]) : wmi
    guard let databaseURL else {
      return identification(
        vin: vin, valid: true, checksum: checksum, years: possibleYears,
        notes: [catalogText("catalog.unavailable")])
    }
    do {
      let database = try CatalogDatabase(url: databaseURL)
      guard
        let maker = try database.rows(
          """
          SELECT w.id, w.vehicle_type, w.truck_type, w.wmi, m.name AS manufacturer, c.name AS country
          FROM vin_wmi w LEFT JOIN vin_manufacturer m ON w.manufacturer_id=m.id
          LEFT JOIN vin_lookup c ON c.kind='country' AND c.id=CAST(w.country_id AS TEXT)
          WHERE w.wmi=? AND (w.public_date IS NULL OR w.public_date <= ?) LIMIT 1
          """, [extendedWMI, ISO8601DateFormatter().string(from: Date())]
        ).first
      else {
        return identification(
          vin: vin, valid: true, checksum: checksum, years: possibleYears,
          notes: [catalogText("vin.wmiUnknown")])
      }
      let manufacturer = maker["manufacturer"]
      let country = maker["country"]
      let wmiID = maker["id"] ?? ""
      let makes = try database.rows(
        """
        SELECT DISTINCT m.name FROM vin_make m JOIN vin_wmi_make wm ON m.id=wm.make_id WHERE wm.wmi_id=?
        UNION SELECT m.name FROM vin_make m JOIN vin_wmi w ON m.id=w.make_id WHERE w.id=?
        """, [wmiID, wmiID]
      ).compactMap { $0["name"] }
      // Position 7 disambiguation is applied only with a valid North American VIN and a covered vehicle type.
      let carOrLightTruck =
        ["2", "7"].contains(maker["vehicle_type"] ?? "")
        || (maker["vehicle_type"] == "3" && maker["truck_type"] == "1")
      if northAmericanWMI && checksumValid && carOrLightTruck {
        if characters[6].isNumber {
          possibleYears = possibleYears.filter { $0 <= 2009 }
        } else {
          possibleYears = possibleYears.filter { $0 >= 2010 }
        }
      }
      let phaeton = wmi == "WVW" && europeanFiller && String(characters[6...7]) == "3D"
      if phaeton { possibleYears = possibleYears.filter { (2002...2016).contains($0) } }
      let descriptor = String(characters[3...7]) + "|" + String(characters[9...16])
      var matches: [VINDecodedVehicle] = []
      for year in possibleYears {
        if phaeton {
          matches.append(
            .init(
              year: year, make: "Volkswagen", model: "Phaeton", engine: nil, fuel: nil,
              bodyStyle: "Sedan / Saloon",
              metadata: ["Factory code": "3D", "Source": "Volkswagen Classic"]))
          continue
        }
        let patterns = try database.rows(
          """
          SELECT p.element, p.attribute, p.value, p.keys, p.updated, ws.year_from
          FROM vin_wmi_schema ws JOIN vin_schema s ON s.id=ws.schema_id
          JOIN vin_pattern p ON p.schema_id=s.id
          WHERE ws.wmi_id=? AND CAST(? AS INTEGER) BETWEEN ws.year_from AND COALESCE(ws.year_to,2999)
          AND s.pending_qc=0 AND ? GLOB (replace(p.keys,'*','?') || '*')
          ORDER BY ws.year_from DESC, p.updated DESC, p.id
          """, [wmiID, String(year), descriptor])
        let facts = Self.unambiguousFacts(patterns)
        let modelFacts = Self.preferredFacts(patterns.filter { $0["element"] == "28" })
        let modelValues = Array(Set(modelFacts.compactMap { $0["value"] })).sorted()
        if modelValues.isEmpty { continue }
        for model in modelValues {
          let modelID = modelFacts.first { $0["value"] == model }?["attribute"] ?? ""
          let modelMakes = try database.rows(
            "SELECT m.name FROM vin_make m JOIN vin_make_model mm ON mm.make_id=m.id WHERE mm.model_id=?",
            [modelID]
          ).compactMap { $0["name"] }
          let make = modelMakes.count == 1 ? modelMakes[0] : makes.count == 1 ? makes[0] : nil
          var metadata: [String: String] = [:]
          for (element, label) in Self.factLabels where facts[element] != nil {
            metadata[label] = facts[element]
          }
          let engine =
            facts["18"]
            ?? [facts["13"].map { "\($0) L" }, facts["9"].map { "\($0) cylinders" }, facts["64"]]
            .compactMap { $0 }.joined(separator: " · ")
          matches.append(
            .init(
              year: year, make: make, model: model, engine: engine.isEmpty ? nil : engine,
              fuel: facts["24"], bodyStyle: facts["5"], metadata: metadata))
        }
      }
      let matchedYears = Array(Set(matches.map(\.year))).sorted()
      if !matchedYears.isEmpty { possibleYears = matchedYears }
      let modelNames = Set(matches.compactMap(\.model))
      let modelHint = modelNames.count == 1 ? modelNames.first : nil
      let exact = matches.count == 1 && matches[0].make != nil && modelHint != nil
      let candidates = candidateVehicles(matches: matches, makes: makes, years: possibleYears)
      var notes: [String] = []
      if possibleYears.count > 1 { notes.append(catalogText("vin.yearAmbiguous")) }
      if !exact {
        notes.append(catalogText(matches.isEmpty ? "vin.chooseModel" : "vin.modelAmbiguous"))
      }
      if phaeton { notes.append(catalogText("vin.phaetonVariant")) }
      if matches.contains(where: { $0.engine == nil }) {
        notes.append(catalogText("vin.engineUnresolved"))
      }
      return .init(
        vin: vin, isValid: true, checksum: checksum, manufacturer: manufacturer, country: country,
        possibleYears: possibleYears, modelHint: modelHint,
        confidence: exact ? .exactModel : .manufacturer,
        matches: matches, candidates: candidates, notes: notes)
    } catch {
      return identification(
        vin: vin, valid: true, checksum: checksum, years: possibleYears,
        notes: [catalogText("catalog.unavailable")])
    }
  }

  private func candidateVehicles(matches: [VINDecodedVehicle], makes: [String], years: [Int])
    -> [CatalogVehicle]
  {
    // A reference listing date never establishes a vehicle's VIN/model year.
    let candidatePool = years.flatMap { indicesByYear[$0] ?? [] }.map { vehicles[$0] }
      .filter { $0.yearBasis != .marketListing }
    if matches.isEmpty {
      let makeSet = Set(makes.map(Self.normalized))
      return Array(
        candidatePool.filter { makeSet.contains(Self.normalized($0.make)) }
          .prefix(150))
    }
    return Array(
      candidatePool.filter { vehicle in
        matches.contains { match in
          guard match.year == vehicle.year, let make = match.make, let model = match.model,
            Self.normalized(make) == Self.normalized(vehicle.make)
          else { return false }
          let catalogModel = Self.modelKey(vehicle.model)
          let decodedModel = Self.modelKey(model)
          guard catalogModel == decodedModel || catalogModel.hasPrefix(decodedModel + " ") else {
            return false
          }
          if let displacement = match.metadata["Displacement (L)"].flatMap(Double.init),
            let catalogDisplacement = vehicle.engine.split(separator: " ").first.flatMap({
              Double($0)
            }),
            abs(displacement - catalogDisplacement) > 0.15
          {
            return false
          }
          if let cylinders = match.metadata["Cylinders"].flatMap(Int.init),
            let cylinderPart = vehicle.engine.components(separatedBy: " · ").first(where: {
              $0.contains("cylinders")
            }),
            let catalogCylinders = cylinderPart.split(separator: " ").first.flatMap({ Int($0) }),
            cylinders != catalogCylinders
          {
            return false
          }
          if let fuel = match.fuel?.lowercased() {
            if fuel == "diesel" && !vehicle.fuel.lowercased().contains("diesel") { return false }
            if fuel.contains("electric") && !vehicle.fuel.lowercased().contains("electric") {
              return false
            }
            if fuel == "gasoline" && vehicle.fuel.lowercased().contains("diesel") { return false }
          }
          return true
        }
      }.prefix(150))
  }

  private static let factLabels = [
    "5": "Body class", "9": "Cylinders", "10": "Destination market", "13": "Displacement (L)",
    "15": "Drive", "18": "Engine model", "21": "Power (kW)", "24": "Fuel", "31": "Plant city",
    "34": "Series", "37": "Transmission", "38": "Trim", "60": "Wheelbase type",
    "63": "Transmission speeds", "64": "Engine configuration", "75": "Plant country",
    "76": "Plant company", "126": "Electrification",
    "14": "Doors",
    "25": "Gross vehicle weight rating",
    "33": "Number of seats",
    "36": "Steering location",
    "40": "Windows",
    "41": "Axles",
    "42": "Brake system",
    "55": "Curtain airbag locations",
    "56": "Seat cushion airbag locations",
    "61": "Seat rows",
    "62": "Valve train design",
    "65": "Front airbag locations",
    "67": "Fuel delivery",
    "69": "Knee airbag locations",
    "77": "Plant state",
    "79": "Seat belt type",
    "86": "Antilock braking system",
    "99": "Electronic stability control",
    "100": "Traction control",
    "104": "Backup camera",
    "107": "Side airbag locations",
    "119": "Front wheel size (in)",
    "120": "Rear wheel size (in)",
    "135": "Turbocharger",
    "136": "Base price (USD)",
    "139": "Top speed (mph)",
    "146": "Engine manufacturer",
    "170": "Dynamic brake support",
    "172": "Automatic window reversal",
    "174": "Automatic crash notification",
    "176": "Keyless ignition",
    "177": "Daytime running lights",
    "179": "Automatic high beams",
    "180": "Adaptive driving beam",
  ]

  /// Retain the newest applicable schema facts. A tied disagreement stays unresolved.
  private static func preferredFacts(_ rows: [[String: String]]) -> [[String: String]] {
    guard let newestYear = rows.compactMap({ Int($0["year_from"] ?? "") }).max() else { return [] }
    let applicable = rows.filter { Int($0["year_from"] ?? "") == newestYear }
    let newestDate = applicable.compactMap { $0["updated"] }.max() ?? ""
    return applicable.filter { ($0["updated"] ?? "") == newestDate }
  }
  private static func unambiguousFacts(_ rows: [[String: String]]) -> [String: String] {
    var facts: [String: String] = [:]
    for (element, rows) in Dictionary(grouping: rows, by: { $0["element"] ?? "" }) {
      let values = Set(preferredFacts(rows).compactMap { $0["value"] })
      if values.count == 1 { facts[element] = values.first }
    }
    return facts
  }
  private func identification(
    vin: String, valid: Bool, checksum: String = "", years: [Int] = [], notes: [String]
  ) -> VINIdentification {
    .init(
      vin: vin, isValid: valid, checksum: checksum, manufacturer: nil, country: nil,
      possibleYears: years,
      modelHint: nil, confidence: .unknown, matches: [], candidates: [], notes: notes)
  }
  private static func normalized(_ value: String) -> String {
    value.folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
  private static func modelKey(_ value: String) -> String {
    normalized(value).replacingOccurrences(of: "-", with: " ").split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
  }
  private static func vehicleRow(_ row: [String: String], qualifiers cache: inout [String: [String]], decoder: JSONDecoder) -> CatalogVehicle? {
    guard let id = row["id"], let make = row["make"], let model = row["model"],
      let year = Int(row["year"] ?? "")
    else { return nil }
    let raw = row["qualifiers"] ?? "[]"
    let qualifiers: [String]
    if let known = cache[raw] { qualifiers = known }
    else {
      qualifiers = (try? decoder.decode([String].self, from: Data(raw.utf8))) ?? []
      cache[raw] = qualifiers
    }
    return .init(
      id: id, make: make, model: model, year: year, engine: row["engine"] ?? "",
      fuel: row["fuel"] ?? "",
      transmission: row["transmission"] ?? "", drive: row["drive"] ?? "",
      bodyStyle: row["body_style"] ?? "",
      source: row["source"] ?? "", qualifiers: qualifiers, generation: row["generation"],
      region: row["region"] ?? "")
  }
  private static func validChecksum(_ vin: [Character]) -> Bool {
    let map: [Character: Int] = [
      "0": 0, "1": 1, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6, "7": 7, "8": 8, "9": 9,
      "A": 1, "B": 2, "C": 3, "D": 4, "E": 5, "F": 6, "G": 7, "H": 8,
      "J": 1, "K": 2, "L": 3, "M": 4, "N": 5, "P": 7, "R": 9,
      "S": 2, "T": 3, "U": 4, "V": 5, "W": 6, "X": 7, "Y": 8, "Z": 9,
    ]
    let weights = [8, 7, 6, 5, 4, 3, 2, 10, 0, 9, 8, 7, 6, 5, 4, 3, 2]
    let remainder = zip(vin, weights).reduce(0) { $0 + (map[$1.0] ?? 0) * $1.1 } % 11
    return vin[8] == (remainder == 10 ? "X" : Character(String(remainder)))
  }
}

private func catalogText(_ key: String) -> String { L10n.text(key, table: "VehicleCatalog") }

private enum CatalogDatabaseError: LocalizedError {
  case unavailable
  case query(String)
  var errorDescription: String? {
    switch self {
    case .unavailable: catalogText("catalog.unavailable")
    case .query(let message): message
    }
  }
}

/// Each operation owns its read-only connection so concurrent search/identification cannot share a statement.
private final class CatalogDatabase {
  private var connection: OpaquePointer?
  init(url: URL) throws {
    guard
      sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        == SQLITE_OK
    else {
      if let connection { sqlite3_close(connection) }
      connection = nil
      throw CatalogDatabaseError.unavailable
    }
    sqlite3_busy_timeout(connection, 1000)
  }
  deinit { sqlite3_close(connection) }
  func rows(_ sql: String, _ parameters: [String] = []) throws -> [[String: String]] {
    try rows(sql, parameters) { $0 }
  }
  func rows<T>(_ sql: String, _ parameters: [String] = [], transform: ([String: String]) -> T?) throws -> [T] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
      throw failure()
    }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in parameters.enumerated() {
      guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, transient) == SQLITE_OK else {
        throw failure()
      }
    }
    let columns = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
    var result: [T] = []
    var status = sqlite3_step(statement)
    while status == SQLITE_ROW {
      var row = Dictionary<String, String>(minimumCapacity: columns.count)
      for (index, name) in columns.enumerated() {
        guard let value = sqlite3_column_text(statement, Int32(index)) else { continue }
        row[name] = String(cString: value)
      }
      if let value = transform(row) { result.append(value) }
      status = sqlite3_step(statement)
    }
    guard status == SQLITE_DONE else { throw failure() }
    return result
  }
  private func failure() -> CatalogDatabaseError {
    .query(
      connection.map { String(cString: sqlite3_errmsg($0)) } ?? catalogText("catalog.unavailable"))
  }
}
