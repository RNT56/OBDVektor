import Foundation

public struct ParameterReading: Identifiable, Sendable, Equatable {
  public var id: String { packID + ":" + definition.id }
  public let definition: ParameterDefinition
  public let packID: String
  public let value: Double?
  public let text: String?
  public let enumLabel: String?
  public let raw: [UInt8]
  /// Negative response code when the module declined the record.
  public let declined: UInt8?
  public let timestamp: Date

  public init(
    definition: ParameterDefinition, packID: String, value: Double?, text: String?,
    enumLabel: String? = nil, raw: [UInt8], declined: UInt8?, timestamp: Date
  ) {
    self.definition = definition
    self.packID = packID
    self.value = value
    self.text = text
    self.enumLabel = enumLabel
    self.raw = raw
    self.declined = declined
    self.timestamp = timestamp
  }
}

public struct CodingBackup: Codable, Sendable, Equatable, Identifiable {
  public let id: UUID
  public let createdAt: Date
  public let address: ModuleAddress
  public let did: UInt16
  public let bytes: [UInt8]
  /// Part number and software version at backup time. A restore requires both to match.
  public let partNumber: String?
  public let softwareVersion: String?
  public let vin: String?
  public var hex: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
}

public actor CodingBackupStore {
  public static let shared = CodingBackupStore(
    directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Vector/CodingBackups", isDirectory: true))
  public nonisolated let directory: URL
  public init(directory: URL) { self.directory = directory }

  public func save(_ backup: CodingBackup) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let url = directory.appendingPathComponent("\(backup.id.uuidString).json")
    try encoder.encode(backup).write(to: url, options: [.atomic])
    // Reading it back proves the backup exists before anything is written to the vehicle.
    let stored = try load(url)
    guard stored.id == backup.id, stored.bytes == backup.bytes else { throw CocoaError(.fileWriteUnknown) }
  }

  public func backups(for address: ModuleAddress, did: UInt16) -> [CodingBackup] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.compactMap { try? load($0) }
      .filter { $0.address == address && $0.did == did }.sorted { $0.createdAt > $1.createdAt }
  }

  private func load(_ url: URL) throws -> CodingBackup {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(CodingBackup.self, from: Data(contentsOf: url))
  }
}

public enum ModuleOperationError: LocalizedError, Equatable, Sendable {
  case unverifiedDefinition
  case aiWriteDraftDisallowed
  case aiWriteDraftUncited
  case codingLengthChanged(expected: Int, actual: Int)
  case backupMismatch
  case verificationFailed
  case securityUndefined

  public var errorDescription: String? {
    switch self {
    case .unverifiedDefinition: L10n.text("This definition is unverified. Allow unverified definitions in Settings to use it.")
    case .aiWriteDraftDisallowed: L10n.text("This write definition was drafted by AI. Enable AI write drafts in Settings to use it.")
    case .aiWriteDraftUncited: L10n.text("This AI write draft has no cited source. Enable experimental write discovery in Settings to use unsourced drafts.")
    case .codingLengthChanged(let expected, let actual):
      L10n.format("The coding must stay %d bytes long. The new value has %d.", expected, actual)
    case .backupMismatch: L10n.text("This backup belongs to a module with another part number or software version.")
    case .verificationFailed: L10n.text("The module accepted the write, but reading it back returned another value.")
    case .securityUndefined: L10n.text("The module requires security access and no definition supplies it.")
    }
  }
}

public struct ActuatorOutcome: Sendable, Equatable {
  /// Seconds the output was driven before control was returned.
  public let seconds: Int
  /// False when the request to return control was not acknowledged.
  public let controlReturned: Bool
}

public struct CodingChange: Sendable, Equatable {
  public let backup: CodingBackup
  public let written: [UInt8]
}

/// Multi-request procedures. Each one leaves the module in its default session, including after an error.
public enum ModuleOperations {
  public typealias Sleeper = @Sendable (Duration) async throws -> Void

  /// Identification and fault memory of one module over any link, or nil when nothing answers there.
  public static func identify(_ address: ModuleAddress, link: any DiagnosticLink) async throws -> ScannedModule? {
    let client = UDSClient(link: link, address: address)
    do { _ = try await client.readData(0xF186) } catch let error as UDSError {
      guard case .negative = error else { return nil }
    } catch is DoIPError { return nil }
    var module = ScannedModule(requestID: address.request, responseID: String(format: "%03X", address.response))
    for did in ModuleScanPlan.identificationDIDs {
      if let bytes = try? await client.readData(did), !bytes.isEmpty { module.identification.append(.init(did: did, bytes: bytes)) }
    }
    do {
      module.codes = try await client.readFaults()
      module.faultMemory = .read
    } catch UDSError.negative(_, let code) {
      module.faultMemory = [0x11, 0x12, 0x7E, 0x7F].contains(code) ? .unsupported : .refused
      module.negativeResponseCode = code
    } catch is UDSError { module.faultMemory = .noResponse }
    return module
  }

