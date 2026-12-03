import ApexCore
import Foundation

/// A visit has two independently durable stages. A disconnect ends the stream
/// while leaving an already completed scan available to the archive writer.
enum CaseAcquisitionEvent: Sendable {
    case scan(DiagnosticCaseVisit)
    case freeze(FreezeFrameResult?, failure: String?)
    case aborted(String)
}

@MainActor
final class CaseVisitAcquisition {
    var visit: DiagnosticCaseVisit
    let events: AsyncStream<CaseAcquisitionEvent>.Continuation
    var emittedScan = false

    init(visit: DiagnosticCaseVisit, events: AsyncStream<CaseAcquisitionEvent>.Continuation) {
        self.visit = visit
        self.events = events
    }

    func emitScan() {
        guard !emittedScan else { return }
        emittedScan = true
        events.yield(.scan(visit))
    }
}

extension Workbench {
    func loadDiagnosticCases() async {
        do {
            var revision: Int
            var listing: DiagnosticCaseArchiveListing
            repeat {
                revision = caseLibraryRevision
                listing = try await caseArchive.list()
            } while caseLibraryRevision != revision && !Task.isCancelled
            guard !Task.isCancelled else { return }
            diagnosticCases = listing.cases
            caseLibraryWarnings = listing.issues.map { "\($0.filename) · \($0.message)" }
            if selectedCaseID == nil || !diagnosticCases.contains(where: { $0.id == selectedCaseID }) {
                selectedCaseID = diagnosticCases.first?.id
            }
        } catch { caseStatusMessage = L10n.error(error) }
    }

    private func showCase(_ item: DiagnosticCase) {
        if let index = diagnosticCases.firstIndex(where: { $0.id == item.id }) {
            guard diagnosticCases[index].revision <= item.revision else { return }
            diagnosticCases.remove(at: index)
        }
        diagnosticCases.insert(item, at: 0)
        caseLibraryRevision += 1
    }

    private func beginCaseAction() -> Bool {
        guard !caseCaptureInProgress else { return false }
        caseCaptureInProgress = true
        caseStatusMessage = nil
        return true
    }

    func createDiagnosticCase(title: String, symptom: String) async {
        guard beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        let symptom = symptom.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !symptom.isEmpty else { caseStatusMessage = CaseCopy.text("work.symptom"); return }
        do {
            let item = try await caseArchive.save(DiagnosticCase(title: title.isEmpty ? String(symptom.prefix(80)) : title, symptom: symptom))
            showCase(item)
            selectedCaseID = item.id
        } catch { caseStatusMessage = L10n.error(error) }
    }

    func addCaseNote(caseID: UUID, text: String) async {
        guard beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        do { showCase(try await caseArchive.addNote(DiagnosticCaseNote(text: note), to: caseID)) }
        catch { caseStatusMessage = L10n.error(error) }
    }

    func setCaseOutcome(caseID: UUID, text: String) async {
        guard let item = diagnosticCases.first(where: { $0.id == caseID }), beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        do { showCase(try await caseArchive.setOutcome(text.trimmingCharacters(in: .whitespacesAndNewlines), for: caseID, expectedRevision: item.revision)) }
        catch { caseStatusMessage = L10n.error(error) }
    }

    func exportDiagnosticCase(caseID: UUID, to url: URL, includeIdentifiers: Bool = false) async {
        guard beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        do {
            let item = try await caseArchive.load(id: caseID)
            guard !item.visits.isEmpty else { caseStatusMessage = CaseCopy.text("work.visitFirst"); return }
            try await DiagnosticCaseHandoff.writeAsync(item, to: url, includeIdentifiers: includeIdentifiers)
        } catch { caseStatusMessage = L10n.error(error) }
    }

    private var caseOrigin: DiagnosticCaseOrigin {
        isReplay ? .replay : (status.isDemo ? .simulation : .vehicle)
    }

