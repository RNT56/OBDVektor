import Foundation

public struct MetricDefinition: Identifiable, Sendable, Equatable, Codable {
  public let id: UInt8
  public let name: String
  public let unit: String
  public let category: String
  public let range: ClosedRange<Double>
  public let decimals: Int
  public init(
    id: UInt8, name: String, unit: String, category: String, range: ClosedRange<Double>,
    decimals: Int = 0
  ) {
    self.id = id
    self.name = name
    self.unit = unit
    self.category = category
    self.range = range
    self.decimals = decimals
  }
  public var command: String { String(format: "01%02X", id) }
  public static let catalog: [MetricDefinition] =
    [
      .init(id: 0x0C, name: "Engine speed", unit: "rpm", category: "Powertrain", range: 0...8000),
      .init(id: 0x0D, name: "Vehicle speed", unit: "km/h", category: "Motion", range: 0...260),
      .init(
        id: 0x04, name: "Engine load", unit: "%", category: "Powertrain", range: 0...100,
        decimals: 1),
      .init(id: 0x05, name: "Coolant", unit: "°C", category: "Thermal", range: -40...150),
      .init(id: 0x0F, name: "Intake air", unit: "°C", category: "Thermal", range: -40...100),
      .init(
        id: 0x11, name: "Throttle", unit: "%", category: "Powertrain", range: 0...100, decimals: 1),
      .init(
        id: 0x42, name: "Control module voltage", unit: "V", category: "Electrical", range: 0...20,
        decimals: 2),
      .init(id: 0x2F, name: "Fuel level", unit: "%", category: "Fuel", range: 0...100, decimals: 1),
      .init(
        id: 0x10, name: "Mass air flow", unit: "g/s", category: "Air", range: 0...300, decimals: 2),
      .init(id: 0x0B, name: "Manifold pressure", unit: "kPa", category: "Air", range: 0...255),
      .init(
        id: 0x06, name: "Short term fuel trim · B1", unit: "%", category: "Fuel", range: -100...100,
        decimals: 1),
      .init(
        id: 0x07, name: "Long term fuel trim · B1", unit: "%", category: "Fuel", range: -100...100,
        decimals: 1),
      .init(
        id: 0x08, name: "Short term fuel trim · B2", unit: "%", category: "Fuel", range: -100...100,
        decimals: 1),
      .init(
        id: 0x09, name: "Long term fuel trim · B2", unit: "%", category: "Fuel", range: -100...100,
        decimals: 1),
      .init(id: 0x0A, name: "Fuel pressure", unit: "kPa", category: "Fuel", range: 0...765),
      .init(
        id: 0x0E, name: "Timing advance", unit: "°", category: "Powertrain", range: -64...64,
        decimals: 1),
      .init(id: 0x1F, name: "Engine runtime", unit: "s", category: "Powertrain", range: 0...65535),
      .init(
        id: 0x21, name: "Distance with MIL", unit: "km", category: "Diagnostics", range: 0...65535),
      .init(id: 0x23, name: "Fuel rail pressure", unit: "kPa", category: "Fuel", range: 0...655350),
      .init(
        id: 0x2E, name: "Evaporative purge", unit: "%", category: "Emissions", range: 0...100,
        decimals: 1),
      .init(
        id: 0x30, name: "Warm-ups since clear", unit: "", category: "Diagnostics", range: 0...255),
      .init(
        id: 0x31, name: "Distance since clear", unit: "km", category: "Diagnostics",
        range: 0...65535),
      .init(id: 0x33, name: "Barometric pressure", unit: "kPa", category: "Air", range: 0...255),
      .init(
        id: 0x43, name: "Absolute load", unit: "%", category: "Powertrain", range: 0...25700,
        decimals: 1),
      .init(
        id: 0x44, name: "Commanded equivalence ratio", unit: "λ", category: "Fuel", range: 0...2,
        decimals: 3),
      .init(
        id: 0x45, name: "Relative throttle", unit: "%", category: "Powertrain", range: 0...100,
        decimals: 1),
      .init(id: 0x46, name: "Ambient air", unit: "°C", category: "Thermal", range: -40...100),
      .init(id: 0x5C, name: "Engine oil", unit: "°C", category: "Thermal", range: -40...180),
      .init(
        id: 0x5E, name: "Fuel rate", unit: "L/h", category: "Fuel", range: 0...100, decimals: 2),
      .init(
        id: 0x61, name: "Driver torque demand", unit: "%", category: "Powertrain", range: -125...130
      ),
      .init(
        id: 0x62, name: "Actual engine torque", unit: "%", category: "Powertrain", range: -125...130
      ),
      .init(
        id: 0x63, name: "Reference engine torque", unit: "Nm", category: "Powertrain",
        range: 0...65535),
    ] + SupplementalMetrics.definitions
}

