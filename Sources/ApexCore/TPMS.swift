import Foundation

public enum WheelPosition: String, Codable, Sendable, CaseIterable, Comparable, Identifiable {
  case frontLeft = "FL"
  case frontRight = "FR"
  case rearLeft = "RL"
  case rearRight = "RR"
  case spare = "SP"

  public var id: String { rawValue }
  private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
  public static func < (lhs: WheelPosition, rhs: WheelPosition) -> Bool { lhs.rank < rhs.rank }
  /// The four wheels on the road, in the order they are read and written.
  public static let road: [WheelPosition] = [.frontLeft, .frontRight, .rearLeft, .rearRight]

  public var name: String {
    switch self {
    case .frontLeft: L10n.text("Front left", table: "TPMS")
    case .frontRight: L10n.text("Front right", table: "TPMS")
    case .rearLeft: L10n.text("Rear left", table: "TPMS")
    case .rearRight: L10n.text("Rear right", table: "TPMS")
    case .spare: L10n.text("Spare wheel", table: "TPMS")
    }
  }
}

/// How a vehicle learns which sensor sits at which wheel.
public enum TPMSRelearnType: String, Codable, Sendable, CaseIterable {
  /// The module learns the sensors by itself while driving.
  case automatic
  /// The module is put into a learn mode and each sensor is triggered in turn with an activation tool.
  case stationary
  /// The diagnostic tool writes the sensor identifiers into the module.
  case obdWrite
}

public struct TPMSWheelDefinition: Codable, Sendable, Equatable, Identifiable {
  public let position: WheelPosition
  /// Record that holds this wheel's sensor identifier.
  public let did: HexBytes
  /// Length of the identifier in bytes.
  public let length: Int
  /// Record the identifier is written to, when it is not the one it is read from. It must be
  /// readable too, because the write is backed up and read back through it.
  public var write: HexBytes?
  /// Identifiers of this module's parameters that carry the sensor's live values.
  public var pressure: String?
  public var temperature: String?
  public var battery: String?
  public var id: String { position.rawValue }

  public init(
    position: WheelPosition, did: HexBytes, length: Int, write: HexBytes? = nil,
    pressure: String? = nil, temperature: String? = nil, battery: String? = nil
  ) {
    self.position = position
    self.did = did
    self.length = length
    self.write = write
    self.pressure = pressure
    self.temperature = temperature
    self.battery = battery
  }

  public var writeDID: HexBytes { write ?? did }
}

public struct TPMSDefinition: Codable, Sendable, Equatable {
  public let type: TPMSRelearnType
  public let wheels: [TPMSWheelDefinition]
  /// True when the tool may write sensor identifiers.
  public var writable: Bool?
  /// True when writing identifiers needs security access first.
  public var security: Bool?
  /// Routine that starts the module's learn mode, with `RoutineDefinition` semantics.
  public var relearn: RoutineDefinition?
  /// First bytes of the routine result that mean the relearn finished. Without it the result is
  /// asked for once and shown as it is.
  public var relearnComplete: HexBytes?
  /// First bytes of the routine result that mean the relearn failed.
  public var relearnFailed: HexBytes?
  /// Seconds to keep asking for the result before giving up, at most 100 so that one access grant covers it.
  public var relearnTimeout: Int?
  /// The vehicle's procedure, one step per entry.
  public var steps: [LocalizedName]?
  public var note: LocalizedName?
  public var trust: DefinitionTrust?
  public var confidence: Double?
  public var evidence: DefinitionEvidence?

  public init(
    type: TPMSRelearnType, wheels: [TPMSWheelDefinition], writable: Bool? = nil, security: Bool? = nil,
    relearn: RoutineDefinition? = nil, relearnComplete: HexBytes? = nil, relearnFailed: HexBytes? = nil,
    relearnTimeout: Int? = nil, steps: [LocalizedName]? = nil, note: LocalizedName? = nil,
    trust: DefinitionTrust? = nil, confidence: Double? = nil, evidence: DefinitionEvidence? = nil
  ) {
    self.type = type
    self.wheels = wheels
    self.writable = writable
    self.security = security
    self.relearn = relearn
    self.relearnComplete = relearnComplete
    self.relearnFailed = relearnFailed
    self.relearnTimeout = relearnTimeout
    self.steps = steps
    self.note = note
    self.trust = trust
    self.confidence = confidence
    self.evidence = evidence
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }
  public func wheel(_ position: WheelPosition) -> TPMSWheelDefinition? { wheels.first { $0.position == position } }
  public var timeoutSeconds: Int { min(max(relearnTimeout ?? 60, 1), 100) }
}

