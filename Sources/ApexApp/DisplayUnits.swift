import Foundation

enum DisplayQuantity: String, CaseIterable {
    case speed, distance, temperature, pressure, torque, flow

    var options: [String] {
        switch self {
        case .speed: ["km/h", "mph"]
        case .distance: ["km", "m", "mi", "ft"]
        case .temperature: ["°C", "°F"]
        case .pressure: ["Pa", "kPa", "bar", "psi"]
        case .torque: ["Nm", "ft·lb"]
        case .flow: ["L/h", "gal/h"]
        }
    }

    static func forUnit(_ unit: String) -> Self? { allCases.first { $0.options.contains(unit) } }

    static func convert(_ value: Double, from source: String, to target: String) -> Double {
        guard source != target else { return value }
        if source == "°C", target == "°F" { return value * 1.8 + 32 }
        if source == "°F", target == "°C" { return (value - 32) / 1.8 }
        let base: [String: Double] = ["km/h": 1, "mph": 1.609344, "km": 1000, "m": 1, "mi": 1609.344, "ft": 0.3048,
            "Pa": 1, "kPa": 1000, "bar": 100000, "psi": 6894.757293168, "Nm": 1, "ft·lb": 1.3558179483314, "L/h": 1, "gal/h": 3.785411784]
        guard let a = base[source], let b = base[target] else { return value }
        return value * a / b
    }
}
