import Foundation

// SAE J1939 for trucks, buses and machinery: 29-bit CAN identifiers at 250 or 500 kbit/s.
// Everything here uses constants from the public standard only. None of it is verified on a vehicle.

func j1939Text(_ key: String) -> String { L10n.text(key, table: "J1939") }

public enum J1939Error: LocalizedError, Equatable, Sendable {
  case notRunning
  /// Another node uses the service tool address, so the tester stays silent.
  case addressContested
  case invalidAddress
  case noResponse
  /// The control unit answered with a negative acknowledgement (control byte attached).
  case refused(UInt8)

  public var errorDescription: String? {
    switch self {
    case .notRunning: j1939Text("The J1939 monitor is not running.")
    case .addressContested: j1939Text("Another device uses the service tool address. OBDVektor stays silent on this network.")
    case .invalidAddress: j1939Text("Requests need the address of one control unit.")
    case .noResponse: j1939Text("The control unit did not answer.")
    case .refused(let control):
      L10n.format("The control unit refused the request (acknowledgement %d).", table: "J1939", Int(control))
    }
  }
}

/// Parameter group numbers used by the tester.
public enum J1939PGN {
  public static let acknowledgement: UInt32 = 59392
  public static let request: UInt32 = 59904
  public static let transportData: UInt32 = 60160
  public static let transportControl: UInt32 = 60416
  public static let addressClaimed: UInt32 = 60928
  /// DM1, active diagnostic trouble codes.
  public static let activeFaults: UInt32 = 65226
  /// DM2, previously active diagnostic trouble codes.
  public static let previouslyActiveFaults: UInt32 = 65227
  /// DM3, clear previously active codes.
  public static let clearPreviouslyActive: UInt32 = 65228
  /// DM11, clear active codes.
  public static let clearActive: UInt32 = 65235
  public static let softwareIdentification: UInt32 = 65242
  public static let componentIdentification: UInt32 = 65259
  public static let vehicleIdentification: UInt32 = 65260
}

// MARK: - Identifier

/// The fields of a 29-bit J1939 identifier.
public struct J1939ID: Sendable, Hashable {
  public static let global: UInt8 = 0xFF
  /// The address of a node that could not claim one.
  public static let null: UInt8 = 0xFE
  /// Off-board diagnostic service tool 1.
  public static let serviceTool: UInt8 = 0xF9

  public let priority: UInt8
  /// 18 bits: extended data page, data page, PDU format and, for PDU2, the group extension.
  public let pgn: UInt32
  public let source: UInt8
  /// The addressed node for PDU1 groups. Always global for PDU2 groups, which are broadcast.
  public let destination: UInt8

  /// PDU1 groups (PDU format below 240) carry a destination and have a zero low byte.
  public static func isPDU1(_ pgn: UInt32) -> Bool { (pgn >> 8) & 0xFF < 240 }
  public var isPDU1: Bool { Self.isPDU1(pgn) }

  /// Nil when a field is out of range or a PDU1 group number carries a non-zero low byte.
  public init?(priority: UInt8 = 6, pgn: UInt32, source: UInt8, destination: UInt8 = J1939ID.global) {
    guard priority <= 7, pgn <= 0x3FFFF else { return nil }
    if Self.isPDU1(pgn) {
      guard pgn & 0xFF == 0 else { return nil }
      self.destination = destination
    } else {
      self.destination = Self.global
    }
    self.priority = priority
    self.pgn = pgn
    self.source = source
  }

  /// Decodes the low 29 bits.
  public init(raw: UInt32) {
    priority = UInt8((raw >> 26) & 0x7)
    source = UInt8(raw & 0xFF)
    let format = (raw >> 16) & 0xFF
    let specific = UInt8((raw >> 8) & 0xFF)
    let pages = (raw >> 24) & 0x3
    if format < 240 {
      pgn = pages << 16 | format << 8
      destination = specific
    } else {
      pgn = pages << 16 | format << 8 | UInt32(specific)
      destination = Self.global
    }
  }

  /// Nil for 11-bit and CAN FD frames, which are not J1939 traffic.
  public init?(frame: CANFrame) {
    guard frame.isExtended, !frame.isFD, frame.id <= 0x1FFF_FFFF, frame.data.count <= 8 else { return nil }
    self.init(raw: frame.id)
  }

  public var raw: UInt32 {
    let specific = isPDU1 ? UInt32(destination) : 0
    return UInt32(priority) << 26 | pgn << 8 | specific << 8 | UInt32(source)
  }

  func frame(_ data: [UInt8]) -> CANFrame { CANFrame(id: raw, data: data, extended: true) }
}

/// One complete parameter group, from a single frame or reassembled from the transport protocol.
public struct J1939Message: Sendable, Equatable {
  public let pgn: UInt32
  public let source: UInt8
  public let destination: UInt8
  public let data: [UInt8]

  public init(pgn: UInt32, source: UInt8, destination: UInt8 = J1939ID.global, data: [UInt8]) {
    self.pgn = pgn
    self.source = source
    self.destination = destination
    self.data = data
  }
}

// MARK: - Transport protocol

/// Reassembles J1939-21 multi-packet messages (9 to 1785 bytes).
///
/// Broadcast (BAM) sessions and sessions between other nodes are followed silently. Only a
/// connection addressed to the tester is answered with CTS and EndOfMsgACK.
public struct J1939Transport: Sendable {
  public static let maximumSize = 1785
  /// T1: the longest gap between two data packets.
  public static let packetTimeout: Duration = .milliseconds(750)
  /// T2: the longest wait for data after a CTS.
  public static let connectionTimeout: Duration = .milliseconds(1250)