public struct MetricReading: Identifiable, Sendable, Equatable, Codable {
  public var id: String { "\(ecu):\(definition.id)" }
  public let definition: MetricDefinition
  public let value: Double
  public let timestamp: Date
  public let ecu: String
  public init(
    definition: MetricDefinition, value: Double, timestamp: Date = Date(), ecu: String = "7E8"
  ) {
    self.definition = definition
    self.value = value
    self.timestamp = timestamp
    self.ecu = ecu
  }
}
public struct VehicleIdentity: Sendable, Equatable, Codable {
  public var vin: String?
  public var protocolName: String
  public var adapterName: String
  public var ecuAddresses: [String]
  public var information: [VehicleInformationRecord]
  public init(
    vin: String? = nil, protocolName: String = "Detecting", adapterName: String = "ELM327",
    ecuAddresses: [String] = [], information: [VehicleInformationRecord] = []
  ) {
    self.vin = vin
    self.protocolName = protocolName
    self.adapterName = adapterName
    self.ecuAddresses = ecuAddresses
    self.information = information
  }
  private enum CodingKeys: String, CodingKey {
    case vin, protocolName, adapterName, ecuAddresses, information
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    vin = try values.decodeIfPresent(String.self, forKey: .vin)
    protocolName = try values.decode(String.self, forKey: .protocolName)
    adapterName = try values.decode(String.self, forKey: .adapterName)
    ecuAddresses = try values.decode([String].self, forKey: .ecuAddresses)
    information =
      try values.decodeIfPresent([VehicleInformationRecord].self, forKey: .information) ?? []
  }
}
public enum DiagnosticStatus: String, Sendable, Codable, CaseIterable {
  case stored, pending, permanent
}
public struct DiagnosticCode: Identifiable, Sendable, Equatable, Codable {
  public var id: String { "\(ecu):\(status.rawValue):\(code)" }
  public let code: String
  public let status: DiagnosticStatus
  public let ecu: String
  public var title: String {
    FaultReference.shared.title(code: code) ?? L10n.text("Diagnostic trouble code")
  }
  public init(code: String, status: DiagnosticStatus, ecu: String) {
    self.code = code
    self.status = status
    self.ecu = ecu
  }
}
public struct ReadinessMonitor: Identifiable, Sendable, Equatable, Codable {
  public let id: String
  public let name: String
  public let complete: Bool
  public let ecu: String
  public init(name: String, complete: Bool, ecu: String) {
    self.id = "\(ecu):\(name)"
    self.name = name
    self.complete = complete
    self.ecu = ecu
  }
}
public struct VehicleSnapshot: Sendable, Equatable, Codable {
  public var identity: VehicleIdentity
  public var supportedPIDs: Set<UInt8>
  public var readings: [MetricReading]
  public var codes: [DiagnosticCode]
  public var monitors: [ReadinessMonitor]
  public var milOn: Bool?
  public var reportedDTCCount: Int?
  public var timestamp: Date
  public var diagnosticsAvailability: [DiagnosticStatus: Bool]
  public var diagnosticsScannedAt: Date?
  public var diagnosticCoverage: [ECUDiagnosticCoverage]
  public var readinessCoverage: [ECUReadinessStatus]
  public init(
    identity: VehicleIdentity = .init(), supportedPIDs: Set<UInt8> = [],
    readings: [MetricReading] = [], codes: [DiagnosticCode] = [], monitors: [ReadinessMonitor] = [],
    milOn: Bool? = nil, reportedDTCCount: Int? = nil, timestamp: Date = Date(),
    diagnosticsAvailability: [DiagnosticStatus: Bool] = [:], diagnosticsScannedAt: Date? = nil,
    diagnosticCoverage: [ECUDiagnosticCoverage] = [], readinessCoverage: [ECUReadinessStatus] = []
  ) {
    self.identity = identity
    self.supportedPIDs = supportedPIDs
    self.readings = readings
    self.codes = codes
    self.monitors = monitors
    self.milOn = milOn
    self.reportedDTCCount = reportedDTCCount
    self.timestamp = timestamp
    self.diagnosticsAvailability = diagnosticsAvailability
    self.diagnosticsScannedAt = diagnosticsScannedAt
    self.diagnosticCoverage = diagnosticCoverage
    self.readinessCoverage = readinessCoverage
  }
  private enum CodingKeys: String, CodingKey {
    case identity, supportedPIDs, readings, codes, monitors, milOn, reportedDTCCount, timestamp
    case diagnosticsAvailability, diagnosticsScannedAt, diagnosticCoverage, readinessCoverage
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      identity: try values.decode(VehicleIdentity.self, forKey: .identity),
      supportedPIDs: try values.decode(Set<UInt8>.self, forKey: .supportedPIDs),
      readings: try values.decode([MetricReading].self, forKey: .readings),
      codes: try values.decode([DiagnosticCode].self, forKey: .codes),
      monitors: try values.decode([ReadinessMonitor].self, forKey: .monitors),
      milOn: try values.decodeIfPresent(Bool.self, forKey: .milOn),
      reportedDTCCount: try values.decodeIfPresent(Int.self, forKey: .reportedDTCCount),
      timestamp: try values.decode(Date.self, forKey: .timestamp),
      diagnosticsAvailability: try values.decodeIfPresent(
        [DiagnosticStatus: Bool].self, forKey: .diagnosticsAvailability) ?? [:],
      diagnosticsScannedAt: try values.decodeIfPresent(Date.self, forKey: .diagnosticsScannedAt),
      diagnosticCoverage: try values.decodeIfPresent(
        [ECUDiagnosticCoverage].self, forKey: .diagnosticCoverage) ?? [],
      readinessCoverage: try values.decodeIfPresent(
        [ECUReadinessStatus].self, forKey: .readinessCoverage) ?? [])
  }
}

