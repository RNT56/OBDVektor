import Foundation

/// One fault record from UDS ReadDTCInformation (ISO 14229 service 0x19, sub-function 0x02).
public struct ModuleDiagnosticCode: Identifiable, Sendable, Equatable, Codable {
  public var id: String { String(format: "%06X", raw) }
  /// The three DTC bytes exactly as the module reported them.
  public let raw: UInt32
  public let status: UInt8

  public init(raw: UInt32, status: UInt8) {
    self.raw = raw & 0xFF_FFFF
    self.status = status
  }

  /// SAE J2012 rendering of the first two bytes. Manufacturers may number these differently.
  public var code: String {
    let high = UInt8(raw >> 16)
    let low = UInt8((raw >> 8) & 0xFF)
    let family = ["P", "C", "B", "U"][Int(high >> 6)]
    return family + String(format: "%01X%01X%02X", (high >> 4) & 3, high & 0x0F, low)
  }
  public var failureType: UInt8 { UInt8(raw & 0xFF) }
  public var display: String { code + String(format: "-%02X", failureType) }
  public var testFailed: Bool { status & 0x01 != 0 }
  public var isPending: Bool { status & 0x04 != 0 }
  public var isConfirmed: Bool { status & 0x08 != 0 }
  public var warningIndicatorRequested: Bool { status & 0x80 != 0 }
}

public struct ModuleIdentificationRecord: Identifiable, Sendable, Equatable, Codable {
  public var id: UInt16 { did }
  public let did: UInt16
  public let bytes: [UInt8]

  public init(did: UInt16, bytes: [UInt8]) {
    self.did = did
    self.bytes = bytes
  }

  /// Printable ASCII after removing padding, otherwise nil.
  public var text: String? {
    var trimmed = bytes[...]
    while let last = trimmed.last, last == 0x00 || last == 0xFF || last == 0x20 { trimmed.removeLast() }
    while let first = trimmed.first, first == 0x00 || first == 0x20 { trimmed.removeFirst() }
    guard !trimmed.isEmpty, trimmed.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
    return String(decoding: trimmed, as: UTF8.self)
  }
  public var hex: String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
}

public enum ModuleFaultMemoryState: String, Sendable, Codable {
  /// A positive response arrived. An empty list is a reported empty memory.
  case read
  /// The module rejected the service or sub-function.
  case unsupported
  /// The module answered with another negative response, such as a security or condition code.
  case refused
  case noResponse
}

public struct ScannedModule: Identifiable, Sendable, Equatable, Codable {
  public var id: UInt16 { requestID }
  public let requestID: UInt16
  /// CAN identifier the module answered from, as printed by the adapter.
  public let responseID: String
  public var identification: [ModuleIdentificationRecord]
  public var faultMemory: ModuleFaultMemoryState
  public var negativeResponseCode: UInt8?
  public var codes: [ModuleDiagnosticCode]
  /// How the module was reached. Nil is 11-bit CAN, or DoIP on an Ethernet link.
  public var transport: ModuleTransport?

  public init(
    requestID: UInt16, responseID: String, identification: [ModuleIdentificationRecord] = [],
    faultMemory: ModuleFaultMemoryState = .noResponse, negativeResponseCode: UInt8? = nil,
    codes: [ModuleDiagnosticCode] = [], transport: ModuleTransport? = nil
  ) {
    self.requestID = requestID
    self.responseID = responseID
    self.identification = identification
    self.faultMemory = faultMemory
    self.negativeResponseCode = negativeResponseCode
    self.codes = codes
    self.transport = transport
  }

  public var requestAddress: String {
    switch transport ?? .can11 {
    case .can11, .extendedAddress: String(format: "%03X", requestID)
    case .can29, .bmwExtended, .tp20, .kline: String(format: "%02X", requestID)
    }
  }
  public func record(_ did: UInt16) -> ModuleIdentificationRecord? {
    identification.first { $0.did == did }
  }
}