  enum Control {
    static let requestToSend: UInt8 = 16
    static let clearToSend: UInt8 = 17
    static let endOfMessage: UInt8 = 19
    static let broadcast: UInt8 = 32
    static let abort: UInt8 = 255
  }
  enum AbortReason {
    static let busy: UInt8 = 1
    static let resources: UInt8 = 2
    static let timeout: UInt8 = 3
    static let badSequence: UInt8 = 7
  }

  public struct Output: Sendable, Equatable {
    /// Flow control the tester owes the sender.
    public var frames: [CANFrame] = []
    public var message: J1939Message?
  }

  private struct Key: Hashable {
    let source: UInt8
    let destination: UInt8
  }
  private struct Session {
    let pgn: UInt32
    let size: Int
    let packets: Int
    /// Sequence number of the next data packet, counted from 1.
    var next = 1
    var data: [UInt8] = []
    /// True when the tester is the receiver and drives the flow control.
    let answering: Bool
    /// Most packets the sender accepts per CTS.
    let window: Int
    var granted = 0
    var deadline: ContinuousClock.Instant
  }

  public let address: UInt8
  /// Sessions followed at once. Further ones are ignored, so a flood cannot grow memory.
  public let sessionLimit: Int
  private var sessions: [Key: Session] = [:]

  public init(address: UInt8 = J1939ID.serviceTool, sessionLimit: Int = 32) {
    self.address = address
    self.sessionLimit = max(1, sessionLimit)
  }

  public var activeSessions: Int { sessions.count }
  public func isReceiving(from source: UInt8) -> Bool { sessions.keys.contains { $0.source == source } }

  /// Feeds one TP.CM or TP.DT frame. `answering` is false while the tester holds no address,
  /// which keeps it from sending flow control it has no right to send.
  public mutating func handle(
    _ id: J1939ID, data: [UInt8], answering: Bool, now: ContinuousClock.Instant
  ) -> Output {
    guard data.count == 8 else { return Output() }
    if id.pgn == J1939PGN.transportControl { return control(id, data, answering, now) }
    if id.pgn == J1939PGN.transportData { return packet(id, data, now) }
    return Output()
  }

  /// Drops sessions whose sender went quiet. Returns the aborts owed for the tester's own sessions.
  public mutating func expire(now: ContinuousClock.Instant) -> [CANFrame] {
    var frames: [CANFrame] = []
    for (key, session) in sessions where session.deadline <= now {
      sessions[key] = nil
      if session.answering { frames.append(abort(to: key.source, pgn: session.pgn, reason: AbortReason.timeout)) }
    }
    return frames
  }

  private mutating func control(_ id: J1939ID, _ data: [UInt8], _ answering: Bool, _ now: ContinuousClock.Instant) -> Output {
    var output = Output()
    let key = Key(source: id.source, destination: id.destination)
    let pgn = UInt32(data[5]) | UInt32(data[6]) << 8 | UInt32(data[7]) << 16
    switch data[0] {
    case Control.broadcast, Control.requestToSend:
      let broadcast = data[0] == Control.broadcast
      // A BAM is global by definition and a connection never is.
      guard broadcast == (id.destination == J1939ID.global) else { return output }
      let mine = !broadcast && answering && id.destination == address
      // A new announcement from the same sender replaces its unfinished one.
      sessions[key] = nil
      let size = Int(data[1]) | Int(data[2]) << 8
      let packets = Int(data[3])
      guard (9...Self.maximumSize).contains(size), packets == (size + 6) / 7, pgn <= 0x3FFFF else {
        if mine { output.frames.append(abort(to: id.source, pgn: pgn, reason: AbortReason.resources)) }
        return output
      }
      guard sessions.count < sessionLimit else {
        if mine { output.frames.append(abort(to: id.source, pgn: pgn, reason: AbortReason.busy)) }
        return output
      }
      var session = Session(
        pgn: pgn, size: size, packets: packets, answering: mine,
        window: broadcast || data[4] == 0 ? packets : Int(data[4]),
        deadline: now.advanced(by: broadcast ? Self.packetTimeout : Self.connectionTimeout))
      session.data.reserveCapacity(packets * 7)
      if mine { output.frames.append(clearToSend(&session, to: id.source)) }
      sessions[key] = session
    case Control.abort:
      // Either side may abort. The receiver's abort travels in the opposite direction.
      for candidate in [key, Key(source: id.destination, destination: id.source)] where sessions[candidate]?.pgn == pgn {
        sessions[candidate] = nil
      }
    default:
      break
    }
    return output
  }

  private mutating func packet(_ id: J1939ID, _ data: [UInt8], _ now: ContinuousClock.Instant) -> Output {
    var output = Output()
    let key = Key(source: id.source, destination: id.destination)
    guard var session = sessions[key] else { return output }
    guard Int(data[0]) == session.next else {
      sessions[key] = nil
      if session.answering { output.frames.append(abort(to: id.source, pgn: session.pgn, reason: AbortReason.badSequence)) }
      return output
    }
    session.data.append(contentsOf: data[1...])
    session.next += 1
    if session.next > session.packets {
      sessions[key] = nil
      output.message = J1939Message(
        pgn: session.pgn, source: id.source, destination: id.destination, data: Array(session.data.prefix(session.size)))
      if session.answering {
        output.frames.append(reply(to: id.source, [
          Control.endOfMessage, UInt8(session.size & 0xFF), UInt8(session.size >> 8), UInt8(session.packets), 0xFF,
        ], pgn: session.pgn))
      }
      return output
    }
    let connection = id.destination != J1939ID.global
    session.deadline = now.advanced(by: connection ? Self.connectionTimeout : Self.packetTimeout)
    if session.answering {
      session.granted -= 1
      if session.granted <= 0 { output.frames.append(clearToSend(&session, to: id.source)) }
    }
    sessions[key] = session
    return output
  }

