import Foundation

public enum MonitorDiscoveryState: String, Sendable, Codable {
    case available, unsupported, unavailable
}

public struct MonitorTestDiscovery: Sendable, Equatable, Codable {
    public let state: MonitorDiscoveryState
    public let monitorIDs: [UInt8]
    public init(state: MonitorDiscoveryState, monitorIDs: [UInt8] = []) {
        self.state = state
        self.monitorIDs = monitorIDs
    }
}

public struct OnboardMonitorResult: Identifiable, Sendable, Equatable, Codable {
    public var id: String { "\(ecu):\(mid):\(testID)" }
    public let ecu: String
    public let mid: UInt8
    public let testID: UInt8
    public let scalingID: UInt8
    public let rawValue: UInt16
    public let rawMinimum: UInt16
    public let rawMaximum: UInt16

    public init(ecu: String, mid: UInt8, testID: UInt8, scalingID: UInt8, rawValue: UInt16, rawMinimum: UInt16, rawMaximum: UInt16) {
        self.ecu = ecu
        self.mid = mid
        self.testID = testID
        self.scalingID = scalingID
        self.rawValue = rawValue
        self.rawMinimum = rawMinimum
        self.rawMaximum = rawMaximum
    }

    public var isNotCompleted: Bool { rawValue == 0 && rawMinimum == 0 && rawMaximum == 0 }
    public var scaling: MonitorTestScaling? { MonitorTestScaling.verified(scalingID) }
    /// Full-range limits can carry manufacturer status encodings, so they receive no verdict.
    public var passed: Bool? {
        guard scaling != nil, !isNotCompleted, rawMinimum <= rawMaximum,
              !(rawMinimum == 0 && rawMaximum == UInt16.max), rawValue != UInt16.max else { return nil }
        return (rawMinimum...rawMaximum).contains(rawValue)
    }
}

public struct MonitorTestScaling: Sendable, Equatable {
    public let unit: String
    public let multiplier: Double
    public let decimals: Int
    public func value(_ raw: UInt16) -> Double { Double(raw) * multiplier }

    // Verified unsigned UASIDs from the GM CAN Mode $06 definitions, ISO 15031-5 references.
    // https://gsi.ext.gm.com/gmspo/mode6/pdf/Bmode6/GM%20CAN%20mode%20%2406%20data%20final_rev1.pdf
    // All unlisted IDs, including signed encodings, retain their exact raw words.
    public static func verified(_ id: UInt8) -> MonitorTestScaling? {
        switch id {
        case 0x01: return .init(unit: "unitless", multiplier: 1, decimals: 0)
        case 0x0F: return .init(unit: "A", multiplier: 0.01, decimals: 2)
        case 0x10: return .init(unit: "s", multiplier: 0.001, decimals: 3)
        case 0x11: return .init(unit: "s", multiplier: 0.1, decimals: 1)
        case 0x14: return .init(unit: "Ω", multiplier: 1, decimals: 0)
        case 0x24: return .init(unit: "count", multiplier: 1, decimals: 0)
        case 0x2B: return .init(unit: "switches", multiplier: 1, decimals: 0)
        default: return nil
        }
    }
}

public enum MonitorTestDecoder {
    public static func supportedMIDs(_ message: OBDMessage, base: UInt8) -> Set<UInt8>? {
        guard message.bytes.count >= 6, message.bytes[0] == 0x46, message.bytes[1] == base else { return nil }
        var supported = Set<UInt8>()
        for offset in 0..<32 where message.bytes[2 + offset / 8] & (0x80 >> (offset % 8)) != 0 {
            let mid = Int(base) + offset + 1
            if mid <= 255 { supported.insert(UInt8(mid)) }
        }
        return supported
    }

