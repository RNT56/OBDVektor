import ApexCore
import Foundation

/// The PID is the stable identity. Legacy raw values remain readable in existing recordings.
struct TelemetryMetric: RawRepresentable, Hashable, Codable, Identifiable, CaseIterable, Sendable {
    let pid: UInt8
    var id: String { rawValue }
    private init(uncheckedPID: UInt8) { pid = uncheckedPID }
    init?(pid: UInt8) {
        guard Self.definitions[pid] != nil else { return nil }
        self.pid = pid
    }
    init?(rawValue: String) {
        if let legacy = Self.legacyIDs[rawValue] { self = Self(uncheckedPID: legacy); return }
        guard rawValue.hasPrefix("pid"), let pid = UInt8(rawValue.dropFirst(3), radix: 16) else { return nil }
        guard Self.definitions[pid] != nil else { return nil }
        self = Self(uncheckedPID: pid)
    }
    var rawValue: String {
        Self.encodedNames[pid] ?? String(format: "pid%02X", pid)
    }
    static let allCases: [TelemetryMetric] = MetricDefinition.catalog.map { .init(uncheckedPID: $0.id) }
    private static let definitions = Dictionary(uniqueKeysWithValues: MetricDefinition.catalog.map { ($0.id, $0) })
    private static let encodedNames = Dictionary(uniqueKeysWithValues: legacyIDs.map { ($0.value, $0.key) })

    // Both initializers above validate membership before a PID can enter the UI.
    var definition: MetricDefinition { Self.definitions[pid]! }
    var name: String { definition.localizedName }
    var shortName: String {
        switch pid {
        case 0x0D: L10n.text("metric.short.speed", table: "Telemetry")
        case 0x05: L10n.text("metric.short.coolant", table: "Telemetry")
        case 0x42: L10n.text("metric.short.voltage", table: "Telemetry")
        default: name
        }
    }
    var unit: String { definition.localizedUnit }
    var decimals: Int { definition.decimals }
    var symbol: String {
        switch definition.category {
        case "Thermal": "thermometer.medium"
        case "Fuel": "fuelpump"
        case "Electrical": "bolt"
        case "Emissions": "leaf"
        case "Diagnostics": "stethoscope"
        default: pid == 0x0C ? "gauge.with.dots.needle.67percent" : pid == 0x0D ? "speedometer" : "waveform.path"
        }
    }
    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        guard let value = Self(rawValue: rawValue) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown standard telemetry PID")
        }
        self = value
    }
    static let rpm = TelemetryMetric(uncheckedPID: 0x0C)
    static let speed = TelemetryMetric(uncheckedPID: 0x0D)
    static let coolant = TelemetryMetric(uncheckedPID: 0x05)
    static let intakeTemp = TelemetryMetric(uncheckedPID: 0x0F)
    static let engineLoad = TelemetryMetric(uncheckedPID: 0x04)
    static let throttle = TelemetryMetric(uncheckedPID: 0x11)
    static let fuelLevel = TelemetryMetric(uncheckedPID: 0x2F)
    static let voltage = TelemetryMetric(uncheckedPID: 0x42)
    static let maf = TelemetryMetric(uncheckedPID: 0x10)
    static let map = TelemetryMetric(uncheckedPID: 0x0B)
    static let timing = TelemetryMetric(uncheckedPID: 0x0E)
    static let shortTrim = TelemetryMetric(uncheckedPID: 0x06)
    static let longTrim = TelemetryMetric(uncheckedPID: 0x07)
    static let fuelRate = TelemetryMetric(uncheckedPID: 0x5E)
    static let oilTemp = TelemetryMetric(uncheckedPID: 0x5C)
    static let barometric = TelemetryMetric(uncheckedPID: 0x33)
    static let runtime = TelemetryMetric(uncheckedPID: 0x1F)
    static let distanceMIL = TelemetryMetric(uncheckedPID: 0x21)
    static let ambient = TelemetryMetric(uncheckedPID: 0x46)
    static let absoluteLoad = TelemetryMetric(uncheckedPID: 0x43)
    static let shortTrimB2 = TelemetryMetric(uncheckedPID: 0x08)
    static let longTrimB2 = TelemetryMetric(uncheckedPID: 0x09)
    static let fuelPressure = TelemetryMetric(uncheckedPID: 0x0A)
    static let railPressure = TelemetryMetric(uncheckedPID: 0x23)
    static let evapPurge = TelemetryMetric(uncheckedPID: 0x2E)
    static let warmups = TelemetryMetric(uncheckedPID: 0x30)
    static let distanceClear = TelemetryMetric(uncheckedPID: 0x31)
    static let equivalenceRatio = TelemetryMetric(uncheckedPID: 0x44)
    static let relativeThrottle = TelemetryMetric(uncheckedPID: 0x45)
    static let torqueDemand = TelemetryMetric(uncheckedPID: 0x61)
    static let actualTorque = TelemetryMetric(uncheckedPID: 0x62)
    static let referenceTorque = TelemetryMetric(uncheckedPID: 0x63)
    private static let legacyIDs: [String: UInt8] = [
        "rpm": 0x0C,
        "speed": 0x0D,
        "coolant": 0x05,
        "intakeTemp": 0x0F,
        "engineLoad": 0x04,
        "throttle": 0x11,
        "fuelLevel": 0x2F,
        "voltage": 0x42,
        "maf": 0x10,
        "map": 0x0B,
        "timing": 0x0E,
        "shortTrim": 0x06,
        "longTrim": 0x07,
        "fuelRate": 0x5E,
        "oilTemp": 0x5C,
        "barometric": 0x33,
        "runtime": 0x1F,
        "distanceMIL": 0x21,
        "ambient": 0x46,
        "absoluteLoad": 0x43,
        "shortTrimB2": 0x08,
        "longTrimB2": 0x09,
        "fuelPressure": 0x0A,
        "railPressure": 0x23,
        "evapPurge": 0x2E,
        "warmups": 0x30,
        "distanceClear": 0x31,
        "equivalenceRatio": 0x44,
        "relativeThrottle": 0x45,
        "torqueDemand": 0x61,
        "actualTorque": 0x62,
        "referenceTorque": 0x63,
    ]
}
