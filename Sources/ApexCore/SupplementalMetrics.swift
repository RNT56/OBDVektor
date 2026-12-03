import Foundation

/// Primary-signal definitions from SAE J1979 data layouts documented by the interface manufacturer.
/// https://www.csselectronics.com/pages/obd2-pid-table-on-board-diagnostics-j1979
/// Multi-value oxygen PIDs expose their named primary signal. Other channels remain available
/// through the validated byte decoder, with their own explicit units and byte offsets.
enum SupplementalMetrics {
    struct Layout: Sendable {
        let definition: MetricDefinition
        let minimumBytes: Int
        let start: Int
        let mask: UInt8
        let width: Int
        let signed: Bool
        let scale: Double
        let offset: Double
    }

    static let layouts: [Layout] = {
        var values: [Layout] = []
        func add(_ pid: UInt8, _ name: String, _ unit: String, _ category: String,
                 bytes: Int = 1, width: Int = 1, start: Int = 0, mask: UInt8 = 0, signed: Bool = false,
                 scale: Double = 1, offset: Double = 0, range: ClosedRange<Double>, decimals: Int = 1) {
            values.append(Layout(definition: .init(id: pid, name: name, unit: unit, category: category,
                range: range, decimals: decimals), minimumBytes: bytes, start: start, mask: mask, width: width,
                signed: signed, scale: scale, offset: offset))
        }
        for pid: UInt8 in 0x14...0x1B {
            add(pid, "Oxygen sensor \(pid - 0x13) voltage", "V", "Emissions", bytes: 2,
                scale: 0.005, range: 0...1.275, decimals: 3)
        }
        add(0x22, "Fuel rail pressure relative to manifold", "kPa", "Fuel", bytes: 2, width: 2,
            scale: 0.079, range: 0...5177.265)
        for pid: UInt8 in 0x24...0x2B {
            add(pid, "Wideband oxygen sensor \(pid - 0x23) equivalence ratio", "λ", "Emissions",
                bytes: 4, width: 2, scale: 1 / 32768, range: 0...2, decimals: 4)
        }
        add(0x2C, "Commanded EGR", "%", "Emissions", scale: 100 / 255, range: 0...100)
        add(0x2D, "EGR error", "%", "Emissions", scale: 100 / 128, offset: -100, range: -100...100)
        add(0x32, "Evaporative system vapor pressure", "Pa", "Emissions", bytes: 2, width: 2,
            signed: true, scale: 0.25, range: -8192...8191.75, decimals: 2)
        for pid: UInt8 in 0x34...0x3B {
            add(pid, "Wideband current sensor \(pid - 0x33) equivalence ratio", "λ", "Emissions",
                bytes: 4, width: 2, scale: 1 / 32768, range: 0...2, decimals: 4)
        }
        for (index, label) in ["B1 S1", "B2 S1", "B1 S2", "B2 S2"].enumerated() {
            add(0x3C + UInt8(index), "Catalyst temperature · \(label)", "°C", "Thermal", bytes: 2,
                width: 2, scale: 0.1, offset: -40, range: -40...6513.5)
        }
        for (index, label) in ["Throttle position B", "Throttle position C", "Accelerator pedal D",
                               "Accelerator pedal E", "Accelerator pedal F", "Commanded throttle actuator"].enumerated() {
            add(0x47 + UInt8(index), label, "%", "Powertrain", scale: 100 / 255, range: 0...100)
        }
        add(0x4D, "Time run with MIL on", "min", "Diagnostics", bytes: 2, width: 2, range: 0...65535, decimals: 0)
        add(0x4E, "Time since codes cleared", "min", "Diagnostics", bytes: 2, width: 2, range: 0...65535, decimals: 0)
        add(0x52, "Ethanol fuel percentage", "%", "Fuel", scale: 100 / 255, range: 0...100)
        add(0x53, "Absolute evaporative vapor pressure", "kPa", "Emissions", bytes: 2, width: 2,
            scale: 0.005, range: 0...327.675, decimals: 3)
        add(0x54, "Evaporative vapor pressure", "Pa", "Emissions", bytes: 2, width: 2,
            offset: -32767, range: -32767...32768, decimals: 0)
        for (index, label) in ["Secondary oxygen trim · short B1", "Secondary oxygen trim · long B1",
                               "Secondary oxygen trim · short B2", "Secondary oxygen trim · long B2"].enumerated() {
            add(0x55 + UInt8(index), label, "%", "Fuel", bytes: 2,
                scale: 100 / 128, offset: -100, range: -100...100)
        }
        add(0x59, "Fuel rail absolute pressure", "kPa", "Fuel", bytes: 2, width: 2,
            scale: 10, range: 0...655350, decimals: 0)
        add(0x5A, "Relative accelerator pedal", "%", "Powertrain", scale: 100 / 255, range: 0...100)
        add(0x5B, "Hybrid battery remaining life", "%", "Electrical", scale: 100 / 255, range: 0...100)
        add(0x5D, "Fuel injection timing", "°", "Fuel", bytes: 2, width: 2,
            scale: 1 / 128, offset: -210, range: -210...301.9921875, decimals: 3)
        add(0x4F, "Maximum equivalence ratio", "λ", "Emissions", range: 0...255)
        add(0x50, "Maximum mass air flow", "g/s", "Air", scale: 10, range: 0...2550)
        add(0x64, "Engine torque at idle", "%", "Powertrain", offset: -125, range: -125...130)
        add(0x67, "Coolant temperature sensor A", "°C", "Thermal", bytes: 2, start: 1, mask: 1, offset: -40, range: -40...215)
        add(0x74, "Turbocharger A speed", "rpm", "Powertrain", bytes: 3, width: 2, start: 1, mask: 1, range: 0...65535, decimals: 0)
        add(0x7F, "Total engine runtime", "s", "Powertrain", bytes: 5, width: 4, start: 1, mask: 1, range: 0...4294967295, decimals: 0)
        add(0x9D, "Engine fuel mass flow", "g/s", "Fuel", bytes: 2, width: 2, scale: 0.02, range: 0...1310.7, decimals: 2)
        add(0xA2, "Cylinder fuel rate", "mg/stroke", "Fuel", bytes: 2, width: 2, scale: 1/32, range: 0...2047.96875, decimals: 2)
        add(0xA6, "Odometer", "km", "Motion", bytes: 4, width: 4, scale: 0.1, range: 0...429496729.5)
        return values
    }()

