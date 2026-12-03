import ApexCore
import Foundation

enum InstalledFindingProvider: String, CaseIterable {
    case claude = "claude-code", codex
    var title: String { self == .claude ? "Claude Code" : "Codex CLI" }
}

enum InstalledFindingError: LocalizedError {
    case missingHelper, missingProvider, failed
    var errorDescription: String? {
        switch self {
        case .missingHelper: diagnosticText("finding.cli.helper")
        case .missingProvider: diagnosticText("finding.cli.missing")
        case .failed: diagnosticText("finding.cli.failed")
        }
    }
}

enum InstalledFindingRunner {
    static func run(input: Data, executable: URL) async throws -> Data {
        guard input.count <= 16_384 else { throw InstalledFindingError.failed }
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard fm.isExecutableFile(atPath: executable.path) else { throw InstalledFindingError.missingHelper }
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let inputURL = folder.appendingPathComponent("request")
            try input.write(to: inputURL)
            let request = try FileHandle(forReadingFrom: inputURL)
            defer { try? request.close() }
            let process = Process()
            process.executableURL = executable
            process.arguments = ["--workbench-explain"]
            process.currentDirectoryURL = folder
            process.standardInput = request
            let reply = Pipe()
            process.standardOutput = reply
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = try reply.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationReason == .exit else { throw InstalledFindingError.failed }
            if process.terminationStatus == 3 { throw InstalledFindingError.missingProvider }
            guard process.terminationStatus == 0, data.count <= 24_002 else { throw InstalledFindingError.failed }
            return data
        }.value
    }

    private struct Answer: Decodable {
        struct Cause: Decodable { let cause: String; let detail: String }
        let summary, severity, drive_advice, vehicle_notes, confidence: String
        let likely_causes: [Cause]
        let checks: [String]
    }

    @MainActor static func explanation(_ data: Data, vin: String?) throws -> FindingExplanation {
        let reply = try JSONDecoder().decode(Answer.self, from: data)
        let causes = reply.likely_causes.map { [$0.cause, $0.detail].filter { !$0.isEmpty }.joined(separator: " — ") }
        let result = FindingExplanation(summary: reply.summary, severity: reply.severity, drivingAdvice: reply.drive_advice,
                                        possibleCauses: causes, nextChecks: reply.checks,
                                        vehicleNotes: reply.vehicle_notes.isEmpty ? nil : reply.vehicle_notes, confidence: reply.confidence)
        let encoded = try JSONEncoder().encode(result)
        guard let safe = FindingExplanation.parse(String(decoding: encoded, as: UTF8.self), vin: vin) else { throw InstalledFindingError.failed }
        return safe
    }
}

extension Workbench {
    func explainFinding(_ fault: VehicleFault, with provider: InstalledFindingProvider) {
        guard !hideAI, installedFindingInProgress == nil, faults.contains(where: { $0.id == fault.id }) else { return }
        let key = explanationKey(fault)
        let token = caseConnectionID
        let bundle = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OBDVektor Portable.app")
        guard let binary = Bundle(url: bundle)?.executableURL else { presentDiagnosticError(InstalledFindingError.missingHelper); return }
        var context: [String: Any] = ["code": fault.code, "status": fault.status,
                                      "description": FaultReference.shared.title(code: fault.code) ?? fault.code,
                                      "other_codes": Array(Set(faults.filter { $0.code != fault.code }.map { $0.code + " (" + $0.status + ")" })).sorted()]
        if let milOn { context["check_engine_light"] = milOn }
        if let car = selectedCatalogVehicle {
            context["vehicle"] = ["year": car.year, "make": car.make, "model": car.model, "engine": car.engine,
                                  "drive": car.drive, "transmission": car.transmission] as [String: Any]
        } else if let car = vinIdentification?.matches.first, vinIdentification?.matches.count == 1 {
            var vehicle: [String: Any] = ["year": car.year]
            vehicle["make"] = car.make; vehicle["model"] = car.model; vehicle["engine"] = car.engine
            context["vehicle"] = vehicle
        }
        let input: [String: Any] = ["provider": provider.rawValue, "language": localeLanguage == .german ? "de" : "en", "finding": context]
        guard let data = try? JSONSerialization.data(withJSONObject: input) else { return }
        let jobID = UUID()
        installedFindingInProgress = jobID
        Task { [weak self] in
            defer { if self?.installedFindingInProgress == jobID { self?.installedFindingInProgress = nil } }
            do {
                let output = try await InstalledFindingRunner.run(input: data, executable: binary)
                guard let self, self.installedFindingInProgress == jobID, !self.hideAI, self.caseConnectionID == token,
                      self.explanationKey(fault) == key, self.faults.contains(where: { $0.id == fault.id }) else { return }
                self.saveExplanation(try InstalledFindingRunner.explanation(output, vin: self.vehicle.vin), key: key, model: provider.title)
            } catch {
                if let self, self.installedFindingInProgress == jobID, !self.hideAI, self.caseConnectionID == token {
                    self.presentDiagnosticError(error)
                }
            }
        }
    }
}
