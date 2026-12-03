import ApexCore
import Foundation

struct AssistantContextSnapshot: Sendable {
    let json: String
    let capturedAt: Date
    let measurementCount: Int
    let historySignalCount: Int
    let includesVIN: Bool
    let source: String
    let latestMeasurementAt: Date?
    let acquisitionPaused: Bool
    let diagnosticsScannedAt: Date?
}

@MainActor
enum AssistantContextBuilder {
    static let historyPointLimit = 24

    static func capture(_ store: Workbench, includeVIN: Bool, detailedSignal: AssistantDetailedSignal? = nil,
                        now: Date = Date()) throws -> AssistantContextSnapshot {
        AssistantPrivacy.registerVIN(store.vehicle.vin)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ value: Date) -> String { formatter.string(from: value) }
        func pid(_ value: UInt8) -> String { String(format: "%02X", value) }
        let historyCount = store.history.count + store.signalHistory.count + store.customSensorHistory.count
        let recentPointLimit = max(1, min(historyPointLimit, 512 / max(1, historyCount)))
        func clean(_ value: String) -> String {
            guard !includeVIN else { return value }
            return AssistantPrivacy.redact(value, knownVINs: Set([store.vehicle.vin].compactMap { $0 }))
        }
        func measurement(_ reading: MetricReading) -> [String: Any] {
            var result: [String: Any] = ["pid": pid(reading.definition.id), "name": reading.definition.name,
             "ecu": clean(reading.ecu), "value": reading.value, "unit": reading.definition.unit,
             "measured_at": date(reading.timestamp), "age_seconds": max(0, now.timeIntervalSince(reading.timestamp))]
            if let metric = TelemetryMetric.allCases.first(where: { $0.pid == reading.definition.id }) {
                result["display_value"] = store.displayNumber(reading.value, for: metric)
                result["display_unit"] = store.unit(metric)
            }
            return result
        }
        func storedMeasurement(_ reading: MetricReading) -> [String: Any] {
            var result = measurement(reading)
            result["measured_at"] = NSNull()
            result["age_seconds"] = NSNull()
            result["retrieved_at"] = date(reading.timestamp)
            result["timestamp_basis"] = "retrieval_of_stored_ecu_data"
            return result
        }
        let readings = store.rawReadings.filter { $0.value.isFinite }.sorted { $0.id < $1.id }.map(measurement)
        let latestMeasurementAt = (store.rawReadings.map(\.timestamp) + store.customSensorReadings.map(\.timestamp)).max()
        func series(_ samples: [TelemetrySample]) -> [String: Any]? {
            let samples = samples.filter { $0.value.isFinite }.sorted { $0.timestamp < $1.timestamp }
            guard let first = samples.first, let last = samples.last else { return nil }
            let values = samples.map(\.value)
            return ["sample_count": samples.count, "from": date(first.timestamp), "to": date(last.timestamp),
                    "minimum": values.min()!, "maximum": values.max()!, "mean": values.reduce(0, +) / Double(values.count),
                    "recent_samples": samples.suffix(recentPointLimit).map { ["at": date($0.timestamp), "value": $0.value] as [String: Any] },
                    "recent_sample_limit": recentPointLimit, "omitted_older_sample_count": max(0, samples.count - recentPointLimit)]
        }
        let history: [[String: Any]] = TelemetryMetric.allCases.compactMap { metric in
            guard var summary = series(store.history[metric] ?? []) else { return nil }
            summary["pid"] = pid(metric.pid)
            summary["name"] = metric.name
            summary["unit"] = metric.unit
            summary["source"] = "UI representative ECU, selected deterministically by ECU address"
            return summary
        }
        let ecuHistory: [[String: Any]] = store.signalHistory.keys.sorted().compactMap { key in
            guard var summary = series(store.signalHistory[key] ?? []) else { return nil }
            summary["signal_id"] = clean(key)
            if let reading = store.rawReadings.first(where: { $0.id == key }) {
                summary["ecu"] = clean(reading.ecu)
                summary["pid"] = pid(reading.definition.id)
                summary["unit"] = reading.definition.unit
            } else if let separator = key.lastIndex(of: ":"),
                      let historicalPID = UInt8(key[key.index(after: separator)...]),
                      let definition = MetricDefinition.catalog.first(where: { $0.id == historicalPID }) {
                summary["ecu"] = clean(String(key[..<separator]))
                summary["pid"] = pid(historicalPID)
                summary["unit"] = definition.unit
            }
            return summary
        }
        let customReadings: [[String: Any]] = store.customSensorReadings.filter { $0.value.isFinite }.map { reading in
            ["sensor_id": reading.id, "name": clean(reading.definition.name), "pid": pid(reading.definition.pid), "ecu": clean(reading.ecu),
             "value": reading.value, "unit": clean(reading.definition.unit), "measured_at": date(reading.timestamp),
             "byte_offset": reading.definition.byteOffset, "byte_width": reading.definition.byteWidth,
             "byte_order": reading.definition.byteOrder.rawValue, "signed": reading.definition.signed,
             "scale": reading.definition.scale, "offset": reading.definition.offset,
             "definition_source": "user-defined affine decoder"]
        }
        let customHistory: [[String: Any]] = store.customSensorHistory.keys.sorted().compactMap { key in
            guard var summary = series(store.customSensorHistory[key] ?? []) else { return nil }
            summary["sensor_id"] = key
            if let separator = key.firstIndex(of: ":") {
                let definitionID = String(key[..<separator])
                summary["definition_id"] = definitionID
                summary["ecu"] = clean(String(key[key.index(after: separator)...]))
                if let definition = store.customSensors.first(where: { $0.id.uuidString == definitionID }) {
                    summary["name"] = clean(definition.name)
                    summary["unit"] = clean(definition.unit)
                    summary["pid"] = pid(definition.pid)
                }
            }
            return summary
        }
        let customDefinitions: [[String: Any]] = store.customSensors.map { definition in
            ["id": definition.id.uuidString, "name": clean(definition.name), "pid": pid(definition.pid), "unit": clean(definition.unit),
             "byte_offset": definition.byteOffset, "byte_width": definition.byteWidth, "byte_order": definition.byteOrder.rawValue,
             "signed": definition.signed, "scale": definition.scale, "offset": definition.offset,
             "definition_source": "user-defined affine decoder"]
        }
        var vehicle: [String: Any] = ["source": store.isReplay ? "adapter_replay" : (store.status == .demo ? "simulated" : (store.status == .live ? "live" : "disconnected")),
                                      "protocol": clean(store.vehicle.protocolName),
                                      "ecu_addresses": store.vehicle.ecuAddresses.map(clean),
                                      "mode_09_record_inventory": store.vehicle.information.map { ["kind": $0.kind.rawValue, "ecu": clean($0.ecu), "value": clean($0.value)] },
                                      "identifier_policy": "VIN requires explicit opt-in. Adapter addresses and serial paths are omitted."]
        if store.status == .demo { vehicle["simulated_vehicle"] = clean(store.vehicle.name + " · " + store.vehicle.subtitle) }
        if let profile = store.selectedCatalogVehicle {
            var metadata: [String: Any] = [
                "make": profile.make, "model": profile.model, "year": profile.year, "year_basis": profile.yearBasis.rawValue,
                "engine": profile.engine, "fuel": profile.fuel, "transmission": profile.transmission,
                "drive": profile.drive, "body_style": profile.bodyStyle, "region": profile.region,
                "origin": store.selectedProfileOrigin?.rawValue ?? "unknown", "source": profile.sourceName,
                "source_url": profile.source, "qualifiers": profile.qualifiers,
                "measurement_policy": "Factory and catalog specifications are reference data."
            ]
            if let date = profile.referenceDate { metadata["reference_date"] = date }
            if let reference = profile.technicalReference {
                metadata["factory_engine_reference"] = [
                    "designation": reference.engineDesignation, "displacement_cm3": reference.displacementCC,
                    "peak_power_kw": reference.peakPowerKW, "peak_power_ps": reference.peakPowerPS,
                    "peak_power_rpm": reference.peakPowerRPM, "peak_torque_nm": reference.peakTorqueNM,
                    "peak_torque_rpm_min": reference.peakTorqueRPM.lowerBound,
                    "peak_torque_rpm_max": reference.peakTorqueRPM.upperBound, "source_url": reference.sourceURL
                ] as [String: Any]
            }
            if let dimensions = profile.familyDimensions {
                metadata["family_wheelbase_options"] = [
                    "standard_mm": dimensions.standardWheelbaseMM, "long_mm": dimensions.longWheelbaseMM,
                    "source_url": dimensions.sourceURL
                ] as [String: Any]
            }
            vehicle["catalog_profile"] = metadata
        }
        if let identification = store.vinIdentification {
            vehicle["offline_identification"] = [
                "confidence": identification.confidence.rawValue,
                "candidate_count": identification.candidates.count,
                "possible_years": identification.possibleYears,
                "matches": identification.matches.map { match in
                    ["year": match.year, "make": match.make as Any? ?? NSNull(),
                     "model": match.model as Any? ?? NSNull(), "engine": match.engine as Any? ?? NSNull(),
                     "fuel": match.fuel as Any? ?? NSNull(), "body_style": match.bodyStyle as Any? ?? NSNull()] as [String: Any]
                }
            ] as [String: Any]
        }
        if includeVIN, let vin = store.vehicle.vin { vehicle["vin"] = vin }

