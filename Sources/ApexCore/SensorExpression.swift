import Foundation

/// Arithmetic over the first five response bytes. Expressions are compiled once
/// when a sensor is created or loaded. Missing operands never produce a reading.
indirect enum SensorExpression: Hashable, Sendable {
    case literal(Double), byte(Int), negative(Self), binary(UInt8, Self, Self)

    static func parse(_ input: String) throws -> Self {
        let bytes = Array(input.utf8)
        guard !bytes.isEmpty, bytes.count <= 128 else { throw CustomSensorError.expression }
        var index = 0
        func skipSpaces() { while index < bytes.count && bytes[index] == 32 { index += 1 } }
        func take(_ byte: UInt8) -> Bool {
            skipSpaces()
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
        func atom() throws -> Self {
            if take(45) { return .negative(try atom()) }
            if take(43) { return try atom() }
            if take(40) {
                let v = try sum()
                guard take(41) else { throw CustomSensorError.expression }
                return v
            }
            guard index < bytes.count else { throw CustomSensorError.expression }
            let byte = bytes[index]
            if (65...69).contains(byte) { index += 1; return .byte(Int(byte - 65)) }
            let start = index
            while index < bytes.count && ((48...57).contains(bytes[index]) || bytes[index] == 46) { index += 1 }
            guard index > start, let v = Double(String(decoding: bytes[start..<index], as: UTF8.self)), v.isFinite else { throw CustomSensorError.expression }
            return .literal(v)
        }
        func product() throws -> Self {
            var v = try atom()
            while true {
                if take(42) { v = .binary(42, v, try atom()) }
                else if take(47) { v = .binary(47, v, try atom()) }
                else { return v }
            }
        }
        func sum() throws -> Self {
            var v = try product()
            while true {
                if take(43) { v = .binary(43, v, try product()) }
                else if take(45) { v = .binary(45, v, try product()) }
                else { return v }
            }
        }
        let result = try sum()
        guard index == bytes.count else { throw CustomSensorError.expression }
        return result
    }

    func value(_ bytes: [UInt8]) -> Double? {
        switch self {
        case .literal(let n): return n
        case .byte(let i): return bytes.indices.contains(i) ? Double(bytes[i]) : nil
        case .negative(let child): return child.value(bytes).map { -$0 }
        case .binary(let op, let left, let right):
            guard let a = left.value(bytes), let b = right.value(bytes) else { return nil }
            let n: Double
            switch op {
            case 43: n = a + b
            case 45: n = a - b
            case 42: n = a * b
            default: guard b != 0 else { return nil }; n = a / b
            }
            return n.isFinite ? n : nil
        }
    }
}
