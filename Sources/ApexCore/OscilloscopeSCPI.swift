import Foundation

public enum ScopeFamily: String, Codable, Sendable, CaseIterable {
  case rigol, siglent

  /// The raw SCPI socket each vendor listens on.
  public var defaultPort: UInt16 { self == .rigol ? 5555 : 5025 }
}

public struct ScopeIdentity: Sendable, Equatable {
  public var vendor: String
  public var model: String
  public var serial: String
  public var firmware: String
  public var family: ScopeFamily
  public var channelCount: Int

  public var summary: String { "\(vendor) \(model)" }

  /// Parses an `*IDN?` answer ("vendor,model,serial,firmware"). Only the command families this
  /// file implements are accepted; anything else is named back to the user as unsupported.
  public init(idn: String) throws {
    let text = WaveformImporter.label(idn.replacingOccurrences(of: "*IDN ", with: "")) ?? ""
    let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count >= 2, !parts[1].isEmpty else { throw ScopeError.malformedResponse }
    vendor = parts[0]
    model = parts[1]
    serial = parts.count > 2 ? parts[2] : ""
    firmware = parts.count > 3 ? parts[3] : ""
    let maker = vendor.uppercased(), name = model.uppercased()
    if maker.contains("RIGOL"), name.hasPrefix("DS") || name.hasPrefix("MSO") { family = .rigol }
    else if maker.contains("SIGLENT"), name.hasPrefix("SDS") { family = .siglent }
    else { throw ScopeError.unsupportedModel(String(text.prefix(80))) }
    // Both vendors end the model number with the channel count (DS1054Z, SDS1202X-E).
    let digits = name.drop { !$0.isNumber }.prefix { $0.isNumber }
    channelCount = digits.last.flatMap { Int(String($0)) }.flatMap { [2, 4].contains($0) ? $0 : nil } ?? 2
  }
}

/// Everything that may be sent to an instrument. These read the scope, never the vehicle, so they
/// need no vehicle access tier; the list still stays closed so this socket cannot be used to
/// reconfigure, calibrate or reset a bench instrument. The `:WAV` selectors and `CHDR OFF` only
/// choose what the following query returns and how it is formatted.
public enum SCPICommandPolicy {
  private static let fixed: Set<String> = [
    "*IDN?", ":WAV:MODE NORM", ":WAV:FORM BYTE", ":WAV:PRE?", ":WAV:DATA?", "CHDR OFF", "TDIV?", "SARA?"
  ]
  private static let perChannel: [(String, String)] = [
    (":WAV:SOUR CHAN", ""), (":CHAN", ":DISP?"), (":CHAN", ":UNIT?"),
    ("C", ":TRA?"), ("C", ":VDIV?"), ("C", ":OFST?"), ("C", ":WF? DAT2")
  ]

  public static func allows(_ command: String) -> Bool {
    if fixed.contains(command) { return true }
    return perChannel.contains { prefix, suffix in
      guard command.hasPrefix(prefix), command.hasSuffix(suffix), command.count == prefix.count + suffix.count + 1 else { return false }
      let digit = command.dropFirst(prefix.count).prefix(1)
      return ["1", "2", "3", "4"].contains(String(digit))
    }
  }
}

