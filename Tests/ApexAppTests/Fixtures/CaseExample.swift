@testable import ApexApp
import ApexCore
import Foundation

/// This optional case is saved only when a person asks to open the simulated example.
enum CaseExample {
    static let id = UUID(uuidString: "633F66C0-443E-4C5F-9FD3-F70D3859C37E")!
    static let version = 1

    @MainActor
    static func save(to archive: DiagnosticCaseArchive) async throws -> DiagnosticCase {
        let listing = try await archive.list()
        if let existing = listing.cases.first(where: { $0.id == id }) {
            guard isExample(existing) else { throw DiagnosticCaseArchiveError.conflict }
            return existing
        }
        do {
            return try await archive.save(make())
        } catch DiagnosticCaseArchiveError.conflict {
            // Another window may have saved the same example while this window was loading.
            let existing = try await archive.load(id: id)
            guard isExample(existing) else { throw DiagnosticCaseArchiveError.conflict }
            return existing
        }
    }

    private static func isExample(_ value: DiagnosticCase) -> Bool {
        value.exampleVersion == version && !value.visits.isEmpty
            && value.visits.allSatisfy { $0.origin == .simulation }
    }

    @MainActor
    private static func make() -> DiagnosticCase {
        let firstDate = Date().addingTimeInterval(-86_400)
        let secondDate = firstDate.addingTimeInterval(82_800)
        let first = visit(at: firstDate, followUp: false)
        let second = visit(at: secondDate, followUp: true)
        var value = DiagnosticCase(title: text("title"), symptom: text("symptom"))
        value.id = id
        value.exampleVersion = version
        value.createdAt = firstDate
        value.visits = [first, second]
        value.notes = [DiagnosticCaseNote(createdAt: secondDate, text: text("note"))]
        return value
    }

    @MainActor
    private static func visit(at date: Date, followUp: Bool) -> DiagnosticCaseVisit {
        let idle = window(at: date.addingTimeInterval(-65), condition: .idle, followUp: followUp)
        let load = window(at: date.addingTimeInterval(-25), condition: .steadyLoad, followUp: followUp)
        var trace = idle.measurements + load.measurements
        if !followUp, let voltage = MetricDefinition.catalog.first(where: { $0.id == 0x42 }) {
            for second in 0...20 {
                trace.append(RecordedMeasurement(pid: voltage.id, name: voltage.name, value: 11.2 + Double(second % 3) * 0.05,
                    unit: voltage.unit, ecu: "7E9", timestamp: idle.startedAt.addingTimeInterval(Double(second))))
            }
        }
        trace.sort { $0.timestamp < $1.timestamp }
        let engineMonitors = [ReadinessMonitor(name: "Fuel system", complete: true, ecu: "7E8"),
                              ReadinessMonitor(name: "Catalyst", complete: followUp, ecu: "7E8")]
        let secondMonitors = [ReadinessMonitor(name: "Comprehensive components", complete: true, ecu: "7E9")]
        let readiness = [
            ECUReadinessStatus(ecu: "7E8", state: .success, lastAttemptAt: date, lastSuccessAt: date,
                milOn: !followUp, reportedDTCCount: followUp ? 0 : 1, monitors: engineMonitors, ignitionType: .spark),
            ECUReadinessStatus(ecu: "7E9", state: followUp ? .noResponse : .success, lastAttemptAt: date,
                lastSuccessAt: followUp ? nil : date, milOn: followUp ? nil : false,
                reportedDTCCount: followUp ? nil : 1, monitors: followUp ? [] : secondMonitors, ignitionType: .spark)
        ]
        let codes: [DiagnosticCode]
        if followUp {
            codes = [DiagnosticCode(code: "P0171", status: .permanent, ecu: "7E8")]
        } else {
            codes = [DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8"),
                     DiagnosticCode(code: "P0171", status: .permanent, ecu: "7E8"),
                     DiagnosticCode(code: "P0562", status: .stored, ecu: "7E9")]
        }
        let identity = VehicleIdentity(protocolName: "ISO 15765-4 CAN", adapterName: "OBDVektor simulator", ecuAddresses: ["7E8", "7E9"])
        let snapshot = VehicleSnapshot(identity: identity, supportedPIDs: Set(trace.map(\.pid)).union([0x01]),
            readings: latestReadings(trace), codes: codes, monitors: engineMonitors + (followUp ? [] : secondMonitors),
            milOn: followUp ? nil : true, reportedDTCCount: followUp ? nil : 2, timestamp: date,
            diagnosticsScannedAt: date, diagnosticCoverage: coverage(at: date, followUp: followUp), readinessCoverage: readiness)
        var result = DiagnosticCaseVisit(capturedAt: date, label: text(followUp ? "followUp" : "baseline"),
            origin: .simulation, vehicleName: text("vehicle"), identityOrigin: text("identity"), snapshot: snapshot)
        result.sameVehicleConfirmed = true
        result.trace = trace
        result.leanWindows = [idle, load]
        result.markers = [DiagnosticCaseMarker(timestamp: idle.startedAt, label: text("marker.idle")),
                          DiagnosticCaseMarker(timestamp: load.startedAt, label: text("marker.load"))]
        result.freezeFrameAttempted = true
        if followUp {
            result.freezeFrame = FreezeFrameResult(state: .empty, timestamp: date)
            result.errors = [text("missingECU")]
        } else {
            let frozen = idle.measurements.filter { $0.timestamp == idle.startedAt }.compactMap { measurement -> MetricReading? in
                guard let definition = MetricDefinition.catalog.first(where: { $0.id == measurement.pid }) else { return nil }
                return MetricReading(definition: definition, value: measurement.value, timestamp: date, ecu: measurement.ecu)
            }
            result.freezeFrame = FreezeFrameResult(state: .captured,
                frames: [FreezeFrameSnapshot(ecu: "7E8", triggerCode: "P0171", readings: frozen,
                    supportedPIDs: CaseLeanGuideWindow.supportedPIDs)], timestamp: date)
        }
        result.captureReferences()
        return result
    }

