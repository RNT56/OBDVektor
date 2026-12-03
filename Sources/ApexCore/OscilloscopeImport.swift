import Foundation

public enum WaveformFileFormat: String, Codable, Sendable, CaseIterable {
  case picoScope, rigol, siglent, generic

  public var title: String {
    switch self {
    case .picoScope: "PicoScope CSV"
    case .rigol: "Rigol CSV"
    case .siglent: "Siglent CSV"
    case .generic: "CSV"
    }
  }
}

/// Reads oscilloscope text exports. Every dialect ends in the same table of numeric rows; they
/// differ in how the header describes channels, units and the time base.
public enum WaveformImporter {
  public static let maximumFileSize = 512 * 1024 * 1024
  public static let maximumRows = 20_000_000
  private static let previewLines = 64

  public static func load(_ url: URL) throws -> Waveform {
    let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard size <= maximumFileSize else { throw ScopeError.tooLarge }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    return try parse(data, name: url.lastPathComponent, capturedAt: date)
  }

  /// The dialect of a text export, or nil when the data is not a table of numbers at all.
  public static func detect(_ data: Data) -> WaveformFileFormat? {
    guard let bytes = text(data) else { return nil }
    return bytes.withUnsafeBufferPointer { buffer in
      let preview = previewLines(buffer)
      guard let layout = Layout(preview) else { return nil }
      return detect(preview, layout: layout)
    }
  }

  public static func parse(_ data: Data, name: String, format: WaveformFileFormat? = nil,
                           capturedAt: Date = Date()) throws -> Waveform {
    guard data.count <= maximumFileSize else { throw ScopeError.tooLarge }
    guard let bytes = text(data) else { throw ScopeError.unrecognizedFile }
    return try bytes.withUnsafeBufferPointer { buffer in
      let preview = previewLines(buffer)
      guard let layout = Layout(preview) else { throw ScopeError.unrecognizedFile }
      let format = format ?? detect(preview, layout: layout)
      let header = preview.prefix(layout.headerLines).map { layout.fields($0) }
      let table = try readTable(buffer, layout: layout)
      let description = try describe(format, header: header, table: table)
      guard table.columns.count >= 1, table.rows >= 2 else { throw ScopeError.noSamples }
      guard description.interval > 0, description.interval.isFinite, description.start.isFinite else { throw ScopeError.noTimeAxis }
      let channels = table.columns.enumerated().map { index, samples in
        let (clean, clipped) = finite(samples)
        return WaveformChannel(
          name: label(description.names[safe: index]) ?? scopeFormat("Channel %d", index + 1),
          unit: label(description.units[safe: index]) ?? "",
          sampleInterval: description.interval, startTime: description.start,
          samples: clean, overRangeCount: clipped).bounded()
      }
      let title = (name as NSString).deletingPathExtension
      let source = [format.title, description.model, name].compactMap { label($0) }.joined(separator: " · ")
      return Waveform(title: label(title) ?? format.title, channels: channels, source: source, capturedAt: capturedAt)
    }
  }

  // MARK: Text and layout

