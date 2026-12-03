import ApexCore
import Foundation

func diagnosticText(_ key: String) -> String { L10n.text(key, table: "DiagnosticsDesk") }
func diagnosticFormat(_ key: String, _ arguments: CVarArg...) -> String {
  String(format: diagnosticText(key), locale: L10n.locale, arguments: arguments)
}

enum DiagnosticFindingStatus: String, CaseIterable, Identifiable {
  case stored, pending, permanent, unknown
  var id: String { rawValue }

  init(_ rawStatus: String) {
    switch rawStatus.lowercased() {
    case "stored", "confirmed": self = .stored
    case "pending": self = .pending
    case "permanent": self = .permanent
    default: self = .unknown
    }
  }

  var title: String { diagnosticText("status." + rawValue) }
  var meaning: String { diagnosticText("status." + rawValue + ".meaning") }
  var service: DiagnosticService? {
    switch self {
    case .stored: .stored
    case .pending: .pending
    case .permanent: .permanent
    case .unknown: nil
    }
  }
}

enum DiagnosticEvidenceOrigin {
  case vehicle, simulation, replay
  var title: String {
    switch self {
    case .vehicle: diagnosticText("origin.vehicle")
    case .simulation: diagnosticText("origin.simulation")
    case .replay: diagnosticText("origin.replay")
    }
  }
}

enum DiagnosticSnapshotState: String, CaseIterable {
  case notRead, reading, reported, partial, unavailable, historic
  var title: String { diagnosticText("snapshot." + rawValue) }
  var detail: String { diagnosticText("snapshot." + rawValue + ".detail") }
}

enum DiagnosticFindingEvidence: String, CaseIterable {
  case reported, previous, unverified
  var title: String { diagnosticText("finding." + rawValue) }
}

/// Diagnostic freshness follows service responses and explicit read timestamps.
/// Streaming telemetry timestamps carry no diagnostic-memory freshness claim.
struct DiagnosticDeskSnapshot {
  let faults: [VehicleFault]
  let coverage: [ECUDiagnosticCoverage]
  let readiness: [ECUReadinessStatus]
  let scannedAt: Date?
  let isConnected: Bool
  let isReading: Bool
  let origin: DiagnosticEvidenceOrigin

  static func finding(id: String?, in faults: [VehicleFault]) -> VehicleFault? {
    guard let id else { return faults.first }
    return faults.first { $0.id == id }
  }

  static func reconciledSelection(_ selectedID: String?, availableIDs: [String]) -> String? {
    if let selectedID, availableIDs.contains(selectedID) { return selectedID }
    return availableIDs.first
  }

  var memoryCoverage: [ECUDiagnosticCoverage] {
    coverage.filter { $0.service != .readiness }.sorted {
      $0.ecu == $1.ecu ? $0.service.rawValue < $1.service.rawValue : $0.ecu < $1.ecu
    }
  }
  var respondedCount: Int { memoryCoverage.filter { $0.state == .success }.count }
  var noResponseCount: Int { memoryCoverage.filter { $0.state == .noResponse }.count }
  var unsupportedCount: Int { memoryCoverage.filter { $0.state == .unsupported }.count }
  var controlUnits: [String] {
    Array(Set(coverage.map(\.ecu) + readiness.map(\.ecu) + faults.map(\.ecu))).sorted()
  }
  var unrecordedMemoryCount: Int { max(0, controlUnits.count * 3 - memoryCoverage.count) }
  var reportedFaults: [VehicleFault] { faults.filter { evidence(for: $0) == .reported } }
  var supportedReadiness: [ReadinessMonitor] {
    readiness.filter { $0.state == .success && isConnected && !isReading }.flatMap(\.monitors)
  }
  var completedMonitorCount: Int { supportedReadiness.filter(\.complete).count }
  var state: DiagnosticSnapshotState {
    if isReading { return .reading }
    if !isConnected {
      return faults.isEmpty && scannedAt == nil && coverage.isEmpty && readiness.isEmpty
        ? .notRead : .historic
    }
    if memoryCoverage.isEmpty && scannedAt == nil { return .notRead }
    guard respondedCount > 0 else { return .unavailable }
    return noResponseCount > 0 || unrecordedMemoryCount > 0 ? .partial : .reported
  }

  func evidence(for fault: VehicleFault) -> DiagnosticFindingEvidence {
    let status = DiagnosticFindingStatus(fault.status)
    let response = memoryCoverage.first { $0.ecu == fault.ecu && $0.service == status.service }
    if isConnected && !isReading && response?.state == .success { return .reported }
    return response?.lastSuccessAt != nil || scannedAt != nil ? .previous : .unverified
  }

  func responseDate(for fault: VehicleFault) -> Date? {
    let service = DiagnosticFindingStatus(fault.status).service
    return memoryCoverage.first { $0.ecu == fault.ecu && $0.service == service }?.lastSuccessAt
  }
}

enum DiagnosticFreezeFrameEvidence: Equatable {
  case notRead, reading, empty, unavailable
  case failed(String)
  case matching(FreezeFrameSnapshot, retrievedAt: Date)
  case otherFrames([FreezeFrameSnapshot], retrievedAt: Date)

  static func resolve(
    fault: VehicleFault, result: FreezeFrameResult?, isReading: Bool, error: String?
  ) -> Self {
    if isReading { return .reading }
    if let error { return .failed(error) }
    guard let result else { return .notRead }
    switch result.state {
    case .empty: return .empty
    case .unavailable: return .unavailable
    case .captured:
      if let frame = result.frames.first(where: {
        $0.ecu.uppercased() == fault.ecu.uppercased()
          && $0.triggerCode.uppercased() == fault.code.uppercased()
      }) {
        return .matching(frame, retrievedAt: result.timestamp)
      }
      return result.frames.isEmpty
        ? .unavailable : .otherFrames(result.frames, retrievedAt: result.timestamp)
    }
  }
}

extension DiagnosticService {
  var deskTitle: String {
    switch self {
    case .readiness: diagnosticText("service.readiness")
    case .stored: DiagnosticFindingStatus.stored.title
    case .pending: DiagnosticFindingStatus.pending.title
    case .permanent: DiagnosticFindingStatus.permanent.title
    }
  }
}

extension DiagnosticAvailabilityState {
  var deskTitle: String {
    switch self {
    case .success: diagnosticText("response.success")
    case .noResponse: diagnosticText("response.noResponse")
    case .unsupported: diagnosticText("response.unsupported")
    }
  }
}