        var diagnostics: [String: Any] = ["checked": store.diagnosticsChecked,
                                           "service_availability": store.diagnosticServices,
                                           "faults": store.faults.map { ["code": $0.code, "status": $0.status, "ecu": clean($0.ecu), "description": clean($0.title)] },
                                           "readiness": store.readiness.map { ["name": $0.name, "complete": $0.complete, "ecu": clean($0.ecu)] }]
        diagnostics["mil_on"] = store.milOn.map { $0 as Any } ?? NSNull()
        diagnostics["reported_dtc_count"] = store.reportedDTCCount.map { $0 as Any } ?? NSNull()
        diagnostics["scanned_at"] = store.diagnosticsScannedAt.map { date($0) as Any } ?? NSNull()
        diagnostics["per_ecu_service_coverage"] = store.diagnosticCoverage.map { coverage -> [String: Any] in
            ["ecu": clean(coverage.ecu), "service": coverage.service.rawValue, "state": coverage.state.rawValue,
             "last_attempt_at": date(coverage.lastAttemptAt),
             "last_success_at": coverage.lastSuccessAt.map { date($0) as Any } ?? NSNull(),
             "negative_response_code": coverage.negativeResponseCode.map { pid($0) as Any } ?? NSNull(),
             "unsupported_by_pid_bitmap": coverage.unsupportedByPIDBitmap]
        }
        diagnostics["per_ecu_readiness"] = store.readinessCoverage.map { status -> [String: Any] in
            ["ecu": clean(status.ecu), "state": status.state.rawValue, "last_attempt_at": date(status.lastAttemptAt),
             "last_success_at": status.lastSuccessAt.map { date($0) as Any } ?? NSNull(),
             "mil_on": status.milOn.map { $0 as Any } ?? NSNull(),
             "reported_dtc_count": status.reportedDTCCount.map { $0 as Any } ?? NSNull(),
             "ignition_type": status.ignitionType.map { $0.rawValue as Any } ?? NSNull(),
             "supported_monitors": status.monitors.map { ["name": $0.name, "complete": $0.complete] as [String: Any] },
             "unsupported_monitors": status.unsupportedMonitors]
        }
        let reportingECUs = Set(store.faults.filter { $0.code.uppercased() == "P0171" }.map(\.ecu)
            + (store.freezeFrame?.frames.filter { $0.triggerCode.uppercased() == "P0171" }.map(\.ecu) ?? []))
        if !reportingECUs.isEmpty {
            diagnostics["reference_guidance"] = referenceGuidance(
                reportingECUs: reportingECUs.sorted().map(clean), readiness: store.readinessCoverage)
        }