    func caseNeedsIdentityConfirmation(caseID: UUID) -> Bool {
        guard status.isConnected, let item = diagnosticCases.first(where: { $0.id == caseID }),
              !item.visits.isEmpty, item.visits.allSatisfy({ $0.origin == caseOrigin }) else { return false }
        return vehicle.vin == nil || item.visits.contains { $0.snapshot.identity.vin == nil }
    }

    func captureCaseVisit(caseID: UUID, label: String, confirmVehicle: Bool = false) async {
        guard beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        guard status.isConnected else { caseStatusMessage = CaseCopy.text("work.connect"); return }
        let token = caseConnectionID
        do {
            let item = try await caseArchive.load(id: caseID)
            guard status.isConnected, token == caseConnectionID else { throw TransportError.disconnected }
            guard item.exampleVersion == nil else { caseStatusMessage = CaseCopy.text("work.example"); return }
            guard item.visits.allSatisfy({ $0.origin == caseOrigin }) else { throw DiagnosticCaseArchiveError.sourceMismatch }
            if let vin = vehicle.vin, item.visits.compactMap({ $0.snapshot.identity.vin }).contains(where: { $0.caseInsensitiveCompare(vin) != .orderedSame }) {
                throw DiagnosticCaseArchiveError.identityMismatch
            }
            let now = Date()
            let snapshot = VehicleSnapshot(identity: VehicleIdentity(vin: vehicle.vin, protocolName: vehicle.protocolName, adapterName: vehicle.adapterName,
                ecuAddresses: vehicle.ecuAddresses, information: vehicle.information), supportedPIDs: supportedPIDs, readings: rawReadings, timestamp: now)
            var visit = DiagnosticCaseVisit(capturedAt: now, label: label, origin: caseOrigin,
                vehicleName: caseVehicleName, identityOrigin: caseIdentityOrigin, snapshot: snapshot)
            visit.trace = caseTrace(from: now.addingTimeInterval(-30), through: now,
                pids: Set((trackedMetrics + [selectedMetric]).map(\.pid)).union(CaseLeanGuideWindow.supportedPIDs)
                    .union(CaseGuideLibrary.evidencePIDs))
            visit.monitorDiscovery = monitorDiscovery
            visit.monitorResults = monitorResults
            visit.monitorDiscoveryReadAt = monitorDiscoveryReadAt
            visit.monitorResultsReadAt = monitorResultsReadAt
            visit.moduleScan = moduleScan
            visit.connectionID = token
            visit.recordingID = caseRecordingID
            if let previous = item.visits.last, previous.connectionID != token {
                visit.markers.append(DiagnosticCaseMarker(timestamp: connectionStartedAt ?? now, label: CaseCopy.text("work.newConnection")))
            }
            let (events, continuation) = AsyncStream<CaseAcquisitionEvent>.makeStream()
            let read = CaseVisitAcquisition(visit: visit, events: continuation)
            caseAcquisition = read
            defer {
                if caseAcquisition === read { caseAcquisition = nil }
                if pendingCaseScanID == visit.id { pendingCaseScanID = nil }
                continuation.finish()
            }
#if DEBUG
            if status == .demo { captureDemoCase(read, at: now) }
            else { pendingCaseScanID = visit.id }
#else
            pendingCaseScanID = visit.id
#endif

            for await event in events {
                switch event {
                case .scan(let captured):
                    showCase(try await caseArchive.appendVisit(captured, to: caseID, confirmedSameVehicle: confirmVehicle))
                case .freeze(let result, let failure):
                    showCase(try await caseArchive.finishFreeze(caseID: caseID, visitID: visit.id, result: result, error: failure))
                case .aborted(let message):
                    caseStatusMessage = message
                }
            }
        } catch { caseStatusMessage = L10n.error(error) }
    }

