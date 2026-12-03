import CryptoKit
import Foundation

extension VehicleFingerprint {
  /// Builds a vehicle fingerprint from a completed module scan and optional OBD-II VIN.
  public init(scan: ModuleScanResult, vin: String?) {
    let resolvedVIN = vin?.trimmingCharacters(in: .whitespacesAndNewlines)
      ?? scan.modules.compactMap { $0.record(0xF190)?.text }.first
    let moduleFingerprints: [ModuleFingerprint] = scan.modules.map { module in
      let responseWord = UInt16(module.responseID, radix: 16) ?? module.requestID
      let reqBytes = HexBytes([UInt8(module.requestID >> 8), UInt8(module.requestID & 0xFF)])
      let resBytes = HexBytes([UInt8(responseWord >> 8), UInt8(responseWord & 0xFF)])
      return ModuleFingerprint(
        request: reqBytes,
        response: resBytes,
        partNumber: module.record(0xF187)?.text ?? module.record(0xF187)?.hex,
        hardwareVersion: module.record(0xF191)?.text ?? module.record(0xF191)?.hex,
        softwareVersion: module.record(0xF189)?.text ?? module.record(0xF189)?.hex,
        systemName: module.record(0xF197)?.text
      )
    }
    self.init(vinPrefix: resolvedVIN, modules: moduleFingerprints)
  }

  /// Short deterministic digest for filenames and UI badges.
  public var shortDigest: String {
    let hash = SHA256.hash(data: Data(canonicalKey.utf8))
    return hash.prefix(5).map { String(format: "%02x", $0) }.joined()
  }

  /// Human-readable summary of the make prefix and module count.
  public var badgeLabel: String {
    let prefix = vinPrefix ?? "—"
    return "\(prefix)·\(shortDigest.prefix(6).uppercased())"
  }
}

/// Coverage metrics for one discovered module against loaded definitions and active candidates.
public struct ModuleCoverageSummary: Identifiable, Sendable, Equatable {
  public var id: UInt16 { address.request }
  public let address: ModuleAddress
  public let name: String
  public let partNumber: String?
  public let hardwareVersion: String?
  public let softwareVersion: String?
  public let definedParameters: Int
  public let definedActions: Int
  public let discoveredRecords: Int
  public let changingRecords: Int
  public let validatedCandidates: Int
  public let confirmedCandidates: Int
  public let pendingCandidates: Int

  public init(
    address: ModuleAddress, name: String, partNumber: String? = nil,
    hardwareVersion: String? = nil, softwareVersion: String? = nil,
    definedParameters: Int = 0, definedActions: Int = 0,
    discoveredRecords: Int = 0, changingRecords: Int = 0,
    validatedCandidates: Int = 0, confirmedCandidates: Int = 0, pendingCandidates: Int = 0
  ) {
    self.address = address
    self.name = name
    self.partNumber = partNumber
    self.hardwareVersion = hardwareVersion
    self.softwareVersion = softwareVersion
    self.definedParameters = definedParameters
    self.definedActions = definedActions
    self.discoveredRecords = discoveredRecords
    self.changingRecords = changingRecords
    self.validatedCandidates = validatedCandidates
    self.confirmedCandidates = confirmedCandidates
    self.pendingCandidates = pendingCandidates
  }

  public var hasDefinitions: Bool { definedParameters > 0 || definedActions > 0 || confirmedCandidates > 0 }

  /// Fraction of discovered records covered by validated/confirmed definitions or loaded pack parameters.
  public var coverageFraction: Double {
    let covered = definedParameters + validatedCandidates + confirmedCandidates
    let denominator = max(discoveredRecords, covered, 1)
    guard covered > 0 else { return 0 }
    return min(1, Double(covered) / Double(denominator))
  }
}

/// Outcome of comparing a connected vehicle's fingerprint against local profiles and loaded packs.
public enum VehicleProfileMatch: Sendable, Equatable {
  case matched(BrandPack)
  case softwareMismatch(BrandPack, [VehicleFingerprint.ModuleMismatch])
  case newVehicle(totalModules: Int, definedModules: Int)
}

/// One candidate definition under review in the Profile Builder.
public struct ProfileCandidate: Identifiable, Codable, Sendable, Equatable {
  public enum Kind: Codable, Sendable, Equatable {
    case parameter(ParameterDefinition)
    case actuator(ActuatorDefinition)
    case routine(RoutineDefinition)
    case coding(CodingDefinition)
    case security(SecurityDefinition)