  /// One request per distinct record, shared by every parameter decoded from it.
  public static func read(
    _ parameters: [ModuleCapabilities.Sourced<ParameterDefinition>], client: UDSClient, now: Date = Date()
  ) async throws -> [ParameterReading] {
    // Two identifier bytes are a UDS record, one byte is a KWP2000 local identifier.
    var records: [[UInt8]: Result<[UInt8], UDSError>] = [:]
    var readings: [ParameterReading] = []
    for parameter in parameters {
      let did = parameter.item.did.bytes
      guard did.count == 1 || did.count == 2 else { continue }
      if records[did] == nil {
        do { records[did] = .success(try await client.read(identifier: did)) } catch let error as UDSError {
          // A declined or silent record is an answer about that record, not a failed link.
          guard case .negative = error else {
            if error == .noResponse || error == .responsePending { records[did] = .failure(error); continue }
            throw error
          }
          records[did] = .failure(error)
        }
      }
      switch records[did]! {
      case .success(let record):
        let named = parameter.item.isNamedValue
        readings.append(.init(
          definition: parameter.item, packID: parameter.packID,
          value: named ? parameter.item.value(in: record) : nil,
          text: named ? parameter.item.string(in: record) : nil,
          enumLabel: named ? parameter.item.enumeration(in: record)?.text : nil,
          raw: record, declined: nil, timestamp: now))
      case .failure(let error):
        guard case .negative(_, let code) = error else { continue }
        readings.append(.init(
          definition: parameter.item, packID: parameter.packID, value: nil, text: nil, enumLabel: nil, raw: [], declined: code, timestamp: now))
      }
    }
    return readings
  }

  static func validateWriteDraft(
    isAIDrafted: Bool, hasCitedSource: Bool, allowAIDrafts: Bool, allowUnsourcedAIDrafts: Bool
  ) throws {
    guard isAIDrafted else { return }
    guard allowAIDrafts else { throw ModuleOperationError.aiWriteDraftDisallowed }
    if !hasCitedSource, !allowUnsourcedAIDrafts { throw ModuleOperationError.aiWriteDraftUncited }
  }

