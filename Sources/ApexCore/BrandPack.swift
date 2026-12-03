import Foundation

public struct LocalizedName: Codable, Sendable, Equatable {
  public let en: String
  public let de: String?
  public init(en: String, de: String? = nil) {
    self.en = en
    self.de = de
  }
  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    en = try fields.decode(String.self, forKey: .en)
    let supplied = try fields.decodeIfPresent(String.self, forKey: .de)
    de = supplied ?? (decoder.userInfo[BundledDefinitionNames.decoderKey] as? Bool == true
      ? BundledDefinitionNames.german(en) : nil)
  }
  public var text: String { L10n.language == .german ? (de ?? en) : en }
}

/// Bytes written as hexadecimal text in definition files, such as "F40C" or "03 01".
public struct HexBytes: Codable, Sendable, Equatable, Hashable {
  public let bytes: [UInt8]
  public init(_ bytes: [UInt8]) { self.bytes = bytes }
  public init?(text: String) {
    let compact = text.filter { !$0.isWhitespace }
    guard compact.count.isMultiple(of: 2), compact.allSatisfy(\.isHexDigit) else { return nil }
    var result: [UInt8] = []
    var index = compact.startIndex
    while index < compact.endIndex {
      let end = compact.index(index, offsetBy: 2)
      result.append(UInt8(compact[index..<end], radix: 16)!)
      index = end
    }
    bytes = result
  }
  public init(from decoder: any Decoder) throws {
    let text = try decoder.singleValueContainer().decode(String.self)
    guard let value = HexBytes(text: text) else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid hexadecimal bytes"))
    }
    self = value
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(text)
  }
  public var text: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
  /// A two-byte identifier, or nil when the value has another length.
  public var word: UInt16? { bytes.count == 2 ? UInt16(bytes[0]) << 8 | UInt16(bytes[1]) : nil }
}

/// Trust progression for a discovered or AI-drafted definition item.
/// Only validated or confirmed items render as named live values; lower levels stay raw.
public enum DefinitionTrust: String, Codable, Sendable, Equatable, Comparable, CaseIterable {
  case hypothesis
  case answered
  case validated
  case confirmed

  private var rank: Int {
    switch self {
    case .hypothesis: 0
    case .answered: 1
    case .validated: 2
    case .confirmed: 3
    }
  }
  public static func < (lhs: DefinitionTrust, rhs: DefinitionTrust) -> Bool { lhs.rank < rhs.rank }
  public var isNamedValueEligible: Bool { self >= .validated }
}

/// Validation and provenance metadata recorded alongside a parameter or write definition.
public struct DefinitionEvidence: Codable, Sendable, Equatable {
  public var source: String?
  public var citedSource: String?
  public var referencePID: String?
  public var correlation: Double?
  public var stimulusPrompt: String?
  public var stimulusDelta: Double?
  public var sampleCount: Int?
  public var minObserved: Double?
  public var maxObserved: Double?
  public var notes: String?
  public var aiDrafted: Bool?
  public var recordedAt: Date?

  public init(
    source: String? = nil, citedSource: String? = nil, referencePID: String? = nil, correlation: Double? = nil,
    stimulusPrompt: String? = nil, stimulusDelta: Double? = nil, sampleCount: Int? = nil,
    minObserved: Double? = nil, maxObserved: Double? = nil, notes: String? = nil,
    aiDrafted: Bool? = nil, recordedAt: Date? = nil
  ) {
    self.source = source
    self.citedSource = citedSource
    self.referencePID = referencePID
    self.correlation = correlation
    self.stimulusPrompt = stimulusPrompt
    self.stimulusDelta = stimulusDelta
    self.sampleCount = sampleCount
    self.minObserved = minObserved
    self.maxObserved = maxObserved
    self.notes = notes
    self.aiDrafted = aiDrafted
    self.recordedAt = recordedAt
  }

  /// The citation as a web address a person can open and read. Free text does not count: nothing
  /// can be checked against "service manual". OBDVektor never fetches or verifies the page itself.
  public var citationURL: URL? {
    guard let cited = citedSource?.trimmingCharacters(in: .whitespacesAndNewlines), cited.utf8.count <= 300,
      let components = URLComponents(string: cited), let scheme = components.scheme?.lowercased(),
      scheme == "https" || scheme == "http", let host = components.host, host.contains("."), !host.hasPrefix(".")
    else { return nil }
    return components.url
  }

