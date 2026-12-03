import Foundation

/// Read-only diagnostic service used during deterministic record discovery.
public enum DiscoveryService: String, Codable, Sendable, Equatable, CaseIterable {
  /// ISO 14229 ReadDataByIdentifier (2-byte DID).
  case uds22 = "22"
  /// KWP2000 ReadDataByLocalIdentifier (1-byte LID).
  case kwp21 = "21"
}

/// One bounded range of identifiers to read from a module.
public struct DiscoveryRange: Codable, Sendable, Equatable, Identifiable {
  public var id: String { "\(service.rawValue):\(String(format: "%04X-%04X", start, end))" }
  public let service: DiscoveryService
  public let start: UInt16
  public let end: UInt16
  public let label: String
  public let priority: Int

  public init(service: DiscoveryService = .uds22, start: UInt16, end: UInt16, label: String, priority: Int = 1) {
    self.service = service
    self.start = min(start, end)
    self.end = max(start, end)
    self.label = label
    self.priority = priority
  }

  public var count: Int { Int(end) - Int(start) + 1 }

  public var identifiers: [HexBytes] {
    (UInt32(start)...UInt32(end)).map { raw in
      let value = UInt16(raw)
      if service == .kwp21 {
        return HexBytes([UInt8(value & 0xFF)])
      }
      return HexBytes([UInt8(value >> 8), UInt8(value & 0xFF)])
    }
  }
}

/// A single timestamped raw payload returned by a module for a record identifier.
public struct RecordSample: Codable, Sendable, Equatable {
  public let timestamp: Date
  public let bytes: [UInt8]

  public init(timestamp: Date, bytes: [UInt8]) {
    self.timestamp = timestamp
    self.bytes = bytes
  }
}

/// Deterministic record discovery log for one responding DID/LID on a module.
public struct DiscoveredRecord: Identifiable, Codable, Sendable, Equatable {
  public static let maxSamples = 180

  public var id: String { "\(moduleAddress.label):\(service.rawValue):\(identifier.text)" }
  public let moduleAddress: ModuleAddress
  public let service: DiscoveryService
  public let identifier: HexBytes
  public var byteLength: Int
  public var samples: [RecordSample]
  public var firstSeenAt: Date
  public var lastSeenAt: Date

  public init(
    moduleAddress: ModuleAddress, service: DiscoveryService, identifier: HexBytes,
    samples: [RecordSample]
  ) {
    self.moduleAddress = moduleAddress
    self.service = service
    self.identifier = identifier
    self.byteLength = samples.last?.bytes.count ?? 0
    self.samples = Array(samples.suffix(Self.maxSamples))
    self.firstSeenAt = samples.first?.timestamp ?? Date()
    self.lastSeenAt = samples.last?.timestamp ?? Date()
  }

  public mutating func append(_ sample: RecordSample) {
    if samples.isEmpty { firstSeenAt = sample.timestamp }
    lastSeenAt = sample.timestamp
    byteLength = sample.bytes.count
    samples.append(sample)
    if samples.count > Self.maxSamples {
      samples.removeFirst(samples.count - Self.maxSamples)
    }
  }

  /// Byte positions whose values changed across recorded samples.
  public var changingByteIndices: [Int] {
    guard samples.count >= 2, byteLength > 0 else { return [] }
    var changed: [Int] = []
    for idx in 0..<byteLength {
      var first: UInt8?
      for sample in samples where idx < sample.bytes.count {
        let value = sample.bytes[idx]
        if let f = first {
          if f != value { changed.append(idx); break }
        } else {
          first = value
        }
      }
    }
    return changed
  }

  public var byteMin: [UInt8] {
    guard byteLength > 0 else { return [] }
    return (0..<byteLength).map { idx in
      samples.compactMap { idx < $0.bytes.count ? $0.bytes[idx] : nil }.min() ?? 0
    }
  }

  public var byteMax: [UInt8] {
    guard byteLength > 0 else { return [] }
    return (0..<byteLength).map { idx in
      samples.compactMap { idx < $0.bytes.count ? $0.bytes[idx] : nil }.max() ?? 0
    }
  }