public enum DiagnosticError: LocalizedError, Sendable {
  case adapterRejected(String)
  case vehicleUnavailable, vehicleIdentityChanged, malformedResponse, sessionBusy
  public var errorDescription: String? {
    switch self {
    case .adapterRejected(let command): L10n.format("Adapter could not accept %@.", command)
    case .vehicleUnavailable:
      L10n.text("Vehicle is not responding. Check the adapter and ignition.")
    case .vehicleIdentityChanged:
      L10n.text("The vehicle VIN changed. Reconnect the adapter to discover this vehicle before capturing evidence.")
    case .malformedResponse: L10n.text("The adapter returned an incomplete response.")
    case .sessionBusy: L10n.text("A vehicle request is already in progress.")
    }
  }
}

public struct OBDMessage: Sendable, Equatable {
  public let ecu: String
  public let bytes: [UInt8]
  public init(ecu: String, bytes: [UInt8]) {
    self.ecu = ecu
    self.bytes = bytes
  }
}

/// Parses ELM output with headers enabled, retaining each ECU's identity and ISO-TP boundaries.
public enum OBDDecoder {
  public static func messages(_ response: String) -> [OBDMessage] {
    struct Assembly {
      var expected: Int
      var next: UInt8
      var bytes: [UInt8]
    }
    var assemblies: [String: Assembly] = [:]
    var result: [OBDMessage] = []
    var indexed: [UInt8] = []
    for rawLine in response.uppercased().components(separatedBy: .newlines) {
      var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
        of: ">", with: "")
      guard !line.isEmpty else { continue }
      if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 2
      {
        line = String(line[line.index(after: colon)...])
        let bytes = hexBytes(line)
        indexed.append(contentsOf: bytes)
        continue
      }
      var tokens = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
      var ecu = "ECU"
      var can = false
      if let first = tokens.first, let identifier = UInt32(first, radix: 16), tokens.count > 1,
        (first.count == 3 && identifier <= 0x7FF) || (first.count == 8 && identifier <= 0x1FFF_FFFF)
      {
        ecu = tokens.removeFirst()
        can = true
      } else if tokens.count >= 6,
        tokens.prefix(4).allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }),
        let identifier = UInt32(tokens.prefix(4).joined(), radix: 16), identifier <= 0x1FFF_FFFF
      {
        ecu = tokens.prefix(4).joined()
        tokens.removeFirst(4)
        can = true
      }
      // Some adapters display a separate CAN data length digit.
      if can, let length = tokens.first, length.count == 1 { tokens.removeFirst() }
      var bytes = hexBytes(tokens.joined())
      guard !bytes.isEmpty else { continue }
      if !can, bytes.count >= 5,
        bytes[0] == 0x48 || bytes[0] == 0x68 || bytes[0] & 0xC0 == 0x80
          || (bytes[0] == 0x41 && bytes[1] == 0x6B),
        (0x41...0x4A).contains(bytes[3]) || bytes[3] == 0x7F
      {
        ecu = String(format: "%02X", bytes[2])
        bytes = Array(bytes.dropFirst(3).dropLast())
      }
      guard let first = bytes.first else { continue }
      if can {
        guard bytes.count <= 8 else { continue }
        switch first >> 4 {
        case 0:
          let count = Int(first & 0x0F)
          guard count > 0, count <= 7, bytes.count >= count + 1 else { continue }
          assemblies[ecu] = nil
          result.append(.init(ecu: ecu, bytes: Array(bytes.dropFirst().prefix(count))))
        case 1:
          guard bytes.count == 8 else { continue }
          let count = Int(first & 0x0F) * 256 + Int(bytes[1])
          guard count > 7, count <= 4095 else { continue }
          assemblies[ecu] = Assembly(expected: count, next: 1, bytes: Array(bytes.dropFirst(2)))
        case 2:
          guard var assembly = assemblies[ecu], first & 0x0F == assembly.next else {
            assemblies[ecu] = nil
            continue
          }
          assembly.bytes.append(contentsOf: bytes.dropFirst())
          assembly.next = (assembly.next + 1) & 0x0F
          if assembly.bytes.count >= assembly.expected {
            result.append(.init(ecu: ecu, bytes: Array(assembly.bytes.prefix(assembly.expected))))
            assemblies[ecu] = nil
          } else {
            assemblies[ecu] = assembly
          }
        default:
          if (0x41...0x4A).contains(first) || first == 0x7F {
            result.append(.init(ecu: ecu, bytes: bytes))
          }
        }
      } else if (0x41...0x4A).contains(first) || first == 0x7F {
        result.append(.init(ecu: ecu, bytes: bytes))
      }
    }
    if let first = indexed.first, (0x41...0x4A).contains(first) || first == 0x7F {
      result.append(.init(ecu: "ECU", bytes: indexed))
    }
    return result
  }
  private static func hexBytes(_ text: String) -> [UInt8] {
    let compact = text.filter { !$0.isWhitespace }
    guard !compact.isEmpty, compact.count.isMultiple(of: 2), compact.allSatisfy({ $0.isHexDigit })
    else { return [] }
    var result: [UInt8] = []
    var index = compact.startIndex
    while index < compact.endIndex {
      let end = compact.index(index, offsetBy: 2)
      guard let byte = UInt8(compact[index..<end], radix: 16) else { return [] }
      result.append(byte)
      index = end
    }
    return result
  }
  public static func supportedPIDs(_ messages: [OBDMessage], base: UInt8, service: UInt8 = 0x41)
    -> Set<UInt8>
  {
    var result = Set<UInt8>()
    for message in messages
    where message.bytes.count >= 6 && message.bytes[0] == service && message.bytes[1] == base {
      for offset in 0..<32 where message.bytes[2 + offset / 8] & (0x80 >> (offset % 8)) != 0 {
        let pid = Int(base) + offset + 1
        if pid <= 255 { result.insert(UInt8(pid)) }
      }
    }
    return result
  }
  public static func value(pid: UInt8, data: [UInt8]) -> Double? {
    guard let aByte = data.first else { return nil }
    let a = Double(aByte)
    let word = data.count >= 2 ? a * 256 + Double(data[1]) : nil
    switch pid {
    case 0x04, 0x11, 0x2E, 0x2F, 0x45: return a * 100 / 255
    case 0x05, 0x0F, 0x46, 0x5C: return a - 40
    case 0x06...0x09: return a * 100 / 128 - 100
    case 0x0A: return a * 3
    case 0x0B, 0x0D, 0x30, 0x33: return a
    case 0x0C: return word.map { $0 / 4 }
    case 0x0E: return a / 2 - 64
    case 0x10: return word.map { $0 / 100 }
    case 0x1F, 0x21, 0x31, 0x63: return word
    case 0x23: return word.map { $0 * 10 }
    case 0x42: return word.map { $0 / 1000 }
    case 0x43: return word.map { $0 * 100 / 255 }
    case 0x44: return word.map { $0 / 32768 }
    case 0x5E: return word.map { $0 / 20 }
    case 0x61, 0x62: return a - 125
    default: return SupplementalMetrics.value(pid: pid, data: data)
    }
  }
  public static func vin(_ messages: [OBDMessage]) -> String? {
    // Legacy ISO responses repeat 49 02 and a record index on each line.
    for ecu in Set(messages.map(\.ecu)).sorted() {
      let records = messages.filter {
        $0.ecu == ecu && $0.bytes.count >= 3 && $0.bytes[0] == 0x49 && $0.bytes[1] == 0x02
      }.sorted { $0.bytes[2] < $1.bytes[2] }
      let bytes = records.flatMap { $0.bytes.dropFirst(3) }.filter { $0 != 0 }
      guard bytes.count == 17, let text = String(bytes: bytes, encoding: .ascii),
        text.allSatisfy({ "ABCDEFGHJKLMNPRSTUVWXYZ0123456789".contains($0) })
      else { continue }
      return text
    }
    return nil
  }
  public static func isValidCodeResponse(_ message: OBDMessage, service: UInt8) -> Bool {
    guard message.bytes.first == service, message.bytes.count >= 2 else { return false }
    let payload = Array(message.bytes.dropFirst())
    if payload.count.isMultiple(of: 2) { return true }
    return Int(payload[0]) <= (payload.count - 1) / 2
  }
  public static func codes(_ messages: [OBDMessage], status: DiagnosticStatus) -> [DiagnosticCode] {
    let service: UInt8 = status == .stored ? 0x43 : status == .pending ? 0x47 : 0x4A
    var result: [DiagnosticCode] = []
    for message in messages where isValidCodeResponse(message, service: service) {
      let payload = Array(message.bytes.dropFirst())
      // CAN replies include a DTC count. Legacy replies contain byte pairs directly.
      let data = payload.count.isMultiple(of: 2) ? payload : Array(payload.dropFirst())
      for index in stride(from: 0, to: data.count - 1, by: 2) {
        let high = data[index]
        let low = data[index + 1]
        guard high != 0 || low != 0 else { continue }
        let family = ["P", "C", "B", "U"][Int(high >> 6)]
        let code = family + String(format: "%01X%01X%02X", (high >> 4) & 3, high & 0x0F, low)
        result.append(.init(code: code, status: status, ecu: message.ecu))
      }
    }
    return Array(Set(result.map(\.id))).sorted().compactMap { id in result.first { $0.id == id } }
  }
  public static func readiness(_ message: OBDMessage) -> (
    mil: Bool, count: Int, monitors: [ReadinessMonitor]
  )? {
    guard let result = readinessCoverage(message), let mil = result.milOn,
      let count = result.reportedDTCCount
    else { return nil }
    return (mil, count, result.monitors)
  }

}