  public var hasCitedSource: Bool { citationURL != nil }
}

/// Identification snapshot of one module used to scope vehicle-specific profiles.
public struct ModuleFingerprint: Codable, Sendable, Equatable, Hashable {
  public let request: HexBytes
  public let response: HexBytes
  public var partNumber: String?
  public var hardwareVersion: String?
  public var softwareVersion: String?
  public var systemName: String?

  public init(
    request: HexBytes, response: HexBytes, partNumber: String? = nil,
    hardwareVersion: String? = nil, softwareVersion: String? = nil, systemName: String? = nil
  ) {
    self.request = request
    self.response = response
    self.partNumber = partNumber
    self.hardwareVersion = hardwareVersion
    self.softwareVersion = softwareVersion
    self.systemName = systemName
  }

  public var canAddress: ModuleAddress? {
    guard let req = request.word, let res = response.word else { return nil }
    return ModuleAddress(request: req, response: res)
  }
}

/// Vehicle scope tying a profile pack to a VIN make prefix and exact module part/software versions.
public struct VehicleFingerprint: Codable, Sendable, Equatable {
  public enum MatchResult: Sendable, Equatable {
    case exact
    case softwareMismatch([ModuleMismatch])
    case differentVehicle
  }

  public struct ModuleMismatch: Sendable, Equatable {
    public let request: UInt16
    public let expectedPartNumber: String?
    public let observedPartNumber: String?
    public let expectedSoftwareVersion: String?
    public let observedSoftwareVersion: String?

    public init(
      request: UInt16, expectedPartNumber: String?, observedPartNumber: String?,
      expectedSoftwareVersion: String?, observedSoftwareVersion: String?
    ) {
      self.request = request
      self.expectedPartNumber = expectedPartNumber
      self.observedPartNumber = observedPartNumber
      self.expectedSoftwareVersion = expectedSoftwareVersion
      self.observedSoftwareVersion = observedSoftwareVersion
    }
  }

  /// Make prefix of the VIN (WMI, first 3 characters), or nil if no VIN was available.
  public var vinPrefix: String?
  public var modules: [ModuleFingerprint]

  public init(vinPrefix: String? = nil, modules: [ModuleFingerprint]) {
    let trimmed = vinPrefix?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    self.vinPrefix = trimmed.flatMap { $0.isEmpty ? nil : String($0.prefix(3)) }
    self.modules = modules.sorted { ($0.request.word ?? 0) < ($1.request.word ?? 0) }
  }

