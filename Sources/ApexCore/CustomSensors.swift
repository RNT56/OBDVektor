import Foundation

public enum SensorByteOrder: String, CaseIterable, Codable, Sendable {
    case bigEndian, littleEndian
}

public enum CustomSensorError: LocalizedError, Sendable {
    case invalidName, invalidUnit, invalidPID, invalidExtraction, invalidScale, unadvertisedPID, expression
    public var errorDescription: String? {
        switch self {
        case .expression: L10n.text("sensor.error.expression", table: "Telemetry")
        case .invalidName: L10n.text("sensor.error.name", table: "Telemetry")
        case .invalidUnit: L10n.text("sensor.error.unit", table: "Telemetry")
        case .invalidPID: L10n.text("sensor.error.pid", table: "Telemetry")
        case .invalidExtraction: L10n.text("sensor.error.extraction", table: "Telemetry")
        case .invalidScale: L10n.text("sensor.error.scale", table: "Telemetry")
        case .unadvertisedPID: L10n.text("sensor.error.unsupported", table: "Telemetry")
        }
    }
}

/// Decodes the data following a diagnostic response header with an equation or a bounded byte field.
public struct CustomSensorDefinition: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let pid: UInt8
    public let byteOffset: Int
    public let byteWidth: Int
    public let byteOrder: SensorByteOrder
    public let signed: Bool
    public let scale: Double
    public let offset: Double
    public let unit: String
    public let equation: String?
    public let extendedRequest: String?
    private let expression: SensorExpression?
    public var request: String { extendedRequest ?? String(format: "01%02X", pid) }
    public func available(on supported: Set<UInt8>) -> Bool { extendedRequest != nil || supported.contains(pid) }

    public init(id: UUID = UUID(), name: String, pid: UInt8, byteOffset: Int = 0,
                byteWidth: Int = 1, byteOrder: SensorByteOrder = .bigEndian, signed: Bool = false,
                scale: Double = 1, offset: Double = 0, unit: String = "", equation: String? = nil, extendedRequest: String? = nil) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 64, !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw CustomSensorError.invalidName }
        guard unit.count <= 16, !unit.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw CustomSensorError.invalidUnit }
        let command = extendedRequest?.uppercased().replacingOccurrences(of: " ", with: "")
        if let command {
            guard ["02", "05", "06", "09", "1A", "21", "22"].contains(String(command.prefix(2))),
                  AdapterCommandPolicy.allows(command),
                  UInt8(command.suffix(2), radix: 16) == pid else { throw CustomSensorError.invalidPID }
        }
        self.extendedRequest = command
        self.equation = equation
        self.expression = try equation.map(SensorExpression.parse)
        guard pid > 0 || command != nil else { throw CustomSensorError.invalidPID }
        guard (0...31).contains(byteOffset), (1...4).contains(byteWidth), byteOffset + byteWidth <= 32 else { throw CustomSensorError.invalidExtraction }
        guard scale.isFinite, offset.isFinite, abs(scale) <= 1_000_000_000,
              scale != 0, abs(offset) <= 1_000_000_000_000 else { throw CustomSensorError.invalidScale }
        self.id = id
        self.name = title
        self.pid = pid
        self.byteOffset = byteOffset
        self.byteWidth = byteWidth
        self.byteOrder = byteOrder
        self.signed = signed
        self.scale = scale
        self.offset = offset
        self.unit = unit
    }

    public func validate(supportedPIDs: Set<UInt8>) throws {
        guard available(on: supportedPIDs) else { throw CustomSensorError.unadvertisedPID }
    }

    public func decode(_ data: [UInt8]) -> Double? {
        guard CompanionSignals.available(self, data: data) else { return nil }
        if let expression { return expression.value(data) }
        guard data.count >= byteOffset + byteWidth else { return nil }
        let payload = Array(data[byteOffset..<(byteOffset + byteWidth)])
        let ordered = byteOrder == .bigEndian ? payload : Array(payload.reversed())
        let raw = ordered.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let bits = byteWidth * 8
        let integral: Int64
        if signed, raw & (UInt64(1) << (bits - 1)) != 0 {
            integral = Int64(raw) - (Int64(1) << bits)
        } else {
            integral = Int64(raw)
        }
        let value = Double(integral) * scale + offset
        return value.isFinite ? value : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pid, byteOffset, byteWidth, byteOrder, signed, scale, offset, unit, equation, extendedRequest
    }
    public init(from decoder: any Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: data.decode(UUID.self, forKey: .id), name: data.decode(String.self, forKey: .name),
            pid: data.decode(UInt8.self, forKey: .pid), byteOffset: data.decode(Int.self, forKey: .byteOffset),
            byteWidth: data.decode(Int.self, forKey: .byteWidth), byteOrder: data.decode(SensorByteOrder.self, forKey: .byteOrder),
            signed: data.decode(Bool.self, forKey: .signed), scale: data.decode(Double.self, forKey: .scale),
            offset: data.decode(Double.self, forKey: .offset), unit: data.decode(String.self, forKey: .unit),
            equation: data.decodeIfPresent(String.self, forKey: .equation), extendedRequest: data.decodeIfPresent(String.self, forKey: .extendedRequest))
    }
}

public struct CustomSensorReading: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(definition.id.uuidString):\(ecu)" }
    public let definition: CustomSensorDefinition
    public let value: Double
    public let ecu: String
    public let timestamp: Date
    public init(definition: CustomSensorDefinition, value: Double, ecu: String, timestamp: Date) {
        self.definition = definition
        self.value = value
        self.ecu = ecu
        self.timestamp = timestamp
    }
}

/// Vehicle-specific Mode 22 definitions. Operators select a preset for a known matching ECU.
public enum ManufacturerOilPreset: String, CaseIterable, Sendable {
    case temperature, pressure, life
    public var title: String { L10n.text("sensor.oil." + rawValue, table: "Telemetry") }
    public var command: String {
        switch self { case .temperature: "221154"; case .pressure: "221470"; case .life: "221940" }
    }
    public var equation: String {
        switch self { case .temperature: "A - 40"; case .pressure: "A * 3.985"; case .life: "A" }
    }
    public var unit: String {
        switch self { case .temperature: "°C"; case .pressure: "kPa"; case .life: "%" }
    }
}

public enum DiagnosticProtocol: String, CaseIterable, Codable, Identifiable, Sendable {
    case automatic = "0", j1850PWM = "1", j1850VPW = "2", iso9141 = "3"
    case kwpSlow = "4", kwpFast = "5", can11_500 = "6", can29_500 = "7"
    case can11_250 = "8", can29_250 = "9"
    public var id: String { rawValue }
    public var command: String { "ATSP\(rawValue)" }
    public var name: String { L10n.text("protocol.\(rawValue)", table: "Telemetry") }
}