  public var distinctSampleCount: Int { Set(samples.map(\.bytes)).count }
  public var isDynamic: Bool { !changingByteIndices.isEmpty }
  public var latestHex: String { samples.last.map { HexBytes($0.bytes).text } ?? "" }

  public var asciiPreview: String? {
    guard let latest = samples.last?.bytes, latest.count >= 2 else { return nil }
    return ModuleIdentificationRecord(did: identifier.word ?? 0, bytes: latest).text
  }
}

public struct DiscoveryProgress: Sendable, Equatable {
  public enum Phase: String, Sendable { case sweeping, sampling, stimulus }
  public let moduleAddress: ModuleAddress
  public let phase: Phase
  public let probed: Int
  public let total: Int
  public let responded: Int
  public let currentIdentifier: String

  public init(
    moduleAddress: ModuleAddress, phase: Phase, probed: Int, total: Int,
    responded: Int, currentIdentifier: String
  ) {
    self.moduleAddress = moduleAddress
    self.phase = phase
    self.probed = probed
    self.total = total
    self.responded = responded
    self.currentIdentifier = currentIdentifier
  }

  public var fraction: Double { total > 0 ? min(1, Double(probed) / Double(total)) : 0 }
}

/// Direction of expected change during a user-performed stimulus test.
public enum StimulusDirection: String, Codable, Sendable, Equatable, CaseIterable {
  case increase
  case decrease
  case toggle
  case change
}

/// A marked time window in which the user performs a physical stimulus (e.g. "Press the brake")
/// while the app records candidate DIDs before, during, and after.
public struct StimulusWindow: Identifiable, Codable, Sendable, Equatable {
  public enum Status: String, Codable, Sendable, Equatable {
    case pending
    case baseline
    case active
    case post
    case completed
    case cancelled
  }

  public let id: UUID
  public let prompt: String
  public let moduleAddress: ModuleAddress
  public let dids: [HexBytes]
  public let expectedDirection: StimulusDirection
  public let durationSeconds: Int
  public var status: Status
  public var baselineStartedAt: Date?
  public var stimulusStartedAt: Date?
  public var stimulusEndedAt: Date?
  public var postEndedAt: Date?
  public var samplesByDID: [String: [RecordSample]]

  public init(
    id: UUID = UUID(), prompt: String, moduleAddress: ModuleAddress, dids: [HexBytes],
    expectedDirection: StimulusDirection = .change, durationSeconds: Int = 6,
    status: Status = .pending, baselineStartedAt: Date? = nil, stimulusStartedAt: Date? = nil,
    stimulusEndedAt: Date? = nil, postEndedAt: Date? = nil,
    samplesByDID: [String: [RecordSample]] = [:]
  ) {
    self.id = id
    self.prompt = prompt
    self.moduleAddress = moduleAddress
    self.dids = dids
    self.expectedDirection = expectedDirection
    self.durationSeconds = min(max(durationSeconds, 2), 30)
    self.status = status
    self.baselineStartedAt = baselineStartedAt
    self.stimulusStartedAt = stimulusStartedAt
    self.stimulusEndedAt = stimulusEndedAt
    self.postEndedAt = postEndedAt
    self.samplesByDID = samplesByDID
  }
}

public enum RecordDiscoveryError: LocalizedError, Equatable, Sendable {
  case rangeTooLarge(Int)
  case invalidIdentifier
  case experimentalWriteDiscoveryDisabled

  public var errorDescription: String? {
    switch self {
    case .rangeTooLarge(let count):
      L10n.format("Sweep range of %d records exceeds the bounded maximum of %d per request.", count, RecordDiscoveryEngine.maxBoundedSweepCount)
    case .invalidIdentifier:
      L10n.text("The record identifier is outside the valid range for this service.")
    case .experimentalWriteDiscoveryDisabled:
      L10n.text("Experimental write-side discovery is switched off. Enable it with acknowledgement in Settings to probe write capabilities.")
    }
  }
}