public struct ModuleScanResult: Sendable, Equatable, Codable {
  public let modules: [ScannedModule]
  public let startedAt: Date
  public let completedAt: Date
  public let probedAddresses: Int
  public let totalAddresses: Int
  /// False when the user stopped the sweep before every address was probed.
  public let isComplete: Bool
  /// False when the adapter rejected the flow-control setup, so long replies may be missing.
  public let flowControlConfigured: Bool

  public init(
    modules: [ScannedModule], startedAt: Date, completedAt: Date, probedAddresses: Int,
    totalAddresses: Int, isComplete: Bool, flowControlConfigured: Bool
  ) {
    self.modules = modules
    self.startedAt = startedAt
    self.completedAt = completedAt
    self.probedAddresses = probedAddresses
    self.totalAddresses = totalAddresses
    self.isComplete = isComplete
    self.flowControlConfigured = flowControlConfigured
  }

  public var codeCount: Int { modules.reduce(0) { $0 + $1.codes.count } }
}

public struct ModuleScanProgress: Sendable, Equatable {
  public enum Phase: String, Sendable { case discovering, reading }
  public let phase: Phase
  public let completed: Int
  public let total: Int
  public let found: Int
  public init(phase: Phase, completed: Int, total: Int, found: Int) {
    self.phase = phase
    self.completed = completed
    self.total = total
    self.found = found
  }
}

public enum ModuleScanError: LocalizedError, Sendable {
  case unsupportedBus, unavailableProtocol
  /// The module is reached over a transport this connection does not carry.
  case unsupportedTransport(ModuleTransport)
  public var errorDescription: String? {
    switch self {
    case .unsupportedBus:
      L10n.text("The module scan requires an ISO 15765 CAN connection.", table: "Protocols")
    case .unsupportedTransport:
      L10n.text("This connection cannot reach the module. Its transport needs a CAN or K-line interface.", table: "Protocols")
    case .unavailableProtocol: L10n.text("The adapter did not confirm the vehicle protocol.")
    }
  }
}

public enum ModuleScanPlan {
  /// Every 11-bit diagnostic request identifier except the functional broadcast address
  /// and the legislated OBD response range, where no module listens.
  public static let requestIDs: [UInt16] = AdapterCommandPolicy.diagnosticRequestIDs.filter {
    $0 != 0x7DF && !(0x7E8...0x7EF).contains($0)
  }
  /// activeDiagnosticSession: a one-byte record, so any answer fits a single frame.
  static let probeDID: UInt16 = 0xF186
  /// VIN, part number, hardware number, software version, system name, serial number.
  public static let identificationDIDs: [UInt16] = [0xF190, 0xF187, 0xF191, 0xF189, 0xF197, 0xF18C]
  /// testFailed, pending and confirmed.
  static let statusMask: UInt8 = 0x0D
}

public enum ModuleScanDecoder {
  public enum Reply: Equatable, Sendable {
    case positive(ecu: String, payload: [UInt8])
    case negative(ecu: String, code: UInt8)
    public var ecu: String {
      switch self {
      case .positive(let ecu, _), .negative(let ecu, _): ecu
      }
    }
  }

  /// The final answer to a physically addressed request. `prefix` is the service and its echoed
  /// parameters. Response-pending frames and the tester's own identifier are ignored.
  public static func reply(
    _ messages: [OBDMessage], requestID: UInt16, prefix: [UInt8], from expected: String? = nil
  ) -> Reply? {
    guard let service = prefix.first else { return nil }
    let own = String(format: "%03X", requestID)
    var negative: Reply?
    for message in messages where message.ecu != own && message.ecu.count == 3 {
      if let expected, message.ecu != expected { continue }
      let bytes = message.bytes
      if bytes.count >= prefix.count, bytes[0] == service &+ 0x40,
        Array(bytes[1..<prefix.count]) == Array(prefix.dropFirst())
      {
        return .positive(ecu: message.ecu, payload: Array(bytes.dropFirst(prefix.count)))
      }
      if bytes.count >= 3, bytes[0] == 0x7F, bytes[1] == service, bytes[2] != 0x78 {
        negative = negative ?? .negative(ecu: message.ecu, code: bytes[2])
      }
    }
    return negative
  }

