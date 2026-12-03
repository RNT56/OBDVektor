import Foundation
import ApexCore

/// What the assistant and local agents see of module-level diagnostics: the module scan, the
/// open module's decoded values, the definition packs in play, and a reference for drafting
/// read definitions. Like the rest of the context it contains only data OBDVektor already read.
@MainActor
enum ModuleDiagnosticsContext {
    private static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    static func payload(_ store: Workbench, includeVIN: Bool) -> [String: Any] {
        var result: [String: Any] = [
            "policy": "Module data is read-only context. Serial numbers are always omitted and the VIN follows the user's sharing choice. The assistant cannot send requests to the vehicle.",
            "access_level_enabled": String(describing: store.accessCeiling),
            "enabled_definition_packs": store.packLibrary.packs.filter { store.isPackEnabled($0.id) }.map(\.id),
            "suggested_definition_packs": store.suggestedDefinitions.map { ["id": $0.id, "name": $0.name, "values": $0.values as Any? ?? NSNull()] as [String: Any] },
        ]
        if let scan = store.moduleScan {
            result["scan"] = [
                "completed_at": ISO8601DateFormatter().string(from: scan.completedAt), "complete": scan.isComplete,
                "addresses_probed": scan.probedAddresses, "addresses_total": scan.totalAddresses,
                "modules": scan.modules.prefix(80).map { module -> [String: Any] in
                    let address = ModuleAddress(request: module.requestID, response: UInt16(module.responseID, radix: 16) ?? module.requestID)
                    let capabilities = store.activeLibrary.capabilities(for: address)
                    var identification: [String: Any] = [:]
                    for record in module.identification {
                        // F18C is the serial number; F190 is the VIN.
                        if record.did == 0xF18C { continue }
                        if record.did == 0xF190, !includeVIN { continue }
                        identification[String(format: "%04X", record.did)] = record.text ?? record.hex
                    }
                    return [
                        "request_id": module.requestAddress, "response_id": module.responseID,
                        "name": module.record(0xF197)?.text ?? capabilities.name?.en as Any? ?? NSNull(),
                        "identification": identification, "fault_memory": module.faultMemory.rawValue,
                        "negative_response_code": module.negativeResponseCode.map { String(format: "%02X", $0) as Any } ?? NSNull(),
                        "faults": module.codes.prefix(40).map { ["code": $0.display, "status_byte": String(format: "%02X", $0.status), "confirmed": $0.isConfirmed, "pending": $0.isPending, "test_failed": $0.testFailed] as [String: Any] },
                        "defined_values": capabilities.parameters.count, "defined_actuator_tests": capabilities.actuators.count,
                        "defined_service_functions": capabilities.routines.count, "defined_codings": capabilities.codings.count,
                    ]
                },
            ] as [String: Any]
        } else {
            result["scan"] = ["state": "not_run"]
        }
        if let workspace = store.moduleWorkspace {
            result["open_module"] = [
                "request_id": workspace.address.label, "name": workspace.name,
                "values": workspace.readings.prefix(120).map { reading -> [String: Any] in
                    var value: [String: Any] = [
                        "name": reading.definition.name.en, "pack": reading.packID, "record": reading.definition.did.text,
                        "offset": reading.definition.offset ?? 0, "length": reading.definition.length ?? 1,
                        "read_at": ISO8601DateFormatter().string(from: reading.timestamp),
                    ]
                    if let code = reading.declined {
                        value["declined_with"] = String(format: "%02X", code)
                    } else {
                        value["raw_bytes"] = hex(Array(reading.raw.prefix(64)))
                        if let number = reading.value { value["value"] = number }
                        if let unit = reading.definition.unit { value["unit"] = unit }
                        if let label = reading.enumLabel { value["state"] = label }
                        if let text = reading.text { value["text"] = text }
                    }
                    return value
                },
            ] as [String: Any]
        }
        return result
    }

    /// A compact reference that fits the chat context: what is reachable, how to work, and the
    /// conventions of this vehicle's manufacturer.
    static func compactReference(_ store: Workbench) -> [String: Any] {
        let knowledge = DiagnosticKnowledge.shared
        var makes = store.vehicle.vin.map(knowledge.manufacturers(forVIN:)) ?? []
        for vehicle in store.identifiedVehicles {
            for make in knowledge.search(vehicle.make).manufacturers where !makes.contains(make) { makes.append(make) }
        }
        return [
            "purpose": "Reference for drafting read-only value definitions for modules OBDVektor has no pack for. Every fact is a hypothesis to confirm with reads on this car. Actuator tests, routines, coding and security keys must never be inferred.",
            "manufacturer_conventions": makes.prefix(3).map { make -> [String: Any] in
                ["name": make.name, "addressing": make.addressing, "services": make.services as Any? ?? NSNull(),
                 "records": (make.records ?? []).map { ["record": $0.did, "meaning": $0.meaning] }, "notes": make.notes ?? [],
                 "packs": make.packs ?? [], "basis": make.basis]
            },
            "definition_format": "A value is: record (two hex bytes read with service 22, or one byte read with service 21), byte offset after the echoed identifier, length 1-4 bytes, optional littleEndian, optional bitOffset and bitLength counted from the least significant bit of those bytes, optional signed, then value = raw x scale + bias, or a values map from raw integer to label.",
            "full_reference": "Local agents receive the complete reference, the authoring guide and the Open Vehicle Monitoring System decode code under definition_briefing in the OBDVektor context.",
        ]
    }

    /// Adds the complete definition briefing to a context document for local agents, whose
    /// snapshot may be far larger than a chat request.
    static func agentJSON(from context: String, store: Workbench) -> String {
        let query = store.identifiedVehicles.first.map { $0.make + " " + $0.model }
        let briefing = DiagnosticKnowledge.shared.briefing(vin: store.vehicle.vin, query: query, limit: 400_000)
        guard let end = context.lastIndex(of: "}"), context.first == "{",
              let permission = try? JSONEncoder().encode(store.agentEmissionState) else { return context }
        var fields = ["\"emissions_clear\":" + String(decoding: permission, as: UTF8.self)]
        if !briefing.isEmpty { fields.append("\"definition_briefing\":" + briefing) }
        let separator = context[..<end].contains(":") ? "," : ""
        return String(context[..<end]) + separator + fields.joined(separator: ",") + "}"
    }
}
