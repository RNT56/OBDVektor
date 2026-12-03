import ApexCore
import Foundation

/// A value copy keeps this conversation attached to the visit the person selected.
struct AssistantSavedVisitScope: Sendable {
    let caseID: UUID
    let caseTitle: String
    let symptom: String
    let visit: DiagnosticCaseVisit

    var sessionKey: String { "saved|\(caseID.uuidString)|\(visit.id.uuidString)" }
    var source: String { "archived_" + visit.origin.rawValue }
}

extension Workbench {
    func askAboutCaseVisit(caseID: UUID, visitID: UUID) {
        guard let item = diagnosticCases.first(where: { $0.id == caseID }),
              let visit = item.visits.first(where: { $0.id == visitID }) else { return }
        assistantSavedVisit = AssistantSavedVisitScope(caseID: item.id, caseTitle: item.title,
            symptom: item.symptom, visit: visit)
        let assistant = AssistantController.shared
        assistant.clear()
        assistant.includeVIN = false
        assistant.synchronizeVehicle(self)
        assistant.draft = AssistantCopy.text("saved.question")
        selectedPage = .assistant
    }

    func returnToLiveAssistant(using assistant: AssistantController = .shared) {
        assistantSavedVisit = nil
        assistant.clear()
        assistant.includeVIN = false
        assistant.synchronizeVehicle(self)
    }
}

extension AssistantContextBuilder {
    static func captureForAssistant(_ store: Workbench, includeVIN: Bool,
                                    detailedSignal: AssistantDetailedSignal? = nil, now: Date = Date()) throws -> AssistantContextSnapshot {
        if let scope = store.assistantSavedVisit {
            return try captureSavedVisit(scope, includeVIN: includeVIN, now: now)
        }
        return try capture(store, includeVIN: includeVIN, detailedSignal: detailedSignal, now: now)
    }