  private func clearToSend(_ session: inout Session, to sender: UInt8) -> CANFrame {
    let count = min(session.packets - session.next + 1, session.window, 255)
    session.granted = count
    return reply(to: sender, [Control.clearToSend, UInt8(count), UInt8(session.next), 0xFF, 0xFF], pgn: session.pgn)
  }

  private func abort(to sender: UInt8, pgn: UInt32, reason: UInt8) -> CANFrame {
    reply(to: sender, [Control.abort, reason, 0xFF, 0xFF, 0xFF], pgn: pgn)
  }

  private func reply(to sender: UInt8, _ head: [UInt8], pgn: UInt32) -> CANFrame {
    let raw = UInt32(7) << 26 | J1939PGN.transportControl << 8 | UInt32(sender) << 8 | UInt32(address)
    return CANFrame(
      id: raw, data: head + [UInt8(pgn & 0xFF), UInt8((pgn >> 8) & 0xFF), UInt8((pgn >> 16) & 0xFF)], extended: true)
  }
}

// MARK: - Diagnostics

public enum J1939LampState: Sendable, Equatable {
  case off, on, slowFlash, fastFlash, notAvailable
  public var isLit: Bool { self == .on || self == .slowFlash || self == .fastFlash }

  init(status: UInt8, flash: UInt8) {
    switch status & 0x3 {
    case 0: self = .off
    case 1:
      switch flash & 0x3 {
      case 0: self = .slowFlash
      case 1: self = .fastFlash
      default: self = .on
      }
    default: self = .notAvailable
    }
  }
}

/// The four lamps a control unit commands with its diagnostic messages.
public struct J1939Lamps: Sendable, Equatable {
  public let malfunction: J1939LampState
  public let redStop: J1939LampState
  public let amberWarning: J1939LampState
  public let protect: J1939LampState

  /// `status` and `flash` are the first two bytes of DM1 or DM2, two bits per lamp.
  public init(status: UInt8, flash: UInt8) {
    malfunction = .init(status: status >> 6, flash: flash >> 6)
    redStop = .init(status: status >> 4, flash: flash >> 4)
    amberWarning = .init(status: status >> 2, flash: flash >> 2)
    protect = .init(status: status, flash: flash)
  }

  public var anyLit: Bool { malfunction.isLit || redStop.isLit || amberWarning.isLit || protect.isLit }
}

/// One diagnostic trouble code: the suspect parameter and how it failed.
public struct J1939DTC: Sendable, Hashable, Identifiable {
  /// Suspect parameter number, 19 bits.
  public let spn: UInt32
  /// Failure mode identifier, 0 to 31.
  public let fmi: UInt8
  /// How often the fault became active. Nil when the control unit does not count (127).
  public let occurrenceCount: UInt8?
  /// The conversion-method bit. When set, the control unit packs the SPN in one of the three
  /// retired layouts and the bits alone do not say which, so `spn` may be wrong.
  public let usesLegacyConversion: Bool

  public var id: String { "\(spn)-\(fmi)" }

  public init(spn: UInt32, fmi: UInt8, occurrenceCount: UInt8? = nil, usesLegacyConversion: Bool = false) {
    self.spn = spn & 0x7FFFF
    self.fmi = fmi & 0x1F
    self.occurrenceCount = occurrenceCount.flatMap { $0 < 127 ? $0 : nil }
    self.usesLegacyConversion = usesLegacyConversion
  }

  /// Four bytes in the current layout (version 4): SPN low, SPN middle, SPN high 3 bits + FMI, CM + count.
  public init?(bytes: some Collection<UInt8>) {
    let b = Array(bytes)
    guard b.count == 4 else { return nil }
    self.init(
      spn: UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2] >> 5) << 16, fmi: b[2] & 0x1F,
      occurrenceCount: b[3] & 0x7F, usesLegacyConversion: b[3] & 0x80 != 0)
  }

  public var encoded: [UInt8] {
    [
      UInt8(spn & 0xFF), UInt8((spn >> 8) & 0xFF), UInt8((spn >> 16) & 0x7) << 5 | fmi,
      (usesLegacyConversion ? 0x80 : 0) | (occurrenceCount ?? 127),
    ]
  }

  /// The name of the suspect parameter where it is one of the parameters this file decodes.
  public var parameterName: String? { J1939Catalog.parameter(spn: spn)?.localizedName }
  public var failureMode: String { J1939FMI.description(fmi) }
}

/// The payload shared by DM1 (active) and DM2 (previously active).
public struct J1939DiagnosticMessage: Sendable, Equatable {
  /// A control unit cannot carry more in one transport message; this also bounds a hostile one.
  public static let codeLimit = 445

  public let lamps: J1939Lamps
  public let codes: [J1939DTC]

  public init(lamps: J1939Lamps, codes: [J1939DTC]) {
    self.lamps = lamps
    self.codes = codes
  }

  public init?(data: [UInt8]) {
    guard data.count >= 2 else { return nil }
    lamps = J1939Lamps(status: data[0], flash: data[1])
    var codes: [J1939DTC] = []
    var index = 2
    while index + 4 <= data.count, codes.count < Self.codeLimit {
      let chunk = data[index..<index + 4]
      index += 4
      // "No fault" is sent as an all-zero code; unused space is 0xFF.
      if chunk.allSatisfy({ $0 == 0 }) || chunk.allSatisfy({ $0 == 0xFF }) { continue }
      if let code = J1939DTC(bytes: chunk), !codes.contains(where: { $0.id == code.id }) { codes.append(code) }
    }
    self.codes = codes
  }