  /// Canonical stable string identifying this exact make-prefix + module part/SW combination.
  public var canonicalKey: String {
    let prefix = vinPrefix ?? "ANY"
    let mods = modules.map { mod in
      let addr = mod.request.word.map { String(format: "%03X", $0) } ?? mod.request.text
      let part = (mod.partNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let sw = (mod.softwareVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return "\(addr):\(part):\(sw)"
    }.joined(separator: "|")
    return "\(prefix)//\(mods)"
  }

  /// Compares this profile scope against a live vehicle fingerprint.
  /// Never returns `.exact` if any fingerprinted module's part number or software version differs.
  public func match(against observed: VehicleFingerprint) -> MatchResult {
    if let expectedPrefix = vinPrefix, let observedPrefix = observed.vinPrefix,
       expectedPrefix.uppercased() != observedPrefix.uppercased() {
      return .differentVehicle
    }
    if vinPrefix != nil && observed.vinPrefix == nil {
      return .differentVehicle
    }
    guard !modules.isEmpty else { return .differentVehicle }
    let observedByReq = Dictionary(observed.modules.compactMap { mod in
      mod.request.word.map { ($0, mod) }
    }, uniquingKeysWith: { first, _ in first })

    var mismatches: [ModuleMismatch] = []
    var matchedCount = 0
    for expected in modules {
      guard let req = expected.request.word, let live = observedByReq[req] else {
        return .differentVehicle
      }
      let expectedPart = expected.partNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
      let observedPart = live.partNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
      let expectedSW = expected.softwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
      let observedSW = live.softwareVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
      let partMismatch = expectedPart != nil && expectedPart != observedPart
      let swMismatch = expectedSW != nil && expectedSW != observedSW
      if partMismatch || swMismatch {
        mismatches.append(.init(
          request: req, expectedPartNumber: expectedPart, observedPartNumber: observedPart,
          expectedSoftwareVersion: expectedSW, observedSoftwareVersion: observedSW))
      } else {
        matchedCount += 1
      }
    }
    if !mismatches.isEmpty { return .softwareMismatch(mismatches) }
    return matchedCount == modules.count ? .exact : .differentVehicle
  }
}

public struct ParameterDefinition: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: LocalizedName
  public let did: HexBytes
  public var offset: Int?
  public var length: Int?
  public var littleEndian: Bool?
  public var bitOffset: Int?
  public var bitLength: Int?
  public var text: Bool?
  public var signed: Bool?
  public var scale: Double?
  public var bias: Double?
  public var unit: String?
  public var decimals: Int?
  /// Discrete value labels keyed by decimal integer string (e.g. "0", "1") or hex ("0x01").
  public var values: [String: LocalizedName]?
  public var trust: DefinitionTrust?
  public var confidence: Double?
  public var evidence: DefinitionEvidence?
  public var expectedMin: Double?
  public var expectedMax: Double?

  public init(
    id: String, name: LocalizedName, did: HexBytes, offset: Int? = nil, length: Int? = nil,
    littleEndian: Bool? = nil, bitOffset: Int? = nil, bitLength: Int? = nil,
    text: Bool? = nil, signed: Bool? = nil, scale: Double? = nil, bias: Double? = nil,
    unit: String? = nil, decimals: Int? = nil, values: [String: LocalizedName]? = nil,
    trust: DefinitionTrust? = nil, confidence: Double? = nil, evidence: DefinitionEvidence? = nil,
    expectedMin: Double? = nil, expectedMax: Double? = nil
  ) {
    self.id = id
    self.name = name
    self.did = did
    self.offset = offset
    self.length = length
    self.littleEndian = littleEndian
    self.bitOffset = bitOffset
    self.bitLength = bitLength
    self.text = text
    self.signed = signed
    self.scale = scale
    self.bias = bias
    self.unit = unit
    self.decimals = decimals
    self.values = values
    self.trust = trust
    self.confidence = confidence
    self.evidence = evidence
    self.expectedMin = expectedMin
    self.expectedMax = expectedMax
  }

  /// True when this parameter should be displayed as a named value (either a standard pack item
  /// without trust staging, or a discovered item that reached validated/confirmed trust).
  public var isNamedValue: Bool { trust?.isNamedValueEligible ?? true }

  /// Extracts the raw integer (applying endianness, optional bitfield shift/mask, and optional sign extension).
  public func rawInteger(in record: [UInt8]) -> Int64? {
    let start = offset ?? 0
    let count = length ?? 1
    guard text != true, start >= 0, (1...4).contains(count), record.count >= start + count else { return nil }
    var raw: UInt32 = 0
    let slice = record[start..<(start + count)]
    if littleEndian == true {
      for (index, byte) in slice.enumerated() { raw |= UInt32(byte) << UInt32(index * 8) }
    } else {
      for byte in slice { raw = raw << 8 | UInt32(byte) }
    }
    let totalBits = count * 8
    let effectiveBits: Int
    if bitOffset != nil || bitLength != nil {
      let shift = bitOffset ?? 0
      let width = bitLength ?? 1
      guard shift >= 0, width >= 1, shift + width <= totalBits else { return nil }
      raw >>= UInt32(shift)
      if width < 32 { raw &= (UInt32(1) << UInt32(width)) - 1 }
      effectiveBits = width
    } else {
      effectiveBits = totalBits
    }
    if signed == true {
      let signMask: UInt32 = UInt32(1) << UInt32(effectiveBits - 1)
      if raw & signMask != 0 {
        let modulus: Int64 = Int64(1) << Int64(effectiveBits)
        return Int64(raw) - modulus
      }
    }
    return Int64(raw)
  }

  /// The numeric value of this parameter in a record, or nil when the record is too short.
  public func value(in record: [UInt8]) -> Double? {
    guard let raw = rawInteger(in: record) else { return nil }
    return Double(raw) * (scale ?? 1) + (bias ?? 0)
  }

  /// Resolves an enumeration label when `values` defines the decoded integer state.
  public func enumeration(in record: [UInt8]) -> LocalizedName? {
    guard let values, !values.isEmpty, let raw = rawInteger(in: record) else { return nil }
    if let direct = values[String(raw)] { return direct }
    if raw >= 0 {
      let hexUpper = String(format: "0x%X", raw)
      let hexPadded = String(format: "0x%02X", raw)
      if let found = values[hexUpper] ?? values[hexPadded] ?? values[hexUpper.lowercased()] ?? values[hexPadded.lowercased()] {
        return found
      }
    }
    return nil
  }

  public func string(in record: [UInt8]) -> String? {
    guard text == true else { return nil }
    return ModuleIdentificationRecord(did: did.word ?? 0, bytes: Array(record.dropFirst(offset ?? 0))).text
  }
}

/// An output the tester drives for a bounded time with InputOutputControlByIdentifier.
public struct ActuatorDefinition: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: LocalizedName
  public let did: HexBytes
  /// Control state sent with "short term adjustment".
  public let state: HexBytes
  public let seconds: Int
  public var note: LocalizedName?
  public var trust: DefinitionTrust?
  public var confidence: Double?
  public var evidence: DefinitionEvidence?