    public var isWriteAction: Bool {
      switch self {
      case .parameter: false
      case .actuator, .routine, .coding, .security: true
      }
    }

    public var kindName: String {
      switch self {
      case .parameter: "parameter"
      case .actuator: "actuator"
      case .routine: "routine"
      case .coding: "coding"
      case .security: "security"
      }
    }
  }

  public enum Decision: String, Codable, Sendable, Equatable, CaseIterable {
    case pending
    case accepted
    case rejected
  }

  public let id: UUID
  public let moduleAddress: ModuleAddress
  public var kind: Kind
  public var trust: DefinitionTrust
  public var confidence: Double
  public var validation: ValidationReport?
  public var decision: Decision
  public var proposedBy: String
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(), moduleAddress: ModuleAddress, kind: Kind,
    trust: DefinitionTrust = .hypothesis, confidence: Double = 0,
    validation: ValidationReport? = nil, decision: Decision = .pending,
    proposedBy: String = "ai", createdAt: Date = Date(), updatedAt: Date = Date()
  ) {
    self.id = id
    self.moduleAddress = moduleAddress
    self.kind = kind
    self.trust = trust
    self.confidence = confidence
    self.validation = validation
    self.decision = decision
    self.proposedBy = proposedBy
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  public var definitionID: String {
    switch kind {
    case .parameter(let item): item.id
    case .actuator(let item): item.id
    case .routine(let item): item.id
    case .coding(let item): item.id
    case .security(let item): "security-l\(item.level)"
    }
  }

  public var displayName: String {
    switch kind {
    case .parameter(let item): item.name.text
    case .actuator(let item): item.name.text
    case .routine(let item): item.name.text
    case .coding(let item): item.name.text
    case .security(let item): L10n.format("Security level 0x%02X", Int(item.level))
    }
  }

  public var identifierText: String {
    switch kind {
    case .parameter(let item): item.did.text
    case .actuator(let item): item.did.text
    case .routine(let item): item.rid.text
    case .coding(let item): item.did.text
    case .security(let item): String(format: "L%02X", item.level)
    }
  }

  public var evidence: DefinitionEvidence? {
    switch kind {
    case .parameter(let item): item.evidence
    case .actuator(let item): item.evidence
    case .routine(let item): item.evidence
    case .coding(let item): item.evidence
    case .security(let item): item.evidence
    }
  }

  public var isAIDrafted: Bool { evidence?.aiDrafted == true || proposedBy == "ai" || proposedBy == "mcp" }
  public var hasCitedSource: Bool { evidence?.hasCitedSource == true }
  public var isWriteAction: Bool { kind.isWriteAction }
}

