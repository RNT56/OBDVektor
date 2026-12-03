import Foundation

/// Additional fields carried in replies already acquired for a primary metric.
public enum CompanionSignals {
    static func field(_ pid: UInt8, _ start: Int, _ name: String, _ unit: String, width: Int = 1,
                      scale: Double = 1, offset: Double = 0) -> CustomSensorDefinition {
        let suffix = String(format: "%02X%02X", pid, start)
        let id = UUID(uuidString: "87FDD003-E85A-49F2-81E6-00000000" + suffix)!
        return try! CustomSensorDefinition(id: id, name: name, pid: pid, byteOffset: start,
                                           byteWidth: width, scale: scale, offset: offset, unit: unit)
    }

    public static let boost = field(0x0B, 0, "Boost relative to ambient", "kPa")
    public static let fields: [CustomSensorDefinition] = {
        var result: [CustomSensorDefinition] = []
        for n in 0..<8 {
            result.append(field(0x14 + UInt8(n), 1, "Oxygen sensor \(n + 1) short-term trim", "%", scale: 100/128, offset: -100))
            result.append(field(0x24 + UInt8(n), 2, "Wideband oxygen sensor \(n + 1) voltage", "V", width: 2, scale: 1/8192))
        }
        for n in 1...4 { result.append(field(0x64, n, "Engine torque point \(n)", "%", offset: -125)) }
        result += [field(0x4F, 1, "Maximum oxygen sensor voltage", "V"),
                   field(0x4F, 2, "Maximum oxygen sensor current", "mA"),
                   field(0x4F, 3, "Maximum manifold pressure", "kPa", scale: 10),
                   field(0x67, 2, "Coolant temperature sensor B", "°C", offset: -40),
                   field(0x74, 3, "Turbocharger B speed", "rpm", width: 2),
                   field(0x9D, 2, "Vehicle fuel mass flow", "g/s", width: 2, scale: 0.02)]
        return result
    }()

    static let reservedIDs = Set((fields + [boost]).map(\.id))
    static func available(_ field: CustomSensorDefinition, data: [UInt8]) -> Bool {
        guard reservedIDs.contains(field.id) else { return true }
        switch field.pid {
        case 0x14...0x1B: return data.count >= 2 && data[1] != 0xFF
        case 0x67, 0x74: return data.first.map { $0 & 2 != 0 } ?? false
        default: return true
        }
    }

    public static func advertised(by pids: Set<UInt8>) -> [CustomSensorDefinition] {
        fields.filter { pids.contains($0.pid) } + (pids.isSuperset(of: [0x0B, 0x33]) ? [boost] : [])
    }
}