  public init(
    id: String, name: LocalizedName, did: HexBytes, state: HexBytes, seconds: Int,
    note: LocalizedName? = nil, trust: DefinitionTrust? = nil, confidence: Double? = nil,
    evidence: DefinitionEvidence? = nil
  ) {
    self.id = id
    self.name = name
    self.did = did
    self.state = state
    self.seconds = seconds
    self.note = note
    self.trust = trust
    self.confidence = confidence
    self.evidence = evidence
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }
}

public struct RoutineDefinition: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: LocalizedName
  public let rid: HexBytes
  public var parameters: HexBytes?
  /// Ask the module for routine results after starting it.
  public var results: Bool?
  public var extendedSession: Bool?
  public var security: Bool?
  /// What the routine changes, shown in the confirmation.
  public var note: LocalizedName?
  public var trust: DefinitionTrust?
  public var confidence: Double?
  public var evidence: DefinitionEvidence?

  public init(
    id: String, name: LocalizedName, rid: HexBytes, parameters: HexBytes? = nil,
    results: Bool? = nil, extendedSession: Bool? = nil, security: Bool? = nil,
    note: LocalizedName? = nil, trust: DefinitionTrust? = nil, confidence: Double? = nil,
    evidence: DefinitionEvidence? = nil
  ) {
    self.id = id
    self.name = name
    self.rid = rid
    self.parameters = parameters
    self.results = results
    self.extendedSession = extendedSession
    self.security = security
    self.note = note
    self.trust = trust
    self.confidence = confidence
    self.evidence = evidence
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }
}

public struct CodingDefinition: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: LocalizedName
  public let did: HexBytes
  public var security: Bool?
  public var note: LocalizedName?
  public var trust: DefinitionTrust?
  public var confidence: Double?
  public var evidence: DefinitionEvidence?

  public init(
    id: String, name: LocalizedName, did: HexBytes, security: Bool? = nil,
    note: LocalizedName? = nil, trust: DefinitionTrust? = nil, confidence: Double? = nil,
    evidence: DefinitionEvidence? = nil
  ) {
    self.id = id
    self.name = name
    self.did = did
    self.security = security
    self.note = note
    self.trust = trust
    self.confidence = confidence
    self.evidence = evidence
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }
}

public struct SecurityDefinition: Codable, Sendable, Equatable {
  public enum Algorithm: String, Codable, Sendable { case add, xor }
  public let level: UInt8
  public let algorithm: Algorithm
  public let constant: HexBytes
  public var trust: DefinitionTrust?
  public var evidence: DefinitionEvidence?

  public init(
    level: UInt8, algorithm: Algorithm, constant: HexBytes,
    trust: DefinitionTrust? = nil, evidence: DefinitionEvidence? = nil
  ) {
    self.level = level
    self.algorithm = algorithm
    self.constant = constant
    self.trust = trust
    self.evidence = evidence
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }

  public func key(for seed: [UInt8]) -> [UInt8] {
    guard !seed.isEmpty, !constant.bytes.isEmpty else { return seed }
    switch algorithm {
    case .xor: return seed.enumerated().map { $1 ^ constant.bytes[$0 % constant.bytes.count] }
    case .add:
      var result = seed
      var carry = 0
      let padded = Array(repeating: UInt8(0), count: max(0, seed.count - constant.bytes.count)) + constant.bytes.suffix(seed.count)
      for index in stride(from: seed.count - 1, through: 0, by: -1) {
        let sum = Int(seed[index]) + Int(padded[index]) + carry
        result[index] = UInt8(sum & 0xFF)
        carry = sum >> 8
      }
      return result
    }
  }
}