/// Result of an opt-in experimental write-capability probe.
public struct ExperimentalWriteProbeResult: Codable, Sendable, Equatable {
  public enum ProbeKind: String, Codable, Sendable {
    case extendedSession
    case securitySeedCheck
    case codingReadCheck
  }
  public let moduleAddress: ModuleAddress
  public let kind: ProbeKind
  public let target: String
  public let supported: Bool
  public let responseHex: String?
  public let negativeResponseCode: UInt8?
  public let timestamp: Date

  public init(
    moduleAddress: ModuleAddress, kind: ProbeKind, target: String, supported: Bool,
    responseHex: String? = nil, negativeResponseCode: UInt8? = nil, timestamp: Date = Date()
  ) {
    self.moduleAddress = moduleAddress
    self.kind = kind
    self.target = target
    self.supported = supported
    self.responseHex = responseHex
    self.negativeResponseCode = negativeResponseCode
    self.timestamp = timestamp
  }
}

/// Deterministic, rate-limited, read-only record discovery engine.
/// All normal sweeps use service 0x22 / 0x21 (read tier), so AdapterCommandPolicy admits them unchanged.
public enum RecordDiscoveryEngine {
  public static let maxBoundedSweepCount = 256

  /// Prioritised sweep ranges for a module:
  /// 1. Legislated OBD mirrors (F400–F46F) for immediate correlation
  /// 2. Knowledge-base candidate DIDs for this module/VIN
  /// 3. Standard identification records (F180–F19F)
  /// 4. Common OEM live-value ranges
  public static func prioritisedRanges(
    for address: ModuleAddress, vin: String? = nil, includeDeepRanges: Bool = false
  ) -> [DiscoveryRange] {
    var ranges: [DiscoveryRange] = [
      DiscoveryRange(service: .uds22, start: 0xF400, end: 0xF46F, label: "OBD-II UDS Mirrors (F400–F46F)", priority: 0),
      DiscoveryRange(service: .uds22, start: 0xF180, end: 0xF19F, label: "Identification (F180–F19F)", priority: 1),
      DiscoveryRange(service: .uds22, start: 0x0100, end: 0x013F, label: "OEM Live Block 01xx", priority: 2),
      DiscoveryRange(service: .uds22, start: 0x1000, end: 0x103F, label: "OEM Live Block 10xx", priority: 3),
    ]
    if includeDeepRanges {
      ranges += [
        DiscoveryRange(service: .uds22, start: 0x0200, end: 0x02FF, label: "OEM Block 02xx", priority: 4),
        DiscoveryRange(service: .uds22, start: 0x2000, end: 0x20FF, label: "OEM Block 20xx", priority: 5),
        DiscoveryRange(service: .uds22, start: 0x2200, end: 0x22FF, label: "OEM Block 22xx", priority: 6),
        DiscoveryRange(service: .uds22, start: 0xF470, end: 0xF4FF, label: "Extended OBD Mirrors (F470–F4FF)", priority: 7),
      ]
    }
    return ranges
  }

  /// Extracts specific candidate DIDs from the bundled DiagnosticKnowledge database for a module/VIN.
  public static func knowledgeCandidateIdentifiers(for address: ModuleAddress, vin: String?) -> [(service: DiscoveryService, id: HexBytes)] {
    var seen = Set<String>()
    var result: [(DiscoveryService, HexBytes)] = []
    let ovms = DiagnosticKnowledge.shared.ovmsRecords(request: address.request)
    for entry in ovms {
      guard let hex = HexBytes(text: entry.record.identifier) else { continue }
      let service: DiscoveryService?
      if entry.record.service == "22", hex.bytes.count == 2 { service = .uds22 }
      else if entry.record.service == "21", hex.bytes.count == 1 { service = .kwp21 }
      else { service = nil }
      if let service, seen.insert("\(service.rawValue):\(hex.text)").inserted {
        result.append((service, hex))
      }
    }
    if let vin {
      for mfr in DiagnosticKnowledge.shared.manufacturers(forVIN: vin) {
        for rec in mfr.records ?? [] {
          if let hex = HexBytes(text: rec.did), hex.bytes.count == 2,
             seen.insert("22:\(hex.text)").inserted {
            result.append((.uds22, hex))
          }
        }
      }
    }
    return result
  }