    static func captureSavedVisit(_ scope: AssistantSavedVisitScope, includeVIN: Bool, now: Date = Date()) throws -> AssistantContextSnapshot {
        let visit = scope.visit
        let snapshot = visit.snapshot
        AssistantPrivacy.registerVIN(snapshot.identity.vin)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: Date) -> String { formatter.string(from: value) }
        func clean(_ value: String, limit: Int = 500) -> String {
            let text = includeVIN ? value : AssistantPrivacy.redact(value)
            return String(text.prefix(limit))
        }
        func reading(_ value: MetricReading, stored: Bool = false) -> [String: Any] {
            var result: [String: Any] = ["ecu": clean(value.ecu), "pid": String(format: "%02X", value.definition.id),
                "name": clean(value.definition.name), "value": value.value, "unit": clean(value.definition.unit)]
            if stored {
                result["measured_at"] = NSNull()
                result["age_seconds"] = NSNull()
                result["retrieved_at"] = date(value.timestamp)
                result["timestamp_basis"] = "retrieval_of_stored_ecu_data"
            } else {
                result["measured_at"] = date(value.timestamp)
                result["age_seconds"] = max(0, now.timeIntervalSince(value.timestamp))
            }
            return result
        }
        let measurements = snapshot.readings.filter { $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }
            .sorted { $0.id < $1.id }
        let latestMeasurementAt = (measurements.map(\.timestamp) + visit.trace.map(\.timestamp)).filter { $0.timeIntervalSince1970.isFinite }.max()
        var vehicle: [String: Any] = ["source": scope.source, "name": clean(visit.vehicleName),
            "protocol": clean(snapshot.identity.protocolName), "ecu_addresses": snapshot.identity.ecuAddresses.prefix(64).map { clean($0) },
            "identity_origin": clean(visit.identityOrigin),
            "identifier_policy": "VIN requires explicit opt-in. Adapter names, addresses, serial paths, and mode 09 payloads are omitted."]
        if includeVIN, let vin = snapshot.identity.vin { vehicle["vin"] = vin }
        let faults: [[String: Any]] = snapshot.codes.prefix(256).map { code in
            ["code": clean(code.code), "status": code.status.rawValue, "ecu": clean(code.ecu),
             "description": clean(visit.faultTitle(code: code.code))]
        }
        let coverage: [[String: Any]] = snapshot.diagnosticCoverage.prefix(256).map { evidence in
            ["ecu": clean(evidence.ecu), "service": evidence.service.rawValue, "state": evidence.state.rawValue,
             "last_attempt_at": date(evidence.lastAttemptAt),
             "last_success_at": evidence.lastSuccessAt.map { date($0) as Any } ?? NSNull(),
             "negative_response_code": evidence.negativeResponseCode.map { String(format: "%02X", $0) as Any } ?? NSNull()]
        }
        let readiness: [[String: Any]] = snapshot.readinessCoverage.prefix(64).map { evidence in
            ["ecu": clean(evidence.ecu), "state": evidence.state.rawValue,
             "last_attempt_at": date(evidence.lastAttemptAt),
             "last_success_at": evidence.lastSuccessAt.map { date($0) as Any } ?? NSNull(),
             "ignition_type": evidence.ignitionType.map { $0.rawValue as Any } ?? NSNull(),
             "mil_on": evidence.milOn.map { $0 as Any } ?? NSNull(),
             "reported_dtc_count": evidence.reportedDTCCount.map { $0 as Any } ?? NSNull(),
             "supported_monitors": evidence.monitors.prefix(32).map { ["name": clean($0.name), "complete": $0.complete] as [String: Any] }]
        }
        var diagnostics: [String: Any] = ["checked": snapshot.diagnosticsScannedAt != nil,
            "scanned_at": snapshot.diagnosticsScannedAt.map { date($0) as Any } ?? NSNull(),
            "faults": faults, "per_ecu_service_coverage": coverage, "per_ecu_readiness": readiness,
            "mil_on": snapshot.milOn.map { $0 as Any } ?? NSNull(),
            "reported_dtc_count": snapshot.reportedDTCCount.map { $0 as Any } ?? NSNull()]
        let reportingECUs = CaseLeanGuideWindow.reportingECUs(snapshot: snapshot, freezeFrame: visit.freezeFrame)
        if !reportingECUs.isEmpty {
            let confirmedECUs = Set(visit.leanWindows.filter { $0.engineApplicabilityConfirmed && $0.prerequisitesConfirmed }.map { $0.ecu.uppercased() })
            diagnostics["reference_guidance"] = referenceGuidance(reportingECUs: reportingECUs.prefix(64).map { clean($0) },
                readiness: snapshot.readinessCoverage, confirmedECUs: confirmedECUs)
        }
        let references: [[String: Any]] = visit.faultReferences.prefix(64).map { reference in
            ["code": clean(reference.code), "title": clean(reference.title()),
             "source_urls": reference.sources.prefix(8).map { clean($0.absoluteString, limit: 1000) }]
        }
        var freeze: [String: Any] = ["state": visit.freezeFrameAttempted ? "unavailable" : "not_requested"]
        if let result = visit.freezeFrame {
            freeze = ["state": result.state.rawValue, "retrieved_at": date(result.timestamp), "occurred_at": NSNull(),
                "time_policy": "Stored ECU conditions have unknown occurrence time. Retrieval timestamps describe when the saved conditions were read.",
                "frames": result.frames.prefix(16).map { frame in
                    ["ecu": clean(frame.ecu), "trigger_code": clean(frame.triggerCode),
                     "fuel_systems": frame.fuelSystems.map { ["system": $0.system, "status": $0.description(in: .english)] as [String: Any] }, "readings": frame.readings.filter { $0.value.isFinite }.prefix(64).map { reading($0, stored: true) }] as [String: Any]
                }]
        }
        let grouped = Dictionary(grouping: visit.trace.filter { $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }) {
            "\($0.ecu)|\($0.pid)|\($0.customSensorID?.uuidString ?? "standard")|\($0.unit)"
        }
        let summaries: [[String: Any]] = grouped.keys.sorted().prefix(64).compactMap { key in
            guard let samples = grouped[key]?.sorted(by: { $0.timestamp < $1.timestamp }),
                  let first = samples.first, let last = samples.last else { return nil }
            let statistics = SessionWindowStatistics(samples[...])
            return ["ecu": clean(first.ecu), "pid": String(format: "%02X", first.pid), "unit": clean(first.unit),
                "custom_sensor_id": first.customSensorID.map { $0.uuidString as Any } ?? NSNull(),
                "sample_count": statistics.count, "from": date(first.timestamp), "to": date(last.timestamp),
                "minimum": statistics.minimum.map { $0 as Any } ?? NSNull(),
                "maximum": statistics.maximum.map { $0 as Any } ?? NSNull(),
                "mean": statistics.mean.map { $0 as Any } ?? NSNull()]
        }
        let windows: [[String: Any]] = visit.leanWindows.prefix(16).map { window in
            let channels: [[String: Any]] = CaseLeanGuideWindow.supportedPIDs.sorted().compactMap { pid in
                let statistics = window.summary(pid: pid)
                guard statistics.count > 0 else { return nil }
                return ["pid": String(format: "%02X", pid), "sample_count": statistics.count,
                    "minimum": statistics.minimum.map { $0 as Any } ?? NSNull(),
                    "maximum": statistics.maximum.map { $0 as Any } ?? NSNull(),
                    "mean": statistics.mean.map { $0 as Any } ?? NSNull()]
            }
            return ["ecu": clean(window.ecu), "condition": window.condition.rawValue,
                "from": date(window.startedAt), "to": date(window.endedAt),
                "prerequisites_confirmed": window.prerequisitesConfirmed,
                "engine_applicability_confirmed": window.engineApplicabilityConfirmed,
                "eligible_for_guided_comparison": CaseLeanGuideWindow.isApplicable(visit: visit, ecu: window.ecu,
                    engineApplicabilityConfirmed: window.engineApplicabilityConfirmed) && window.prerequisitesConfirmed,
                "signal_summaries": channels]
        }
        let monitorResults: [[String: Any]] = visit.monitorResults.prefix(128).map { result in
            ["ecu": clean(result.ecu), "mid": String(format: "%02X", result.mid), "test_id": String(format: "%02X", result.testID),
             "raw_value": result.rawValue, "raw_minimum": result.rawMinimum, "raw_maximum": result.rawMaximum,
             "scaling_id": String(format: "%02X", result.scalingID), "passed": result.passed.map { $0 as Any } ?? NSNull()]
        }
        let payload: [String: Any] = ["schema": "vector.vehicle-context.v1", "captured_at": date(now),
            "context_kind": "saved_diagnostic_visit", "connection_state": "archived", "acquisition_paused": true,
            "vehicle": vehicle, "adapter_replay": visit.origin == .replay,
            "latest_measurement_at": latestMeasurementAt.map { date($0) as Any } ?? NSNull(),
            "saved_visit": ["case_id": scope.caseID.uuidString, "visit_id": visit.id.uuidString,
                "case_title": clean(scope.caseTitle, limit: 160), "symptom": clean(scope.symptom, limit: 2000),
                "label": clean(visit.label, limit: 160), "captured_at": date(visit.capturedAt),
                "age_seconds": max(0, now.timeIntervalSince(visit.capturedAt)), "origin": visit.origin.rawValue,
                "decoder_version": clean(visit.decoderVersion), "content_version": visit.contentVersion.map { clean($0) as Any } ?? NSNull(),
                "errors": visit.errors.prefix(16).map { clean($0) }],
            "current_measurements": measurements.prefix(128).map { reading($0) },
            "diagnostics": diagnostics, "freeze_frame": freeze, "onboard_monitor_tests": monitorResults,
            "saved_fault_references": references, "per_ecu_history": summaries, "guided_windows": windows,
            "bounds": ["history": "Deterministic summaries of saved measurements only. No raw traces or live attachments are included.",
                "omitted_trace_channels": max(0, grouped.count - summaries.count),
                "omitted_snapshot_measurements": max(0, measurements.count - 128),
                "omitted_faults": max(0, snapshot.codes.count - 256),
                "omitted_coverage_records": max(0, snapshot.diagnosticCoverage.count - 256),
                "omitted_readiness_records": max(0, snapshot.readinessCoverage.count - 64),
                "omitted_reference_records": max(0, visit.faultReferences.count - 64),
                "omitted_guided_windows": max(0, visit.leanWindows.count - 16),
                "omitted_monitor_results": max(0, visit.monitorResults.count - 128)],
            "evidence_policy": "This is an immutable historical saved visit. No current vehicle, connection, profile, or live measurements are included. Context generation time is separate from visit capture, scan, and measurement times. Missing or omitted evidence remains unknown."]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        let json = String(decoding: data, as: UTF8.self)
        let redacted = includeVIN ? json : try AssistantPrivacy.redactJSON(json, knownVINs: Set([snapshot.identity.vin].compactMap { $0 }))
        return AssistantContextSnapshot(json: redacted, capturedAt: now, measurementCount: min(measurements.count, 128),
            historySignalCount: summaries.count, includesVIN: includeVIN && snapshot.identity.vin != nil,
            source: scope.source, latestMeasurementAt: latestMeasurementAt, acquisitionPaused: true,
            diagnosticsScannedAt: snapshot.diagnosticsScannedAt)
    }
}
