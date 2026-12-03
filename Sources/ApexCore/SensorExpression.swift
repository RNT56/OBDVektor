import Foundation

/// Arithmetic over the first five response bytes. Expressions are compiled once
/// when a sensor is created or loaded. Missing operands never produce a reading.
indirect enum SensorExpression: Hashable, Sendable {
    case literal(Double), byte(Int), negative(Self), binary(UInt8, Self, Self)

    static func parse(_ input: String) throws -> Self {
        let bytes = Array(input.utf8)
        guard !bytes.isEmpty, bytes.count <= 128 else { throw CustomSensorError.expression }
        var index = 0
        func skipSpaces() {
            while index < bytes.count && [9, 32].contains(bytes[index]) { index += 1 }
        }
        func precedence(_ op: UInt8) -> Int {
            switch op {
            case 43, 45: return 1                 // + -
            case 42, 47, 37: return 2             // * / %
            case 94: return 4                     // ^
            default: return 0
            }
        }
        func operand() throws -> Self {
            skipSpaces()
            guard index < bytes.count else { throw CustomSensorError.expression }
            let byte = bytes[index]
            if byte == 45 || byte == 43 {
                index += 1
                let child = try expression(minimumPrecedence: 3)
                return byte == 45 ? .negative(child) : child
            }
            if byte == 40 {
                index += 1
                let child = try expression(minimumPrecedence: 1)
                guard index < bytes.count, bytes[index] == 41 else { throw CustomSensorError.expression }
                index += 1
                return child
            }
            if (65...69).contains(byte) || (97...101).contains(byte) {
                index += 1
                return .byte(Int((byte & 0xDF) - 65))
            }
            let start = index
            while index < bytes.count && ((48...57).contains(bytes[index]) || bytes[index] == 46) { index += 1 }
            guard index > start, let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)),
                  value.isFinite else { throw CustomSensorError.expression }
            return .literal(value)
        }
        func expression(minimumPrecedence: Int) throws -> Self {
            var left = try operand()
            skipSpaces()
            while index < bytes.count {
                let op = bytes[index]
                let priority = precedence(op)
                guard priority >= minimumPrecedence else { break }
                index += 1
                let right = try expression(minimumPrecedence: priority + 1)
                left = .binary(op, left, right)
                skipSpaces()
            }
            return left
        }
        let result = try expression(minimumPrecedence: 1)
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
            case 47:
                guard b != 0 else { return nil }
                n = a / b
            case 37:
                guard b != 0 else { return nil }
                n = a.truncatingRemainder(dividingBy: b)
            case 94: n = pow(a, b)
            default: return nil
            }
            return n.isFinite ? n : nil
        }
    }
}