  /// Sweeps a single bounded range on one module (enforcing the 256-record cap for AI/API requests).
  public static func boundedSweep(
    client: UDSClient,
    service: DiscoveryService = .uds22,
    start: UInt16,
    end: UInt16,
    samplesPerHit: Int = 2,
    interRequestDelay: Duration = .milliseconds(25),
    sleeper: ModuleOperations.Sleeper = { try await Task.sleep(for: $0) },
    now: @Sendable () -> Date = { Date() },
    onProgress: (@Sendable (DiscoveryProgress) async -> Bool)? = nil
  ) async throws -> [DiscoveredRecord] {
    let low = min(start, end)
    let high = max(start, end)
    if service == .kwp21, high > 0xFF { throw RecordDiscoveryError.invalidIdentifier }
    let total = Int(high) - Int(low) + 1
    guard total <= maxBoundedSweepCount else { throw RecordDiscoveryError.rangeTooLarge(total) }
    let range = DiscoveryRange(service: service, start: low, end: high, label: String(format: "%04X–%04X", low, high))
    return try await sweep(
      client: client,
      identifiers: range.identifiers.map { (service, $0) },
      samplesPerHit: min(max(samplesPerHit, 1), 6),
      interRequestDelay: interRequestDelay,
      sleeper: sleeper,
      now: now,
      onProgress: onProgress
    )
  }

  /// Sweeps an explicit ordered list of `(DiscoveryService, HexBytes)` identifiers at read tier.
  public static func sweep(
    client: UDSClient,
    identifiers: [(service: DiscoveryService, id: HexBytes)],
    samplesPerHit: Int = 2,
    interRequestDelay: Duration = .milliseconds(25),
    sleeper: ModuleOperations.Sleeper = { try await Task.sleep(for: $0) },
    now: @Sendable () -> Date = { Date() },
    onProgress: (@Sendable (DiscoveryProgress) async -> Bool)? = nil,
    onDiscovered: (@Sendable (DiscoveredRecord) async -> Void)? = nil
  ) async throws -> [DiscoveredRecord] {
    var results: [DiscoveredRecord] = []
    let total = identifiers.count
    for (index, item) in identifiers.enumerated() {
      try Task.checkCancellation()
      let bytes = item.id.bytes
      let valid = (item.service == .uds22 && bytes.count == 2) || (item.service == .kwp21 && bytes.count == 1)
      guard valid else { continue }
      do {
        let payload = try await client.read(identifier: bytes)
        var record = DiscoveredRecord(
          moduleAddress: client.address,
          service: item.service,
          identifier: item.id,
          samples: [RecordSample(timestamp: now(), bytes: payload)]
        )
        if samplesPerHit > 1 {
          for _ in 1..<samplesPerHit {
            try Task.checkCancellation()
            if interRequestDelay > .zero { try await sleeper(interRequestDelay) }
            if let followUp = try? await client.read(identifier: bytes) {
              record.append(RecordSample(timestamp: now(), bytes: followUp))
            }
          }
        }
        results.append(record)
        if let onDiscovered { await onDiscovered(record) }
      } catch let error as UDSError {
        switch error {
        case .negative, .noResponse, .responsePending:
          break
        case .malformed, .requestTooLong:
          break
        }
      }
      if let onProgress {
        let keepGoing = await onProgress(DiscoveryProgress(
          moduleAddress: client.address,
          phase: .sweeping,
          probed: index + 1,
          total: total,
          responded: results.count,
          currentIdentifier: item.id.text
        ))
        if !keepGoing { break }
      }
      if interRequestDelay > .zero, index + 1 < total {
        try await sleeper(interRequestDelay)
      }
    }
    return results
  }

