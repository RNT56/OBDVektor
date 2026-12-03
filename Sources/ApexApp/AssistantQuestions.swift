import ApexCore
import Foundation

struct AssistantQuestionShortcut: Identifiable {
    let id: String
    let title: String
    let evidence: String
    let prompt: String
    var detailedSignal: AssistantDetailedSignal? = nil
}

struct AssistantQuestionEvidence {
    var faults: [VehicleFault] = []
    var readiness: [ReadinessItem] = []
    var readings: [MetricReading] = []
    var selectedPID: UInt8 = 0x0C
    var detailedOptions: [AssistantDetailedSignalOption] = []
    var freezeFrames: [FreezeFrameSnapshot] = []
    var monitorResults: [OnboardMonitorResult] = []
    var diagnosticCoverage: [ECUDiagnosticCoverage] = []

    @MainActor
    static func capture(_ store: Workbench) -> AssistantQuestionEvidence {
        AssistantQuestionEvidence(faults: store.faults, readiness: store.readiness,
            readings: store.rawReadings, selectedPID: store.selectedMetric.pid,
            detailedOptions: AssistantDetailedSignals.options(store),
            freezeFrames: store.freezeFrame?.frames ?? [], monitorResults: store.monitorResults,
            diagnosticCoverage: store.diagnosticCoverage)
    }
}

enum AssistantQuestions {
    /// Shortcuts quote available evidence and request interpretation from the chosen provider.
    static func shortcuts(_ data: AssistantQuestionEvidence) -> [AssistantQuestionShortcut] {
        var result: [AssistantQuestionShortcut] = []
        if !data.faults.isEmpty {
            let codes = data.faults.map { "\($0.code) · ECU \($0.ecu) · \($0.localizedStatus)" }.joined(separator: ", ")
            result.append(.init(id: "faults", title: AssistantCopy.text("question.faults.title"),
                evidence: AssistantCopy.format(data.faults.count == 1 ? "question.faults.evidenceSingle" : "question.faults.evidence", data.faults.count),
                prompt: AssistantCopy.format("question.faults.prompt", codes)))
        }
        if data.diagnosticCoverage.contains(where: { $0.state != .success }) {
            result.append(.init(id: "coverage", title: AssistantCopy.text("question.coverage.title"),
                evidence: AssistantCopy.format(data.diagnosticCoverage.count == 1 ? "question.coverage.evidenceSingle" : "question.coverage.evidence", data.diagnosticCoverage.count),
                prompt: AssistantCopy.text("question.coverage.prompt")))
        }
        let readings = data.readings.filter { $0.value.isFinite }.sorted {
            if ($0.definition.id == data.selectedPID) != ($1.definition.id == data.selectedPID) { return $0.definition.id == data.selectedPID }
            if $0.timestamp == $1.timestamp { return $0.id < $1.id }
            return $0.timestamp > $1.timestamp
        }
        if let reading = readings.first {
            let name = reading.definition.localizedName
            let value = L10n.number(reading.value, decimals: reading.definition.decimals) + " " + reading.definition.localizedUnit
            result.append(.init(id: "signal", title: AssistantCopy.format("question.signal.title", name),
                evidence: "\(value) · ECU \(reading.ecu)",
                prompt: AssistantCopy.format("question.signal.prompt", name, value, reading.ecu,
                                             L10n.date(reading.timestamp, timeStyle: .standard))))
        }
        let grouped = Dictionary(grouping: readings, by: { $0.definition.id })
        let comparisonPID = ([data.selectedPID] + grouped.keys.sorted()).first {
            Set((grouped[$0] ?? []).map(\.ecu)).count > 1
        }
        if let pid = comparisonPID, let group = grouped[pid], let reading = group.first {
            let ecus = Set(group.map(\.ecu)).sorted().joined(separator: ", ")
            let name = reading.definition.localizedName
            result.append(.init(id: "ecus", title: AssistantCopy.text("question.ecus.title"),
                evidence: "\(name) · ECU \(ecus)", prompt: AssistantCopy.format("question.ecus.prompt", name, ecus)))
        }
        if !data.readiness.isEmpty {
            let complete = data.readiness.filter(\.complete).count
            result.append(.init(id: "readiness", title: AssistantCopy.text("question.readiness.title"),
                evidence: AssistantCopy.format("question.readiness.evidence", complete, data.readiness.count),
                prompt: AssistantCopy.text("question.readiness.prompt")))
        }
        let timed = data.detailedOptions.filter { $0.sampleCount > 1 }
        if let option = timed.first(where: { $0.pid == data.selectedPID }) ?? timed.first {
            result.append(.init(id: "timing", title: AssistantCopy.text("question.timing.title"),
                evidence: option.label, prompt: AssistantCopy.format("question.timing.prompt", option.name, option.ecu),
                detailedSignal: option.selection))
        }
        if !data.freezeFrames.isEmpty {
            let codes = data.freezeFrames.map { "\($0.triggerCode) · ECU \($0.ecu)" }.joined(separator: ", ")
            result.append(.init(id: "freeze", title: AssistantCopy.text("question.freeze.title"),
                evidence: codes, prompt: AssistantCopy.format("question.freeze.prompt", codes)))
        }
        if !data.monitorResults.isEmpty {
            result.append(.init(id: "monitors", title: AssistantCopy.text("question.monitors.title"),
                evidence: AssistantCopy.format(data.monitorResults.count == 1 ? "question.monitors.evidenceSingle" : "question.monitors.evidence", data.monitorResults.count),
                prompt: AssistantCopy.text("question.monitors.prompt")))
        }
        return result
    }
}