    private var caseVehicleName: String {
        if selectedProfileOrigin == .vin && vehicle.vin == nil { return CaseCopy.text("work.vehicle") }
        if let selectedCatalogVehicle { return "\(selectedCatalogVehicle.make) \(selectedCatalogVehicle.model)" }
        // The dashboard may use a VIN suffix for display; keep it out of shareable labels.
        if let vin = vehicle.vin, vehicle.name.hasSuffix(String(vin.suffix(6))) {
            return CaseCopy.text("work.vehicle")
        }
        return vehicle.name
    }

    private var caseIdentityOrigin: String {
        if selectedProfileOrigin == .vin && vehicle.vin == nil { return "unidentified" }
        return selectedProfileOrigin?.rawValue ?? (vehicle.vin == nil ? "unidentified" : "vin")
    }

#if DEBUG
    private func captureDemoCase(_ read: CaseVisitAcquisition, at now: Date) {
        refreshDemoDiagnostics(at: now)
        var snapshot = read.visit.snapshot
        snapshot.diagnosticsScannedAt = now
        snapshot.diagnosticCoverage = diagnosticCoverage
        snapshot.readinessCoverage = readinessCoverage
        snapshot.monitors = readinessCoverage.flatMap(\.monitors)
        snapshot.reportedDTCCount = reportedDTCCount
        snapshot.milOn = milOn
        snapshot.codes = faults.compactMap {
            guard let status = DiagnosticStatus(rawValue: $0.status.lowercased()) else { return nil }
            return DiagnosticCode(code: $0.code, status: status, ecu: $0.ecu)
        }
        caseScanReceived(read.visit.id, snapshot: snapshot)
        let state: FreezeFrameState = supportedPIDs.contains(1) ? .empty : .unavailable
        caseFreezeReceived(read.visit.id, result: FreezeFrameResult(state: state, timestamp: now))
    }

#endif

    func caseScanReceived(_ id: UUID, snapshot: VehicleSnapshot) {
        guard let read = caseAcquisition, read.visit.id == id, !read.emittedScan else { return }
        read.visit.snapshot = snapshot
        read.visit.vehicleName = caseVehicleName
        read.visit.identityOrigin = caseIdentityOrigin
        read.visit.freezeFramePending = true
        read.visit.captureReferences()
        read.emitScan()
    }

    func casePartialScanReceived(_ id: UUID, snapshot: VehicleSnapshot, error: any Error) {
        guard let read = caseAcquisition, read.visit.id == id, !read.emittedScan else { return }
        read.visit.snapshot = snapshot
        read.visit.vehicleName = caseVehicleName
        read.visit.identityOrigin = caseIdentityOrigin
        read.visit.captureReferences()
        caseScanFailed(id, error: error)
    }

    func caseFreezeReceived(_ id: UUID, result: FreezeFrameResult) {
        guard let read = caseAcquisition, read.visit.id == id, read.emittedScan else { return }
        read.events.yield(.freeze(result, failure: nil))
        read.events.finish()
    }

    func caseFreezeFailed(_ id: UUID, error: any Error) {
        guard let read = caseAcquisition, read.visit.id == id else { return }
        read.events.yield(.freeze(nil, failure: CaseCopy.format("work.freezeFailed", L10n.error(error))))
        read.events.finish()
    }

    func caseScanFailed(_ id: UUID, error: any Error) {
        guard let read = caseAcquisition, read.visit.id == id else { return }
        if read.emittedScan {
            caseFreezeFailed(id, error: error)
        } else {
            read.visit.errors.append(CaseCopy.format("work.scanFailed", L10n.error(error)))
            read.emitScan()
            read.events.finish()
        }
    }

    func abortUnverifiedCaseVisit(_ id: UUID, error: any Error) {
        guard let read = caseAcquisition, read.visit.id == id else { return }
        read.events.yield(.aborted(L10n.error(error)))
        read.events.finish()
        caseAcquisition = nil
    }

    func failActiveCaseCapture(_ error: any Error) {
        pendingCaseScanID = nil
        guard let read = caseAcquisition else { return }
        if read.emittedScan { caseFreezeFailed(read.visit.id, error: error) }
        else { abortUnverifiedCaseVisit(read.visit.id, error: error) }
    }