public struct ModuleDefinition: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: LocalizedName
  /// CAN request and response identifiers. Omitted for definitions that apply to every module.
  public var request: HexBytes?
  public var response: HexBytes?
  /// DoIP logical address.
  public var doip: HexBytes?
  public var parameters: [ParameterDefinition]?
  public var actuators: [ActuatorDefinition]?
  public var routines: [RoutineDefinition]?
  public var codings: [CodingDefinition]?
  public var security: SecurityDefinition?
  /// Tyre pressure sensors this module learns, when it is the vehicle's TPMS module.
  public var tpms: TPMSDefinition?

  public init(
    id: String, name: LocalizedName, request: HexBytes? = nil, response: HexBytes? = nil,
    doip: HexBytes? = nil, parameters: [ParameterDefinition]? = nil,
    actuators: [ActuatorDefinition]? = nil, routines: [RoutineDefinition]? = nil,
    codings: [CodingDefinition]? = nil, security: SecurityDefinition? = nil, tpms: TPMSDefinition? = nil
  ) {
    self.id = id
    self.name = name
    self.request = request
    self.response = response
    self.doip = doip
    self.parameters = parameters
    self.actuators = actuators
    self.routines = routines
    self.codings = codings
    self.security = security
    self.tpms = tpms
  }

  public var canAddress: ModuleAddress? {
    guard let request = request?.word, let response = response?.word else { return nil }
    return .init(request: request, response: response)
  }
  public var doipAddress: ModuleAddress? { doip?.word.map { .init(request: $0, response: $0) } }
  public var appliesToEveryModule: Bool { request == nil && doip == nil }
  public func matches(_ address: ModuleAddress) -> Bool {
    appliesToEveryModule || canAddress == address || doipAddress == address
  }
}

public enum BrandPackError: LocalizedError, Equatable, Sendable {
  case invalid(String)
  public var errorDescription: String? {
    switch self {
    case .invalid(let reason): L10n.format("The definition file is invalid: %@", reason)
    }
  }
}