  public var encoded: [UInt8] {
    func bits(_ lamp: J1939LampState) -> (UInt8, UInt8) {
      switch lamp {
      case .off: (0, 3)
      case .on: (1, 3)
      case .slowFlash: (1, 0)
      case .fastFlash: (1, 1)
      case .notAvailable: (3, 3)
      }
    }
    let all = [lamps.malfunction, lamps.redStop, lamps.amberWarning, lamps.protect].map(bits)
    let status = all.reduce(UInt8(0)) { $0 << 2 | $1.0 }
    let flash = all.reduce(UInt8(0)) { $0 << 2 | $1.1 }
    var data = [status, flash] + (codes.isEmpty ? [0, 0, 0, 0] : codes.flatMap(\.encoded))
    while data.count < 8 { data.append(0xFF) }
    return data
  }
}

/// Failure mode identifiers of SAE J1939-73.
public enum J1939FMI {
  static let english: [UInt8: String] = [
    0: "Data valid but above normal operating range (most severe)",
    1: "Data valid but below normal operating range (most severe)",
    2: "Data erratic, intermittent or incorrect",
    3: "Voltage above normal or shorted to high source",
    4: "Voltage below normal or shorted to low source",
    5: "Current below normal or open circuit",
    6: "Current above normal or grounded circuit",
    7: "Mechanical system not responding or out of adjustment",
    8: "Abnormal frequency, pulse width or period",
    9: "Abnormal update rate",
    10: "Abnormal rate of change",
    11: "Root cause not known",
    12: "Bad intelligent device or component",
    13: "Out of calibration",
    14: "Special instructions",
    15: "Data valid but above normal operating range (least severe)",
    16: "Data valid but above normal operating range (moderately severe)",
    17: "Data valid but below normal operating range (least severe)",
    18: "Data valid but below normal operating range (moderately severe)",
    19: "Received network data in error",
    20: "Data drifted high",
    21: "Data drifted low",
    31: "Condition exists",
  ]

  /// Identifiers 22 to 30 are reserved by the standard.
  public static func description(_ fmi: UInt8) -> String {
    j1939Text(english[fmi & 0x1F] ?? "Reserved failure mode")
  }
}

/// Identification text a control unit reports on request.
public struct J1939Identification: Sendable, Equatable {
  public var vin: String?
  /// Make, model, serial number and unit number, in that order, as far as reported.
  public var component: [String] = []
  public var software: [String] = []

  public init(vin: String? = nil, component: [String] = [], software: [String] = []) {
    self.vin = vin
    self.component = component
    self.software = software
  }
  public var isEmpty: Bool { vin == nil && component.isEmpty && software.isEmpty }

  /// Fields are ASCII separated by `*`. Anything unprintable is dropped rather than shown.
  static func fields(_ data: some Sequence<UInt8>, keepingEmpty: Bool = false) -> [String] {
    let parts = data.split(separator: 0x2A, omittingEmptySubsequences: false).map { part in
      String(decoding: part.filter { (0x20...0x7E).contains($0) }.prefix(200), as: UTF8.self)
        .trimmingCharacters(in: .whitespaces)
    }
    return Array((keepingEmpty ? parts : parts.filter { !$0.isEmpty }).prefix(16))
  }

  static func vin(_ data: [UInt8]) -> String? { fields(data).first }
  static func component(_ data: [UInt8]) -> [String] {
    var parts = fields(data, keepingEmpty: true)
    while parts.last?.isEmpty == true { parts.removeLast() }
    return parts
  }
  /// The first byte counts the fields that follow.
  static func software(_ data: [UInt8]) -> [String] { fields(data.dropFirst()) }
}

// MARK: - Live data

public enum J1939ValueState: Sendable, Equatable {
  case value(Double)
  /// The sender marks its own signal as faulty (0xFE).
  case error
  /// Not fitted, not measured, or in the reserved range above the valid values.
  case notAvailable
}

/// One suspect parameter with its place and scaling inside a parameter group.
public struct J1939Parameter: Sendable, Hashable, Identifiable {
  public let spn: UInt32
  public let pgn: UInt32
  /// English name, also the localization key.
  public let name: String
  public let unit: String
  public let decimals: Int
  let offset: Int
  let length: Int
  let scale: Double
  let bias: Double

  public var id: UInt32 { spn }
  public var localizedName: String { j1939Text(name) }
  public var localizedUnit: String { unit.isEmpty ? "" : j1939Text(unit) }

  /// Nil when the payload is too short to hold the parameter.
  public func decode(_ data: [UInt8]) -> J1939ValueState? {
    guard offset >= 0, length >= 1, length <= 4, data.count >= offset + length else { return nil }
    var raw: UInt32 = 0
    for index in 0..<length { raw |= UInt32(data[offset + index]) << (8 * UInt32(index)) }
    // The top byte carries the indicator ranges for every parameter width.
    switch UInt8(raw >> (8 * UInt32(length - 1))) {
    case 0xFE: return .error
    case 0xFB...0xFD, 0xFF: return .notAvailable
    default: return .value(Double(raw) * scale + bias)
    }
  }
}

public struct J1939Reading: Sendable, Equatable, Identifiable {
  public let parameter: J1939Parameter
  public let state: J1939ValueState
  public var id: UInt32 { parameter.spn }

  /// The value with its unit, or nil when the sender has none to give.
  public var formatted: String? {
    guard case .value(let value) = state else { return nil }
    let number = L10n.number(value, decimals: parameter.decimals)
    return parameter.unit.isEmpty ? number : number + " " + parameter.localizedUnit
  }
}

/// The broadcast parameters this app decodes. Only entries whose number, position and scaling are
/// part of the public J1939-71 definitions are listed; switches and status bits are left out.
public enum J1939Catalog {
  private static func p(
    _ spn: UInt32, _ pgn: UInt32, byte: Int, _ length: Int, _ scale: Double, _ bias: Double,
    _ unit: String, _ decimals: Int, _ name: String
  ) -> J1939Parameter {
    .init(spn: spn, pgn: pgn, name: name, unit: unit, decimals: decimals, offset: byte - 1, length: length, scale: scale, bias: bias)
  }