  /// Repeatedly samples a targeted set of responding identifiers (for live volatility watch or stimulus capture).
  public static func sampleRecords(
    client: UDSClient,
    identifiers: [HexBytes],
    rounds: Int,
    interval: Duration = .milliseconds(250),
    sleeper: ModuleOperations.Sleeper = { try await Task.sleep(for: $0) },
    now: @Sendable () -> Date = { Date() },
    onRound: (@Sendable (Int, [String: RecordSample]) async -> Bool)? = nil
  ) async throws -> [String: [RecordSample]] {
    var collected: [String: [RecordSample]] = [:]
    let safeRounds = min(max(rounds, 1), 120)
    for round in 0..<safeRounds {
      try Task.checkCancellation()
      var roundSamples: [String: RecordSample] = [:]
      for id in identifiers {
        try Task.checkCancellation()
        guard (1...2).contains(id.bytes.count) else { continue }
        if let payload = try? await client.read(identifier: id.bytes) {
          let sample = RecordSample(timestamp: now(), bytes: payload)
          collected[id.text, default: []].append(sample)
          roundSamples[id.text] = sample
        }
      }
      if let onRound {
        let keepGoing = await onRound(round + 1, roundSamples)
        if !keepGoing { break }
      }
      if interval > .zero, round + 1 < safeRounds {
        try await sleeper(interval)
      }
    }
    return collected
  }

  /// Opt-in capability probe. It never writes data or sends a security key, but it is not free of
  /// effect: an extended session suspends some module functions while it lasts, and on some
  /// modules repeated seed requests start a delay timer or count as access attempts.
  /// Requires explicit user opt-in (`allowExperimentalWriteDiscovery == true`) and an active grant
  /// matching the service tier (`.actuate` for extended session, `.code` for security seed check).
  /// The module is asked to return to its standard session on every exit path, including errors.
  public static func probeWriteCapability(
    client: UDSClient,
    kind: ExperimentalWriteProbeResult.ProbeKind,
    securityLevel: UInt8 = 0x01,
    codingDID: UInt16 = 0x0600,
    allowExperimentalWriteDiscovery: Bool,
    now: @Sendable () -> Date = { Date() }
  ) async throws -> ExperimentalWriteProbeResult {
    guard allowExperimentalWriteDiscovery else {
      throw RecordDiscoveryError.experimentalWriteDiscoveryDisabled
    }
    switch kind {
    case .codingReadCheck:
      do {
        let bytes = try await client.readData(codingDID)
        return ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: String(format: "%04X", codingDID),
          supported: true, responseHex: HexBytes(bytes).text, timestamp: now())
      } catch UDSError.negative(_, let code) {
        return ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: String(format: "%04X", codingDID),
          supported: false, negativeResponseCode: code, timestamp: now())
      }

    case .extendedSession:
      do {
        try await client.start(.extended)
        await returnToStandardSession(client)
        return ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: "10 03",
          supported: true, responseHex: "50 03", timestamp: now())
      } catch UDSError.negative(_, let code) {
        return ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: "10 03",
          supported: false, negativeResponseCode: code, timestamp: now())
      } catch {
        // A lost answer does not prove the session stayed closed.
        await returnToStandardSession(client)
        throw error
      }

    case .securitySeedCheck:
      // Only requests the seed for an odd level and never submits a key.
      let oddLevel = securityLevel | 0x01
      var outcome: ExperimentalWriteProbeResult
      do {
        try await client.start(.extended)
        let seed = try await client.securitySeed(level: oddLevel)
        outcome = ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: String(format: "27 %02X", oddLevel),
          supported: true, responseHex: HexBytes(seed).text, timestamp: now())
      } catch UDSError.negative(_, let code) {
        outcome = ExperimentalWriteProbeResult(
          moduleAddress: client.address, kind: kind, target: String(format: "27 %02X", oddLevel),
          supported: false, negativeResponseCode: code, timestamp: now())
      } catch {
        await returnToStandardSession(client)
        throw error
      }
      await returnToStandardSession(client)
      return outcome
    }
  }

  /// Runs outside the caller's task so a cancelled probe still closes the session it opened.
  private static func returnToStandardSession(_ client: UDSClient) async {
    _ = await Task { try? await client.start(.standard) }.value
  }
}
