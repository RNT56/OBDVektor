import ApexCore
import Foundation

enum VehicleProfileOrigin: String {
    case manual, vin, demo
}

/// These parameters shape an explicitly simulated drive. They carry no live measurement claims.
#if DEBUG
struct DemoVehicleDynamics {
    static let defaultProfile: CatalogVehicle? = {
        let catalog = VehicleCatalog.shared
        return catalog.vehicles.first { $0.make == "Volkswagen" && $0.model == "Phaeton" && $0.year == 2014 && $0.engine.contains("3.0") && $0.fuel.localizedCaseInsensitiveContains("diesel") }
            ?? catalog.vehicles.first { $0.make == "Volkswagen" && $0.model == "Phaeton" }
    }()

    let diesel: Bool
    let electric: Bool
    let heavy: Bool
    private let evaporativeFuel: Bool
    init(profile: CatalogVehicle?) {
        let fuel = profile?.fuel.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let engine = profile?.engine.lowercased() ?? ""
        let liquidFuelLabels = ["gasoline", "petrol", "regular", "premium", "midgrade", "ethanol", "methanol", "e85", "essence"]
        evaporativeFuel = profile == nil || liquidFuelLabels.contains { fuel.contains($0) }
        diesel = fuel.contains("diesel") || fuel.contains("gazole") || fuel == "go"
        electric = fuel == "electricity" || fuel == "electric" || engine.hasPrefix("ev ") || engine.hasPrefix("electric motor")
        heavy = profile?.model.localizedCaseInsensitiveContains("phaeton") == true || ["SUV", "Truck", "Minivan"].contains(profile?.bodyStyle ?? "")
    }

    var readinessNames: [String] {
        if electric { return [] }
        if diesel {
            return ["Misfire", "Fuel system", "Comprehensive components", "NMHC catalyst", "NOx / SCR",
                    "Boost pressure", "Exhaust gas sensor", "Particulate filter", "EGR / VVT"]
        }
        let common = ["Misfire", "Fuel system", "Comprehensive components", "Catalyst"]
        let evaporative = evaporativeFuel ? ["Evaporative system"] : []
        return common + evaporative + ["Oxygen sensor", "Oxygen sensor heater"]
    }

    func values(at time: Double) -> [TelemetryMetric: Double] {
        let wave = sin(time / 11)
        var values: [TelemetryMetric: Double] = [
            .speed: 83 + sin(time / 19) * 14 + sin(time / 5) * 2,
            .voltage: 14.28 + sin(time / 8) * 0.07,
            .ambient: 18
        ]
        if !electric {
            let rpm = (diesel ? 1850.0 : 2450.0) + wave * (diesel ? 330 : 650)
                + sin(time * 0.71) * 90 + sin(time * 2.2) * 25
            values.merge([
                .rpm: rpm, .coolant: (diesel ? 89 : 91) + sin(time / 37) * 1.5,
                .intakeTemp: 27 + sin(time / 27) * 2,
                .engineLoad: (heavy ? 42 : 32) + wave * 12 + sin(time * 0.3) * 3,
                .fuelLevel: max(0, 68 - max(time, 0) / 720),
                .maf: rpm / (diesel ? 45 : 92) + sin(time / 8) * 2,
                .map: (diesel ? 132 : 55) + wave * (diesel ? 22 : 12),
                .fuelRate: (diesel ? 6.8 : 7.8) + wave * 2.2,
                .oilTemp: (diesel ? 98 : 103) + sin(time / 44) * 2,
                .barometric: 100, .distanceMIL: 0, .absoluteLoad: 41 + wave * 15,
                .runtime: max(0, 924 + time)
            ]) { _, new in new }
            if diesel {
                let combustionSignals: [(UInt8, Double)] = [
                    (0x2C, 32 + wave * 8), (0x2D, sin(time / 9) * 2),
                    (0x3C, 290 + sin(time / 23) * 32), (0x5D, 5 + sin(time / 7) * 2)
                ]
                for (pid, value) in combustionSignals {
                    if let metric = TelemetryMetric(pid: pid) { values[metric] = value }
                }
            } else {
                values[.throttle] = 23 + wave * 9
                values[.timing] = 25 + sin(time / 5) * 4
                values[.shortTrim] = sin(time / 4) * 2.3
                values[.longTrim] = 1.56
            }
        }
        // Every displayed measurement is decoded from the exact bytes exposed by the simulator.
        return Dictionary(uniqueKeysWithValues: values.compactMap { metric, value -> (TelemetryMetric, Double)? in
            guard let quantized = DemoRawSignals.quantizedValue(pid: metric.pid, value: value) else { return nil }
            return (metric, quantized)
        })
    }
}
#endif