    /// ISO 15765 service 06 returns nine-byte records after the response-service byte.
    public static func results(_ message: OBDMessage, mid: UInt8) -> [OnboardMonitorResult] {
        guard message.bytes.first == 0x46, mid != 0, mid % 0x20 != 0 else { return [] }
        let payload = Array(message.bytes.dropFirst())
        guard !payload.isEmpty, payload.count.isMultiple(of: 9) else { return [] }
        var records: [OnboardMonitorResult] = []
        for index in stride(from: 0, to: payload.count, by: 9) where payload[index] == mid {
            let bytes = Array(payload[index..<(index + 9)])
            func word(_ offset: Int) -> UInt16 { UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]) }
            records.append(.init(ecu: message.ecu, mid: mid, testID: bytes[1], scalingID: bytes[2], rawValue: word(3), rawMinimum: word(5), rawMaximum: word(7)))
        }
        return records
    }

    static func canProtocol(_ response: String) -> Bool? {
        let values = response.uppercased().components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "ATDPN" }
        guard values.count == 1 else { return nil }
        let value = values[0]
        let number = value.count == 2 && value.hasPrefix("A") ? String(value.dropFirst()) : value
        guard number.count == 1, let protocolID = UInt8(number, radix: 16) else { return nil }
        if (6...9).contains(protocolID) { return true }
        return protocolID == 0 ? nil : false
    }
}

public enum MonitorTestError: LocalizedError {
    case unsupportedProtocol, unavailableProtocol, unadvertisedMonitor
    public var errorDescription: String? {
        switch self {
        case .unsupportedProtocol: L10n.text("Monitor test decoding requires an ISO 15765 CAN connection.")
        case .unavailableProtocol: L10n.text("The adapter did not confirm the vehicle protocol.")
        case .unadvertisedMonitor: L10n.text("The selected monitor is not advertised by the vehicle.")
        }
    }
}

extension ELM327Session {
    public func discoverMonitorTests() async throws -> MonitorTestDiscovery {
        guard !busy else { throw DiagnosticError.sessionBusy }
        busy = true
        defer { busy = false }
        let protocolState = MonitorTestDecoder.canProtocol(try await request("ATDPN", timeout: .seconds(3)))
        guard protocolState == true else {
            return MonitorTestDiscovery(state: protocolState == false ? .unsupported : .unavailable)
        }
        let support = try await monitorSupport()
        let mids = Set(support.values.flatMap { $0 }).filter { $0 % 0x20 != 0 }.sorted()
        return MonitorTestDiscovery(state: support.isEmpty ? .unavailable : (mids.isEmpty ? .unsupported : .available), monitorIDs: mids)
    }

    public func readMonitorTests(mid: UInt8) async throws -> [OnboardMonitorResult] {
        guard !busy else { throw DiagnosticError.sessionBusy }
        busy = true
        defer { busy = false }
        let protocolState = MonitorTestDecoder.canProtocol(try await request("ATDPN", timeout: .seconds(3)))
        guard let protocolState else { throw MonitorTestError.unavailableProtocol }
        guard protocolState else { throw MonitorTestError.unsupportedProtocol }
        // Rechecking capabilities keeps stale UI selections from querying an unadvertised MID.
        let support = try await monitorSupport()
        guard mid != 0, mid % 0x20 != 0, support.values.contains(where: { $0.contains(mid) }) else {
            throw MonitorTestError.unadvertisedMonitor
        }
        let response = try await request(String(format: "06%02X", mid), timeout: .seconds(6))
        var records: [String: OnboardMonitorResult] = [:]
        for message in OBDDecoder.messages(response) where support[message.ecu, default: []].contains(mid) {
            for record in MonitorTestDecoder.results(message, mid: mid) { records[record.id] = record }
        }
        return records.values.sorted { $0.id < $1.id }
    }

    private func monitorSupport() async throws -> [String: Set<UInt8>] {
        var support: [String: Set<UInt8>] = [:]
        // Eight bitmap requests cover the complete one-byte MID address space.
        for base: UInt8 in [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0] {
            if base != 0 && !support.values.contains(where: { $0.contains(base) }) { break }
            let response = try await request(String(format: "06%02X", base), timeout: .seconds(3))
            for message in OBDDecoder.messages(response) {
                guard let mids = MonitorTestDecoder.supportedMIDs(message, base: base) else { continue }
                support[message.ecu, default: []].formUnion(mids)
            }
        }
        return support
    }
}