    func canCaptureLeanWindow(caseID: UUID, visitID: UUID) -> Bool {
        guard status.isConnected, !isPaused,
              let visit = diagnosticCases.first(where: { $0.id == caseID })?.visits.last,
              visit.id == visitID, visit.connectionID == caseConnectionID, visit.origin == caseOrigin else { return false }
        if let stored = visit.snapshot.identity.vin, let current = vehicle.vin {
            return stored.caseInsensitiveCompare(current) == .orderedSame
        }
        return true
    }

    var caseAcquisitionPriorities: [TelemetryMetric] {
        guard selectedPage == .cases, let id = selectedCaseID,
              let visit = diagnosticCases.first(where: { $0.id == id })?.visits.last,
              canCaptureLeanWindow(caseID: id, visitID: visit.id),
              visit.snapshot.codes.contains(where: { $0.code == "P0171" }) ||
                visit.freezeFrame?.frames.contains(where: { $0.triggerCode == "P0171" }) == true else { return [] }
        return [0x06, 0x07, 0x0C, 0x04, 0x05, 0x0D].compactMap { TelemetryMetric(pid: $0) }
    }

    func captureLeanWindow(caseID: UUID, visitID: UUID, condition: CaseLeanCondition, ecu: String,
                           prerequisitesConfirmed: Bool = false, engineApplicabilityConfirmed: Bool = false) async {
        guard beginCaseAction() else { return }
        defer { caseCaptureInProgress = false }
        guard prerequisitesConfirmed else { caseStatusMessage = CaseCopy.text("work.confirmGuide"); return }
        guard canCaptureLeanWindow(caseID: caseID, visitID: visitID),
              let visit = diagnosticCases.first(where: { $0.id == caseID })?.visits.last,
              CaseLeanGuideWindow.isApplicable(visit: visit, ecu: ecu, engineApplicabilityConfirmed: engineApplicabilityConfirmed)
        else { caseStatusMessage = CaseCopy.text("work.visitFirst"); return }
        let end = Date()
        let start = max(end.addingTimeInterval(-CaseLeanGuideWindow.captureDuration), connectionStartedAt ?? end)
        let samples = caseTrace(from: start, through: end, pids: CaseLeanGuideWindow.supportedPIDs, ecu: ecu)
        guard !samples.isEmpty else { caseStatusMessage = CaseCopy.text("work.noSamples"); return }
        let window = CaseLeanGuideWindow(condition: condition, ecu: ecu, startedAt: start, endedAt: end,
            measurements: samples, prerequisitesConfirmed: prerequisitesConfirmed, engineApplicabilityConfirmed: engineApplicabilityConfirmed)
        do { showCase(try await caseArchive.appendLeanWindow(caseID: caseID, visitID: visitID, window: window)) }
        catch { caseStatusMessage = L10n.error(error) }
    }

    private func caseTrace(from start: Date, through end: Date, pids: Set<UInt8>, ecu: String? = nil) -> [RecordedMeasurement] {
        var result: [RecordedMeasurement] = []
        for (key, samples) in signalHistory {
            guard let separator = key.lastIndex(of: ":"), let pid = UInt8(key[key.index(after: separator)...]),
                  pids.contains(pid), let metric = TelemetryMetric(pid: pid) else { continue }
            let address = String(key[..<separator])
            guard ecu == nil || ecu == address else { continue }
            for sample in samples where sample.timestamp >= start && sample.timestamp <= end && sample.value.isFinite {
                result.append(RecordedMeasurement(pid: pid, name: metric.definition.name, value: sample.value,
                    unit: metric.definition.unit, ecu: address, timestamp: sample.timestamp))
            }
        }
        return result.sorted { ($0.timestamp, $0.ecu, $0.pid) < ($1.timestamp, $1.ecu, $1.pid) }
    }
}
