import Foundation

public struct RawPIDResponse: Identifiable, Sendable, Equatable, Codable {
    public var id: String { "\(ecu):\(pid)" }
    public let ecu: String
    public let pid: UInt8
    public let data: [UInt8]

    public init(ecu: String, pid: UInt8, data: [UInt8]) {
        self.ecu = ecu
        self.pid = pid
        self.data = data
    }

    public var hex: String { data.map { String(format: "%02X", $0) }.joined(separator: " ") }
    public var decodedValue: Double? { OBDDecoder.value(pid: pid, data: data) }
}

public struct RawSignalResult: Sendable, Equatable, Codable {
    public let pid: UInt8
    public let responses: [RawPIDResponse]
    public let timestamp: Date
    public let simulated: Bool

    public init(pid: UInt8, responses: [RawPIDResponse], timestamp: Date = Date(), simulated: Bool = false) {
        self.pid = pid
        self.responses = responses
        self.timestamp = timestamp
        self.simulated = simulated
    }
}

public enum RawSignalError: LocalizedError, Sendable {
    case unsupportedPID(UInt8)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPID(let pid):
            L10n.format("The vehicle has not advertised support for PID %@.", String(format: "%02X", pid))
        }
    }
}

public enum RawSignalDecoder {
    /// OBDDecoder already validates framing and separates complete ECU messages.
    public static func responses(_ response: String, pid: UInt8) -> [RawPIDResponse] {
        var responses: [String: RawPIDResponse] = [:]
        for message in OBDDecoder.messages(response) {
            guard message.bytes.count > 2,
                  message.bytes[0] == 0x41,
                  message.bytes[1] == pid else { continue }
            responses[message.ecu] = RawPIDResponse(ecu: message.ecu, pid: pid, data: Array(message.bytes.dropFirst(2)))
        }
        return responses.values.sorted { $0.ecu < $1.ecu }
    }
}

extension ELM327Session {
    /// Reads one vehicle-advertised Mode 01 parameter under the shared session gate.
    public func readRawSignal(pid: UInt8) async throws -> RawSignalResult {
        guard !busy else { throw DiagnosticError.sessionBusy }
        guard supports(pid: pid) else { throw RawSignalError.unsupportedPID(pid) }
        busy = true
        defer { busy = false }
        let response = try await request(String(format: "01%02X", pid))
        let responses = RawSignalDecoder.responses(response, pid: pid).filter { ecuSupportedPIDs[$0.ecu, default: []].contains(pid) }
        return RawSignalResult(pid: pid, responses: responses)
    }
}