  /// Payload after `59 02`: an availability mask followed by four-byte records.
  public static func codes(_ payload: [UInt8]) -> [ModuleDiagnosticCode] {
    guard payload.count >= 1 else { return [] }
    let records = Array(payload.dropFirst())
    var result: [ModuleDiagnosticCode] = []
    var seen = Set<UInt32>()
    for index in stride(from: 0, to: records.count - records.count % 4, by: 4) {
      let raw =
        UInt32(records[index]) << 16 | UInt32(records[index + 1]) << 8 | UInt32(records[index + 2])
      guard raw != 0, seen.insert(raw).inserted else { continue }
      result.append(.init(raw: raw, status: records[index + 3]))
    }
    return result
  }

  static func protocolNumber(_ response: String) -> UInt8? {
    let values = response.uppercased().components(separatedBy: .newlines)
      .map { $0.replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && $0 != "ATDPN" }
    guard values.count == 1 else { return nil }
    let value = values[0]
    let number = value.count == 2 && value.hasPrefix("A") ? String(value.dropFirst()) : value
    guard number.count == 1, let protocolID = UInt8(number, radix: 16), protocolID != 0 else {
      return nil
    }
    return protocolID
  }

  static func reportsBusFailure(_ response: String) -> Bool {
    let text = response.uppercased()
    return ["UNABLE TO CONNECT", "CAN ERROR", "BUS ERROR", "BUS BUSY"].contains { text.contains($0) }
  }
}

extension ELM327Session {
  /// Sweeps the 11-bit diagnostic address range with read requests, then reads identification
  /// and fault memory from each module that answered. Adapter addressing is restored before
  /// returning. If it cannot be restored the connection is closed, so no later request can
  /// reach the wrong module.
  ///
  /// `onProgress` returns false to stop. Stopping the sweep still reads the modules found so far;
  /// stopping during the reads keeps the modules already read.
  public func scanModules(
    onProgress: (@Sendable (ModuleScanProgress) async -> Bool)? = nil
  ) async throws -> ModuleScanResult {
    guard !busy else { throw DiagnosticError.sessionBusy }
    busy = true
    defer { busy = false }
    return try await withModuleAddressing {
      guard self.moduleBusExtended else { return try await self.performModuleScan(onProgress: onProgress) }
      // A 29-bit bus has no shared reply range to listen on, so each module address is asked in turn.
      return try await self.withOpenModuleLink { link in
        try await LinkModuleScan.scan(link: link, candidates: LinkModuleScan.candidates(.can29), onProgress: onProgress)
      }
    }
  }

  /// Runs physically addressed requests on an 11-bit CAN bus, then returns the adapter to
  /// functional OBD addressing. If that fails the connection is closed, so no later request
  /// can reach the wrong module. The caller holds `busy`.
  func withModuleAddressing<T: Sendable>(_ body: () async throws -> T) async throws -> T {
    guard
      let protocolID = ModuleScanDecoder.protocolNumber(
        try await request("ATDPN", timeout: .seconds(3)))
    else { throw ModuleScanError.unavailableProtocol }
    guard [6, 7, 8, 9].contains(protocolID) else { throw ModuleScanError.unsupportedBus }
    moduleBusExtended = protocolID == 7 || protocolID == 9
    do {
      let result = try await body()
      try await restoreModuleAddressing()
      return result
    } catch {
      // A cancelled task cannot issue requests, so the restore runs in one that is not cancelled.
      let restored = await Task { () -> Bool in
        do {
          try await self.restoreModuleAddressing()
          return true
        } catch { return false }
      }.value
      if !restored { await close() }
      throw error
    }
  }

