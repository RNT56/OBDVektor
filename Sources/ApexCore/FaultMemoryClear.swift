import Foundation

public enum FaultClearOutcome: String, Codable, Sendable {
  /// The module answered positively.
  case cleared
  /// The module refused, for example while the engine runs.
  case declined
  /// The module asked for more time and no final answer was seen.
  case unconfirmed
  case noResponse
}

public struct FaultClearResult: Identifiable, Codable, Sendable, Equatable {
  public var id: String { ecu }
  /// The CAN identifier or legacy address the answer came from.
  public let ecu: String
  public let outcome: FaultClearOutcome
  public let negativeResponseCode: UInt8?

  public init(ecu: String, outcome: FaultClearOutcome, negativeResponseCode: UInt8? = nil) {
    self.ecu = ecu
    self.outcome = outcome
    self.negativeResponseCode = negativeResponseCode
  }
}

public enum FaultClearDecoder {
  /// One result per ECU that answered `service`, plus `noResponse` for each expected ECU that did not.
  public static func results(_ messages: [OBDMessage], service: UInt8, expected: [String])
    -> [FaultClearResult]
  {
    var byECU: [String: FaultClearResult] = [:]
    for message in messages {
      let bytes = message.bytes
      if bytes.first == service &+ 0x40 {
        byECU[message.ecu] = .init(ecu: message.ecu, outcome: .cleared)
      } else if bytes.count >= 3, bytes[0] == 0x7F, bytes[1] == service {
        // A final answer replaces an earlier response-pending frame, never the reverse.
        if bytes[2] == 0x78 {
          if byECU[message.ecu] == nil {
            byECU[message.ecu] = .init(ecu: message.ecu, outcome: .unconfirmed, negativeResponseCode: 0x78)
          }
        } else if byECU[message.ecu]?.outcome != .cleared {
          byECU[message.ecu] = .init(ecu: message.ecu, outcome: .declined, negativeResponseCode: bytes[2])
        }
      }
    }
    for ecu in expected where byECU[ecu] == nil { byECU[ecu] = .init(ecu: ecu, outcome: .noResponse) }
    return byECU.values.sorted { $0.ecu < $1.ecu }
  }
}

extension ELM327Session {
  /// OBD service 04: erases emission fault codes, freeze frames and monitor results in every
  /// emissions ECU, and resets readiness. The transport admits it only under a clear-tier grant.
  public func clearEmissionFaults() async throws -> [FaultClearResult] {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    let expected = currentSnapshot().identity.ecuAddresses
    let response = try await request("04", timeout: .seconds(8))
    return FaultClearDecoder.results(OBDDecoder.messages(response), service: 0x04, expected: expected)
  }

  /// UDS ClearDiagnosticInformation for all groups in one physically addressed module.
  public func clearModuleFaults(requestID: UInt16, responseID: String) async throws
    -> FaultClearResult
  {
    guard AdapterCommandPolicy.diagnosticRequestIDs.contains(requestID) else {
      throw DiagnosticError.malformedResponse
    }
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    return try await withModuleAddressing {
      // Erasing can take longer than a read, so the adapter waits its maximum before giving up.
      for command in ["ATCF700", "ATCM700", "ATSTFF", String(format: "ATSH%03X", requestID)] {
        try await self.moduleSetup(command)
      }
      let response = try await self.request("14FFFFFF", timeout: .seconds(10))
      let messages = OBDDecoder.messages(response).filter { $0.ecu == responseID }
      return FaultClearDecoder.results(messages, service: 0x14, expected: [responseID])[0]
    }
  }
}
