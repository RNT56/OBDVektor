import Foundation

public enum DiagnosticService: String, Codable, CaseIterable, Sendable {
  case readiness = "01"
  case stored = "03"
  case pending = "07"
  case permanent = "0A"

  public var status: DiagnosticStatus? {
    switch self {
    case .readiness: nil
    case .stored: .stored
    case .pending: .pending
    case .permanent: .permanent
    }
  }
  var command: String { self == .readiness ? "0101" : rawValue }
  var requestService: UInt8 { UInt8(rawValue, radix: 16)! }
  var responseService: UInt8 { requestService + 0x40 }
}

public enum DiagnosticAvailabilityState: String, Codable, Sendable {
  case success
  case noResponse
  case unsupported
}

public struct ECUDiagnosticCoverage: Identifiable, Codable, Equatable, Sendable {
  public var id: String { "\(ecu):\(service.rawValue)" }
  public let ecu: String
  public let service: DiagnosticService
  public let state: DiagnosticAvailabilityState
  public let lastAttemptAt: Date
  public let lastSuccessAt: Date?
  public let negativeResponseCode: UInt8?
  public let unsupportedByPIDBitmap: Bool

  public init(
    ecu: String, service: DiagnosticService, state: DiagnosticAvailabilityState,
    lastAttemptAt: Date, lastSuccessAt: Date? = nil, negativeResponseCode: UInt8? = nil,
    unsupportedByPIDBitmap: Bool = false
  ) {
    self.ecu = ecu
    self.service = service
    self.state = state
    self.lastAttemptAt = lastAttemptAt
    self.lastSuccessAt = lastSuccessAt
    self.negativeResponseCode = negativeResponseCode
    self.unsupportedByPIDBitmap = unsupportedByPIDBitmap
  }
}

public enum OBDIgnitionType: String, Codable, Sendable {
  case spark
  case compression
}

public struct ECUReadinessStatus: Identifiable, Codable, Equatable, Sendable {
  public var id: String { ecu }
  public let ecu: String
  public let state: DiagnosticAvailabilityState
  public let lastAttemptAt: Date
  public let lastSuccessAt: Date?
  public let milOn: Bool?
  public let reportedDTCCount: Int?
  public let monitors: [ReadinessMonitor]
  public let unsupportedMonitors: [String]
  public let ignitionType: OBDIgnitionType?

  public init(
    ecu: String, state: DiagnosticAvailabilityState, lastAttemptAt: Date,
    lastSuccessAt: Date? = nil, milOn: Bool? = nil, reportedDTCCount: Int? = nil,
    monitors: [ReadinessMonitor] = [], unsupportedMonitors: [String] = [],
    ignitionType: OBDIgnitionType? = nil
  ) {
    self.ecu = ecu
    self.state = state
    self.lastAttemptAt = lastAttemptAt
    self.lastSuccessAt = lastSuccessAt
    self.milOn = milOn
    self.reportedDTCCount = reportedDTCCount
    self.monitors = monitors
    self.unsupportedMonitors = unsupportedMonitors
    self.ignitionType = ignitionType
  }
}

extension OBDDecoder {
  /// A valid PID 01 response supplies the support and completion bits for its own ignition family.
  public static func readinessCoverage(_ message: OBDMessage, at timestamp: Date = Date())
    -> ECUReadinessStatus?
  {
    let bytes = message.bytes
    guard bytes.count >= 6, bytes[0] == 0x41, bytes[1] == 0x01 else { return nil }
    let milAndCount = bytes[2]
    let continuous = bytes[3]
    let supported = bytes[4]
    let incomplete = bytes[5]
    let ignition: OBDIgnitionType = continuous & 0x08 == 0 ? .spark : .compression
    var monitors: [ReadinessMonitor] = []
    var unsupported: [String] = []
    for (bit, name) in ["Misfire", "Fuel system", "Comprehensive components"].enumerated() {
      if continuous & (1 << bit) != 0 {
        monitors.append(
          .init(name: name, complete: continuous & (1 << (bit + 4)) == 0, ecu: message.ecu))
      } else {
        unsupported.append(name)
      }
    }
    let family: [(Int, String)] =
      ignition == .spark
      ? [
        (0, "Catalyst"), (1, "Heated catalyst"), (2, "Evaporative system"), (3, "Secondary air"),
        (4, "A/C refrigerant"), (5, "Oxygen sensor"), (6, "Oxygen sensor heater"), (7, "EGR / VVT"),
      ]
      : [
        (0, "NMHC catalyst"), (1, "NOx / SCR"), (3, "Boost pressure"), (5, "Exhaust gas sensor"),
        (6, "Particulate filter"), (7, "EGR / VVT"),
      ]
    for (bit, name) in family {
      if supported & (1 << bit) != 0 {
        monitors.append(.init(name: name, complete: incomplete & (1 << bit) == 0, ecu: message.ecu))
      } else {
        unsupported.append(name)
      }
    }
    return .init(
      ecu: message.ecu, state: .success, lastAttemptAt: timestamp, lastSuccessAt: timestamp,
      milOn: milAndCount & 0x80 != 0, reportedDTCCount: Int(milAndCount & 0x7F),
      monitors: monitors, unsupportedMonitors: unsupported, ignitionType: ignition)
  }
}