extension DefinitionValidator {
  /// Structural problems of a TPMS definition inside its module, empty when it is sound.
  public static func problems(in tpms: TPMSDefinition, module: ModuleDefinition) -> [String] {
    var problems: [String] = []
    if module.appliesToEveryModule { problems.append("needs a module with an address") }
    if tpms.wheels.isEmpty || tpms.wheels.count > WheelPosition.allCases.count { problems.append("needs one to five wheels") }
    if Set(tpms.wheels.map(\.position)).count != tpms.wheels.count { problems.append("names a wheel position twice") }
    var records = Set<UInt16>()
    let parameters = Set((module.parameters ?? []).map(\.id))
    for wheel in tpms.wheels {
      let place = "wheel \(wheel.position.rawValue)"
      guard let did = wheel.did.word, (1...8).contains(wheel.length) else {
        problems.append("\(place): needs a two-byte record and a length of 1–8 bytes")
        continue
      }
      if !records.insert(did).inserted { problems.append("\(place): record \(wheel.did.text) is used twice") }
      if let write = wheel.write {
        if let word = write.word {
          if word != did, !records.insert(word).inserted { problems.append("\(place): record \(write.text) is used twice") }
        } else {
          problems.append("\(place): write record must be two bytes")
        }
      }
      for reference in [wheel.pressure, wheel.temperature, wheel.battery].compactMap({ $0 }) where !parameters.contains(reference) {
        problems.append("\(place): parameter \(reference) is not defined in this module")
      }
    }
    if tpms.type == .obdWrite, tpms.writable != true { problems.append("type obdWrite needs writable sensor ids") }
    if let relearn = tpms.relearn {
      if relearn.rid.word == nil || (relearn.parameters?.bytes.count ?? 0) > 32 { problems.append("relearn routine \(relearn.id)") }
    } else if tpms.relearnComplete != nil || tpms.relearnFailed != nil || tpms.relearnTimeout != nil {
      problems.append("relearn result settings without a relearn routine")
    }
    for pattern in [tpms.relearnComplete, tpms.relearnFailed].compactMap({ $0 }) where pattern.bytes.isEmpty || pattern.bytes.count > 8 {
      problems.append("relearn result pattern must be 1–8 bytes")
    }
    if let complete = tpms.relearnComplete, complete == tpms.relearnFailed { problems.append("relearn complete and failed patterns are equal") }
    if let timeout = tpms.relearnTimeout, !(1...100).contains(timeout) { problems.append("relearn timeout must be 1–100 seconds") }
    if (tpms.steps?.count ?? 0) > 24 { problems.append("has more than 24 steps") }
    if let confidence = tpms.confidence, !(0...1).contains(confidence) { problems.append("confidence out of range") }
    return problems
  }
}

/// How an identifier is printed on the sensor or its box.
public enum TPMSIDFormat: String, Sendable, CaseIterable { case hex, decimal }

/// A sensor identifier as the module stores it.
public struct TPMSSensorID: Codable, Sendable, Hashable {
  public let bytes: [UInt8]
  public init(bytes: [UInt8]) { self.bytes = bytes }