  public static let parameters: [J1939Parameter] = [
    // EEC1
    p(190, 61444, byte: 4, 2, 0.125, 0, "rpm", 0, "Engine speed"),
    p(512, 61444, byte: 2, 1, 1, -125, "%", 0, "Driver's demand engine torque"),
    p(513, 61444, byte: 3, 1, 1, -125, "%", 0, "Actual engine torque"),
    // EEC2
    p(91, 61443, byte: 2, 1, 0.4, 0, "%", 1, "Accelerator pedal position"),
    p(92, 61443, byte: 3, 1, 1, 0, "%", 0, "Engine load at current speed"),
    // CCVS
    p(84, 65265, byte: 2, 2, 1.0 / 256, 0, "km/h", 1, "Wheel-based vehicle speed"),
    p(86, 65265, byte: 6, 1, 1, 0, "km/h", 0, "Cruise control set speed"),
    // ET1
    p(110, 65262, byte: 1, 1, 1, -40, "°C", 0, "Engine coolant temperature"),
    p(174, 65262, byte: 2, 1, 1, -40, "°C", 0, "Fuel temperature"),
    p(175, 65262, byte: 3, 2, 0.03125, -273, "°C", 1, "Engine oil temperature"),
    p(52, 65262, byte: 7, 1, 1, -40, "°C", 0, "Engine intercooler temperature"),
    // EFL/P1
    p(94, 65263, byte: 1, 1, 4, 0, "kPa", 0, "Fuel delivery pressure"),
    p(98, 65263, byte: 3, 1, 0.4, 0, "%", 1, "Engine oil level"),
    p(100, 65263, byte: 4, 1, 4, 0, "kPa", 0, "Engine oil pressure"),
    p(109, 65263, byte: 7, 1, 2, 0, "kPa", 0, "Engine coolant pressure"),
    p(111, 65263, byte: 8, 1, 0.4, 0, "%", 1, "Engine coolant level"),
    // LFE
    p(183, 65266, byte: 1, 2, 0.05, 0, "L/h", 2, "Fuel rate"),
    p(184, 65266, byte: 3, 2, 1.0 / 512, 0, "km/L", 2, "Instantaneous fuel economy"),
    p(185, 65266, byte: 5, 2, 1.0 / 512, 0, "km/L", 2, "Average fuel economy"),
    p(51, 65266, byte: 7, 1, 0.4, 0, "%", 1, "Throttle position"),
    // AMB
    p(108, 65269, byte: 1, 1, 0.5, 0, "kPa", 1, "Barometric pressure"),
    p(170, 65269, byte: 2, 2, 0.03125, -273, "°C", 1, "Cab interior temperature"),
    p(171, 65269, byte: 4, 2, 0.03125, -273, "°C", 1, "Ambient air temperature"),
    p(172, 65269, byte: 6, 1, 1, -40, "°C", 0, "Air inlet temperature"),
    // IC1
    p(102, 65270, byte: 2, 1, 2, 0, "kPa", 0, "Boost pressure"),
    p(105, 65270, byte: 3, 1, 1, -40, "°C", 0, "Intake manifold temperature"),
    p(106, 65270, byte: 4, 1, 2, 0, "kPa", 0, "Air inlet pressure"),
    p(173, 65270, byte: 6, 2, 0.03125, -273, "°C", 1, "Exhaust gas temperature"),
    // VEP1
    p(114, 65271, byte: 1, 1, 1, -125, "A", 0, "Net battery current"),
    p(115, 65271, byte: 2, 1, 1, 0, "A", 0, "Alternator current"),
    p(167, 65271, byte: 3, 2, 0.05, 0, "V", 2, "Charging system voltage"),
    p(168, 65271, byte: 5, 2, 0.05, 0, "V", 2, "Battery voltage"),
    p(158, 65271, byte: 7, 2, 0.05, 0, "V", 2, "Key switch battery voltage"),
    // TRF1
    p(124, 65272, byte: 2, 1, 0.4, 0, "%", 1, "Transmission oil level"),
    p(127, 65272, byte: 4, 1, 16, 0, "kPa", 0, "Transmission oil pressure"),
    p(177, 65272, byte: 5, 2, 0.03125, -273, "°C", 1, "Transmission oil temperature"),
    // ETC2. Negative gears are reverse, zero is neutral; the park indicator (251) reads as not available.
    p(524, 61445, byte: 1, 1, 1, -125, "", 0, "Selected gear"),
    p(526, 61445, byte: 2, 2, 0.001, 0, "", 3, "Actual gear ratio"),
    p(523, 61445, byte: 4, 1, 1, -125, "", 0, "Current gear"),
    // HOURS
    p(247, 65253, byte: 1, 4, 0.05, 0, "h", 1, "Engine total hours of operation"),
    // VD and VDHR
    p(244, 65248, byte: 1, 4, 0.125, 0, "km", 1, "Trip distance"),
    p(245, 65248, byte: 5, 4, 0.125, 0, "km", 1, "Total vehicle distance"),
    p(917, 65217, byte: 1, 4, 0.005, 0, "km", 2, "Total vehicle distance (high resolution)"),
    p(918, 65217, byte: 5, 4, 0.005, 0, "km", 2, "Trip distance (high resolution)"),
    // Aftertreatment 1 diesel exhaust fluid tank 1
    p(1761, 65110, byte: 1, 1, 0.4, 0, "%", 1, "Diesel exhaust fluid tank level"),
    p(3031, 65110, byte: 2, 1, 1, -40, "°C", 0, "Diesel exhaust fluid tank temperature"),
  ]

