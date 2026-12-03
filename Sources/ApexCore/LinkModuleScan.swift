import Foundation

/// A module sweep over any diagnostic link, for the transports an ELM327's 11-bit sweep cannot reach.
public enum LinkModuleScan {
  /// The addresses a sweep of `transport` probes. TP 2.0 and K-line have their own sweeps.
  public static func candidates(_ transport: ModuleTransport) -> [ModuleAddress] {
    switch transport {
    case .can29: (0x00...0xFF).filter { $0 != ISOTPRoute.testerAddress }.map { ModuleAddress.can29($0) }
    case .bmwExtended: (0x00...0xEF).map { ModuleAddress.bmw($0) }
    // Toyota reaches its body modules behind the main body ECU's identifiers.
    case .extendedAddress: (0x00...0xFF).map { ModuleAddress.extended(request: 0x750, response: 0x758, target: $0) }
    case .can11, .tp20, .kline: []
    }
  }

  /// Probes each candidate with one short read, then reads identification and fault memory from
  /// every module that answered. `onProgress` returns false to stop; modules read so far are kept.
  public static func scan(
    link: any DiagnosticLink, candidates: [ModuleAddress], probeTimeout: Duration = .milliseconds(60),
    onProgress: (@Sendable (ModuleScanProgress) async -> Bool)? = nil
  ) async throws -> ModuleScanResult {
    let startedAt = Date()
    var found: [ModuleAddress] = []
    var probed = 0
    var stopped = false
    for address in candidates {
      try Task.checkCancellation()
      if try await answers(address, link: link, timeout: probeTimeout) { found.append(address) }
      probed += 1
      if let onProgress,
        await onProgress(.init(phase: .discovering, completed: probed, total: candidates.count, found: found.count)) == false
      {
        stopped = true
        break
      }
    }
    let sweepStopped = stopped
    var modules: [ScannedModule] = []
    for (index, address) in found.enumerated() {
      try Task.checkCancellation()
      modules.append(try await read(address, link: link))
      if let onProgress,
        await onProgress(.init(phase: .reading, completed: index + 1, total: found.count, found: found.count)) == false,
        !sweepStopped
      {
        stopped = true
        break
      }
    }
    return .init(
      modules: modules, startedAt: startedAt, completedAt: Date(), probedAddresses: probed,
      totalAddresses: candidates.count, isComplete: !stopped && probed == candidates.count, flowControlConfigured: true)
  }

  /// True when the module gives any answer, positive or negative, to a one-frame read.
  static func answers(_ address: ModuleAddress, link: any DiagnosticLink, timeout: Duration) async throws -> Bool {
    do {
      let probe = ModuleScanPlan.probeDID
      _ = try await link.transact([0x22, UInt8(probe >> 8), UInt8(probe & 0xFF)], to: address, timeout: timeout)
      return true
    } catch UDSError.noResponse {
      return false
    } catch UDSError.responsePending {
      return true
    }
  }

  /// Identification and fault memory of one module. A module that rejects the UDS reads is
  /// asked again with the KWP2000 services that modules built before UDS answer.
  public static func read(_ address: ModuleAddress, link: any DiagnosticLink) async throws -> ScannedModule {
    let client = UDSClient(link: link, address: address)
    var module = ScannedModule(
      requestID: address.request, responseID: address.label, transport: address.transport)
    var legacy = address.transport?.usesKWP2000 == true
    if !legacy {
      for did in ModuleScanPlan.identificationDIDs {
        do {
          let bytes = try await client.readData(did)
          if !bytes.isEmpty { module.identification.append(.init(did: did, bytes: bytes)) }
        } catch UDSError.negative(_, let code) where code == 0x11 || code == 0x7F {
          legacy = true
          break
        } catch is UDSError {
          continue
        }
      }
    }
    if legacy {
      // ReadEcuIdentification: 0x9B is the VW/Audi record, 0x80 the BMW one, 0x90 the VIN.
      for option: UInt8 in [0x9B, 0x80, 0x90] {
        if let bytes = try? await client.request([0x1A, option], echo: 2), !bytes.isEmpty {
          module.identification.append(.init(did: 0x1A00 | UInt16(option), bytes: bytes))
        }
      }
      await readLegacyFaults(into: &module, client: client)
    } else {
      await readFaults(into: &module, client: client)
    }
    return module
  }

  private static func readFaults(into module: inout ScannedModule, client: UDSClient) async {
    do {
      module.codes = try await client.readFaults(mask: ModuleScanPlan.statusMask)
      module.faultMemory = .read
    } catch UDSError.negative(_, let code) {
      module.faultMemory = [0x11, 0x12, 0x7E, 0x7F].contains(code) ? .unsupported : .refused
      module.negativeResponseCode = code
    } catch {
      module.faultMemory = .noResponse
    }
  }

  private static func readLegacyFaults(into module: inout ScannedModule, client: UDSClient) async {
    // Stored codes of all groups. BMW modules expect the group FFFF, others FF00.
    for group: [UInt8] in [[0xFF, 0x00], [0xFF, 0xFF]] {
      do {
        let payload = try await client.request([0x18, 0x02] + group, echo: 1, timeout: .seconds(6))
        module.codes = KWP2000Faults.codes(payload)
        module.faultMemory = .read
        module.negativeResponseCode = nil
        return
      } catch UDSError.negative(_, let code) {
        module.faultMemory = [0x11, 0x12].contains(code) ? .unsupported : .refused
        module.negativeResponseCode = code
        if code != 0x31 && code != 0x12 { return }
      } catch {
        module.faultMemory = .noResponse
        return
      }
    }
  }
}

/// Fault records of KWP2000 ReadDTCsByStatus (ISO 14230-3 service 0x18).
public enum KWP2000Faults {
  /// Payload after `58`: a count followed by records of two code bytes and a status byte.
  /// The code fills the two high bytes of the UDS-shaped record, so both render alike.
  public static func codes(_ payload: [UInt8]) -> [ModuleDiagnosticCode] {
    guard let count = payload.first else { return [] }
    let records = Array(payload.dropFirst())
    var result: [ModuleDiagnosticCode] = []
    var seen = Set<UInt32>()
    for index in stride(from: 0, to: min(records.count - records.count % 3, Int(count) * 3), by: 3) {
      let raw = UInt32(records[index]) << 16 | UInt32(records[index + 1]) << 8
      guard raw != 0, seen.insert(raw).inserted else { continue }
      result.append(.init(raw: raw, status: status(records[index + 2])))
    }
    return result
  }

  /// Maps the ISO 14230 status byte onto ISO 14229 status bits: bits 5–6 hold the storage state
  /// (01 stored, 10 maturing, 11 present and stored), bit 7 the warning lamp.
  public static func status(_ kwp: UInt8) -> UInt8 {
    var status: UInt8 = 0
    switch (kwp >> 5) & 0x03 {
    case 0b01: status |= 0x08
    case 0b10: status |= 0x04
    case 0b11: status |= 0x09
    default: break
    }
    if kwp & 0x80 != 0 { status |= 0x80 }
    return status
  }
}