public struct BrandPack: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let version: Int
  /// True only for definitions confirmed on a vehicle. User files are always treated as unverified.
  public var verified: Bool
  public var source: String?
  /// True for definitions of one vehicle line. They start switched off so other cars are not asked for them.
  public var vehicleSpecific: Bool?
  /// Optional vehicle fingerprint scope. When present, this pack loads only on an exact make + module part/SW match.
  public var fingerprint: VehicleFingerprint?
  public var modules: [ModuleDefinition]

  public init(
    id: String, name: String, version: Int, verified: Bool, source: String? = nil,
    vehicleSpecific: Bool? = nil, fingerprint: VehicleFingerprint? = nil, modules: [ModuleDefinition]
  ) {
    self.id = id
    self.name = name
    self.version = version
    self.verified = verified
    self.source = source
    self.vehicleSpecific = vehicleSpecific
    self.fingerprint = fingerprint
    self.modules = modules
  }

  public static func decode(_ data: Data, trusted: Bool) throws -> BrandPack {
    try decode(data, trusted: trusted, localizeBundledNames: false)
  }

  fileprivate static func decode(_ data: Data, trusted: Bool, localizeBundledNames: Bool) throws -> BrandPack {
    guard data.count <= 4 * 1024 * 1024 else { throw BrandPackError.invalid("larger than 4 MB") }
    let decoder = JSONDecoder()
    decoder.userInfo[BundledDefinitionNames.decoderKey] = localizeBundledNames
    decoder.dateDecodingStrategy = .iso8601
    var pack: BrandPack
    do { pack = try decoder.decode(BrandPack.self, from: data) } catch {
      throw BrandPackError.invalid(String(describing: error).prefix(160).description)
    }
    if !trusted { pack.verified = false }
    try pack.validate()
    return pack
  }

  public func encode() throws -> Data {
    try validate()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }

  func validate() throws {
    func fail(_ reason: String) -> BrandPackError { .invalid(reason) }
    guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { throw fail("pack id") }
    guard Set(modules.map(\.id)).count == modules.count else { throw fail("duplicate module id") }
    if let fingerprint {
      for mod in fingerprint.modules {
        guard let address = mod.canAddress, AdapterCommandPolicy.diagnosticRequestIDs.contains(address.request),
          AdapterCommandPolicy.diagnosticRequestIDs.contains(address.response), address.request != 0x7DF
        else { throw fail("fingerprint CAN identifiers must be 0700–07FF") }
      }
    }
    for module in modules {
      let place = "module \(module.id)"
      if module.request != nil || module.response != nil {
        guard let address = module.canAddress, AdapterCommandPolicy.diagnosticRequestIDs.contains(address.request),
          AdapterCommandPolicy.diagnosticRequestIDs.contains(address.response), address.request != 0x7DF
        else { throw fail("\(place): CAN identifiers must be 0700–07FF") }
      }
      if let doip = module.doip, doip.word == nil { throw fail("\(place): DoIP address must be two bytes") }
      for parameter in module.parameters ?? [] {
        // One identifier byte is a KWP2000 local identifier, two are a UDS record.
        let byteLength = parameter.length ?? 1
        guard (1...2).contains(parameter.did.bytes.count), (parameter.offset ?? 0) >= 0, (1...4).contains(byteLength) else {
          throw fail("\(place): parameter \(parameter.id)")
        }
        if parameter.bitOffset != nil || parameter.bitLength != nil {
          let bitOffset = parameter.bitOffset ?? 0
          let bitLength = parameter.bitLength ?? 1
          guard bitOffset >= 0, bitLength >= 1, bitOffset + bitLength <= byteLength * 8 else {
            throw fail("\(place): parameter \(parameter.id) bitfield out of range")
          }
        }
        if let confidence = parameter.confidence, !(0...1).contains(confidence) {
          throw fail("\(place): parameter \(parameter.id) confidence out of range")
        }
      }
      for actuator in module.actuators ?? [] {
        guard actuator.did.word != nil, (1...30).contains(actuator.seconds), actuator.state.bytes.count <= 16 else {
          throw fail("\(place): actuator \(actuator.id) needs a two-byte record and 1–30 seconds")
        }
      }
      for routine in module.routines ?? [] {
        guard routine.rid.word != nil, (routine.parameters?.bytes.count ?? 0) <= 32 else { throw fail("\(place): routine \(routine.id)") }
      }
      for coding in module.codings ?? [] {
        guard coding.did.word != nil else { throw fail("\(place): coding \(coding.id)") }
      }
      if let tpms = module.tpms, let problem = DefinitionValidator.problems(in: tpms, module: module).first {
        throw fail("\(place): tpms \(problem)")
      }
    }
  }
}

/// The definitions that apply to one module, merged from every pack.
public struct ModuleCapabilities: Sendable, Equatable {
  public struct Sourced<Item: Sendable & Equatable>: Sendable, Equatable {
    public let item: Item
    public let packID: String
    public let verified: Bool
    public init(item: Item, packID: String, verified: Bool) {
      self.item = item
      self.packID = packID
      self.verified = verified
    }
  }
  public var name: LocalizedName?
  public var parameters: [Sourced<ParameterDefinition>] = []
  public var actuators: [Sourced<ActuatorDefinition>] = []
  public var routines: [Sourced<RoutineDefinition>] = []
  public var codings: [Sourced<CodingDefinition>] = []
  public var security: SecurityDefinition?
  public var tpms: Sourced<TPMSDefinition>?
  public var isEmpty: Bool { parameters.isEmpty && actuators.isEmpty && routines.isEmpty && codings.isEmpty && tpms == nil }
}

public struct BrandPackLibrary: Sendable {
  public let packs: [BrandPack]
  public init(packs: [BrandPack]) { self.packs = packs }