  public var hex: String { bytes.map { String(format: "%02X", $0) }.joined() }
  /// The identifier as one unsigned number, the way some sensors print it.
  public var decimal: String {
    guard bytes.count <= 8 else { return hex }
    return String(bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
  }
  public func text(_ format: TPMSIDFormat) -> String { format == .hex ? hex : decimal }
  /// All zero or all FF is what modules hold where no sensor was learned.
  public var isPlaceholder: Bool { bytes.isEmpty || bytes.allSatisfy { $0 == 0x00 } || bytes.allSatisfy { $0 == 0xFF } }

  /// Reads an identifier typed from a sensor label. Spaces, dashes, colons and a leading "0x" are
  /// ignored; a shorter identifier is padded with leading zeros to the module's length.
  public static func parse(_ text: String, length: Int, format: TPMSIDFormat) throws -> TPMSSensorID {
    guard (1...8).contains(length) else { throw TPMSError.idInvalid }
    var compact = text.filter { !$0.isWhitespace && !"-:.".contains($0) }
    guard !compact.isEmpty else { throw TPMSError.idEmpty }
    let value: UInt64
    switch format {
    case .hex:
      if compact.lowercased().hasPrefix("0x") { compact.removeFirst(2) }
      guard !compact.isEmpty, compact.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw TPMSError.idInvalid }
      guard compact.count <= length * 2, let parsed = UInt64(compact, radix: 16) else { throw TPMSError.idTooLong(bytes: length) }
      value = parsed
    case .decimal:
      guard compact.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw TPMSError.idInvalid }
      // Twenty digits is the longest a 64-bit number can be.
      guard compact.count <= 20, let parsed = UInt64(compact) else { throw TPMSError.idTooLong(bytes: length) }
      guard length == 8 || parsed < UInt64(1) << UInt64(length * 8) else { throw TPMSError.idTooLong(bytes: length) }
      value = parsed
    }
    let id = TPMSSensorID(bytes: (0..<length).map { UInt8(truncatingIfNeeded: value >> UInt64((length - 1 - $0) * 8)) })
    guard !id.isPlaceholder else { throw TPMSError.idPlaceholder }
    return id
  }
}

public enum TPMSError: LocalizedError, Equatable, Sendable {
  case idEmpty
  case idInvalid
  case idTooLong(bytes: Int)
  case idPlaceholder
  case idLength(WheelPosition, expected: Int, actual: Int)
  case duplicateID(String)
  case notWritable
  case unknownWheel(WheelPosition)
  case unreadable(WheelPosition)
  case noRelearnRoutine
  case relearnFailed([UInt8])
  case relearnTimedOut(seconds: Int, last: [UInt8])
  case writeFailed(WheelPosition, reason: String, restored: Bool)

  public var errorDescription: String? {
    func text(_ key: String) -> String { L10n.text(key, table: "TPMS") }
    switch self {
    case .idEmpty: return text("Enter a sensor ID.")
    case .idInvalid: return text("A sensor ID contains only digits, or the letters A–F in hexadecimal.")
    case .idTooLong(let bytes): return L10n.format("This sensor ID is too long. The module stores %d bytes.", table: "TPMS", bytes)
    case .idPlaceholder: return text("All zeros or all FF is not a sensor ID.")
    case .idLength(let position, let expected, let actual):
      return L10n.format("The sensor ID for %@ must be %d bytes long, not %d.", table: "TPMS", position.name, expected, actual)
    case .duplicateID(let id): return L10n.format("Sensor ID %@ would be stored at two wheels.", table: "TPMS", id)
    case .notWritable: return text("The loaded definition does not allow writing sensor IDs on this vehicle.")
    case .unknownWheel(let position): return L10n.format("The loaded definition has no wheel “%@”.", table: "TPMS", position.name)
    case .unreadable(let position):
      return L10n.format("The sensor ID for %@ could not be read, so nothing was written.", table: "TPMS", position.name)
    case .noRelearnRoutine: return text("The loaded definition names no relearn routine for this vehicle.")
    case .relearnFailed(let bytes): return L10n.format("The module reported that the relearn failed (%@).", table: "TPMS", HexBytes(bytes).text)
    case .relearnTimedOut(let seconds, let last):
      return L10n.format(
        "The module did not report a finished relearn within %d seconds (last result %@).", table: "TPMS",
        seconds, last.isEmpty ? "—" : HexBytes(last).text)
    case .writeFailed(let position, let reason, let restored):
      return L10n.format(
        restored
          ? "Writing %@ failed: %@ The sensor IDs written before it were restored from their backups."
          : "Writing %@ failed: %@ Sensor IDs written before it could not all be restored. Read the sensor IDs and restore them from the backups.",
        table: "TPMS", position.name, reason)
    }
  }
}