  /// UTF-8 bytes of the file, or nil for data that is clearly not text. Exports from Windows
  /// tools arrive as UTF-8, UTF-16 with a byte order mark, or an 8-bit code page; only the
  /// header can contain non-ASCII characters, and its handling tolerates a lost "µ".
  private static func text(_ data: Data) -> [UInt8]? {
    guard !data.isEmpty else { return nil }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      guard let string = String(data: data, encoding: .utf16) else { return nil }
      return Array(string.utf8)
    }
    let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? [UInt8](data.dropFirst(3)) : [UInt8](data)
    let probe = bytes.prefix(4096)
    let control = probe.filter { $0 < 9 || ($0 > 13 && $0 < 32) }.count
    return control == 0 ? bytes : nil
  }

  private static func previewLines(_ buffer: UnsafeBufferPointer<UInt8>) -> [String] {
    var lines: [String] = []
    var position = 0
    while lines.count < previewLines, let line = nextLine(buffer, &position) {
      lines.append(String(decoding: UnsafeBufferPointer(rebasing: buffer[line.prefix(4096)]), as: UTF8.self))
    }
    return lines
  }

  /// The next line without its terminator, or nil at the end. Handles LF, CRLF and lone CR.
  private static func nextLine(_ buffer: UnsafeBufferPointer<UInt8>, _ position: inout Int) -> Range<Int>? {
    guard position < buffer.count else { return nil }
    let start = position
    while position < buffer.count, buffer[position] != 10, buffer[position] != 13 { position += 1 }
    let end = position
    if position < buffer.count {
      if buffer[position] == 13, position + 1 < buffer.count, buffer[position + 1] == 10 { position += 2 } else { position += 1 }
    }
    return start..<end
  }

  struct Layout {
    var delimiter: UInt8
    var decimalComma: Bool
    /// Preview lines before the first numeric row.
    var headerLines: Int

    init?(_ preview: [String]) {
      // The last preview lines are the most likely to be data rather than header.
      let sample = preview.suffix(8).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      guard !sample.isEmpty else { return nil }
      func count(_ character: Character) -> Int { sample.reduce(0) { $0 + $1.filter { $0 == character }.count } }
      if count("\t") > 0 { delimiter = 9 } else if count(";") > 0 { delimiter = 59 } else if count(",") > 0 { delimiter = 44 } else { delimiter = 32 }
      decimalComma = delimiter != 44 && count(",") > 0
      headerLines = 0
      guard let first = preview.firstIndex(where: { isNumeric($0) }) else { return nil }
      headerLines = first
    }

    func fields(_ line: String) -> [String] {
      var parts = line.split(separator: Character(UnicodeScalar(delimiter)), omittingEmptySubsequences: delimiter == 32)
        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")) }
      while parts.last?.isEmpty == true { parts.removeLast() }
      return parts
    }

    /// A data row: at least two cells and every non-empty one is a number.
    func isNumeric(_ line: String) -> Bool {
      let cells = fields(line)
      guard cells.count >= 2 else { return false }
      return cells.allSatisfy { cell in
        cell.isEmpty || Array(cell.utf8).withUnsafeBufferPointer { number($0, 0..<$0.count, decimalComma: decimalComma) != nil }
      }
    }
  }

  private static func detect(_ preview: [String], layout: Layout) -> WaveformFileFormat {
    let header = preview.prefix(layout.headerLines).map { layout.fields($0) }
    let keys = header.compactMap { $0.first?.lowercased() }
    if keys.contains(where: { $0.hasPrefix("record length") || $0.hasPrefix("sample interval") || $0.hasPrefix("vertical units") }) {
      return .siglent
    }
    let cells = header.flatMap { $0 }.map { $0.lowercased() }
    if cells.contains("increment") && cells.contains("start") || cells.contains(where: { $0.hasPrefix("tinc") }) { return .rigol }
    let rows = header.filter { !$0.isEmpty }
    if rows.count >= 2, let units = rows.last, units.count >= 2, units.allSatisfy({ $0.hasPrefix("(") && $0.hasSuffix(")") }) {
      return .picoScope
    }
    return .generic
  }

  // MARK: Numeric table

  struct Table {
    /// The first column, kept only as what the time base needs.
    var firstTime = 0.0
    var lastTime = 0.0
    var rows = 0
    var columns: [[Float]] = []
  }

  private static func readTable(_ buffer: UnsafeBufferPointer<UInt8>, layout: Layout) throws -> Table {
    var position = 0
    for _ in 0..<layout.headerLines { _ = nextLine(buffer, &position) }
    var table = Table()
    var rejected = 0
    var values: [Double] = []
    while let line = nextLine(buffer, &position) {
      if table.rows & 0xFFFF == 0 { try Task.checkCancellation() }
      values.removeAll(keepingCapacity: true)
      var valid = true, cell = line.lowerBound, blank = true
      var index = line.lowerBound
      while index <= line.upperBound {
        if index == line.upperBound || buffer[index] == layout.delimiter {
          if let value = number(buffer, cell..<index, decimalComma: layout.decimalComma) {
            values.append(value)
            blank = false
          } else if isBlank(buffer, cell..<index) {
            // Space-separated files pad with runs of blanks; elsewhere an empty cell is a gap.
            if layout.delimiter != 32 { values.append(.nan) }
          } else {
            valid = false
            break
          }
          cell = index + 1
        }
        index += 1
      }
      if valid && blank { continue }
      while values.last?.isNaN == true { values.removeLast() }
      if table.columns.isEmpty, valid, values.count >= 2 {
        guard values.count - 1 <= Waveform.maximumChannels else { throw ScopeError.unrecognizedFile }
        table.columns = Array(repeating: [], count: values.count - 1)
        table.firstTime = values[0]
      }
      // A stray footer or a damaged row is skipped; a file that is mostly such rows is not a capture.
      guard valid, values.count >= 2, values.count <= table.columns.count + 1, !values[0].isNaN else {
        rejected += 1
        guard rejected <= 16 + table.rows / 100 else { throw ScopeError.unrecognizedFile }
        continue
      }
      guard table.rows < maximumRows else { throw ScopeError.tooLarge }
      table.lastTime = values[0]
      for column in table.columns.indices {
        table.columns[column].append(column + 1 < values.count ? Float(values[column + 1]) : .nan)
      }
      table.rows += 1
    }
    guard !table.columns.isEmpty else { throw ScopeError.unrecognizedFile }
    return table
  }

  private static func isBlank(_ buffer: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
    range.allSatisfy { buffer[$0] == 32 || buffer[$0] == 9 || buffer[$0] == 34 }
  }

  /// A decimal number without allocating a string per cell. Accepts a decimal comma, exponents,
  /// quotes and the over-range markers scopes write ("∞", "-∞", "Inf", "NaN").
  static func number(_ buffer: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, decimalComma: Bool) -> Double? {
    var index = range.lowerBound, end = range.upperBound
    while index < end, buffer[index] == 32 || buffer[index] == 9 || buffer[index] == 34 { index += 1 }
    while end > index, buffer[end - 1] == 32 || buffer[end - 1] == 9 || buffer[end - 1] == 34 { end -= 1 }
    guard index < end else { return nil }
    var negative = false
    if buffer[index] == 45 || buffer[index] == 43 {
      negative = buffer[index] == 45
      index += 1
    } else if end - index > 3, buffer[index] == 0xE2, buffer[index + 1] == 0x88, buffer[index + 2] == 0x92 {
      // U+2212 MINUS SIGN, written by some localized exports.
      negative = true
      index += 3
    }
    guard index < end else { return nil }
    let rest = end - index
    if rest == 3, buffer[index] == 0xE2, buffer[index + 1] == 0x88, buffer[index + 2] == 0x9E { return negative ? -.infinity : .infinity }
    if buffer[index] >= 65, rest == 3 || rest == 8 {
      let word = String(decoding: UnsafeBufferPointer(rebasing: buffer[index..<end]), as: UTF8.self).lowercased()
      if word == "inf" || word == "infinity" { return negative ? -.infinity : .infinity }
      if word == "nan" { return .nan }
    }
    var mantissa = 0.0, scale = 0, digits = 0, fraction = false
    while index < end {
      let byte = buffer[index]
      if byte >= 48 && byte <= 57 {
        mantissa = mantissa * 10 + Double(byte - 48)
        digits += 1
        if fraction { scale -= 1 }
      } else if !fraction && (byte == 46 || (decimalComma && byte == 44)) {
        fraction = true
      } else { break }
      index += 1
    }
    guard digits > 0, digits <= 40 else { return nil }
    if index < end, buffer[index] == 101 || buffer[index] == 69 {
      index += 1
      var sign = 1, exponent = 0, exponentDigits = 0
      if index < end, buffer[index] == 45 || buffer[index] == 43 { sign = buffer[index] == 45 ? -1 : 1; index += 1 }
      while index < end, buffer[index] >= 48, buffer[index] <= 57, exponentDigits < 4 {
        exponent = exponent * 10 + Int(buffer[index] - 48)
        exponentDigits += 1
        index += 1
      }
      guard exponentDigits > 0 else { return nil }
      scale += sign * exponent
    }
    guard index == end else { return nil }
    let value = scale == 0 ? mantissa : scale > 0 ? mantissa * pow(10, Double(scale)) : mantissa / pow(10, Double(-scale))
    return negative ? -value : value
  }

  /// Over-range samples become the nearest measured extreme and gaps repeat the previous sample,
  /// so measurements and drawing never meet a non-finite value.
  private static func finite(_ samples: [Float]) -> ([Float], Int) {
    var low = Float.greatestFiniteMagnitude, high = -Float.greatestFiniteMagnitude, irregular = false
    for value in samples {
      if value.isFinite { low = min(low, value); high = max(high, value) } else { irregular = true }
    }
    guard irregular else { return (samples, 0) }
    guard low <= high else { return (Array(repeating: 0, count: samples.count), samples.count) }
    var clean = samples, clipped = 0, previous = samples.first { $0.isFinite } ?? 0
    for index in clean.indices {
      let value = clean[index]
      if value.isNaN { clean[index] = previous } else if value.isInfinite {
        clean[index] = value > 0 ? high : low
        clipped += 1
      }
      previous = clean[index]
    }
    return (clean, clipped)
  }

  // MARK: Dialects

  struct Description {
    var names: [String] = []
    var units: [String] = []
    var start = 0.0
    var interval = 0.0
    var model: String?
  }

  private static func describe(_ format: WaveformFileFormat, header: [[String]], table: Table) throws -> Description {
    var result = Description()
    let rows = header.filter { !$0.isEmpty }
    // Unless the header states the time base, it follows from the first column.
    var timeScale = 1.0
    func timeBaseFromColumn() {
      result.start = table.firstTime * timeScale
      result.interval = (table.lastTime - table.firstTime) * timeScale / Double(max(table.rows - 1, 1))
    }
    switch format {
    case .picoScope:
      // "Time,Channel A,Channel B" / "(ms),(V),(V)" / blank line.
      let units = rows.last?.map { String($0.dropFirst().dropLast()) } ?? []
      let names = rows.count >= 2 ? rows[rows.count - 2] : []
      timeScale = units.first.flatMap(timeFactor) ?? 1
      result.names = Array(names.dropFirst())
      result.units = Array(units.dropFirst())
      timeBaseFromColumn()

    case .rigol:
      // DS1000Z: "X,CH1,CH2,Start,Increment," / "Sequence,Volt,Volt,-6.0e-03,1.0e-05".
      // Newer firmware: "Time(s),CH1(V),t0 = -6.0e-03s, tInc = 1.0e-05,".
      let first = rows.first ?? []
      let lowered = first.map { $0.lowercased() }
      if let startColumn = lowered.firstIndex(of: "start"), let stepColumn = lowered.firstIndex(of: "increment"),
         rows.count >= 2, let start = rows[1][safe: startColumn].flatMap(leadingNumber),
         let step = rows[1][safe: stepColumn].flatMap(leadingNumber) {
        let count = min(startColumn, stepColumn)
        result.names = Array(first.prefix(count).dropFirst())
        result.units = rows[1].prefix(count).dropFirst().map(unitSymbol)
        result.start = start
        result.interval = step
      } else if let origin = first.first(where: { $0.lowercased().hasPrefix("t0") }).flatMap(assignedNumber),
                let step = first.first(where: { $0.lowercased().hasPrefix("tinc") }).flatMap(assignedNumber) {
        let labels = first.filter { !$0.lowercased().hasPrefix("t0") && !$0.lowercased().hasPrefix("tinc") }
        let split = labels.dropFirst().map(nameAndUnit)
        result.names = split.map(\.0)
        result.units = split.map(\.1)
        result.start = origin
        result.interval = step
      } else {
        let split = first.dropFirst().map(nameAndUnit)
        result.names = split.map(\.0)
        result.units = split.map(\.1)
        timeBaseFromColumn()
      }

    case .siglent:
      // "Key,value" lines, then "Source,CH1,CH2" and "Second,Volt,Volt" above the data.
      var stated: Double?
      for row in rows {
        let key = row[0].lowercased()
        let values = Array(row.dropFirst()).filter { !$0.isEmpty }
        if key.hasPrefix("sample interval") { stated = values.first.flatMap { leadingNumber(afterColon($0)) } }
        else if key.hasPrefix("vertical units") { result.units = values.map { unitSymbol(afterColon($0)) } }
        else if key == "source" { result.names = values }
        else if key.hasPrefix("model number") { result.model = values.first }
        else if key == "second" && result.units.isEmpty { result.units = values.map(unitSymbol) }
      }
      timeBaseFromColumn()
      if let stated, stated > 0 { result.interval = stated }

    case .generic:
      if let labels = rows.last, labels.count >= 2 {
        let time = nameAndUnit(labels[0])
        timeScale = timeFactor(time.1) ?? 1
        let split = labels.dropFirst().map(nameAndUnit)
        result.names = split.map(\.0)
        result.units = split.map(\.1)
      }
      timeBaseFromColumn()
    }
    return result
  }

  /// Seconds per unit of a time column, e.g. "ms". Tolerates a "µ" lost to an 8-bit code page.
  private static func timeFactor(_ unit: String) -> Double? {
    let unit = unit.trimmingCharacters(in: .whitespaces)
    switch unit.lowercased() {
    case "s", "sec", "second", "seconds", "sekunden": return 1
    case "ms": return 1e-3
    case "us", "µs", "μs", "\u{FFFD}s": return 1e-6
    case "ns": return 1e-9
    case "ps": return 1e-12
    default: return nil
    }
  }

  /// "CH1(V)", "Voltage [mV]" or "Time (s)" as name and unit.
  private static func nameAndUnit(_ label: String) -> (String, String) {
    for (open, close) in [("(", ")"), ("[", "]")] {
      if label.hasSuffix(close), let start = label.lastIndex(of: Character(open)) {
        let unit = label[label.index(after: start)..<label.index(before: label.endIndex)]
        return (label[..<start].trimmingCharacters(in: .whitespaces), unit.trimmingCharacters(in: .whitespaces))
      }
    }
    return (label, "")
  }

  private static func unitSymbol(_ word: String) -> String {
    switch word.trimmingCharacters(in: .whitespaces).lowercased() {
    case "volt", "volts", "v": "V"
    case "ampere", "amp", "amps", "a": "A"
    case "watt", "w": "W"
    case "unknown", "unkn", "u": ""
    default: word
    }
  }

  private static func afterColon(_ value: String) -> String {
    value.split(separator: ":", maxSplits: 1).last.map(String.init) ?? value
  }

  /// "t0 = -6.0e-03s" as -0.006.
  private static func assignedNumber(_ cell: String) -> Double? {
    cell.split(separator: "=", maxSplits: 1).dropFirst().first.flatMap { leadingNumber(String($0)) }
  }

  /// The number a cell starts with, ignoring a unit written after it.
  static func leadingNumber(_ cell: String) -> Double? {
    let trimmed = cell.trimmingCharacters(in: .whitespaces)
    var end = trimmed.startIndex
    var previous: Character?
    for character in trimmed {
      let exponentSign = (character == "-" || character == "+") && (previous == "e" || previous == "E")
      let leadingSign = (character == "-" || character == "+") && previous == nil
      guard character.isASCII, character.isNumber || character == "." || character == "e" || character == "E" || exponentSign || leadingSign else { break }
      previous = character
      end = trimmed.index(after: end)
    }
    var text = String(trimmed[..<end])
    // "1.5e" would be a number followed by a unit starting with "e"; none of the units here do.
    while let last = text.last, !last.isNumber { text.removeLast() }
    return Double(text).flatMap { $0.isFinite ? $0 : nil }
  }

  /// Labels come from files and instruments: keep them printable and short.
  static func label(_ value: String?) -> String? {
    guard let value else { return nil }
    let clean = String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(Character.init))
      .trimmingCharacters(in: .whitespaces)
    return clean.isEmpty ? nil : String(clean.prefix(120))
  }
}

extension Array {
  fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