/// Persists fingerprint-scoped vehicle profiles as standard BrandPack JSON files.
/// Profiles are scoped to a VIN make prefix and module part/software versions so they
/// never load onto a vehicle running different module firmware.
public actor VehicleProfileStore {
  public static let shared = VehicleProfileStore(
    directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Vector/Profiles", isDirectory: true)
  )

  public nonisolated let directory: URL

  public init(directory: URL) { self.directory = directory }

  public func allProfiles() -> [BrandPack] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return files
      .filter { $0.pathExtension.lowercased() == "json" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
      .compactMap { url in
        guard let data = try? Data(contentsOf: url),
              let pack = try? BrandPack.decode(data, trusted: false),
              pack.fingerprint != nil else { return nil }
        return pack
      }
  }

  public func save(_ pack: BrandPack) throws -> URL {
    guard pack.fingerprint != nil else {
      throw BrandPackError.invalid("vehicle profile must include a fingerprint scope")
    }
    let data = try pack.encode()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    let filename = "\(pack.id).json"
    let url = directory.appendingPathComponent(filename)
    try data.write(to: url, options: [.atomic])
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return url
  }

  public func delete(packID: String) throws {
    let url = directory.appendingPathComponent("\(packID).json")
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
  }

  /// Matches an observed vehicle fingerprint against stored profiles, falling back to
  /// counting how many modules have existing definitions in `library`.
  public func match(
    fingerprint: VehicleFingerprint, library: BrandPackLibrary, activePackIDs: Set<String>? = nil
  ) -> VehicleProfileMatch {
    let stored = allProfiles()
    var mismatchFound: (BrandPack, [VehicleFingerprint.ModuleMismatch])?
    for pack in stored {
      guard let scope = pack.fingerprint else { continue }
      switch scope.match(against: fingerprint) {
      case .exact:
        return .matched(pack)
      case .softwareMismatch(let mismatches):
        if mismatchFound == nil { mismatchFound = (pack, mismatches) }
      case .differentVehicle:
        continue
      }
    }
    if let (pack, mismatches) = mismatchFound {
      return .softwareMismatch(pack, mismatches)
    }
    let definedModules = fingerprint.modules.filter { mod in
      guard let address = mod.canAddress else { return false }
      let caps = library.capabilities(for: address, packIDs: activePackIDs, fingerprint: fingerprint)
      // Ignore universal ISO-standard-only matches when checking whether a module has vehicle-specific definitions.
      let specificParams = caps.parameters.filter { $0.packID != "iso-standard" }
      return !specificParams.isEmpty || !caps.actuators.isEmpty || !caps.routines.isEmpty || !caps.codings.isEmpty
    }.count
    return .newVehicle(totalModules: fingerprint.modules.count, definedModules: definedModules)
  }

  /// Builds a clean fingerprint-scoped `BrandPack` from accepted (or validated) candidates.
  /// Unvalidated parameters remain excluded from named values; accepted items are promoted to `.confirmed`.
  public static func buildPack(
    id: String, name: String, fingerprint: VehicleFingerprint,
    candidates: [ProfileCandidate], source: String? = nil
  ) -> BrandPack {
    let accepted = candidates.filter { $0.decision == .accepted }
    let byAddress = Dictionary(grouping: accepted, by: \.moduleAddress)

    var moduleDefs: [ModuleDefinition] = []
    var usedIDs = Set<String>()
    for mod in fingerprint.modules {
      guard let address = mod.canAddress else { continue }
      let items = byAddress[address] ?? []
      guard !items.isEmpty else { continue }
      var params: [ParameterDefinition] = []
      var actuators: [ActuatorDefinition] = []
      var routines: [RoutineDefinition] = []
      var codings: [CodingDefinition] = []
      var security: SecurityDefinition?

      for candidate in items {
        switch candidate.kind {
        case .parameter(var p):
          p.trust = .confirmed
          p.confidence = candidate.confidence
          params.append(p)
        case .actuator(var a):
          a.trust = .confirmed
          a.confidence = candidate.confidence
          actuators.append(a)
        case .routine(var r):
          r.trust = .confirmed
          r.confidence = candidate.confidence
          routines.append(r)
        case .coding(var c):
          c.trust = .confirmed
          c.confidence = candidate.confidence
          codings.append(c)
        case .security(var s):
          s.trust = .confirmed
          security = s
        }
      }

      let baseID = String(format: "mod-%03x", address.request)
      var uniqueID = baseID
      var suffix = 2
      while !usedIDs.insert(uniqueID).inserted {
        uniqueID = "\(baseID)-\(suffix)"
        suffix += 1
      }
      let title = mod.systemName ?? String(format: "Module %03X", address.request)
      moduleDefs.append(ModuleDefinition(
        id: uniqueID,
        name: LocalizedName(en: title),
        request: mod.request,
        response: mod.response,
        parameters: params.isEmpty ? nil : params,
        actuators: actuators.isEmpty ? nil : actuators,
        routines: routines.isEmpty ? nil : routines,
        codings: codings.isEmpty ? nil : codings,
        security: security
      ))
    }

    let safeID = sanitizePackID(id)
    return BrandPack(
      id: safeID,
      name: name,
      version: 1,
      verified: false,
      source: source ?? "Built and validated on vehicle fingerprint \(fingerprint.badgeLabel)",
      vehicleSpecific: true,
      fingerprint: fingerprint,
      modules: moduleDefs
    )
  }

  public static func sanitizePackID(_ raw: String) -> String {
    let cleaned = raw.lowercased().map { char -> Character in
      (char.isLetter || char.isNumber || char == "-" || char == ".") ? char : "-"
    }
    let collapsed = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    return collapsed.isEmpty ? "vehicle-profile" : String(collapsed.prefix(48))
  }
}