public struct TPMSWheelReading: Sendable, Equatable, Identifiable {
  public let position: WheelPosition
  /// Nil when the module declined the record or returned another length.
  public let sensorID: TPMSSensorID?
  public let raw: [UInt8]
  /// Negative response code when the module declined the identifier record.
  public let declined: UInt8?
  public let pressure: ParameterReading?
  public let temperature: ParameterReading?
  public let battery: ParameterReading?
  public var id: String { position.rawValue }

  public init(
    position: WheelPosition, sensorID: TPMSSensorID?, raw: [UInt8] = [], declined: UInt8? = nil,
    pressure: ParameterReading? = nil, temperature: ParameterReading? = nil, battery: ParameterReading? = nil
  ) {
    self.position = position
    self.sensorID = sensorID
    self.raw = raw
    self.declined = declined
    self.pressure = pressure
    self.temperature = temperature
    self.battery = battery
  }
}

public struct TPMSSnapshot: Sendable, Equatable {
  public let wheels: [TPMSWheelReading]
  public let timestamp: Date
  public init(wheels: [TPMSWheelReading], timestamp: Date) {
    self.wheels = wheels
    self.timestamp = timestamp
  }
  public func wheel(_ position: WheelPosition) -> TPMSWheelReading? { wheels.first { $0.position == position } }
  public var ids: [WheelPosition: TPMSSensorID] {
    Dictionary(wheels.compactMap { wheel in wheel.sensorID.map { (wheel.position, $0) } }, uniquingKeysWith: { first, _ in first })
  }
}

/// One wheel whose stored identifier was replaced.
public struct TPMSIDChange: Sendable, Equatable, Identifiable {
  public let position: WheelPosition
  public let change: CodingChange
  public var id: String { position.rawValue }
  public var before: TPMSSensorID { .init(bytes: change.backup.bytes) }
  public var after: TPMSSensorID { .init(bytes: change.written) }
}

/// Where each wheel goes when the wheels are swapped around the car.
public enum TPMSRotation: String, Sendable, CaseIterable, Identifiable {
  /// Front and rear swap on each side.
  case frontToRear
  /// Left and right swap on each axle.
  case sideToSide
  /// Every wheel moves to the opposite corner.
  case cross
  /// Front wheels move straight back, rear wheels cross to the front.
  case forwardCross
  /// Rear wheels move straight forward, front wheels cross to the rear.
  case rearwardCross

  public var id: String { rawValue }

  /// The position a wheel ends up at. The spare never moves.
  public func destination(of position: WheelPosition) -> WheelPosition {
    switch (self, position) {
    case (_, .spare): .spare
    case (.frontToRear, .frontLeft), (.forwardCross, .frontLeft), (.cross, .frontRight), (.rearwardCross, .frontRight): .rearLeft
    case (.frontToRear, .frontRight), (.forwardCross, .frontRight), (.cross, .frontLeft), (.rearwardCross, .frontLeft): .rearRight
    case (.frontToRear, .rearLeft), (.rearwardCross, .rearLeft), (.cross, .rearRight), (.forwardCross, .rearRight): .frontLeft
    case (.frontToRear, .rearRight), (.rearwardCross, .rearRight), (.cross, .rearLeft), (.forwardCross, .rearLeft): .frontRight
    case (.sideToSide, .frontLeft): .frontRight
    case (.sideToSide, .frontRight): .frontLeft
    case (.sideToSide, .rearLeft): .rearRight
    case (.sideToSide, .rearRight): .rearLeft
    }
  }
}

/// One identifier that has to be stored at another wheel.
public struct TPMSMove<Value: Sendable & Equatable>: Sendable, Equatable {
  public let position: WheelPosition
  public let from: Value?
  public let to: Value
}