  public static var userDirectory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Vector/Definitions", isDirectory: true)
  }

  /// A bundled vehicle pack that stays on disk until the user switches it on.
  public struct CatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let modules: Int
    public let values: Int
    public init(id: String, name: String, modules: Int, values: Int) {
      self.id = id
      self.name = name
      self.modules = modules
      self.values = values
    }
  }

  /// The hundreds of OBDb vehicle packs shipped with the app. Reading them all at launch would
  /// cost seconds and memory for packs nobody switched on, so only this index is read eagerly.
  public static let onDemandCatalog: [CatalogEntry] = {
    guard let url = Bundle.module.url(forResource: "obdb-index", withExtension: "json"), let data = try? Data(contentsOf: url),
      let entries = try? JSONDecoder().decode([CatalogEntry].self, from: data)
    else { return [] }
    return entries
  }()

  /// Loads one on-demand pack by identifier, or nil when the bundle has none.
  public static func onDemandPack(_ id: String) -> BrandPack? {
    guard id.hasPrefix("obdb-"), id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
      let url = Bundle.module.url(forResource: "pack-" + id, withExtension: "json"), let data = try? Data(contentsOf: url)
    else { return nil }
    return try? BrandPack.decode(data, trusted: true, localizeBundledNames: true)
  }

  /// Bundled packs, the on-demand packs named in `onDemand`, and every readable `.json` or
  /// `.csv` file in the user's definitions folder.
  public static func load(
    userDirectory: URL? = BrandPackLibrary.userDirectory, onDemand: Set<String> = []
  ) -> (library: BrandPackLibrary, problems: [String]) {
    var packs: [BrandPack] = []
    var problems: [String] = []
    let bundled = (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
      .filter { $0.lastPathComponent.hasPrefix("pack-") && !$0.lastPathComponent.hasPrefix("pack-obdb-") }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    for url in bundled {
      if let data = try? Data(contentsOf: url),
        let pack = try? BrandPack.decode(data, trusted: true, localizeBundledNames: true) { packs.append(pack) }
    }
    for id in onDemand.sorted() {
      if let pack = onDemandPack(id) { packs.append(pack) }
    }
    let files = userDirectory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
    for url in files.filter({ ["json", "csv"].contains($0.pathExtension.lowercased()) }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
      do {
        // A .csv file is a Torque Pro extended-PID list and a JSON file with `commands` is an
        // OBDb signal set. Both are converted on load.
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        let pack: BrandPack
        if url.pathExtension.lowercased() == "csv" {
          pack = try TorqueImport.pack(from: data, fileName: name).pack
        } else if OBDbImport.looksLikeSignalSet(data) {
          pack = try OBDbImport.pack(from: data, fileName: name).pack
        } else {
          pack = try BrandPack.decode(data, trusted: false)
        }
        if let existing = packs.firstIndex(where: { $0.id == pack.id }) {
          // A signal set the user downloaded is newer than the bundled copy of the same vehicle.
          // Hand-written packs may not take over another pack's identifier.
          if pack.id.hasPrefix("obdb-") { packs[existing] = pack } else { problems.append("\(url.lastPathComponent): \(pack.id)") }
        } else {
          packs.append(pack)
        }
      } catch { problems.append("\(url.lastPathComponent): \(L10n.error(error))") }
    }
    return (.init(packs: packs), problems)
  }

  public func capabilities(
    for address: ModuleAddress, packIDs: Set<String>? = nil,
    fingerprint: VehicleFingerprint? = nil, includeUnvalidated: Bool = false
  ) -> ModuleCapabilities {
    var result = ModuleCapabilities()
    for pack in packs where packIDs?.contains(pack.id) ?? true {
      if let scope = pack.fingerprint {
        guard let fingerprint, scope.match(against: fingerprint) == .exact else { continue }
      }
      for module in pack.modules where module.matches(address) {
        if !module.appliesToEveryModule, result.name == nil { result.name = module.name }
        let params = (module.parameters ?? []).filter { includeUnvalidated || $0.isNamedValue }
        result.parameters += params.map { .init(item: $0, packID: pack.id, verified: pack.verified) }
        result.actuators += (module.actuators ?? []).map { .init(item: $0, packID: pack.id, verified: pack.verified) }
        result.routines += (module.routines ?? []).map { .init(item: $0, packID: pack.id, verified: pack.verified) }
        result.codings += (module.codings ?? []).map { .init(item: $0, packID: pack.id, verified: pack.verified) }
        if !module.appliesToEveryModule, result.security == nil { result.security = module.security }
        // TPMS belongs to one addressed module; the first enabled pack that describes it wins.
        if !module.appliesToEveryModule, result.tpms == nil, let tpms = module.tpms {
          result.tpms = .init(item: tpms, packID: pack.id, verified: pack.verified)
        }
      }
    }
    return result
  }

  /// Known module addresses of one pack, used where a bus cannot be swept.
  public func addresses(in packID: String, doip: Bool) -> [(address: ModuleAddress, name: LocalizedName)] {
    (packs.first { $0.id == packID }?.modules ?? []).compactMap { module in
      (doip ? module.doipAddress : module.canAddress).map { ($0, module.name) }
    }
  }
}