/// One owner serializes all adapter traffic. Each poll is bounded to six advertised PIDs.
public actor ELM327Session {
  private let transport: any ELMTransport
  private let clock: @Sendable () -> Date
  private var snapshot = VehicleSnapshot()
  private var cursor = 0
  var busy = false
  /// Physical addressing state while a module link is open.
  var moduleLinkActive = false
  var moduleLinkHeader: UInt16?
  var moduleLinkFlowControl: Bool?
  /// The adapter response timeout in force, in its 4 ms units.
  var moduleLinkTimeout: UInt8 = 0
  /// True while the bus in use carries 29-bit identifiers.
  var moduleBusExtended = false
  /// Whether the adapter is an OBDLink (STN). Asked once, before the first request that needs it.
  var stnAdapter: Bool?
  /// The CAN bus behind the adapter interface when the connection is a raw CAN interface.
  var bridge: CANELMBridge? { (transport as? CANELMBridge) ?? ((transport as? JournaledELMTransport)?.journaled as? CANELMBridge) }
  private var failures: [UInt8: Int] = [:]
  private var silentPolls = 0
  private var retryAfter: [UInt8: Date] = [:]
  private var lastHeartbeat = Date.distantPast
  private let selectedProtocol: DiagnosticProtocol
  private var priorityPIDs: [UInt8] = []
  private var pausedPIDs: Set<UInt8> = []
  private var customDefinitions: [CustomSensorDefinition] = []
  private var priorityCursor = 0
  private var pendingVehicleInformation: [String] = []
  private var authenticatedVIN: String?
  public private(set) var customReadings: [CustomSensorReading] = []
  public private(set) var ecuSupportedPIDs: [String: Set<UInt8>] = [:]
  private var readinessCapability: [String: Bool] = [:]
  private var diagnosticSuccessTimes: [String: Date] = [:]
  public private(set) var lastVehicleResponse: Date?

  public init(transport: any ELMTransport, protocolSelection: DiagnosticProtocol = .automatic) {
    self.transport = transport
    self.selectedProtocol = protocolSelection
    self.clock = { Date() }
  }
  init(transport: any ELMTransport, clock: @escaping @Sendable () -> Date) {
    self.transport = transport
    self.selectedProtocol = .automatic
    self.clock = clock
  }

  private var extendedCursor = 0
  private var extendedLastRead: [String: Date] = [:]
  private func pollExtended() async throws {
    let grouped = Dictionary(grouping: customDefinitions.filter { $0.extendedRequest != nil }, by: \.request)
    let commands = grouped.keys.sorted()
    guard !commands.isEmpty else { return }
    let command = commands[extendedCursor % commands.count]
    extendedCursor = (extendedCursor + 1) % commands.count
    let now = clock()
    guard now.timeIntervalSince(extendedLastRead[command] ?? .distantPast) >= 1 else { return }
    extendedLastRead[command] = now
    let id = Array(command.utf8)
    let header = stride(from: 0, to: id.count, by: 2).compactMap { UInt8(String(decoding: id[$0..<$0+2], as: UTF8.self), radix: 16) }
    guard var prefix = header.first.map({ [$0 + 0x40] }) else { return }
    prefix.append(contentsOf: header.dropFirst())
    let response: String
    do { response = try await request(command, timeout: .seconds(2)) } catch TransportError.timedOut { return }
    customReadings.removeAll { $0.definition.extendedRequest == command }
    for message in OBDDecoder.messages(response) where message.bytes.starts(with: prefix) {
      let payload = Array(message.bytes.dropFirst(prefix.count))
      for field in grouped[command, default: []] {
        if let value = field.decode(payload) {
          customReadings.append(.init(definition: field, value: value, ecu: message.ecu, timestamp: now))
        }
      }
    }
  }

  public func configureAcquisition(
    priorityPIDs: [UInt8], pausedPIDs: Set<UInt8>, customSensors: [CustomSensorDefinition]
  ) throws {
    guard !busy else { throw DiagnosticError.sessionBusy }
    guard customSensors.count <= 64, Set(customSensors.map(\.id)).count == customSensors.count
    else { throw CustomSensorError.invalidExtraction }
    var seen = Set<UInt8>()
    self.priorityPIDs = Array(
      priorityPIDs.filter { snapshot.supportedPIDs.contains($0) && seen.insert($0).inserted }
        .prefix(16))
    self.pausedPIDs = pausedPIDs
    self.customDefinitions = CompanionSignals.advertised(by: snapshot.supportedPIDs)
      + customSensors.filter { !CompanionSignals.reservedIDs.contains($0.id) && $0.available(on: snapshot.supportedPIDs) }
    let activeIDs = Set(self.customDefinitions.map(\.id))
    customReadings.removeAll { !activeIDs.contains($0.definition.id) }
  }

  public func initialize() async throws -> VehicleSnapshot {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    try await initializeAdapter()
    while !pendingVehicleInformation.isEmpty {
      try await readNextVehicleInformation()
    }
    try await updateDiagnostics()
    snapshot.timestamp = clock()
    return snapshot
  }

  /// Establish vehicle capabilities so acquisition can begin before supplementary information reads.
  public func initializeConnection() async throws -> VehicleSnapshot {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    try await initializeAdapter()
    snapshot.timestamp = clock()
    return snapshot
  }

  /// Read at most one supplementary request between telemetry polls. Nil marks completion.
  public func refreshNextVehicleInformation() async throws -> VehicleSnapshot? {
    guard !busy else { throw DiagnosticError.sessionBusy }
    guard !pendingVehicleInformation.isEmpty else { return nil }
    busy = true
    defer { busy = false }
    try await readNextVehicleInformation()
    snapshot.timestamp = clock()
    return snapshot
  }

  /// Read current identity for a visit while retaining the authenticated connection identity.
  public func refreshVehicleVIN(force: Bool = false) async throws -> VehicleSnapshot {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    if force || pendingVehicleInformation.contains("0902") {
      let response = try await request("0902", timeout: .seconds(8))
      try updateVIN(response)
      pendingVehicleInformation.removeAll { $0 == "0902" }
      snapshot.timestamp = clock()
    }
    return snapshot
  }

  private func initializeAdapter() async throws {
    try await transport.open()
    let identity = try await request("ATZ", timeout: .seconds(5))
    snapshot = VehicleSnapshot(identity: .init(adapterName: cleaned(identity)))
    cursor = 0
    failures = [:]
    silentPolls = 0
    retryAfter = [:]
    customReadings = []
    ecuSupportedPIDs = [:]
    readinessCapability = [:]
    diagnosticSuccessTimes = [:]
    priorityCursor = 0
    lastVehicleResponse = nil
    pendingVehicleInformation = []
    authenticatedVIN = nil
    lastHeartbeat = clock()
    for command in ["ATE0", "ATL0", "ATS1", "ATH1", selectedProtocol.command] {
      let response = try await request(command)
      guard response.uppercased().contains("OK") else {
        throw DiagnosticError.adapterRejected(command)
      }
    }
    var discovered = Set<UInt8>()
    var addresses = Set<String>()
    for base: UInt8 in [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0] {
      if base != 0, !discovered.contains(base) { break }
      let messages = OBDDecoder.messages(
        try await request(String(format: "01%02X", base), timeout: .seconds(12)))
      if base == 0,
        !messages.contains(where: { $0.bytes.count >= 6 && $0.bytes[0] == 0x41 && $0.bytes[1] == 0 }
        )
      {
        throw DiagnosticError.vehicleUnavailable
      }
      for message in messages
      where message.bytes.count >= 6 && message.bytes[0] == 0x41 && message.bytes[1] == base {
        let supported = OBDDecoder.supportedPIDs([message], base: base)
        discovered.formUnion(supported)
        ecuSupportedPIDs[message.ecu, default: []].formUnion(supported)
        if base == 0 {
          readinessCapability[message.ecu] =
            readinessCapability[message.ecu, default: false] || supported.contains(1)
        }
        addresses.insert(message.ecu)
      }
      lastVehicleResponse = clock()
    }
    snapshot.supportedPIDs = discovered
    snapshot.identity.ecuAddresses = addresses.sorted()
    pendingVehicleInformation = ["ATDP", "0902", "0900"]
  }

  private func readNextVehicleInformation() async throws {
    guard let command = pendingVehicleInformation.first else { return }
    let response = try await request(command, timeout: command == "ATDP" || command == "0900" ? .seconds(4) : .seconds(8))
    pendingVehicleInformation.removeFirst()
    switch command {
    case "ATDP":
      snapshot.identity.protocolName = cleaned(response)
    case "0902":
      try updateVIN(response)
    case "0900":
      let support = OBDDecoder.supportedPIDs(OBDDecoder.messages(response), base: 0, service: 0x49)
      pendingVehicleInformation.append(contentsOf: [UInt8(0x04), 0x06, 0x0A]
        .filter { support.contains($0) }.map { String(format: "09%02X", $0) })
    default:
      guard let pid = UInt8(command.suffix(2), radix: 16) else { return }
      snapshot.identity.information.append(contentsOf:
        OBDDecoder.vehicleInformation(OBDDecoder.messages(response), pid: pid))
    }
  }

  private func updateVIN(_ response: String) throws {
    let observedVIN = OBDDecoder.vin(OBDDecoder.messages(response))
    if let authenticatedVIN, let observedVIN, authenticatedVIN != observedVIN {
      throw DiagnosticError.vehicleIdentityChanged
    }
    if authenticatedVIN == nil { authenticatedVIN = observedVIN }
    snapshot.identity.vin = observedVIN
  }

  public func poll(
    onUpdate: (@Sendable (VehicleSnapshot, [CustomSensorReading]) async -> Void)? = nil
  ) async throws -> VehicleSnapshot {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    try await pollExtended()
    let pollTime = clock()
    let catalogOrder = Dictionary(
      uniqueKeysWithValues: MetricDefinition.catalog.enumerated().map { ($0.element.id, $0.offset) }
    )
    let candidates = Set(MetricDefinition.catalog.map(\.id) + customDefinitions.filter { $0.extendedRequest == nil }.map(\.pid))
    let available = candidates.filter {
      snapshot.supportedPIDs.contains($0) && !pausedPIDs.contains($0)
        && retryAfter[$0, default: .distantPast] <= pollTime
    }.sorted { left, right in
      (catalogOrder[left] ?? 1000 + Int(left)) < (catalogOrder[right] ?? 1000 + Int(right))
    }
    guard !available.isEmpty else {
      if pollTime.timeIntervalSince(lastHeartbeat) >= 3 { try await heartbeat() }
      snapshot.timestamp = clock()
      await onUpdate?(snapshot, customReadings)
      return snapshot
    }
    let fast = priorityPIDs.filter { available.contains($0) }
    let slow = available.filter { !fast.contains($0) }
    var plan: [UInt8] = []
    let fastCount = min(fast.count, slow.isEmpty ? 6 : 4)
    for _ in 0..<fastCount {
      plan.append(fast[priorityCursor % fast.count])
      priorityCursor += 1
    }
    let slowCount = min(slow.count, 6 - plan.count)
    for _ in 0..<slowCount {
      plan.append(slow[cursor % slow.count])
      cursor += 1
    }
    var received = false
    for pid in plan {
      try Task.checkCancellation()
      let messages = OBDDecoder.messages(try await request(String(format: "01%02X", pid)))
      let now = clock()
      var found = false
      for message in messages
      where message.bytes.count >= 3 && message.bytes[0] == 0x41
        && message.bytes[1] == pid && ecuSupportedPIDs[message.ecu, default: []].contains(pid)
      {
        let data = Array(message.bytes.dropFirst(2))
        if let definition = MetricDefinition.catalog.first(where: { $0.id == pid }),
          let value = OBDDecoder.value(pid: pid, data: data)
        {
          let reading = MetricReading(
            definition: definition, value: value, timestamp: now, ecu: message.ecu)
          snapshot.readings.removeAll { $0.id == reading.id }
          snapshot.readings.append(reading)
          found = true
        }
        for definition in customDefinitions where definition.extendedRequest == nil && definition.pid == pid && definition.id != CompanionSignals.boost.id {
          guard let value = definition.decode(data) else { continue }
          let reading = CustomSensorReading(
            definition: definition, value: value, ecu: message.ecu, timestamp: now)
          customReadings.removeAll { $0.id == reading.id }
          customReadings.append(reading)
          found = true
        }
        if (pid == 0x0B || pid == 0x33), let pressure = snapshot.readings.first(where: { $0.ecu == message.ecu && $0.definition.id == 0x0B }),
           let ambient = snapshot.readings.first(where: { $0.ecu == message.ecu && $0.definition.id == 0x33 }),
           abs(pressure.timestamp.timeIntervalSince(ambient.timestamp)) <= 3 {
          let boost = CustomSensorReading(definition: CompanionSignals.boost, value: pressure.value - ambient.value, ecu: message.ecu, timestamp: now)
          customReadings.removeAll { $0.id == boost.id }
          customReadings.append(boost)
        }
        lastVehicleResponse = now
      }
      received = received || found
      failures[pid] = found ? 0 : failures[pid, default: 0] + 1
      if found { retryAfter[pid] = nil }
      if failures[pid, default: 0] >= 3 {
        snapshot.readings.removeAll { $0.definition.id == pid }
        customReadings.removeAll { $0.definition.pid == pid }
        retryAfter[pid] = clock().addingTimeInterval(20)
      }
      snapshot.readings.sort {
        $0.definition.id == $1.definition.id ? $0.ecu < $1.ecu : $0.definition.id < $1.definition.id
      }
      snapshot.timestamp = now
      await onUpdate?(snapshot, customReadings)
    }
    silentPolls = received ? 0 : silentPolls + 1
    if silentPolls >= 3 {
      try await heartbeat()
      silentPolls = 0
    }
    snapshot.readings.sort {
      $0.definition.id == $1.definition.id ? $0.ecu < $1.ecu : $0.definition.id < $1.definition.id
    }
    snapshot.timestamp = clock()
    return snapshot
  }
  public func checkConnection() async throws {
    guard !busy else { throw DiagnosticError.sessionBusy }
    guard clock().timeIntervalSince(lastHeartbeat) >= 3 else { return }
    busy = true
    defer { busy = false }
    try await heartbeat()
  }

  public func refreshDiagnostics() async throws -> VehicleSnapshot {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    try await updateDiagnostics()
    snapshot.timestamp = clock()
    return snapshot
  }
  /// Includes successful service responses from an interrupted diagnostic attempt.
  public func currentSnapshot() -> VehicleSnapshot { snapshot }

  public func close() async { await transport.close() }
  func supports(pid: UInt8) -> Bool { snapshot.supportedPIDs.contains(pid) }
  private func heartbeat() async throws {
    let messages = OBDDecoder.messages(try await request("0100"))
    guard
      messages.contains(where: { $0.bytes.count >= 6 && $0.bytes[0] == 0x41 && $0.bytes[1] == 0 })
    else {
      throw DiagnosticError.vehicleUnavailable
    }
    lastHeartbeat = clock()
    lastVehicleResponse = lastHeartbeat
  }
  private func updateDiagnostics() async throws {
    // Each attempt replaces current evidence. Historical success times remain separately attributable.
    snapshot.codes = []
    snapshot.monitors = []
    snapshot.milOn = nil
    snapshot.reportedDTCCount = nil
    snapshot.diagnosticsAvailability = [:]
    snapshot.diagnosticCoverage = []
    snapshot.readinessCoverage = []
    defer {
      let completedAt = clock()
      snapshot.diagnosticsScannedAt = completedAt
      snapshot.timestamp = completedAt
    }
    var expectedECUs = Set(snapshot.identity.ecuAddresses)
    for key in diagnosticSuccessTimes.keys {
      if let separator = key.lastIndex(of: ":") { expectedECUs.insert(String(key[..<separator])) }
    }
    var attempts: [DiagnosticService: (at: Date, messages: [OBDMessage])] = [:]
    for service in DiagnosticService.allCases {
      try Task.checkCancellation()
      let attemptedAt = clock()
      let shouldRequest =
        service != .readiness || snapshot.supportedPIDs.contains(1)
        || expectedECUs.contains { readinessCapability[$0] == nil }
      let messages: [OBDMessage]
      if shouldRequest {
        do {
          messages = OBDDecoder.messages(try await request(service.command, timeout: .seconds(6)))
        } catch {
          // Record this failed read before propagating the original transport/cancellation error.
          attempts[service] = (attemptedAt, [])
          for ecu in expectedECUs.sorted() {
            applyDiagnosticEvidence(
              service: service, ecu: ecu, messages: [], attemptedAt: attemptedAt)
          }
          updateDiagnosticAggregates()
          throw error
        }
      } else {
        messages = []
      }
      attempts[service] = (attemptedAt, messages)
      let responding = messages.filter {
        $0.bytes.first == service.responseService
          || ($0.bytes.count >= 3 && $0.bytes[0] == 0x7F && $0.bytes[1] == service.requestService)
      }
      expectedECUs.formUnion(responding.map(\.ecu))
      for ecu in expectedECUs.sorted() {
        applyDiagnosticEvidence(
          service: service, ecu: ecu, messages: messages.filter { $0.ecu == ecu },
          attemptedAt: attemptedAt)
      }
    }
    // An ECU discovered by a later service also had the earlier functional requests addressed to it.
    let covered = Set(snapshot.diagnosticCoverage.map(\.id))
    for ecu in expectedECUs.sorted() {
      for service in DiagnosticService.allCases {
        guard !covered.contains("\(ecu):\(service.rawValue)"), let attempt = attempts[service]
        else { continue }
        if service == .readiness, !snapshot.supportedPIDs.contains(1),
          readinessCapability[ecu] == nil
        {
          continue
        }
        applyDiagnosticEvidence(
          service: service, ecu: ecu, messages: attempt.messages.filter { $0.ecu == ecu },
          attemptedAt: attempt.at)
      }
    }
    snapshot.identity.ecuAddresses = expectedECUs.sorted()
    snapshot.diagnosticCoverage.sort {
      $0.ecu == $1.ecu ? $0.service.rawValue < $1.service.rawValue : $0.ecu < $1.ecu
    }
    snapshot.readinessCoverage.sort { $0.ecu < $1.ecu }
    updateDiagnosticAggregates()
  }

  private func applyDiagnosticEvidence(
    service: DiagnosticService, ecu: String, messages: [OBDMessage], attemptedAt: Date
  ) {
    let key = "\(ecu):\(service.rawValue)"
    let previousSuccess = diagnosticSuccessTimes[key]
    let negative = messages.first {
      $0.bytes.count >= 3 && $0.bytes[0] == 0x7F && $0.bytes[1] == service.requestService
    }?.bytes[2]
    let positiveReadiness =
      service == .readiness
      ? messages.compactMap { OBDDecoder.readinessCoverage($0, at: clock()) }.first : nil
    let positiveCodes =
      service == .readiness
      ? []
      : messages.filter { OBDDecoder.isValidCodeResponse($0, service: service.responseService) }
    let success = positiveReadiness != nil || !positiveCodes.isEmpty
    if positiveReadiness != nil { readinessCapability[ecu] = true }
    let bitmapUnsupported = service == .readiness && readinessCapability[ecu] == false
    let state: DiagnosticAvailabilityState =
      success ? .success : (negative == 0x11 || bitmapUnsupported ? .unsupported : .noResponse)
    let completedAt = clock()
    if success { diagnosticSuccessTimes[key] = completedAt }
    snapshot.diagnosticCoverage.append(
      .init(
        ecu: ecu, service: service, state: state,
        lastAttemptAt: attemptedAt, lastSuccessAt: success ? completedAt : previousSuccess,
        negativeResponseCode: success ? nil : negative,
        unsupportedByPIDBitmap: !success && bitmapUnsupported))
    if service == .readiness {
      if let response = positiveReadiness {
        snapshot.readinessCoverage.append(
          .init(
            ecu: ecu, state: .success, lastAttemptAt: attemptedAt,
            lastSuccessAt: completedAt, milOn: response.milOn,
            reportedDTCCount: response.reportedDTCCount,
            monitors: response.monitors, unsupportedMonitors: response.unsupportedMonitors,
            ignitionType: response.ignitionType))
      } else {
        snapshot.readinessCoverage.append(
          .init(ecu: ecu, state: state, lastAttemptAt: attemptedAt, lastSuccessAt: previousSuccess))
      }
    } else if let status = service.status {
      snapshot.codes.append(contentsOf: OBDDecoder.codes(positiveCodes, status: status))
    }
  }

  private func updateDiagnosticAggregates() {
    snapshot.monitors = snapshot.readinessCoverage.filter { $0.state == .success }.flatMap(
      \.monitors)
    let applicable = snapshot.readinessCoverage.filter { $0.state != .unsupported }
    let succeeded = applicable.filter { $0.state == .success }
    if succeeded.contains(where: { $0.milOn == true }) {
      snapshot.milOn = true
    } else {
      snapshot.milOn = !applicable.isEmpty && succeeded.count == applicable.count ? false : nil
    }
    snapshot.reportedDTCCount =
      !applicable.isEmpty && succeeded.count == applicable.count
      ? succeeded.compactMap(\.reportedDTCCount).reduce(0, +) : nil
    for service in DiagnosticService.allCases {
      guard let status = service.status else { continue }
      let coverage = snapshot.diagnosticCoverage.filter { $0.service == service }
      if !coverage.isEmpty {
        snapshot.diagnosticsAvailability[status] = coverage.contains { $0.state == .success }
      }
    }
  }
  func request(_ command: String, timeout: Duration = .seconds(4)) async throws -> String {
    try Task.checkCancellation()
    return try await transport.exchange(command, timeout: timeout)
  }
  private func cleaned(_ response: String) -> String {
    response.components(separatedBy: .newlines).map {
      $0.replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty && !$0.hasPrefix("AT") }.joined(separator: " ")
  }
}