/// Reads, writes and relearns tyre pressure sensors as a definition describes them. Every request
/// goes through the link, so the access policy decides what may leave the Mac.
public enum TPMS {
  /// What each position holds after the wheels moved. The spare stays. When one of the four road
  /// wheels has no value nothing moves, because a partial rotation would store one value twice.
  public static func rotate<Value>(_ values: [WheelPosition: Value], _ rotation: TPMSRotation) -> [WheelPosition: Value] {
    guard WheelPosition.road.allSatisfy({ values[$0] != nil }) else { return values }
    var result = values
    for position in WheelPosition.road { result[rotation.destination(of: position)] = values[position] }
    return result
  }

  /// The writes that turn `current` into `target`, in wheel order.
  public static func moves<Value: Sendable & Equatable>(
    from current: [WheelPosition: Value], to target: [WheelPosition: Value]
  ) -> [TPMSMove<Value>] {
    WheelPosition.allCases.compactMap { position in
      guard let value = target[position], current[position] != value else { return nil }
      return .init(position: position, from: current[position], to: value)
    }
  }

  /// The coding definition one wheel's identifier is written through. Trust and evidence are the
  /// TPMS definition's, so the same gates apply as to any other write definition.
  public static func coding(for wheel: TPMSWheelDefinition, in tpms: TPMSDefinition) -> CodingDefinition {
    .init(
      id: "tpms-" + wheel.position.rawValue,
      name: .init(
        en: "Sensor ID · " + L10n.text(wheel.position.englishName, table: "TPMS", language: .english),
        de: "Sensor-ID · " + L10n.text(wheel.position.englishName, table: "TPMS", language: .german)),
      did: wheel.writeDID, security: tpms.security, trust: tpms.trust, confidence: tpms.confidence,
      evidence: tpms.evidence)
  }

  /// Sensor identifiers and, where the definition names parameters, the sensors' live values.
  public static func read(
    _ tpms: ModuleCapabilities.Sourced<TPMSDefinition>, parameters: [ModuleCapabilities.Sourced<ParameterDefinition>],
    client: UDSClient, now: Date = Date()
  ) async throws -> TPMSSnapshot {
    let wanted = Set(tpms.item.wheels.flatMap { [$0.pressure, $0.temperature, $0.battery].compactMap { $0 } })
    let live = parameters.filter { $0.packID == tpms.packID && wanted.contains($0.item.id) }
    let readings = try await ModuleOperations.read(live, client: client, now: now)
    func reading(_ id: String?) -> ParameterReading? { id.flatMap { id in readings.first { $0.definition.id == id && $0.declined == nil } } }
    var wheels: [TPMSWheelReading] = []
    for wheel in tpms.item.wheels.sorted(by: { $0.position < $1.position }) {
      try Task.checkCancellation()
      guard let did = wheel.did.word else { throw UDSError.malformed }
      var raw: [UInt8] = []
      var declined: UInt8?
      do { raw = try await client.readData(did) } catch UDSError.negative(_, let code) { declined = code }
      wheels.append(.init(
        position: wheel.position, sensorID: raw.count == wheel.length ? .init(bytes: raw) : nil, raw: raw, declined: declined,
        pressure: reading(wheel.pressure), temperature: reading(wheel.temperature), battery: reading(wheel.battery)))
    }
    return .init(wheels: wheels, timestamp: now)
  }

