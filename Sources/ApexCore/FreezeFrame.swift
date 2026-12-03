import Foundation

public enum FreezeFrameState: String, Sendable, Codable {
    case captured, empty, unavailable
}

public struct FuelSystemReading: Identifiable, Codable, Equatable, Sendable {
    public enum State: UInt8, Codable, Sendable {
        case warming = 1, closed = 2, openLoad = 4, openFault = 8, closedFault = 16
    }
    public var id: Int { system }
    public let system: Int
    public let state: State

    public func description(in language: AppLanguage = L10n.language) -> String {
        L10n.text("fuel.loop." + String(state.rawValue), table: "DiagnosticsDesk", language: language)
    }
}

public struct FreezeFrameSnapshot: Identifiable, Sendable, Equatable, Codable {
    public var id: String { ecu }
    public let ecu: String
    public let triggerCode: String
    public let readings: [MetricReading]
    public let supportedPIDs: Set<UInt8>

    public let fuelSystems: [FuelSystemReading]

    public init(ecu: String, triggerCode: String, readings: [MetricReading], supportedPIDs: Set<UInt8>, fuelSystems: [FuelSystemReading] = []) {
        self.ecu = ecu
        self.triggerCode = triggerCode
        self.readings = readings
        self.supportedPIDs = supportedPIDs
        self.fuelSystems = fuelSystems
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ecu = try c.decode(String.self, forKey: .ecu)
        triggerCode = try c.decode(String.self, forKey: .triggerCode)
        readings = try c.decode([MetricReading].self, forKey: .readings)
        supportedPIDs = try c.decode(Set<UInt8>.self, forKey: .supportedPIDs)
        fuelSystems = try c.decodeIfPresent([FuelSystemReading].self, forKey: .fuelSystems) ?? []
    }
}

public struct FreezeFrameResult: Sendable, Equatable, Codable {
    public let state: FreezeFrameState
    public let frames: [FreezeFrameSnapshot]
    public let timestamp: Date

    public init(state: FreezeFrameState, frames: [FreezeFrameSnapshot] = [], timestamp: Date = Date()) {
        self.state = state
        self.frames = frames
        self.timestamp = timestamp
    }

    // Older captures use timestamp for retrieval. The ECU supplies no event
    // clock here; preserve that distinction in exported case evidence as well.
    private enum CodingKeys: String, CodingKey {
        case state, frames, timestamp, retrievedAt, faultOccurredAt, readingTimestampBasis
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        state = try fields.decode(FreezeFrameState.self, forKey: .state)
        frames = try fields.decode([FreezeFrameSnapshot].self, forKey: .frames)
        timestamp = try fields.decodeIfPresent(Date.self, forKey: .retrievedAt) ?? fields.decode(Date.self, forKey: .timestamp)
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(state, forKey: .state)
        try fields.encode(frames, forKey: .frames)
        try fields.encode(timestamp, forKey: .timestamp)
        try fields.encode(timestamp, forKey: .retrievedAt)
        try fields.encodeNil(forKey: .faultOccurredAt)
        try fields.encode("retrieval", forKey: .readingTimestampBasis)
    }
}

public enum FreezeFrameDecoder {
    /// Service 02 includes the frame number between the PID and its data bytes.
    public static func payload(_ message: OBDMessage, pid: UInt8) -> [UInt8]? {
        guard message.bytes.count >= 3,
              message.bytes[0] == 0x42,
              message.bytes[1] == pid,
              message.bytes[2] == 0 else { return nil }
        return Array(message.bytes.dropFirst(3))
    }

    public static func supportedPIDs(_ message: OBDMessage, base: UInt8) -> Set<UInt8>? {
        guard let data = payload(message, pid: base), data.count >= 4 else { return nil }
        var supported = Set<UInt8>()
        for offset in 0..<32 where data[offset / 8] & (0x80 >> (offset % 8)) != 0 {
            let pid = Int(base) + offset + 1
            if pid <= 255 { supported.insert(UInt8(pid)) }
        }
        return supported
    }