    private static func coverage(at date: Date, followUp: Bool) -> [ECUDiagnosticCoverage] {
        ["7E8", "7E9"].flatMap { ecu in
            DiagnosticService.allCases.map { service in
                let state: DiagnosticAvailabilityState = followUp && ecu == "7E9" ? .noResponse : .success
                return ECUDiagnosticCoverage(ecu: ecu, service: service, state: state,
                    lastAttemptAt: date, lastSuccessAt: state == .success ? date : nil)
            }
        }
    }

    private static func latestReadings(_ trace: [RecordedMeasurement]) -> [MetricReading] {
        let groups = Dictionary(grouping: trace) { "\($0.ecu):\($0.pid)" }
        return groups.keys.sorted().compactMap { key in
            guard let measurement = groups[key]?.max(by: { $0.timestamp < $1.timestamp }),
                  let definition = MetricDefinition.catalog.first(where: { $0.id == measurement.pid }) else { return nil }
            return MetricReading(definition: definition, value: measurement.value, timestamp: measurement.timestamp, ecu: measurement.ecu)
        }
    }

    private static func window(at start: Date, condition: CaseLeanCondition, followUp: Bool) -> CaseLeanGuideWindow {
        var measurements: [RecordedMeasurement] = []
        for second in 0...20 {
            let ripple = Double(second % 5 - 2)
            let loaded = condition == .steadyLoad
            let shortTrim = followUp ? (loaded ? 1.5 : 2.5) : (loaded ? 4.5 : 22.5)
            let longTrim = followUp ? 3.9 : (loaded ? 9.4 : 18.8)
            let values: [(UInt8, Double)] = [
                (0x04, loaded ? 43 + ripple : 21 + ripple), (0x05, 89),
                (0x06, shortTrim + ripple * 0.4), (0x07, longTrim),
                (0x0C, loaded ? 2100 + ripple * 15 : 760 + ripple * 7), (0x0D, loaded ? 50 : 0)
            ]
            for (pid, value) in values {
                guard let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else { continue }
                measurements.append(RecordedMeasurement(pid: pid, name: definition.name, value: value,
                    unit: definition.unit, ecu: "7E8", timestamp: start.addingTimeInterval(Double(second))))
            }
        }
        return CaseLeanGuideWindow(condition: condition, ecu: "7E8", startedAt: start, endedAt: start.addingTimeInterval(20),
            capturedAt: start.addingTimeInterval(20), measurements: measurements, prerequisitesConfirmed: true)
    }

    static func text(_ key: String, language: AppLanguage = L10n.language) -> String {
        guard let url = Bundle.module.url(forResource: language.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return key }
        return bundle.localizedString(forKey: key, value: nil, table: "CaseExample")
    }
}
