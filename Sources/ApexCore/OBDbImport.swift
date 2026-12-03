import Foundation

/// Converts an OBDb signal set (github.com/OBDb, `signalsets/v3/*.json`, CC BY-SA 4.0) into a
/// definition pack. Only read commands on 11-bit CAN are taken over, and only signals that are
/// numbers, bit fields or enumerations within four adjacent bytes. Everything else is counted as
/// skipped, never approximated.
public enum OBDbImport {
  public static let credit =
    "Vehicle signal definitions from the OBDb (https://github.com/OBDb), by OBDb contributors, licensed under CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/)."

  public struct Result: Sendable {
    public let pack: BrandPack
    public let converted: Int
    public let skipped: Int
  }

  private struct SignalSet: Decodable {
    struct ECU: Decodable {
      let hdr: String?
      let type: String?
    }
    struct Command: Decodable {
      let hdr: String?
      let rax: String?
      let eax: String?
      let cmd: [String: String]?
      let signals: [Signal]?
    }
    struct Signal: Decodable {
      let id: String?
      let name: String?
      let fmt: Format?
    }
    struct Format: Decodable {
      let bix: Int?
      let len: Int?
      let blsb: Bool?
      let sign: Bool?
      let mul: Double?
      let div: Double?
      let add: Double?
      let min: Double?
      let max: Double?
      let unit: String?
      let map: [String: Label]?
    }
    /// An enumeration entry: `{"description": "...", "value": "CODE"}` or a bare string.
    struct Label: Decodable {
      let text: String
      init(from decoder: any Decoder) throws {
        struct Entry: Decodable {
          let description: String?
          let value: String?
        }
        if let entry = try? Entry(from: decoder), let text = entry.description ?? entry.value {
          self.text = text
        } else {
          self.text = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        }
      }
    }
    let ecu: [ECU]?
    let commands: [Command]
  }

  /// True for JSON whose top level has `commands` and no `modules`.
  public static func looksLikeSignalSet(_ data: Data) -> Bool {
    struct Probe: Decodable {
      struct Item: Decodable { init(from decoder: any Decoder) throws {} }
      let commands: [Item]?
      let modules: [Item]?
    }
    guard let probe = try? JSONDecoder().decode(Probe.self, from: data) else { return false }
    return probe.commands != nil && probe.modules == nil
  }

  private static let units: [String: String] = [
    "percent": "%", "volts": "V", "millivolts": "mV", "amps": "A", "milliamps": "mA", "celsius": "°C", "fahrenheit": "°F",
    "kilometersPerHour": "km/h", "milesPerHour": "mph", "kilometers": "km", "miles": "mi", "meters": "m", "centimeters": "cm",
    "millimeters": "mm", "kilowattHours": "kWh", "wattHours": "Wh", "kilowatts": "kW", "watts": "W", "rpm": "rpm", "psi": "psi",
    "bar": "bar", "bars": "bar", "kilopascal": "kPa", "seconds": "s", "milliseconds": "ms", "minutes": "min", "hours": "h",
    "degrees": "°", "radians": "rad", "liters": "l", "gallons": "gal", "newtonMeters": "Nm", "ampereHours": "Ah", "ohms": "Ω",
    "milliohms": "mΩ", "kiloohms": "kΩ", "megaohms": "MΩ", "gramsPerSecond": "g/s", "kilogramsPerHour": "kg/h", "hertz": "Hz",
    "kilograms": "kg", "metersPerSecondSquared": "m/s²", "metersPerSecond": "m/s", "gravity": "g", "litersPerHour": "l/h",
    "gramsPerLiter": "g/l",
  ]
  /// Two-state units name their states in value order: "offon" is 0 = off, 1 = on.
  private static let states: [String: [(en: String, de: String)]] = [
    "offon": [("Off", "Aus"), ("On", "Ein")], "onoff": [("On", "Ein"), ("Off", "Aus")],
    "noyes": [("No", "Nein"), ("Yes", "Ja")], "yesno": [("Yes", "Ja"), ("No", "Nein")],
  ]