  private func performModuleScan(
    onProgress: (@Sendable (ModuleScanProgress) async -> Bool)?
  ) async throws -> ModuleScanResult {
    let startedAt = Date()
    let requestIDs = ModuleScanPlan.requestIDs
    // 0x19 × 4 ms: long enough for a module's 50 ms answer window, short enough for a full sweep.
    for command in ["ATCF700", "ATCM700", "ATST19"] { try await moduleSetup(command) }
    var modules: [ScannedModule] = []
    var probed = 0
    var stopped = false
    let probe: [UInt8] = [
      0x22, UInt8(ModuleScanPlan.probeDID >> 8), UInt8(ModuleScanPlan.probeDID & 0xFF),
    ]
    for requestID in requestIDs {
      try Task.checkCancellation()
      try await moduleSetup(String(format: "ATSH%03X", requestID))
      let response = try await request(
        String(format: "22%04X", ModuleScanPlan.probeDID), timeout: .seconds(3))
      if ModuleScanDecoder.reportsBusFailure(response) { throw DiagnosticError.vehicleUnavailable }
      if let reply = ModuleScanDecoder.reply(
        OBDDecoder.messages(response), requestID: requestID, prefix: probe)
      {
        modules.append(.init(requestID: requestID, responseID: reply.ecu))
      }
      probed += 1
      if let onProgress,
        await onProgress(
          .init(
            phase: .discovering, completed: probed, total: requestIDs.count, found: modules.count))
          == false
      {
        stopped = true
        break
      }
    }
    try await moduleSetup("ATST32")
    let sweepStopped = stopped
    var flowControl: Bool?
    for index in modules.indices {
      try Task.checkCancellation()
      let address = modules[index].requestAddress
      try await moduleSetup("ATSH" + address)
      // Long replies need the tester's flow-control frame to carry this module's request ID.
      if flowControl != false {
        var accepted = try await moduleAccepts("ATFCSH" + address)
        if accepted, flowControl == nil {
          accepted = try await moduleAccepts("ATFCSD300000")
          if accepted { accepted = try await moduleAccepts("ATFCSM1") }
        }
        flowControl = accepted
      }
      for did in ModuleScanPlan.identificationDIDs {
        let prefix: [UInt8] = [0x22, UInt8(did >> 8), UInt8(did & 0xFF)]
        let messages = OBDDecoder.messages(
          try await request(String(format: "22%04X", did), timeout: .seconds(4)))
        if case .positive(_, let payload)? = ModuleScanDecoder.reply(
          messages, requestID: modules[index].requestID, prefix: prefix,
          from: modules[index].responseID), !payload.isEmpty
        {
          modules[index].identification.append(.init(did: did, bytes: payload))
        }
      }
      let messages = OBDDecoder.messages(
        try await request(
          String(format: "1902%02X", ModuleScanPlan.statusMask), timeout: .seconds(6)))
      switch ModuleScanDecoder.reply(
        messages, requestID: modules[index].requestID, prefix: [0x19, 0x02],
        from: modules[index].responseID)
      {
      case .positive(_, let payload)?:
        modules[index].faultMemory = .read
        modules[index].codes = ModuleScanDecoder.codes(payload)
      case .negative(_, let code)?:
        // serviceNotSupported, subFunctionNotSupported, and their active-session variants.
        modules[index].faultMemory = [0x11, 0x12, 0x7E, 0x7F].contains(code) ? .unsupported : .refused
        modules[index].negativeResponseCode = code
      case nil:
        modules[index].faultMemory = .noResponse
      }
      if let onProgress,
        await onProgress(
          .init(
            phase: .reading, completed: index + 1, total: modules.count, found: modules.count))
          == false, !sweepStopped
      {
        stopped = true
        modules.removeSubrange((index + 1)...)
        break
      }
    }
    return .init(
      modules: modules, startedAt: startedAt, completedAt: Date(), probedAddresses: probed,
      totalAddresses: requestIDs.count, isComplete: !stopped && probed == requestIDs.count,
      flowControlConfigured: flowControl ?? true)
  }

  func moduleAccepts(_ command: String) async throws -> Bool {
    try await request(command).uppercased().contains("OK")
  }

  func moduleSetup(_ command: String) async throws {
    guard try await moduleAccepts(command) else { throw DiagnosticError.adapterRejected(command) }
  }

  /// Returns the adapter to functional OBD addressing with automatic filters and flow control.
  private func restoreModuleAddressing() async throws {
    // An adapter without user flow control never left automatic mode, so its rejection is harmless.
    _ = try await request("ATFCSM0")
    for command in ["ATAR", moduleBusExtended ? "ATSHDB33F1" : "ATSH7DF", "ATST32"] { try await moduleSetup(command) }
  }
}