    static var definitions: [MetricDefinition] { layouts.map(\.definition) }

    static func value(pid: UInt8, data: [UInt8]) -> Double? {
        guard let layout = layouts.first(where: { $0.definition.id == pid }), data.count >= layout.minimumBytes else { return nil }
        guard layout.mask == 0 || data[0] & layout.mask != 0 else { return nil }
        let raw = data.dropFirst(layout.start).prefix(layout.width).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let number = layout.signed ? Double(Int16(bitPattern: UInt16(raw))) : Double(raw)
        return number * layout.scale + layout.offset
    }
}

extension MetricDefinition {
    public var localizedName: String { name(in: L10n.language) }

    public func name(in language: AppLanguage) -> String {
        let key = String(format: "metric.%02X", id)
        let translated = L10n.text(key, table: "Telemetry", language: language)
        return translated == key ? name : translated
    }

    public var localizedUnit: String { unit(in: L10n.language) }

    public func unit(in language: AppLanguage) -> String {
        unit == "rpm" ? L10n.text("unit.rpm", table: "Telemetry", language: language) : unit
    }
}

public struct StandardPIDReference: Decodable, Sendable {
    public let pid: UInt8
    public let name: String
    public let unit: String
    public let formula: String

    public static let byPID: [UInt8: [Self]] = {
        guard let url = Bundle.module.url(forResource: "PIDReference", withExtension: "json"),
              let data = try? Data(contentsOf: url), let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [:] }
        return Dictionary(grouping: rows, by: \.pid)
    }()
}