  /// Writes new identifiers for the named wheels. Each wheel goes through `writeCoding`, so its old
  /// identifier is on disk before the write and the new one is read back. Nothing is written when
  /// the result would store one identifier at two wheels. When a later wheel fails, the wheels
  /// written before it are put back from their backups.
  public static func writeIDs(
    _ ids: [WheelPosition: TPMSSensorID], tpms: ModuleCapabilities.Sourced<TPMSDefinition>,
    client: UDSClient, security: SecurityDefinition?, store: CodingBackupStore, vin: String?, allowUnverified: Bool,
    allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false
  ) async throws -> [TPMSIDChange] {
    try ModuleOperations.validateWriteDraft(
      isAIDrafted: tpms.item.isAIDrafted, hasCitedSource: tpms.item.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    guard tpms.verified || allowUnverified else { throw ModuleOperationError.unverifiedDefinition }
    guard tpms.item.writable == true else { throw TPMSError.notWritable }
    for (position, id) in ids.sorted(by: { $0.key < $1.key }) {
      guard let wheel = tpms.item.wheel(position) else { throw TPMSError.unknownWheel(position) }
      guard id.bytes.count == wheel.length else { throw TPMSError.idLength(position, expected: wheel.length, actual: id.bytes.count) }
      guard !id.isPlaceholder else { throw TPMSError.idPlaceholder }
    }
    // Every wheel is read first: the comparison below needs the wheels that are not being written too.
    var current: [WheelPosition: TPMSSensorID] = [:]
    for wheel in tpms.item.wheels {
      try Task.checkCancellation()
      guard let did = wheel.did.word else { throw UDSError.malformed }
      if let bytes = try? await client.readData(did), bytes.count == wheel.length { current[wheel.position] = .init(bytes: bytes) }
      else if ids[wheel.position] != nil { throw TPMSError.unreadable(wheel.position) }
    }
    let target = current.merging(ids) { _, new in new }
    var holders: [TPMSSensorID: WheelPosition] = [:]
    for (position, id) in target.sorted(by: { $0.key < $1.key }) where !id.isPlaceholder {
      if holders.updateValue(position, forKey: id) != nil { throw TPMSError.duplicateID(id.hex) }
    }
    var changes: [TPMSIDChange] = []
    for move in moves(from: current, to: ids) {
      guard let wheel = tpms.item.wheel(move.position) else { continue }
      do {
        try Task.checkCancellation()
        let change = try await write(move.to.bytes, restoring: nil, wheel: wheel, tpms: tpms, client: client, security: security,
                                     store: store, vin: vin, allowUnverified: allowUnverified,
                                     allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
        changes.append(.init(position: move.position, change: change))
      } catch {
        guard !changes.isEmpty else { throw error }
        // A half-applied rotation is worse than none, so this runs even when the task was cancelled.
        let done = changes
        let restored = await Task { () -> Bool in
          var complete = true
          for earlier in done.reversed() {
            guard let wheel = tpms.item.wheel(earlier.position),
              (try? await write(earlier.change.backup.bytes, restoring: earlier.change.backup, wheel: wheel, tpms: tpms, client: client,
                                security: security, store: store, vin: vin, allowUnverified: allowUnverified,
                                allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)) != nil
            else {
              complete = false
              continue
            }
          }
          return complete
        }.value
        throw TPMSError.writeFailed(move.position, reason: L10n.error(error), restored: restored)
      }
    }
    return changes
  }

  /// Puts one wheel's identifier back from a backup. The same part-number and software check as a
  /// coding restore applies, and a restore that would duplicate another wheel's identifier is refused.
  public static func restore(
    _ backup: CodingBackup, position: WheelPosition, tpms: ModuleCapabilities.Sourced<TPMSDefinition>,
    client: UDSClient, security: SecurityDefinition?, store: CodingBackupStore, vin: String?, allowUnverified: Bool,
    allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false
  ) async throws -> TPMSIDChange {
    guard tpms.item.writable == true else { throw TPMSError.notWritable }
    guard let wheel = tpms.item.wheel(position) else { throw TPMSError.unknownWheel(position) }
    guard backup.did == wheel.writeDID.word else { throw ModuleOperationError.backupMismatch }
    for other in tpms.item.wheels where other.position != position {
      guard let did = other.did.word, let bytes = try? await client.readData(did) else { continue }
      if bytes == backup.bytes, !TPMSSensorID(bytes: bytes).isPlaceholder { throw TPMSError.duplicateID(TPMSSensorID(bytes: bytes).hex) }
    }
    let change = try await write(backup.bytes, restoring: backup, wheel: wheel, tpms: tpms, client: client, security: security,
                                 store: store, vin: vin, allowUnverified: allowUnverified,
                                 allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    return .init(position: position, change: change)
  }

  private static func write(
    _ bytes: [UInt8], restoring backup: CodingBackup?, wheel: TPMSWheelDefinition,
    tpms: ModuleCapabilities.Sourced<TPMSDefinition>, client: UDSClient, security: SecurityDefinition?,
    store: CodingBackupStore, vin: String?, allowUnverified: Bool, allowAIDrafts: Bool, allowUnsourcedAIDrafts: Bool
  ) async throws -> CodingChange {
    let coding = ModuleCapabilities.Sourced(item: coding(for: wheel, in: tpms.item), packID: tpms.packID, verified: tpms.verified)
    let change = try await ModuleOperations.writeCoding(
      coding, to: bytes, restoring: backup, client: client, security: security, store: store, vin: vin,
      allowUnverified: allowUnverified, allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    // With a separate write record, the record the identifier is read from has to follow.
    if let read = wheel.did.word, read != wheel.writeDID.word {
      guard try await client.readData(read) == bytes else { throw ModuleOperationError.verificationFailed }
    }
    return change
  }

  public enum RelearnOutcome: Sendable, Equatable {
    /// The module accepted the start. The definition asks for no result.
    case started([UInt8])
    /// The result the module gave, where the definition does not say what "finished" looks like.
    case reported([UInt8])
    /// The result matched the definition's "finished" pattern.
    case completed([UInt8])
  }

  /// Starts the relearn routine and, when the definition says how a finished relearn looks, asks
  /// for its result once a second until it finishes, fails or the time is up. The module is back in
  /// its default session afterwards, including after an error.
  public static func relearn(
    _ tpms: ModuleCapabilities.Sourced<TPMSDefinition>, client: UDSClient, security: SecurityDefinition?,
    allowUnverified: Bool, allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false,
    sleeper: ModuleOperations.Sleeper = { try await Task.sleep(for: $0) },
    onPoll: (@Sendable (Int, [UInt8]) async -> Bool)? = nil
  ) async throws -> RelearnOutcome {
    guard let routine = tpms.item.relearn else { throw TPMSError.noRelearnRoutine }
    try ModuleOperations.validateWriteDraft(
      isAIDrafted: tpms.item.isAIDrafted || routine.isAIDrafted,
      hasCitedSource: routine.isAIDrafted ? routine.hasCitedSource : tpms.item.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    guard tpms.verified || allowUnverified else { throw ModuleOperationError.unverifiedDefinition }
    guard let rid = routine.rid.word else { throw UDSError.malformed }
    let extended = routine.extendedSession ?? true
    if extended { try await client.start(.extended) }
    var failure: (any Error)?
    var outcome = RelearnOutcome.started([])
    do {
      if routine.security == true {
        try await ModuleOperations.unlock(security, client: client, allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
      }
      var record = try await client.routine(0x01, rid, parameters: routine.parameters?.bytes ?? [])
      outcome = .started(record)
      if routine.results == true {
        if let complete = tpms.item.relearnComplete?.bytes {
          let limit = tpms.item.timeoutSeconds
          var elapsed = 0
          var finished = false
          while !finished {
            try Task.checkCancellation()
            record = try await client.routine(0x03, rid)
            if record.starts(with: complete) {
              finished = true
            } else if let failed = tpms.item.relearnFailed?.bytes, record.starts(with: failed) {
              throw TPMSError.relearnFailed(record)
            } else {
              guard elapsed < limit else { throw TPMSError.relearnTimedOut(seconds: limit, last: record) }
              try await sleeper(.seconds(1))
              elapsed += 1
              if let onPoll, await onPoll(elapsed, record) == false { throw CancellationError() }
            }
          }
          outcome = .completed(record)
        } else {
          outcome = .reported(try await client.routine(0x03, rid))
        }
      }
    } catch { failure = error }
    if extended { _ = await Task { try? await client.start(.standard) }.value }
    if let failure { throw failure }
    return outcome
  }
}

extension WheelPosition {
  /// The key of `name` in the TPMS table.
  var englishName: String {
    switch self {
    case .frontLeft: "Front left"
    case .frontRight: "Front right"
    case .rearLeft: "Rear left"
    case .rearRight: "Rear right"
    case .spare: "Spare wheel"
    }
  }
}
