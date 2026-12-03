import Foundation

/// Converts a Torque Pro "extended PID" list (CSV) into a definition pack.
///
/// Community lists in this format exist for most makes. Only read requests are taken over,
/// and only equations that are a plain scaled number from adjacent bytes or one bit. Everything else is
/// reported as skipped, never guessed.
public enum TorqueImport {
  public struct Result: Sendable {
    public let pack: BrandPack
    /// One line per row that could not be converted, with the reason.
    public let skipped: [String]
  }

  public enum Failure: LocalizedError, Equatable, Sendable {
    case notAList
    case nothingConvertible(Int)
    public var errorDescription: String? {
      switch self {
      case .notAList: L10n.text("The file is not a Torque extended PID list.")
      case .nothingConvertible(let rows):
        L10n.format("None of the %d rows could be converted. Only plain scaled values on 11-bit CAN are supported.", rows)
      }
    }
  }

  public static func pack(from data: Data, fileName: String) throws -> Result {
    guard data.count <= 4 * 1024 * 1024, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    else { throw Failure.notAList }
    let rows = parseCSV(text)
    guard let header = rows.first?.map({ $0.lowercased().replacingOccurrences(of: " ", with: "") }),
      let nameColumn = header.firstIndex(of: "name"), let pidColumn = header.firstIndex(of: "modeandpid"),
      let equationColumn = header.firstIndex(of: "equation")
    else { throw Failure.notAList }
    let shortColumn = header.firstIndex(of: "shortname")
    let unitColumn = header.firstIndex(of: "units")
    let headerColumn = header.firstIndex(of: "header")

    var modules: [UInt16: [[String: Any]]] = [:]
    var order: [UInt16] = []
    var skipped: [String] = []
    var used = Set<String>()
    let body = rows.dropFirst().prefix(4000)
    for row in body {
      func cell(_ index: Int?) -> String {
        guard let index, index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespaces)
      }
      let name = cell(nameColumn)
      guard !name.isEmpty || !cell(pidColumn).isEmpty else { continue }
      func skip(_ reason: String) { skipped.append("\(name.isEmpty ? cell(pidColumn) : name): \(reason)") }

      var request = cell(pidColumn).uppercased().replacingOccurrences(of: " ", with: "")
      if request.hasPrefix("0X") { request.removeFirst(2) }
      guard let bytes = HexBytes(text: request)?.bytes, bytes.count >= 2 else {
        skip("request is not hexadecimal")
        continue
      }
      let identifier: [UInt8]
      switch (bytes[0], bytes.count) {
      case (0x22, 3): identifier = Array(bytes[1...])
      case (0x21, 2): identifier = [bytes[1]]
      default:
        skip("only services 22 (two-byte record) and 21 (one-byte identifier) are read")
        continue
      }
      var headerText = cell(headerColumn).uppercased()
      if headerText.hasPrefix("0X") { headerText.removeFirst(2) }
      let address: UInt16
      if headerText.isEmpty || headerText == "AUTO" {
        address = 0x7E0
      } else if let value = UInt16(headerText, radix: 16), AdapterCommandPolicy.diagnosticRequestIDs.contains(value), value != 0x7DF,
        AdapterCommandPolicy.diagnosticRequestIDs.contains(value + 8)
      {
        address = value
      } else {
        skip("header \(headerText) is not an 11-bit diagnostic request identifier")
        continue
      }
      let field: Field
      do { field = try Equation.field(cell(equationColumn)) } catch let error as Equation.Unsupported {
        skip(error.reason)
        continue
      }
      var id = slug(cell(shortColumn).isEmpty ? name : cell(shortColumn))
      if id.isEmpty { id = "value" }
      var unique = id
      var counter = 2
      while !used.insert("\(address):\(unique)").inserted {
        unique = "\(id)-\(counter)"
        counter += 1
      }
      var parameter: [String: Any] = [
        "id": unique, "name": ["en": name.isEmpty ? unique : String(name.prefix(80))], "did": HexBytes(identifier).text,
        "offset": field.offset, "length": field.length,
      ]
      if let bit = field.bit {
        parameter["bitOffset"] = bit
        parameter["bitLength"] = 1
        parameter["values"] = ["0": ["en": "Off", "de": "Aus"], "1": ["en": "On", "de": "Ein"]]
      }
      if field.signed { parameter["signed"] = true }
      if field.scale != 1 { parameter["scale"] = field.scale }
      if field.bias != 0 { parameter["bias"] = field.bias }
      if field.scale != field.scale.rounded() || field.bias != field.bias.rounded() { parameter["decimals"] = 2 }
      let unit = cell(unitColumn)
      if !unit.isEmpty { parameter["unit"] = String(unit.prefix(12)) }
      if modules[address] == nil { order.append(address) }
      modules[address, default: []].append(parameter)
    }
    guard !modules.isEmpty else { throw Failure.nothingConvertible(body.count) }
    let packID = "torque-" + (slug(fileName).isEmpty ? "list" : slug(fileName))
    let document: [String: Any] = [
      "id": packID, "name": String(fileName.prefix(80)), "version": 1, "verified": false,
      "source": "Imported from a Torque Pro extended PID list. The response identifier is assumed to be the request identifier plus 8.",
      "modules": order.map { address in
        [
          "id": String(format: "%03X", address), "name": ["en": String(format: "Module %03X", address)],
          "request": String(format: "%04X", address), "response": String(format: "%04X", address + 8),
          "parameters": modules[address] ?? [],
        ] as [String: Any]
      },
    ]
    let pack = try BrandPack.decode(try JSONSerialization.data(withJSONObject: document), trusted: false)
    return Result(pack: pack, skipped: skipped)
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
    return String(result.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40))
  }

  /// RFC 4180 fields with quoted commas, quotes and line breaks.
  static func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var iterator = text.makeIterator()
    var pending = iterator.next()
    while let character = pending {
      pending = iterator.next()
      if quoted {
        if character == "\"" {
          if pending == "\"" {
            field.append("\"")
            pending = iterator.next()
          } else {
            quoted = false
          }
        } else {
          field.append(character)
        }
      } else if character == "\"" {
        quoted = true
      } else if character == "," {
        row.append(field)
        field = ""
      } else if character == "\n" || character == "\r\n" || character == "\r" {
        row.append(field)
        field = ""
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        row = []
      } else {
        field.append(character)
      }
    }
    row.append(field)
    if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
    return rows
  }

  struct Field: Equatable {
    let offset: Int
    let length: Int
    let signed: Bool
    let scale: Double
    let bias: Double
    /// Set for a single-bit test such as `{A:3}`, counted from the least significant bit.
    var bit: Int? = nil
  }

  /// Torque equations name response bytes A, B, C … Z, AA, AB … An equation converts when it
  /// reduces to `scale × (big-endian number from adjacent bytes) + bias`.
  enum Equation {
    struct Unsupported: Error { let reason: String }

    private struct Affine {
      var coefficients: [Int: Double] = [:]
      var constant: Double = 0
      var signed: Set<Int> = []
      var isConstant: Bool { coefficients.isEmpty }
    }
    private enum Token: Equatable {
      case number(Double), name(String), symbol(Character)
    }

    static func field(_ text: String) throws -> Field {
      // `{A:3}` on its own is bit 3 of byte A. Combined with arithmetic it is not converted.
      let compact = text.uppercased().filter { !$0.isWhitespace }
      if compact.hasPrefix("{"), compact.hasSuffix("}"), !compact.dropFirst().dropLast().contains("{") {
        let parts = compact.dropFirst().dropLast().split(separator: ":")
        if parts.count == 2, let index = byteIndex(String(parts[0])), let bit = Int(parts[1]), (0...7).contains(bit) {
          return Field(offset: index, length: 1, signed: false, scale: 1, bias: 0, bit: bit)
        }
        throw Unsupported(reason: "bit test is not of the form {A:0}")
      }
      var parser = Parser(tokens: try tokenize(text))
      let value = try parser.expression()
      guard parser.position == parser.tokens.count else { throw Unsupported(reason: "equation has trailing text") }
      let indices = value.coefficients.keys.sorted()
      guard let first = indices.first, let last = indices.last else { throw Unsupported(reason: "equation uses no response byte") }
      let length = last - first + 1
      guard indices.count == length, length <= 4 else { throw Unsupported(reason: "bytes are not adjacent or span more than four") }
      let scale = value.coefficients[last] ?? 0
      guard scale != 0, scale.isFinite, value.constant.isFinite else { throw Unsupported(reason: "equation has no usable scale") }
      for (position, index) in indices.enumerated() {
        let expected = scale * pow(256, Double(length - 1 - position))
        guard let actual = value.coefficients[index], abs(actual - expected) <= abs(expected) * 1e-9 else {
          throw Unsupported(reason: "bytes are not combined as one big-endian number")
        }
      }
      guard value.signed.isEmpty || value.signed == [first] else { throw Unsupported(reason: "only the first byte can carry the sign") }
      return Field(offset: first, length: length, signed: !value.signed.isEmpty, scale: scale, bias: value.constant)
    }

    private static func tokenize(_ text: String) throws -> [Token] {
      var tokens: [Token] = []
      let characters = Array(text)
      var index = 0
      guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw Unsupported(reason: "empty equation") }
      while index < characters.count {
        let character = characters[index]
        if character.isWhitespace {
          index += 1
        } else if character.isNumber || character == "." {
          var end = index
          while end < characters.count, characters[end].isNumber || characters[end] == "." { end += 1 }
          guard let number = Double(String(characters[index..<end])) else { throw Unsupported(reason: "unreadable number") }
          tokens.append(.number(number))
          index = end
        } else if character.isLetter {
          var end = index
          while end < characters.count, characters[end].isLetter || characters[end].isNumber { end += 1 }
          tokens.append(.name(String(characters[index..<end]).uppercased()))
          index = end
        } else if "+-*/()<:,".contains(character) {
          tokens.append(.symbol(character))
          index += 1
        } else {
          // Bit tests, masks, lookups and references to other PIDs are not plain scaled numbers.
          throw Unsupported(reason: "equation uses '\(character)', which is not a plain scaled value")
        }
      }
      return tokens
    }

    private static func byteIndex(_ name: String) -> Int? {
      let letters = Array(name.unicodeScalars)
      guard letters.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else { return nil }
      switch letters.count {
      case 1: return Int(letters[0].value) - 65
      case 2: return (Int(letters[0].value) - 64) * 26 + Int(letters[1].value) - 65
      default: return nil
      }
    }

    private struct Parser {
      let tokens: [Token]
      var position = 0

      private var current: Token? { position < tokens.count ? tokens[position] : nil }
      private mutating func take(_ symbol: Character) -> Bool {
        guard current == .symbol(symbol) else { return false }
        position += 1
        return true
      }

      /// Shifts bind loosest, as written in community lists: `(A<8)+B`.
      mutating func expression() throws -> Affine {
        var left = try sum()
        while take("<") {
          _ = take("<")  // "<<" and "<" both mean shift left
          let right = try sum()
          guard right.isConstant, right.constant == right.constant.rounded(), (0...24).contains(right.constant) else {
            throw Unsupported(reason: "shift amount is not a small whole number")
          }
          left = scale(left, by: pow(2, right.constant))
        }
        return left
      }

      private mutating func sum() throws -> Affine {
        var left = try product()
        while true {
          if take("+") {
            left = combine(left, try product(), sign: 1)
          } else if take("-") {
            left = combine(left, try product(), sign: -1)
          } else {
            return left
          }
        }
      }

      private mutating func product() throws -> Affine {
        var left = try unary()
        while true {
          if take("*") {
            let right = try unary()
            if right.isConstant {
              left = scale(left, by: right.constant)
            } else if left.isConstant {
              left = scale(right, by: left.constant)
            } else {
              throw Unsupported(reason: "equation multiplies two response bytes")
            }
          } else if take("/") {
            let right = try unary()
            guard right.isConstant, right.constant != 0 else { throw Unsupported(reason: "equation divides by a response byte or zero") }
            left = scale(left, by: 1 / right.constant)
          } else {
            return left
          }
        }
      }

      private mutating func unary() throws -> Affine {
        if take("-") { return scale(try unary(), by: -1) }
        if take("+") { return try unary() }
        return try primary()
      }

      private mutating func primary() throws -> Affine {
        guard let token = current else { throw Unsupported(reason: "equation ends unexpectedly") }
        position += 1
        switch token {
        case .number(let value): return Affine(constant: value)
        case .symbol("("):
          let inner = try expression()
          guard take(")") else { throw Unsupported(reason: "missing closing bracket") }
          return inner
        case .name(let name):
          if current == .symbol("(") {
            position += 1
            defer { _ = take(")") }
            switch name {
            case "SIGNED":
              var inner = try expression()
              guard inner.coefficients.count == 1, inner.constant == 0, let index = inner.coefficients.keys.first, inner.coefficients[index] == 1 else {
                throw Unsupported(reason: "Signed() must wrap one response byte")
              }
              inner.signed = [index]
              return inner
            case "INT16", "INT24", "INT32":
              guard case .name(let high)? = current, let first = byteIndex(high) else { throw Unsupported(reason: "\(name)() needs response bytes") }
              position += 1
              guard take(":"), case .name(let low)? = current, let last = byteIndex(low) else { throw Unsupported(reason: "\(name)() needs a byte range") }
              position += 1
              let length = name == "INT16" ? 2 : (name == "INT24" ? 3 : 4)
              guard last - first + 1 == length else { throw Unsupported(reason: "\(name)() range has the wrong width") }
              var value = Affine()
              for offset in 0..<length { value.coefficients[first + offset] = pow(256, Double(length - 1 - offset)) }
              value.signed = [first]
              return value
            default: throw Unsupported(reason: "function \(name)() is not a plain scaled value")
            }
          }
          guard let index = byteIndex(name), index < 4000 else { throw Unsupported(reason: "'\(name)' is not a response byte") }
          return Affine(coefficients: [index: 1])
        default: throw Unsupported(reason: "unexpected symbol in equation")
        }
      }

      private func scale(_ value: Affine, by factor: Double) -> Affine {
        Affine(coefficients: value.coefficients.mapValues { $0 * factor }, constant: value.constant * factor, signed: value.signed)
      }
      private func combine(_ left: Affine, _ right: Affine, sign: Double) -> Affine {
        var result = left
        for (index, coefficient) in right.coefficients { result.coefficients[index, default: 0] += sign * coefficient }
        result.coefficients = result.coefficients.filter { $0.value != 0 }
        result.constant += sign * right.constant
        result.signed.formUnion(right.signed)
        return result
      }
    }
  }
}