/// A network oscilloscope on its raw SCPI socket (LXI). One query is in flight at a time.
public actor SCPIScope {
  public static let maximumBlockSize = 64 * 1024 * 1024
  private static let maximumLine = 4096

  private let stream: any ByteStream
  private let timeout: Duration
  private let clock = ContinuousClock()
  private var buffer: [UInt8] = []
  public private(set) var identity: ScopeIdentity?

  /// `timeout` is how long the instrument may stay silent before a query fails.
  public init(stream: any ByteStream, timeout: Duration = .seconds(5)) {
    self.stream = stream
    self.timeout = timeout
  }

  public static func tcpStream(host: String, port: UInt16) throws -> POSIXByteStream {
    let host = host.trimmingCharacters(in: .whitespaces)
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-:")
    guard !host.isEmpty, host.count <= 253, host.unicodeScalars.allSatisfy(allowed.contains), port > 0 else {
      throw ScopeError.invalidEndpoint
    }
    return POSIXByteStream(endpoint: .tcp(host: host, port: port))
  }

  @discardableResult
  public func open() async throws -> ScopeIdentity {
    try await stream.open()
    buffer.removeAll()
    do {
      let identity = try ScopeIdentity(idn: try await query("*IDN?"))
      self.identity = identity
      return identity
    } catch {
      await stream.close()
      throw error
    }
  }

  public func close() async {
    identity = nil
    buffer.removeAll()
    await stream.close()
  }

  /// Downloads what the scope currently shows. `channels` are 1-based; nil takes every channel
  /// that is switched on.
  public func capture(channels requested: [Int]? = nil, capturedAt: Date = Date()) async throws -> Waveform {
    guard let identity else { throw TransportError.notConnected }
    let numbers = (requested ?? Array(1...identity.channelCount)).filter { (1...4).contains($0) }
    var channels: [WaveformChannel] = []
    do {
      switch identity.family {
      case .rigol:
        for number in numbers {
          try Task.checkCancellation()
          if requested == nil, try await query(":CHAN\(number):DISP?").first != "1" { continue }
          channels.append(try await rigolChannel(number))
        }
      case .siglent:
        try await send("CHDR OFF")
        for number in numbers {
          try Task.checkCancellation()
          if requested == nil, !(try await query("C\(number):TRA?")).uppercased().contains("ON") { continue }
          channels.append(try await siglentChannel(number))
        }
      }
    } catch {
      // A failed query leaves the reply stream out of step; start the next attempt clean.
      buffer.removeAll()
      throw error
    }
    guard !channels.isEmpty else { throw ScopeError.noActiveChannel }
    let title = scopeFormat("Capture %@", L10n.date(capturedAt, dateStyle: .numeric, timeStyle: .standard))
    return Waveform(title: title, channels: channels,
                    source: [identity.vendor, identity.model, identity.serial].filter { !$0.isEmpty }.joined(separator: " · "),
                    capturedAt: capturedAt)
  }

  // MARK: Command families

  /// Rigol DS/MSO: the preamble holds the scaling for the byte block that follows.
  private func rigolChannel(_ number: Int) async throws -> WaveformChannel {
    try await send(":WAV:SOUR CHAN\(number)")
    try await send(":WAV:MODE NORM")
    try await send(":WAV:FORM BYTE")
    // format, type, points, count, xincrement, xorigin, xreference, yincrement, yorigin, yreference
    let preamble = try await query(":WAV:PRE?").split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard preamble.count >= 10, let step = preamble[4], let origin = preamble[5],
          let scale = preamble[7], let yOrigin = preamble[8], let yReference = preamble[9],
          step > 0, step.isFinite, origin.isFinite, scale.isFinite, yOrigin.isFinite, yReference.isFinite
    else { throw ScopeError.malformedResponse }
    let unit: String
    switch try await query(":CHAN\(number):UNIT?").uppercased().prefix(3) {
    case "VOL": unit = "V"
    case "AMP": unit = "A"
    case "WAT": unit = "W"
    default: unit = ""
    }
    let block = try await queryBlock(":WAV:DATA?")
    guard !block.isEmpty else { throw ScopeError.malformedResponse }
    let samples = block.map { Float((Double($0) - yOrigin - yReference) * scale) }
    return WaveformChannel(name: "CH\(number)", unit: unit, sampleInterval: step, startTime: origin, samples: samples).bounded()
  }

  /// Siglent SDS: signed 8-bit codes, 25 codes per vertical division.
  private func siglentChannel(_ number: Int) async throws -> WaveformChannel {
    guard let perDivision = Self.value(try await query("C\(number):VDIV?")),
          let offset = Self.value(try await query("C\(number):OFST?")),
          let timePerDivision = Self.value(try await query("TDIV?")), timePerDivision > 0
    else { throw ScopeError.malformedResponse }
    let rate = Self.value(try await query("SARA?"))
    let block = try await queryBlock("C\(number):WF? DAT2")
    guard !block.isEmpty else { throw ScopeError.malformedResponse }
    let samples = block.map { Float(Double(Int8(bitPattern: $0)) * perDivision / 25 - offset) }
    // The sample rate gives the spacing. Without it the record is taken to fill the 14-division grid.
    let interval = rate.flatMap { $0 > 0 ? 1 / $0 : nil } ?? timePerDivision * 14 / Double(block.count)
    // The record is centred on the trigger point. A trigger delay set at the scope shifts the
    // real position; it is not read, so absolute times are relative to the screen centre.
    let start = -interval * Double(block.count) / 2
    return WaveformChannel(name: "C\(number)", unit: "V", sampleInterval: interval, startTime: start, samples: samples).bounded()
  }

  /// "1.00E-03", "C1:VDIV 1.00E+00V" or "1.00GSa/s" as a number.
  static func value(_ reply: String) -> Double? {
    let text = reply.split(separator: " ").last.map(String.init) ?? reply
    guard let number = WaveformImporter.leadingNumber(text) else { return nil }
    let suffix = text.trimmingCharacters(in: .whitespaces).drop { $0.isNumber || ".+-eE".contains($0) }
    switch suffix.first {
    case "G" where suffix.hasPrefix("GS"): return number * 1e9
    case "M" where suffix.hasPrefix("MS"): return number * 1e6
    case "k" where suffix.hasPrefix("kS"), "K" where suffix.hasPrefix("KS"): return number * 1e3
    case "m" where suffix.hasPrefix("mV") || suffix.hasPrefix("ms"): return number * 1e-3
    case "u": return number * 1e-6
    case "n": return number * 1e-9
    default: return number
    }
  }

  // MARK: Wire

  private func send(_ command: String) async throws {
    guard SCPICommandPolicy.allows(command) else { throw ScopeError.prohibitedCommand }
    try await stream.write(Array((command + "\n").utf8))
  }

  /// One text reply line. Blank lines left over from a block terminator are skipped.
  private func query(_ command: String) async throws -> String {
    try await send(command)
    let deadline = clock.now.advanced(by: timeout)
    while true {
      while let end = buffer.firstIndex(of: 10) {
        let line = String(decoding: buffer[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer.removeSubrange(...end)
        if !line.isEmpty { return line }
      }
      guard buffer.count <= Self.maximumLine else { throw ScopeError.malformedResponse }
      guard try await fill(until: deadline) else { throw ScopeError.timedOut }
    }
  }

  /// An IEEE 488.2 definite-length block: "#", one digit N, N digits of byte count, the bytes.
  private func queryBlock(_ command: String) async throws -> [UInt8] {
    try await send(command)
    var deadline = clock.now.advanced(by: timeout)
    // Siglent prefixes the block with "DAT2," (or "C1:WF DAT2," with headers on).
    while true {
      if let marker = buffer.firstIndex(of: 35) {
        buffer.removeSubrange(..<marker)
        break
      }
      guard buffer.count <= 64 else { throw ScopeError.malformedResponse }
      guard try await fill(until: deadline) else { throw ScopeError.timedOut }
    }
    try await need(2, until: deadline)
    // "#0" announces an indefinite block that only ends when the connection does.
    guard buffer[1] >= 49, buffer[1] <= 57 else { throw ScopeError.malformedResponse }
    let digits = Int(buffer[1] - 48)
    try await need(2 + digits, until: deadline)
    guard let length = Int(String(decoding: buffer[2..<(2 + digits)], as: UTF8.self)), length <= Self.maximumBlockSize else {
      throw ScopeError.malformedResponse
    }
    let total = 2 + digits + length
    while buffer.count < total {
      // A large transfer may take longer than one quiet period, as long as bytes keep arriving.
      let before = buffer.count
      let arrived: Bool
      do { arrived = try await fill(until: deadline) } catch let error as TransportError where error == .disconnected {
        throw ScopeError.truncatedBlock(expected: length, received: max(buffer.count - 2 - digits, 0))
      }
      guard arrived else { throw ScopeError.truncatedBlock(expected: length, received: max(buffer.count - 2 - digits, 0)) }
      if buffer.count > before { deadline = clock.now.advanced(by: timeout) }
    }
    let payload = Array(buffer[(2 + digits)..<total])
    buffer.removeSubrange(..<total)
    return payload
  }

  private func need(_ count: Int, until deadline: ContinuousClock.Instant) async throws {
    while buffer.count < count {
      guard try await fill(until: deadline) else { throw ScopeError.timedOut }
    }
  }

  /// Waits for more bytes. False once the deadline passes with nothing new.
  private func fill(until deadline: ContinuousClock.Instant) async throws -> Bool {
    while true {
      try Task.checkCancellation()
      let remaining = deadline - clock.now
      guard remaining > .zero else { return false }
      let chunk = try await stream.read(timeout: min(remaining, .milliseconds(250)))
      if !chunk.isEmpty {
        guard buffer.count + chunk.count <= Self.maximumBlockSize + 64 else { throw ScopeError.malformedResponse }
        buffer.append(contentsOf: chunk)
        return true
      }
      // A stream that returns at once instead of waiting must not spin the actor.
      try await Task.sleep(for: .milliseconds(2))
    }
  }
}