        var freeze: [String: Any] = ["state": "not_requested"]
        if let result = store.freezeFrame {
            freeze = ["state": result.state.rawValue, "retrieved_at": date(result.timestamp),
                      "occurred_at": NSNull(),
                      "time_policy": "Service 02 values were stored by the ECU when the fault occurred. The occurrence time is unknown. Retrieval timestamps do not describe when those conditions occurred.",
                      "frames": result.frames.map { ["ecu": clean($0.ecu), "trigger_code": $0.triggerCode,
                                                       "fuel_systems": $0.fuelSystems.map { ["system": $0.system, "status": $0.description(in: .english)] as [String: Any] }, "supported_pids": $0.supportedPIDs.sorted().map(pid), "readings": $0.readings.filter { $0.value.isFinite }.map(storedMeasurement)] }]
        }
        var raw: [String: Any] = ["state": "not_requested"]
        if let result = store.rawSignalResult {
            raw = ["pid": pid(result.pid), "retrieved_at": date(result.timestamp), "simulated": result.simulated,
                   "responses": result.responses.map { response -> [String: Any] in
                       let redacted = !includeVIN && AssistantPrivacy.containsVINBytes(response.data)
                       return ["ecu": clean(response.ecu),
                               "hex": redacted ? "[VIN-like payload omitted]" : response.data.prefix(512).map { String(format: "%02X", $0) }.joined(separator: " "),
                               "identifier_redacted": redacted,
                               "omitted_bytes": redacted ? response.data.count : max(0, response.data.count - 512)]
                   }]
        }
        let monitors: [String: Any] = ["discovery": store.monitorDiscovery?.state.rawValue ?? "not_requested",
                                        "discovered_mids": store.monitorDiscovery?.monitorIDs.map(pid) ?? [],
                                        "selected_mid": store.selectedMonitorID.map(pid) ?? "none",
                                        "results": store.monitorResults.prefix(256).map { result -> [String: Any] in
                                            var record: [String: Any] = ["ecu": clean(result.ecu), "mid": pid(result.mid), "test_id": pid(result.testID),
                                                                           "scaling_id": pid(result.scalingID), "raw_value": result.rawValue,
                                                                           "raw_minimum": result.rawMinimum, "raw_maximum": result.rawMaximum,
                                                                           "not_completed": result.isNotCompleted]
                                            record["passed"] = result.passed.map { $0 as Any } ?? NSNull()
                                            if let scaling = result.scaling {
                                                record["value"] = scaling.value(result.rawValue)
                                                record["minimum"] = scaling.value(result.rawMinimum)
                                                record["maximum"] = scaling.value(result.rawMaximum)
                                                record["unit"] = scaling.unit
                                            }
                                            return record
                                        }, "omitted_result_count": max(0, store.monitorResults.count - 256)]
        var payload: [String: Any] = ["schema": "vector.vehicle-context.v1", "captured_at": date(now),
                                       "diagnostic_session": store.caseConnectionID.uuidString, "vehicle": vehicle, "connection_state": store.status.rawValue, "acquisition_paused": store.isPaused,
                                       "display_units": store.metricUnits ? "metric" : "US customary",
                                       "measurement_rate_per_second": store.sampleRate,
                                       "recording_active": store.isRecording,
                                       "adapter_replay": store.isReplay,
                                       "latest_measurement_at": latestMeasurementAt.map { date($0) as Any } ?? NSNull(),
                                       "selected_signal_pid": pid(store.selectedMetric.pid), "supported_pids": store.supportedPIDs.sorted().map(pid),
                                       "tracked_pids": store.trackedMetrics.map { pid($0.pid) },
                                       "hidden_pids": store.hiddenMetrics.map { pid($0.pid) }.sorted(),
                                       "paused_pids": store.pausedMetrics.map { pid($0.pid) }.sorted(),
                                       "decoded_catalog_pids": MetricDefinition.catalog.map { pid($0.id) },
                                       "supported_without_decoder": store.supportedPIDs.subtracting(Set(MetricDefinition.catalog.map(\.id))).sorted().map(pid),
                                       "current_measurements": readings, "history": history, "per_ecu_history": ecuHistory,
                                       "custom_sensor_definitions": customDefinitions, "custom_sensor_readings": customReadings, "custom_sensor_history": customHistory,
                                       "diagnostics": diagnostics,
                                       "freeze_frame": freeze, "raw_parameter": raw, "onboard_monitor_tests": monitors,
                                       "bounds": ["history": "Summary uses every retained sample. Up to 24 recent points per signal use a shared 512-point target, with at least one point per retained series. Each series reports its actual limit and omitted point count. UI retains up to 5 minutes and 4096 points per signal.",
                                                  "coverage": "Only data already read by OBDVektor is included. Missing, unsupported, or unrequested data remains unknown.",
                                                  "raw_parameter_bytes_per_ecu": 512, "mode_06_results": 256]]
        payload["module_diagnostics"] = ModuleDiagnosticsContext.payload(store, includeVIN: includeVIN)
        payload["definition_reference"] = ModuleDiagnosticsContext.compactReference(store)
        if let detailedSignal {
            payload["detailed_signal"] = try AssistantDetailedSignals.packet(detailedSignal, store: store, includeVIN: includeVIN)
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        guard let json = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return AssistantContextSnapshot(json: json, capturedAt: now, measurementCount: readings.count + customReadings.count,
                                        historySignalCount: history.count + ecuHistory.count + customHistory.count,
                                        includesVIN: includeVIN && store.vehicle.vin != nil,
                                        source: store.isReplay ? "adapter_replay" : (store.status == .demo ? "simulated" : (store.status == .live ? "live" : "disconnected")),
                                        latestMeasurementAt: latestMeasurementAt,
                                        acquisitionPaused: store.isPaused, diagnosticsScannedAt: store.diagnosticsScannedAt)
    }

    static func referenceGuidance(reportingECUs: [String], readiness: [ECUReadinessStatus], confirmedECUs: Set<String> = []) -> [String: Any] {
        let guide = LeanGuideReference.p0171
        let perECU: [[String: Any]] = reportingECUs.map { ecu in
            let scope = CaseLeanGuideWindow.applicability(readiness: readiness, ecu: ecu, reportsP0171: true)
            var result: [String: Any] = ["ecu": ecu, "scope": scope.rawValue, "scope_explanation": scope.explanation]
            let confirmed = scope == .unconfirmed && confirmedECUs.contains(ecu.uppercased())
            result["operator_engine_applicability_confirmed"] = confirmed
            if scope == .spark || confirmed {
                result["prerequisites"] = guide.prerequisites
                result["steps"] = guide.steps
            }
            return result
        }
        return ["code": "P0171", "kind": "reference_data", "applicability": guide.applicability,
                "per_ecu": perECU, "source_urls": guide.sources.map(\.absoluteString),
                "scope_policy": "Procedural steps require spark ignition evidence or saved operator confirmation of petrol closed-loop applicability on the reporting ECU. Compression ignition requires applicable vehicle service information. A code or fuel-trim comparison alone does not establish a failed component or root cause."]
    }
}
