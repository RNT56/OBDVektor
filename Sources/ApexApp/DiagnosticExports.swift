import AppKit
import ApexCore
import UniformTypeIdentifiers

struct FaultClassification {
    let system: String
    let generic: Bool
    let area: String?

    init?(_ code: String) {
        let c = Array(code.uppercased())
        guard c.count == 5, let system = ["P": "Powertrain", "C": "Chassis", "B": "Body", "U": "Network"][String(c[0])],
              "0123".contains(c[1]), c.dropFirst(2).allSatisfy(\.isHexDigit) else { return nil }
        self.system = system
        generic = c[0] == "P" ? c[1] != "1" && !(c[1] == "3" && "0123".contains(c[2])) : !"12".contains(c[1])
        guard c[0] == "P", c[1] == "0" || c[1] == "2" else { area = nil; return }
        switch (c[1], c[2]) {
        case (_, "0"): area = "fuel and air metering, auxiliary emission controls"
        case (_, "1"), (_, "2"): area = "fuel and air metering"
        case (_, "3"): area = "ignition system or misfire"
        case (_, "4"): area = "auxiliary emission controls"
        case ("0", "5"): area = "vehicle speed, idle control and auxiliary inputs"
        case ("2", "5"): area = "auxiliary inputs"
        case (_, "6"): area = "computer and output circuits"
        case (_, "7"), ("0", "8"), ("0", "9"): area = "transmission"
        case ("0", "A"): area = "hybrid propulsion"
        default: area = nil
        }
    }
}

@MainActor
enum DiagnosticExports {
    nonisolated private static func nullable<Value>(_ value: Value?) -> Any {
        if let value { return value }
        return NSNull()
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func faultRows(_ store: Workbench) -> [[String: Any]] {
        store.faults.map { fault in
            let classification = FaultClassification(fault.code)
            let frame = store.freezeFrame?.frames.first { $0.ecu == fault.ecu && $0.triggerCode == fault.code }
            let saved = frame.map { frame in
                frame.readings.map { ["name": $0.definition.localizedName, "value": "\(L10n.number($0.value, decimals: $0.definition.decimals)) \($0.definition.localizedUnit)"] }
                + frame.fuelSystems.map { ["name": diagnosticFormat("fuel.system", $0.system), "value": $0.description()] }
            }
            return ["code": fault.code, "status": fault.status, "ecu": fault.ecu,
                    "description": nullable(FaultReference.shared.title(code: fault.code)),
                    "system": nullable(classification?.system), "generic": nullable(classification?.generic),
                    "area": nullable(classification?.area), "freezeFrame": nullable(saved), "explanation": nullable(store.explanation(for: fault)?.export),
                    "origin": store.isReplay ? "replay" : store.status.isDemo ? "simulation" : "vehicle",
                    "scannedAt": nullable(store.diagnosticsScannedAt?.ISO8601Format())]
        }
    }

    static func readinessRows(_ units: [ECUReadinessStatus]) -> [[String: Any]] {
        units.flatMap { unit -> [[String: Any]] in
            let common: [String: Any] = ["ecu": unit.ecu, "coverage": unit.state.rawValue,
                                          "readAt": unit.lastAttemptAt.ISO8601Format()]
            func row(_ name: String?, _ available: Bool?, _ complete: Bool?, _ status: String) -> [String: Any] {
                common.merging(["name": nullable(name), "available": nullable(available),
                                "complete": nullable(complete), "status": status]) { _, new in new }
            }
            guard unit.state == .success else { return [row(nil, nil, nil, unit.state.rawValue)] }
            let rows = unit.monitors.map { row($0.name, true, $0.complete, $0.complete ? "Complete" : "Incomplete") }
                      + unit.unsupportedMonitors.map { row($0, false, nil, "Not supported") }
            return rows.isEmpty ? [row(nil, false, nil, "No supported monitors")] : rows
        }
    }

    static func vinData(_ result: VINIdentification, hideVIN: Bool) throws -> Data {
        let encoder = JSONEncoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(result)) as? [String: Any] ?? [:]
        if hideVIN { object["vin"] = NSNull() }
        object["vinRedacted"] = hideVIN
        return try json(object)
    }

    static func faultText(_ store: Workbench) -> Data {
        var lines = ["OBDVektor · " + diagnosticText("report.faults"), store.diagnosticsScannedAt?.ISO8601Format() ?? "—"]
        for row in faultRows(store) {
            lines.append("\n\(row["code"] ?? "") · \(row["status"] ?? "") · ECU \(row["ecu"] ?? "")")
            if let title = row["description"] as? String { lines.append(title) }
            if let explanation = row["explanation"] as? [String: Any] {
                for key in ["summary","severity","drivingAdvice"] { if let value = explanation[key] as? String { lines.append(value) } }
                lines += (explanation["possibleCauses"] as? [String] ?? []) + (explanation["nextChecks"] as? [String] ?? [])
            }
            for field in row["freezeFrame"] as? [[String: String]] ?? [] {
                lines.append("  \(field["name"] ?? "")  \(field["value"] ?? "")")
            }
        }
        for item in store.diagnosticCoverage {
            lines.append("\(item.ecu) · \(item.service.rawValue) · \(item.state.rawValue)")
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    static func save(_ store: Workbench, filename: String, data: () throws -> Data) {
        do {
            let bytes = try data()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = filename
            panel.allowedContentTypes = [filename.hasSuffix(".txt") ? .plainText : .json]
            NativeMenuLocalization.localizePanel(panel)
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do { try bytes.write(to: url, options: .atomic) }
                catch { NSApp.presentError(error) }
            }
        } catch { NSApp.presentError(error) }
    }
}
