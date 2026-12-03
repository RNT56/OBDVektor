import ApexCore
import Foundation

enum AssistantDetailedSignal: Hashable, Sendable {
    case standard(String)
    case custom(String)
}

struct AssistantDetailedSignalOption: Identifiable {
    let selection: AssistantDetailedSignal
    let channelID: String
    let name: String
    let ecu: String
    let unit: String
    let pid: UInt8
    let sampleCount: Int
    var id: AssistantDetailedSignal { selection }
    var label: String {
        AssistantCopy.format(sampleCount == 1 ? "context.detailOptionSingle" : "context.detailOption", name, ecu, sampleCount)
    }
}

enum AssistantDetailedSignalError: Error {
    case unavailable, invalidSamples
}

@MainActor
enum AssistantDetailedSignals {
    static func options(_ store: Workbench) -> [AssistantDetailedSignalOption] {
        let standard = store.signalHistory.keys.sorted().compactMap { key -> AssistantDetailedSignalOption? in
            guard let samples = store.signalHistory[key], !samples.isEmpty,
                  let separator = key.lastIndex(of: ":"),
                  let pid = UInt8(key[key.index(after: separator)...]),
                  let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else { return nil }
            return AssistantDetailedSignalOption(selection: .standard(key), channelID: key,
                name: TelemetryMetric(pid: pid)?.name ?? definition.name,
                ecu: String(key[..<separator]), unit: definition.unit, pid: pid, sampleCount: samples.count)
        }
        let custom = store.customSensorHistory.keys.sorted().compactMap { key -> AssistantDetailedSignalOption? in
            guard let samples = store.customSensorHistory[key], !samples.isEmpty,
                  let separator = key.firstIndex(of: ":"),
                  let definition = store.customSensors.first(where: { $0.id.uuidString == String(key[..<separator]) }) else { return nil }
            return AssistantDetailedSignalOption(selection: .custom(key), channelID: key,
                name: definition.name, ecu: String(key[key.index(after: separator)...]), unit: definition.unit,
                pid: definition.pid, sampleCount: samples.count)
        }
        return standard + custom
    }

    static func packet(_ selection: AssistantDetailedSignal, store: Workbench, includeVIN: Bool) throws -> [String: Any] {
        guard let option = options(store).first(where: { $0.selection == selection }) else {
            throw AssistantDetailedSignalError.unavailable
        }
        let samples: [TelemetrySample]
        let kind: String
        switch selection {
        case .standard(let key):
            samples = store.signalHistory[key] ?? []
            kind = "standard"
        case .custom(let key):
            samples = store.customSensorHistory[key] ?? []
            kind = "user_defined"
        }
        guard samples.allSatisfy({ $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }) else {
            throw AssistantDetailedSignalError.invalidSamples
        }
        func clean(_ value: String) -> String { includeVIN ? value : AssistantPrivacy.redact(value) }
        return ["channel_id": clean(option.channelID), "kind": kind, "name": clean(option.name),
                "pid": String(format: "%02X", option.pid), "ecu": clean(option.ecu), "unit": clean(option.unit),
                "sample_count": samples.count, "omitted_point_count": 0,
                "sampling": "all retained points in acquisition order, without thinning",
                "point_format": ["unix_seconds_utc", "value"],
                "points": samples.map { [$0.timestamp.timeIntervalSince1970, $0.value] }]
    }
}