  /// Drives one output for its defined time, keeping the extended session alive, then returns control.
  public static func runActuator(
    _ actuator: ModuleCapabilities.Sourced<ActuatorDefinition>, client: UDSClient, allowUnverified: Bool,
    allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false,
    sleeper: Sleeper = { try await Task.sleep(for: $0) }, onSecond: (@Sendable (Int) async -> Bool)? = nil
  ) async throws -> ActuatorOutcome {
    try validateWriteDraft(
      isAIDrafted: actuator.item.isAIDrafted, hasCitedSource: actuator.item.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    guard actuator.verified || allowUnverified else { throw ModuleOperationError.unverifiedDefinition }
    guard let did = actuator.item.did.word else { throw UDSError.malformed }
    let total = min(max(actuator.item.seconds, 1), 30)
    try await client.start(.extended)
    var elapsed = 0
    var failure: (any Error)?
    do {
      _ = try await client.ioControl(did, parameter: 0x03, state: actuator.item.state.bytes)
      while elapsed < total {
        try await sleeper(.seconds(1))
        elapsed += 1
        if let onSecond, await onSecond(elapsed) == false { break }
        // S3 is five seconds; a keep-alive every other second holds the session.
        if elapsed.isMultiple(of: 2), elapsed < total { try await client.testerPresent() }
      }
    } catch { failure = error }
    // The output must not stay driven, so the release runs even when this task was cancelled.
    let returned = await Task { () -> Bool in
      let released = (try? await client.ioControl(did, parameter: 0x00)) != nil
      try? await client.start(.standard)
      return released
    }.value
    if let failure { throw failure }
    return .init(seconds: elapsed, controlReturned: returned)
  }

  public static func unlock(
    _ security: SecurityDefinition?, client: UDSClient,
    allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false
  ) async throws {
    guard let security else { throw ModuleOperationError.securityUndefined }
    try validateWriteDraft(
      isAIDrafted: security.isAIDrafted, hasCitedSource: security.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    let seed = try await client.securitySeed(level: security.level)
    // An all-zero seed means the level is already unlocked.
    guard seed.contains(where: { $0 != 0 }) else { return }
    try await client.securityKey(level: security.level, key: security.key(for: seed))
  }

  /// Starts a routine and returns the status record the module sent, with results when defined.
  public static func runRoutine(
    _ routine: ModuleCapabilities.Sourced<RoutineDefinition>, client: UDSClient, security: SecurityDefinition?,
    allowUnverified: Bool, allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false
  ) async throws -> [UInt8] {
    try validateWriteDraft(
      isAIDrafted: routine.item.isAIDrafted, hasCitedSource: routine.item.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    guard routine.verified || allowUnverified else { throw ModuleOperationError.unverifiedDefinition }
    guard let rid = routine.item.rid.word else { throw UDSError.malformed }
    let extended = routine.item.extendedSession ?? true
    if extended { try await client.start(.extended) }
    var failure: (any Error)?
    var record: [UInt8] = []
    do {
      if routine.item.security == true {
        try await unlock(security, client: client, allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
      }
      record = try await client.routine(0x01, rid, parameters: routine.item.parameters?.bytes ?? [])
      if routine.item.results == true { record = try await client.routine(0x03, rid) }
    } catch { failure = error }
    if extended { _ = await Task { try? await client.start(.standard) }.value }
    if let failure { throw failure }
    return record
  }

  public static func readCoding(_ coding: CodingDefinition, client: UDSClient, vin: String?) async throws -> CodingBackup {
    guard let did = coding.did.word else { throw UDSError.malformed }
    let bytes = try await client.readData(did)
    func identity(_ record: UInt16) async -> String? {
      guard let data = try? await client.readData(record) else { return nil }
      let value = ModuleIdentificationRecord(did: record, bytes: data)
      return value.text ?? value.hex
    }
    return CodingBackup(
      id: UUID(), createdAt: Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)),
      address: client.address, did: did, bytes: bytes,
      partNumber: await identity(0xF187), softwareVersion: await identity(0xF189), vin: vin)
  }

  /// Saves the current coding, writes the new value and reads it back. Nothing is written unless
  /// the backup is on disk and the length is unchanged.
  public static func writeCoding(
    _ coding: ModuleCapabilities.Sourced<CodingDefinition>, to newBytes: [UInt8], restoring source: CodingBackup? = nil,
    client: UDSClient, security: SecurityDefinition?, store: CodingBackupStore, vin: String?, allowUnverified: Bool,
    allowAIDrafts: Bool = false, allowUnsourcedAIDrafts: Bool = false
  ) async throws -> CodingChange {
    try validateWriteDraft(
      isAIDrafted: coding.item.isAIDrafted, hasCitedSource: coding.item.hasCitedSource,
      allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
    guard coding.verified || allowUnverified else { throw ModuleOperationError.unverifiedDefinition }
    guard let did = coding.item.did.word else { throw UDSError.malformed }
    let current = try await readCoding(coding.item, client: client, vin: vin)
    if let source {
      guard source.address == client.address, source.did == did, source.bytes == newBytes,
        source.partNumber == current.partNumber, source.softwareVersion == current.softwareVersion
      else { throw ModuleOperationError.backupMismatch }
    }
    guard newBytes.count == current.bytes.count, !newBytes.isEmpty else {
      throw ModuleOperationError.codingLengthChanged(expected: current.bytes.count, actual: newBytes.count)
    }
    try await store.save(current)
    try await client.start(.extended)
    var failure: (any Error)?
    do {
      if coding.item.security == true {
        try await unlock(security, client: client, allowAIDrafts: allowAIDrafts, allowUnsourcedAIDrafts: allowUnsourcedAIDrafts)
      }
      try await client.writeData(did, newBytes)
      guard try await client.readData(did) == newBytes else { throw ModuleOperationError.verificationFailed }
    } catch { failure = error }
    _ = await Task { try? await client.start(.standard) }.value
    if let failure { throw failure }
    return .init(backup: current, written: newBytes)
  }
}

/// A set of in-memory modules that answer like UDS servers. It backs the simulated vehicle and
/// the tests, and applies the same access check as a hardware link.
public actor SimulatedModuleLink: DiagnosticLink {
  public struct Module: Sendable {
    public var records: [UInt16: [UInt8]]
    public var writable: Set<UInt16>
    public var outputs: Set<UInt16>
    public var routines: [UInt16: [UInt8]]
    public var faults: [ModuleDiagnosticCode]
    public var security: SecurityDefinition?
    /// Successive answers to "request routine results" after a start; the last one repeats.
    public var routineResults: [UInt16: [[UInt8]]]
    public init(
      records: [UInt16: [UInt8]] = [:], writable: Set<UInt16> = [], outputs: Set<UInt16> = [],
      routines: [UInt16: [UInt8]] = [:], faults: [ModuleDiagnosticCode] = [], security: SecurityDefinition? = nil,
      routineResults: [UInt16: [[UInt8]]] = [:]
    ) {
      self.records = records
      self.writable = writable
      self.outputs = outputs
      self.routines = routines
      self.faults = faults
      self.security = security
      self.routineResults = routineResults
    }
  }
  private struct State {
    var extended = false; var unlocked = false; var seed: [UInt8] = []; var driven: Set<UInt16> = []
    var polls: [UInt16: Int] = [:]
  }

  private var modules: [ModuleAddress: Module]
  private var states: [ModuleAddress: State] = [:]
  private let authorization: AccessAuthorization?
  public private(set) var log: [(address: ModuleAddress, request: [UInt8])] = []

  public init(modules: [ModuleAddress: Module], authorization: AccessAuthorization?) {
    self.modules = modules
    self.authorization = authorization
  }
  public func module(_ address: ModuleAddress) -> Module? { modules[address] }
  public func updateRecord(_ did: UInt16, on address: ModuleAddress, to bytes: [UInt8]) {
    modules[address]?.records[did] = bytes
  }
  public func drivenOutputs(_ address: ModuleAddress) -> Set<UInt16> { states[address]?.driven ?? [] }
  public func isExtended(_ address: ModuleAddress) -> Bool { states[address]?.extended ?? false }

  public func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    try Task.checkCancellation()
    try await AdapterCommandPolicy.authorize(request: request, with: authorization)
    log.append((address, request))
    guard var module = modules[address], let service = request.first else { throw UDSError.noResponse }
    var state = states[address] ?? State()
    defer {
      modules[address] = module
      states[address] = state
    }
    func negative(_ code: UInt8) -> [UInt8] { [0x7F, service, code] }
    func word(_ index: Int) -> UInt16? { request.count > index + 1 ? UInt16(request[index]) << 8 | UInt16(request[index + 1]) : nil }
    let locked = module.security != nil && !state.unlocked
    switch service {
    case 0x10:
      guard request.count == 2 else { return negative(0x13) }
      state.extended = request[1] == 0x03
      if !state.extended {
        state.unlocked = false
        state.driven = []
      }
      return [0x50, request[1], 0x00, 0x32, 0x01, 0xF4]
    case 0x3E: return [0x7E, 0x00]
    case 0x22:
      guard let did = word(1), let record = module.records[did] else { return negative(0x31) }
      return [0x62, request[1], request[2]] + record
    case 0x21:
      // Local identifiers share the record table under 0x0000–0x00FF.
      guard request.count == 2, let record = module.records[UInt16(request[1])] else { return negative(0x31) }
      return [0x61, request[1]] + record
    case 0x19:
      guard request.count == 3, request[1] == 0x02 else { return negative(0x12) }
      return [0x59, 0x02, 0xFF] + module.faults.filter { $0.status & request[2] != 0 }.flatMap {
        [UInt8($0.raw >> 16), UInt8(($0.raw >> 8) & 0xFF), UInt8($0.raw & 0xFF), $0.status]
      }
    case 0x14:
      module.faults = []
      return [0x54]
    case 0x27:
      guard state.extended else { return negative(0x7F) }
      guard let security = module.security, request.count >= 2 else { return negative(0x12) }
      if request[1] == security.level {
        state.seed = [0x12, 0x34, 0x56, 0x78]
        return [0x67, request[1]] + state.seed
      }
      guard request[1] == security.level + 1, !state.seed.isEmpty else { return negative(0x24) }
      guard Array(request.dropFirst(2)) == security.key(for: state.seed) else { return negative(0x35) }
      state.unlocked = true
      return [0x67, request[1]]
    case 0x2F:
      guard state.extended else { return negative(0x7F) }
      guard let did = word(1), module.outputs.contains(did), request.count >= 4 else { return negative(0x31) }
      if request[3] == 0x03 { state.driven.insert(did) } else { state.driven.remove(did) }
      return [0x6F, request[1], request[2], request[3]]
    case 0x31:
      guard let rid = word(2), let result = module.routines[rid] else { return negative(0x31) }
      guard state.extended else { return negative(0x7F) }
      if locked { return negative(0x33) }
      if let sequence = module.routineResults[rid], !sequence.isEmpty {
        if request[1] == 0x01 { state.polls[rid] = 0 }
        if request[1] == 0x03 {
          // Results of a routine that was never started are a sequence error.
          guard let asked = state.polls[rid] else { return negative(0x24) }
          state.polls[rid] = asked + 1
          return [0x71, request[1], request[2], request[3]] + sequence[min(asked, sequence.count - 1)]
        }
      }
      return [0x71, request[1], request[2], request[3]] + result
    case 0x2E:
      guard let did = word(1), module.writable.contains(did), let current = module.records[did] else { return negative(0x31) }
      guard state.extended else { return negative(0x7F) }
      if locked { return negative(0x33) }
      guard request.count - 3 == current.count else { return negative(0x13) }
      module.records[did] = Array(request.dropFirst(3))
      return [0x6E, request[1], request[2]]
    default: return negative(0x11)
    }
  }
}