  private static let byPGN = Dictionary(grouping: parameters, by: \.pgn)
  private static let bySPN = Dictionary(parameters.map { ($0.spn, $0) }, uniquingKeysWith: { first, _ in first })

  public static func parameter(spn: UInt32) -> J1939Parameter? { bySPN[spn] }

  /// Every listed parameter the payload is long enough to hold.
  public static func decode(pgn: UInt32, data: [UInt8]) -> [J1939Reading] {
    (byPGN[pgn] ?? []).compactMap { parameter in
      parameter.decode(data).map { J1939Reading(parameter: parameter, state: $0) }
    }
  }
}

/// Preferred source addresses of the on-highway address table. Other addresses stay unnamed
/// rather than guessed, because manufacturers assign them freely.
public enum J1939SourceAddress {
  static let english: [UInt8: String] = [
    0: "Engine", 1: "Engine 2", 3: "Transmission", 11: "Brakes (system controller)", 15: "Engine retarder",
    16: "Driveline retarder", 17: "Cruise control", 23: "Instrument cluster", 33: "Body controller",
    49: "Cab controller", 61: "Exhaust emission controller", 238: "Tachograph",
    249: "Off-board service tool", 250: "Off-board service tool 2",
  ]

  public static func name(_ address: UInt8) -> String {
    if let name = english[address] { return j1939Text(name) }
    return L10n.format("Control unit %d", table: "J1939", Int(address))
  }
}

// MARK: - Access policy

/// What the tester may ask for with the Request group (PGN 59904).
public enum J1939RequestPolicy {
  /// Groups whose request only makes a control unit report.
  public static let readable: Set<UInt32> = [
    J1939PGN.activeFaults, J1939PGN.previouslyActiveFaults, J1939PGN.vehicleIdentification,
    J1939PGN.componentIdentification, J1939PGN.softwareIdentification,
    // Engine hours and distance are sent on request by many control units.
    65253, 65248, 65217,
  ]
  /// Requesting DM3 or DM11 erases fault memory.
  public static let clearing: Set<UInt32> = [J1939PGN.clearPreviouslyActive, J1939PGN.clearActive]

  /// The access level a request needs, or nil when no level admits it. Clears must name one
  /// control unit: a global clear would erase units the user never looked at.
  public static func tier(forRequesting pgn: UInt32, from destination: UInt8) -> AccessTier? {
    guard destination != J1939ID.null else { return nil }
    if readable.contains(pgn) { return .read }
    if clearing.contains(pgn) { return destination == J1939ID.global ? nil : .clear }
    return nil
  }

  /// The check the monitor applies before a request reaches the bus, as `AdapterCommandPolicy.authorize` does.
  static func authorize(
    requesting pgn: UInt32, from destination: UInt8, with authorization: AccessAuthorization?
  ) async throws {
    guard let tier = tier(forRequesting: pgn, from: destination) else { throw TransportError.prohibitedCommand }
    guard tier > .read else { return }
    guard let authorization else { throw TransportError.accessDenied(tier) }
    try await authorization.authorize(String(format: "J1939REQ%05X@%02X", Int(pgn), Int(destination)), tier: tier)
  }
}

public enum J1939ClearScope: Sendable, Equatable {
  /// DM11.
  case active
  /// DM3.
  case previouslyActive

  public var pgn: UInt32 { self == .active ? J1939PGN.clearActive : J1939PGN.clearPreviouslyActive }
}

public enum J1939ClearOutcome: Sendable, Equatable {
  /// The control unit sent a positive acknowledgement.
  case cleared
  /// Negative acknowledgement, access denied or busy (control byte attached).
  case declined(UInt8)
  case noResponse
}

// MARK: - Address claim

/// The 64-bit NAME sent with an address claim.
public struct J1939Name: Sendable, Equatable {
  public let raw: UInt64
  public init(raw: UInt64) { self.raw = raw }

  /// A service tool that cannot move to another address: function 129, global industry group.
  /// The manufacturer code is 0 because this project has none assigned.
  public static func serviceTool(identity: UInt32 = .random(in: 0..<(1 << 21))) -> J1939Name {
    J1939Name(raw: UInt64(identity & 0x1F_FFFF) | UInt64(129) << 40)
  }

  public var bytes: [UInt8] { (0..<8).map { UInt8((raw >> (8 * UInt64($0))) & 0xFF) } }
}

public enum J1939AddressState: Sendable, Equatable {
  /// Nothing sent yet. The tester only listens.
  case unclaimed
  case claiming
  case claimed
  /// Another node uses the address. The tester sends nothing further.
  case contested
}

// MARK: - Monitor

public struct J1939SourceSnapshot: Sendable, Equatable, Identifiable {
  public let address: UInt8
  public let lastSeen: Date
  public let readings: [J1939Reading]
  /// The latest DM1, or nil while the control unit has not broadcast one.
  public let active: J1939DiagnosticMessage?
  /// The latest DM2. Only present after a request.
  public let previouslyActive: J1939DiagnosticMessage?
  public let identification: J1939Identification

  public var id: UInt8 { address }
  public var name: String { J1939SourceAddress.name(address) }
}

public struct J1939Snapshot: Sendable, Equatable {
  public var sources: [J1939SourceSnapshot] = []
  public var frameCount = 0
  public var addressState = J1939AddressState.unclaimed
  public var isRunning = false
  /// Why the receive loop ended, when it ended on its own.
  public var failure: String?

  public init() {}
  public func source(_ address: UInt8) -> J1939SourceSnapshot? { sources.first { $0.address == address } }
}

