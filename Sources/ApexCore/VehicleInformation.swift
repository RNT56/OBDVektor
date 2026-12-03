import Foundation

public enum VehicleInformationKind: String, Sendable, Codable, CaseIterable {
  case ecuName
  case calibrationID
  case calibrationVerificationNumber

  public var name: String {
    switch self {
    case .ecuName: "ECU name"
    case .calibrationID: "Calibration ID"
    case .calibrationVerificationNumber: "Calibration verification number"
    }
  }
}

public struct VehicleInformationRecord: Identifiable, Sendable, Equatable, Codable {
  public var id: String { "\(ecu):\(kind.rawValue):\(index)" }
  public var name: String { kind.name }
  public let kind: VehicleInformationKind
  public let value: String
  public let ecu: String
  public let index: Int

  public init(kind: VehicleInformationKind, value: String, ecu: String, index: Int = 0) {
    self.kind = kind
    self.value = value
    self.ecu = ecu
    self.index = index
  }
}

extension OBDDecoder {
  /// CAN has a count followed by fixed-size records. Legacy service 09 splits records into numbered replies.
  public static func vehicleInformation(_ messages: [OBDMessage], pid: UInt8)
    -> [VehicleInformationRecord]
  {
    let kind: VehicleInformationKind
    let width: Int
    switch pid {
    case 0x04:
      kind = .calibrationID
      width = 16
    case 0x06:
      kind = .calibrationVerificationNumber
      width = 4
    case 0x0A:
      kind = .ecuName
      width = 20
    default:
      return []
    }
    let matching = messages.filter {
      $0.bytes.count >= 3 && $0.bytes[0] == 0x49 && $0.bytes[1] == pid
    }
    var result: [VehicleInformationRecord] = []
    for ecu in Set(matching.map(\.ecu)).sorted() {
      let records = matching.filter { $0.ecu == ecu }.sorted { $0.bytes[2] < $1.bytes[2] }
      guard let first = records.first else { continue }
      let data = records.flatMap { $0.bytes.dropFirst(3) }
      let legacy = ecu.count <= 2 || records.count > 1
      guard !data.isEmpty, data.count.isMultiple(of: width) else { continue }
      if legacy {
        guard records.count <= 255 else { continue }
        let expectedIndices = Array(1...records.count).map(UInt8.init)
        guard records.map({ $0.bytes[2] }) == expectedIndices else { continue }
      }
      let count = data.count / width
      if !legacy, Int(first.bytes[2]) != count { continue }
      for index in 0..<count {
        let bytes = Array(data[(index * width)..<((index + 1) * width)])
        let value: String
        if kind == .calibrationVerificationNumber {
          value = bytes.map { String(format: "%02X", $0) }.joined()
        } else {
          guard bytes.allSatisfy({ $0 == 0 || (0x20...0x7E).contains($0) }),
            let decoded = String(bytes: bytes.filter { $0 != 0 }, encoding: .ascii)
          else { continue }
          value = decoded.trimmingCharacters(in: .whitespaces)
          guard !value.isEmpty else { continue }
        }
        result.append(.init(kind: kind, value: value, ecu: ecu, index: index))
      }
    }
    return result
  }
}