  public static func pack(from data: Data, fileName: String) throws -> Result {
    guard data.count <= 8 * 1024 * 1024, let set = try? JSONDecoder().decode(SignalSet.self, from: data) else {
      throw BrandPackError.invalid("not an OBDb signal set")
    }
    var roles: [UInt16: String] = [:]
    for ecu in set.ecu ?? [] {
      if let header = ecu.hdr.flatMap({ UInt16($0, radix: 16) }), let type = ecu.type { roles[header] = type }
    }
    var modules: [UInt16: (response: UInt16, parameters: [[String: Any]])] = [:]
    var order: [UInt16] = []
    var used = Set<String>()
    var converted = 0
    var skipped = 0
    for command in set.commands {
      let signals = command.signals ?? []
      guard command.eax == nil, let headerText = command.hdr, headerText.count == 3, let request = UInt16(headerText, radix: 16),
        AdapterCommandPolicy.diagnosticRequestIDs.contains(request), request != 0x7DF,
        let entry = command.cmd?.first, command.cmd?.count == 1
      else {
        skipped += signals.count
        continue
      }
      let response = command.rax.flatMap { UInt16($0, radix: 16) } ?? request + 8
      guard AdapterCommandPolicy.diagnosticRequestIDs.contains(response), response != request,
        let identifier = HexBytes(text: entry.value)?.bytes,
        (entry.key == "22" && identifier.count == 2) || (entry.key == "21" && identifier.count == 1)
      else {
        skipped += signals.count
        continue
      }
      // One module has one response identifier here; a second one for the same request is left out.
      if let existing = modules[request], existing.response != response {
        skipped += signals.count
        continue
      }
      for signal in signals {
        // OBDb numbers bits from the most significant bit of the first payload byte, and a value's
        // bits form one big-endian number. OBDVektor reads the bytes that contain it and shifts.
        guard let format = signal.fmt, let bits = format.len, bits >= 1, (format.div ?? 1) != 0 else {
          skipped += 1
          continue
        }
        let bit = format.bix ?? 0
        let firstByte = bit / 8
        let byteCount = (bit + bits - 1) / 8 - firstByte + 1
        let aligned = bit % 8 == 0 && bits % 8 == 0
        // Little-endian is taken over only for whole bytes; OBDb reverses bytes before picking bits.
        guard bit >= 0, byteCount <= 4, !(format.blsb == true && bits > 8 && !aligned) else {
          skipped += 1
          continue
        }
        let scale = (format.mul ?? 1) / (format.div ?? 1)
        let bias = format.add ?? 0
        guard scale != 0, scale.isFinite, bias.isFinite else {
          skipped += 1
          continue
        }
        var id = slug(signal.id ?? signal.name ?? "value")
        if id.isEmpty { id = "value" }
        var unique = id
        var counter = 2
        while !used.insert("\(request):\(unique)").inserted {
          unique = "\(id)-\(counter)"
          counter += 1
        }
        var parameter: [String: Any] = [
          "id": unique, "name": ["en": String((signal.name ?? signal.id ?? unique).prefix(90))], "did": HexBytes(identifier).text,
          "offset": firstByte, "length": byteCount,
        ]
        if !aligned {
          parameter["bitOffset"] = byteCount * 8 - (bit - firstByte * 8) - bits
          parameter["bitLength"] = bits
        } else if format.blsb == true, bits > 8 {
          parameter["littleEndian"] = true
        }
        if format.sign == true, bits > 1 { parameter["signed"] = true }
        if let map = format.map, !map.isEmpty {
          parameter["values"] = Dictionary(uniqueKeysWithValues: map.prefix(256).map { ($0.key, ["en": String($0.value.text.prefix(60))] as [String: String]) })
        } else if let pair = format.unit.flatMap({ states[$0] }), bits <= 8 {
          parameter["values"] = ["0": ["en": pair[0].en, "de": pair[0].de], "1": ["en": pair[1].en, "de": pair[1].de]]
        } else {
          if scale != 1 { parameter["scale"] = scale }
          if bias != 0 { parameter["bias"] = bias }
          if scale != scale.rounded() || bias != bias.rounded() { parameter["decimals"] = scale.magnitude < 0.05 ? 3 : (scale.magnitude < 0.5 ? 2 : 1) }
          if let unit = format.unit, !["scalar", "unknown", "hex"].contains(unit), states[unit] == nil {
            parameter["unit"] = units[unit] ?? String(unit.prefix(12))
          }
          // OBDb's lower bound defaults to zero.
          if let high = format.max, high.isFinite, (format.min ?? 0).isFinite, high > (format.min ?? 0) {
            parameter["expectedMin"] = format.min ?? 0
            parameter["expectedMax"] = high
          }
        }
        if modules[request] == nil {
          order.append(request)
          modules[request] = (response, [])
        }
        modules[request]?.parameters.append(parameter)
        converted += 1
      }
    }
    guard converted > 0 else { throw BrandPackError.invalid("no signal can be read on 11-bit CAN") }
    let title = fileName.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
    let document: [String: Any] = [
      "id": "obdb-" + (slug(fileName).isEmpty ? "vehicle" : slug(fileName)), "name": String(title.prefix(80)), "version": 1, "verified": false,
      "vehicleSpecific": true,
      "source": "Imported from a local signal set. For files obtained from the OBDb: " + credit + " Converted on load: \(converted) values taken over, \(skipped) left out because they are not reachable or do not fit four adjacent bytes.",
      "modules": order.map { request in
        [
          "id": String(format: "%03X", request), "name": ["en": roleName(roles[request]) ?? String(format: "Module %03X", request)],
          "request": String(format: "%04X", request), "response": String(format: "%04X", modules[request]?.response ?? request + 8),
          "parameters": modules[request]?.parameters ?? [],
        ] as [String: Any]
      },
    ]
    let pack = try BrandPack.decode(try JSONSerialization.data(withJSONObject: document), trusted: false)
    return Result(pack: pack, converted: converted, skipped: skipped)
  }

  private static func roleName(_ role: String?) -> String? {
    guard let role, !role.isEmpty else { return nil }
    var words = ""
    for character in role {
      if character.isUppercase, !words.isEmpty { words.append(" ") }
      words.append(character)
    }
    return words.prefix(1).uppercased() + words.dropFirst().lowercased()
  }

  private static func slug(_ text: String) -> String {
    var result = ""
    for character in text.lowercased() {
      if character.isASCII, character.isLetter || character.isNumber {
        result.append(character)
      } else if !result.isEmpty, result.last != "-" {
        result.append("-")
      }
    }
    return String(result.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(48))
  }
}