/// Listens to a J1939 network and keeps the latest state of every node heard.
///
/// It transmits only on request: one address claim for 0xF9 before the first request, the
/// request itself, and the flow control of answers addressed to it. If another node turns out
/// to use the address, it stops transmitting for good.
public actor J1939Monitor {
  private struct Source {
    var lastSeen: Date
    var values: [UInt32: J1939ValueState] = [:]
    var active: J1939DiagnosticMessage?
    var previouslyActive: J1939DiagnosticMessage?
    var identification = J1939Identification()
  }
  private struct Key: Hashable {
    let source: UInt8
    let pgn: UInt32
  }

  private let bus: any CANBus
  private let authorization: AccessAuthorization?
  private let address: UInt8
  private let name: J1939Name
  private let claimSettle: Duration
  private let now: @Sendable () -> Date
  private let clock = ContinuousClock()

  private var transport: J1939Transport
  private var sources: [UInt8: Source] = [:]
  private var arrivals: [Key: UInt64] = [:]
  private var acknowledgements: [Key: (serial: UInt64, control: UInt8)] = [:]
  private var serial: UInt64 = 0
  private var state = J1939AddressState.unclaimed
  /// Set when traffic from the tester's address was heard before any claim.
  private var addressInUse = false
  private var frameCount = 0
  private var failure: String?
  private var loop: Task<Void, Never>?
  private var running = false

  /// `claimSettle` is the wait after the address claim during which other nodes may object.
  public init(
    bus: any CANBus, authorization: AccessAuthorization? = nil, address: UInt8 = J1939ID.serviceTool,
    name: J1939Name = .serviceTool(), claimSettle: Duration = .milliseconds(250),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.bus = bus
    self.authorization = authorization
    self.address = address
    self.name = name
    self.claimSettle = claimSettle
    self.now = now
    transport = J1939Transport(address: address)
  }

  /// Opens the bus and starts listening. Nothing is transmitted.
  public func start() async throws {
    guard !running else { return }
    try await bus.open()
    running = true
    failure = nil
    loop = Task { [weak self] in await self?.run() }
  }

  public func stop() async {
    let task = loop
    loop = nil
    task?.cancel()
    await task?.value
    if running {
      running = false
      await bus.close()
    }
  }

  public func snapshot() -> J1939Snapshot {
    var result = J1939Snapshot()
    result.frameCount = frameCount
    result.addressState = state
    result.isRunning = running
    result.failure = failure
    result.sources = sources.keys.sorted().compactMap { address in
      guard let source = sources[address] else { return nil }
      let readings = J1939Catalog.parameters.compactMap { parameter in
        source.values[parameter.spn].map { J1939Reading(parameter: parameter, state: $0) }
      }
      return J1939SourceSnapshot(
        address: address, lastSeen: source.lastSeen, readings: readings, active: source.active,
        previouslyActive: source.previouslyActive, identification: source.identification)
    }
    return result
  }

  /// Sends a Request for one of the readable groups. The answer arrives through the receive loop.
  public func request(_ pgn: UInt32, from destination: UInt8) async throws {
    try await send(requesting: pgn, from: destination)
  }

  /// Asks one control unit for its previously active codes (DM2).
  public func requestStoredFaults(
    from address: UInt8, timeout: Duration = J1939Transport.connectionTimeout
  ) async throws -> J1939DiagnosticMessage {
    try await exchange(J1939PGN.previouslyActiveFaults, with: address, timeout: timeout)
    guard let message = sources[address]?.previouslyActive else { throw J1939Error.noResponse }
    return message
  }

  /// Asks one control unit for VIN, component and software identification. A group it does
  /// not support is left empty; the call fails only when nothing at all came back.
  public func requestIdentification(
    from address: UInt8, timeout: Duration = J1939Transport.connectionTimeout
  ) async throws -> J1939Identification {
    var answered = false
    for pgn in [J1939PGN.vehicleIdentification, J1939PGN.componentIdentification, J1939PGN.softwareIdentification] {
      try Task.checkCancellation()
      do {
        try await exchange(pgn, with: address, timeout: timeout)
        answered = true
      } catch let error as J1939Error {
        guard error == .noResponse || { if case .refused = error { true } else { false } }() else { throw error }
      }
    }
    guard answered, let identification = sources[address]?.identification else { throw J1939Error.noResponse }
    return identification
  }

  /// Requests DM11 or DM3 from one control unit. Needs an active grant of tier `.clear`.
  public func clearFaults(
    _ scope: J1939ClearScope, from address: UInt8, timeout: Duration = J1939Transport.connectionTimeout
  ) async throws -> J1939ClearOutcome {
    do {
      try await exchange(scope.pgn, with: address, timeout: timeout)
    } catch J1939Error.noResponse {
      return .noResponse
    } catch J1939Error.refused(let control) {
      return .declined(control)
    }
    // What was shown before the erase no longer describes the control unit.
    if scope == .previouslyActive { sources[address]?.previouslyActive = nil }
    return .cleared
  }

  // MARK: Sending

  private func send(requesting pgn: UInt32, from destination: UInt8) async throws {
    try await J1939RequestPolicy.authorize(requesting: pgn, from: destination, with: authorization)
    guard running else { throw J1939Error.notRunning }
    try await claimAddress()
    guard let id = J1939ID(priority: 6, pgn: J1939PGN.request, source: address, destination: destination) else {
      throw J1939Error.invalidAddress
    }
    try await transmit(id.frame([UInt8(pgn & 0xFF), UInt8((pgn >> 8) & 0xFF), UInt8((pgn >> 16) & 0xFF)]))
  }

  /// Sends the request and waits for the group or an acknowledgement from that control unit.
  private func exchange(_ pgn: UInt32, with target: UInt8, timeout: Duration) async throws {
    guard target < J1939ID.null, target != address else { throw J1939Error.invalidAddress }
    let key = Key(source: target, pgn: pgn)
    let mark = serial
    try await send(requesting: pgn, from: target)
    let start = clock.now
    let deadline = start.advanced(by: min(max(timeout, .milliseconds(50)), .seconds(10)))
    // A multi-packet answer that is still arriving may finish after the deadline.
    let limit = deadline.advanced(by: .seconds(5))
    while true {
      try Task.checkCancellation()
      if let acknowledgement = acknowledgements[key], acknowledgement.serial > mark {
        if acknowledgement.control == 0 { return }
        throw J1939Error.refused(acknowledgement.control)
      }
      if let arrival = arrivals[key], arrival > mark { return }
      guard running else { throw J1939Error.notRunning }
      let time = clock.now
      guard time < deadline || (time < limit && transport.isReceiving(from: target)) else { throw J1939Error.noResponse }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  /// Claims the service tool address once, before the first request, and waits for objections.
  private func claimAddress() async throws {
    let waitLimit = clock.now.advanced(by: claimSettle + .seconds(1))
    while state == .claiming {
      guard clock.now < waitLimit else { throw TransportError.timedOut }
      try await Task.sleep(for: .milliseconds(10))
    }
    switch state {
    case .claimed: return
    case .contested, .claiming: throw J1939Error.addressContested
    case .unclaimed: break
    }
    guard !addressInUse else {
      state = .contested
      throw J1939Error.addressContested
    }
    state = .claiming
    do {
      try await sendClaim()
      try await Task.sleep(for: claimSettle)
    } catch {
      if state == .claiming { state = .unclaimed }
      throw error
    }
    guard state == .claiming else { throw J1939Error.addressContested }
    state = .claimed
  }

  private func sendClaim() async throws {
    guard let id = J1939ID(priority: 6, pgn: J1939PGN.addressClaimed, source: address, destination: J1939ID.global) else { return }
    try await bus.send(id.frame(name.bytes))
  }

  /// Every frame after the claim leaves through here, so a lost address silences the tester.
  private func transmit(_ frame: CANFrame) async throws {
    guard state == .claimed else { throw J1939Error.addressContested }
    try await bus.send(frame)
  }

  // MARK: Receiving

  private func run() async {
    while !Task.isCancelled {
      do {
        if let frame = try await bus.receive(timeout: .milliseconds(100)) { try await ingest(frame) }
        for frame in transport.expire(now: clock.now) where state == .claimed { try await bus.send(frame) }
      } catch is CancellationError {
        break
      } catch {
        failure = L10n.error(error)
        break
      }
    }
    if loop != nil {
      // The loop ended on its own; `stop()` did not close the bus.
      loop = nil
      running = false
      await bus.close()
    }
  }

  private func ingest(_ frame: CANFrame) async throws {
    guard let id = J1939ID(frame: frame) else { return }
    frameCount += 1
    if id.source == address {
      if state == .unclaimed {
        addressInUse = true
      } else if id.pgn == J1939PGN.addressClaimed, frame.data != name.bytes {
        // Only a foreign claim contests the address: an interface that echoes what the
        // tester itself sent is not a second node.
        state = .contested
      }
      return
    }
    guard id.source < J1939ID.null else { return }
    sources[id.source, default: Source(lastSeen: now())].lastSeen = now()

    if id.pgn == J1939PGN.transportControl || id.pgn == J1939PGN.transportData {
      let output = transport.handle(id, data: frame.data, answering: state == .claimed, now: clock.now)
      for reply in output.frames where state == .claimed { try await bus.send(reply) }
      if let message = output.message { try await deliver(message) }
    } else {
      try await deliver(J1939Message(pgn: id.pgn, source: id.source, destination: id.destination, data: frame.data))
    }
  }

  private func deliver(_ message: J1939Message) async throws {
    let data = message.data
    let key = Key(source: message.source, pgn: message.pgn)
    switch message.pgn {
    case J1939PGN.request:
      // A node that holds an address answers a request for its claim.
      guard data.count >= 3, state == .claimed, message.destination == address || message.destination == J1939ID.global,
            UInt32(data[0]) | UInt32(data[1]) << 8 | UInt32(data[2]) << 16 == J1939PGN.addressClaimed
      else { return }
      try await sendClaim()
      return
    case J1939PGN.acknowledgement:
      guard data.count == 8, data[4] == address || data[4] == J1939ID.global else { return }
      let pgn = UInt32(data[5]) | UInt32(data[6]) << 8 | UInt32(data[7]) << 16
      guard J1939RequestPolicy.readable.contains(pgn) || J1939RequestPolicy.clearing.contains(pgn) else { return }
      serial += 1
      acknowledgements[Key(source: message.source, pgn: pgn)] = (serial, data[0])
      return
    case J1939PGN.activeFaults:
      guard let parsed = J1939DiagnosticMessage(data: data) else { return }
      sources[message.source]?.active = parsed
    case J1939PGN.previouslyActiveFaults:
      guard let parsed = J1939DiagnosticMessage(data: data) else { return }
      sources[message.source]?.previouslyActive = parsed
    case J1939PGN.vehicleIdentification:
      sources[message.source]?.identification.vin = J1939Identification.vin(data)
    case J1939PGN.componentIdentification:
      sources[message.source]?.identification.component = J1939Identification.component(data)
    case J1939PGN.softwareIdentification:
      sources[message.source]?.identification.software = J1939Identification.software(data)
    default:
      for reading in J1939Catalog.decode(pgn: message.pgn, data: data) {
        sources[message.source]?.values[reading.parameter.spn] = reading.state
      }
    }
    // Only requestable groups are counted, which bounds the table.
    if J1939RequestPolicy.readable.contains(message.pgn) {
      serial += 1
      arrivals[key] = serial
    }
  }
}