    public static func trigger(_ message: OBDMessage) -> String? {
        guard let bytes = payload(message, pid: 0x02), bytes.count >= 2 else { return nil }
        guard bytes[0] != 0 || bytes[1] != 0 else { return "" }
        let family = ["P", "C", "B", "U"][Int(bytes[0] >> 6)]
        return family + String(format: "%01X%01X%02X", (bytes[0] >> 4) & 3, bytes[0] & 15, bytes[1])
    }
}

extension ELM327Session {
    /// Reads frame zero only. The session gate prevents polling from interleaving requests.
    public func readFreezeFrame() async throws -> FreezeFrameResult {
        guard !busy else { throw DiagnosticError.sessionBusy }
        busy = true
        defer { busy = false }

        let fallback: Set<UInt8> = [0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0B, 0x0C,
                                    0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x1F, 0x2F, 0x33, 0x42, 0x46]
        var support: [String: Set<UInt8>] = [:]
        var pages: [String: Set<UInt8>] = [:]
        func optionalMessages(_ pid: UInt8) async throws -> [OBDMessage] {
            try Task.checkCancellation()
            do {
                let response = try await request(String(format: "02%02X00", pid), timeout: .seconds(2))
                return OBDDecoder.messages(response)
            } catch TransportError.timedOut { return [] }
        }
        for base: UInt8 in [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0] {
            if base != 0 && !support.values.contains(where: { $0.contains(base) }) { break }
            for message in try await optionalMessages(base) {
                guard let pids = FreezeFrameDecoder.supportedPIDs(message, base: base) else { continue }
                support[message.ecu, default: []].formUnion(pids)
                pages[message.ecu, default: []].insert(base)
            }
        }

        let triggerMessages = OBDDecoder.messages(try await request("020200", timeout: .seconds(3)))
        var triggers: [String: String] = [:]
        var confirmedEmpty = false
        for message in triggerMessages {
            guard let code = FreezeFrameDecoder.trigger(message) else { continue }
            if code.isEmpty { confirmedEmpty = true }
            else { triggers[message.ecu] = code }
        }
        guard !triggers.isEmpty else {
            return FreezeFrameResult(state: confirmedEmpty ? .empty : .unavailable)
        }

        var readings: [String: [MetricReading]] = [:]
        var fuelSystems: [String: [FuelSystemReading]] = [:]
        let knownSupport = support, reportedPages = pages
        func mayRead(_ pid: UInt8, ecu: String) -> Bool {
            let base = ((pid - 1) / 32) * 32
            let knownPages = reportedPages[ecu, default: []]
            if knownPages.contains(base) { return knownSupport[ecu, default: []].contains(pid) }
            // An earlier complete bitmap can explicitly rule out all subsequent pages.
            if knownPages.contains(where: { $0 < base && !knownSupport[ecu, default: []].contains($0 + 32) }) { return false }
            return fallback.contains(pid)
        }
        let candidates = Set(MetricDefinition.catalog.map(\.id)).union([0x03]).sorted()
        for pid in candidates where triggers.keys.contains(where: { mayRead(pid, ecu: $0) }) {
            for message in try await optionalMessages(pid) where triggers[message.ecu] != nil && mayRead(pid, ecu: message.ecu) {
                guard let data = FreezeFrameDecoder.payload(message, pid: pid) else { continue }
                if pid == 0x03 {
                    fuelSystems[message.ecu] = data.prefix(2).enumerated().compactMap { index, byte in
                        FuelSystemReading.State(rawValue: byte).map { FuelSystemReading(system: index + 1, state: $0) }
                    }
                } else if let definition = MetricDefinition.catalog.first(where: { $0.id == pid }),
                          let value = OBDDecoder.value(pid: pid, data: data) {
                    readings[message.ecu, default: []].removeAll { $0.definition.id == pid }
                    readings[message.ecu, default: []].append(MetricReading(definition: definition, value: value, ecu: message.ecu))
                }
            }
        }
        let frames = triggers.keys.sorted().map { ecu in
            FreezeFrameSnapshot(ecu: ecu, triggerCode: triggers[ecu]!, readings: readings[ecu, default: []], supportedPIDs: support[ecu, default: []], fuelSystems: fuelSystems[ecu, default: []])
        }
        return FreezeFrameResult(state: .captured, frames: frames)
    }
}
