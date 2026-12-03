import ApexCore
import Foundation

/// A portable report containing its own styles, plots, and original evidence.
@MainActor
enum DiagnosticCaseHandoff {
    static func write(_ diagnosticCase: DiagnosticCase, to destination: URL,
                      language: AppLanguage = L10n.language, includeIdentifiers: Bool = false) throws {
        let report = try html(for: diagnosticCase, language: language, includeIdentifiers: includeIdentifiers)
        try Data(report.utf8).write(to: destination, options: [.atomic])
    }

    static func html(for diagnosticCase: DiagnosticCase, language: AppLanguage = L10n.language,
                     includeIdentifiers: Bool = false) throws -> String {
        let exported = try diagnosticCase.redactedForExport(includeIdentifiers: includeIdentifiers)
        return try render(exported, comparison: comparison(for: diagnosticCase, shared: exported),
                          language: language, includeIdentifiers: includeIdentifiers)
    }

    /// Privacy is applied to an immutable copy before rendering and disk access leave the UI actor.
    static func writeAsync(_ diagnosticCase: DiagnosticCase, to destination: URL,
                           language: AppLanguage = L10n.language, includeIdentifiers: Bool = false) async throws {
        try Task.checkCancellation()
        let exported = try diagnosticCase.redactedForExport(includeIdentifiers: includeIdentifiers)
        let changes = comparison(for: diagnosticCase, shared: exported)
        let writer = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let report = try render(exported, comparison: changes, language: language, includeIdentifiers: includeIdentifiers)
            try Task.checkCancellation()
            try Data(report.utf8).write(to: destination, options: [.atomic])
        }
        try await withTaskCancellationHandler {
            try await writer.value
        } onCancel: {
            writer.cancel()
        }
    }

    nonisolated private static func render(_ diagnosticCase: DiagnosticCase, comparison: DiagnosticCaseComparison?,
                                          language: AppLanguage, includeIdentifiers: Bool) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let evidence = try encoder.encode(diagnosticCase)
        return CaseHandoffRenderer(language: language).document(diagnosticCase, encodedEvidence: evidence.base64EncodedString(),
                                                              includeIdentifiers: includeIdentifiers, comparison: comparison)
    }

    nonisolated private static func comparison(for diagnosticCase: DiagnosticCase, shared: DiagnosticCase) -> DiagnosticCaseComparison? {
        let visits = diagnosticCase.visits
        let sharedVisits = shared.visits
        if visits.count > 1, let first = visits.first, let last = visits.last {
            let identityCheck = DiagnosticCaseComparison(baseline: first, followUp: last,
                                                        confirmedSameVehicle: last.sameVehicleConfirmed)
            if identityCheck.identity == .sameVehicle, let sharedFirst = sharedVisits.first, let sharedLast = sharedVisits.last {
                return DiagnosticCaseComparison(baseline: sharedFirst, followUp: sharedLast,
                                                confirmedSameVehicle: true)
            } else {
                return identityCheck
            }
        }
        return nil
    }
}

private struct CaseHandoffRenderer {
    let language: AppLanguage

    private func text(_ key: String) -> String {
        L10n.text(key, table: "CaseHandoff", language: language)
    }

    private func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func date(_ value: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: value)
    }

    private func number(_ value: Double) -> String {
        guard value.isFinite else { return text("unknown") }
        return value.formatted(.number.precision(.fractionLength(0...3))
            .locale(language.locale))
    }

    private func field(_ label: String, _ value: String) -> String {
        "<div><dt>\(escaped(text(label)))</dt><dd>\(escaped(value))</dd></div>"
    }

    private func summaryText(_ value: String, screenLimit: Int, printLimit: Int) -> String {
        func shortened(_ source: String, limit: Int) -> String {
            let content = escaped(String(source.prefix(limit)))
            return source.count > limit ? content + "… <span class=muted>\(escaped(text("summaryLimit")))</span>" : content
        }
        let printable = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "<span class=screen-only>\(shortened(value, limit: screenLimit))</span><span class=print-only>\(shortened(printable, limit: printLimit))</span>"
    }

    private func table(_ headings: [String], rows: [[String]]) -> String {
        guard !rows.isEmpty else { return "<p class=muted>\(escaped(text("none")))</p>" }
        let header = headings.map { "<th scope=col>\(escaped(text($0)))</th>" }.joined()
        let body = rows.map { row in "<tr>" + row.map { "<td>\(escaped($0))</td>" }.joined() + "</tr>" }.joined()
        return "<div class=table-wrap><table><thead><tr>\(header)</tr></thead><tbody>\(body)</tbody></table></div>"
    }

    func document(_ diagnosticCase: DiagnosticCase, encodedEvidence: String,
                  includeIdentifiers: Bool, comparison: DiagnosticCaseComparison?) -> String {
        let visits = diagnosticCase.visits
        let latest = visits.last
        let facts = field("case", diagnosticCase.id.uuidString)
            + field("created", date(diagnosticCase.createdAt))
            + field("updated", date(diagnosticCase.updatedAt))
            + field("vehicle", latest?.vehicleName ?? text("unknown"))
            + field("source", latest.map { text("origin." + $0.origin.rawValue) } ?? text("unknown"))
            + field("identity", latest?.identityOrigin ?? text("unknown"))
        let notes = diagnosticCase.notes.map {
            "<li><time>\(escaped(date($0.createdAt)))</time><p class=preserve>\(escaped($0.text))</p></li>"
        }.joined()
        let visitDetails = visits.enumerated().map { index, visit in
            visitSection(visit, index: index + 1)
        }.joined()
        let summary = latest.map(summarySection) ?? "<p>\(escaped(text("noScan")))</p>"
        let changes = comparisonSection(comparison, compact: true)
        let outcome = diagnosticCase.outcome.isEmpty ? "" : "<h2>\(escaped(text("outcome")))</h2><p class=preserve>\(summaryText(diagnosticCase.outcome, screenLimit: 400, printLimit: 140))</p>"
        let fullOutcome = diagnosticCase.outcome.isEmpty ? "" : "<h3>\(escaped(text("outcome")))</h3><p class=preserve>\(escaped(diagnosticCase.outcome))</p>"
        let privacy = text(includeIdentifiers ? "identifiersIncluded" : "identifiersOmitted")
        return """
        <!doctype html>
        <html lang="\(language.rawValue)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
        <title>\(escaped(diagnosticCase.title)) · OBDVektor</title><style>\(Self.styles)</style></head>
        <body><main>
        <section class=summary>
        <header><p class=brand>OBDVEKTOR</p><p>\(escaped(text("report")))</p></header>
        <h1>\(summaryText(diagnosticCase.title, screenLimit: 200, printLimit: 85))</h1>
        <dl class=facts>\(facts)</dl>
        <h2>\(escaped(text("symptom")))</h2><p class=preserve>\(summaryText(diagnosticCase.symptom, screenLimit: 600, printLimit: 220))</p>
        <h2>\(escaped(text("latest")))</h2>\(summary)
        \(changes)
        \(outcome)
        <p class=muted>\(escaped(text("coverageMeaning")))</p>
        <p class=muted>\(escaped(privacy))</p>
        <p class=\"muted print-only\">\(escaped(text("printSummary")))</p>
        </section>
        <section class=supporting><h2>\(escaped(text("evidence")))</h2>
        <h3>\(escaped(text("symptom")))</h3><p class=preserve>\(escaped(diagnosticCase.symptom))</p>
        \(fullOutcome)\(comparisonSection(comparison, compact: false))\(visitDetails)</section>
        <section><h2>\(escaped(text("notes")))</h2>\(notes.isEmpty ? "<p class=muted>\(escaped(text("none")))</p>" : "<ol class=notes>\(notes)</ol>")</section>
        <section class=machine><h2>\(escaped(text("originalEvidence")))</h2>
        <p>\(escaped(text("offline")))</p>
        <a download="OBDVektor-case-\(diagnosticCase.id.uuidString).json" href="data:application/json;base64,\(encodedEvidence)">\(escaped(text("download")))</a>
        </section>
        <footer>OBDVektor · \(escaped(text("timestampMeaning")))</footer>
        </main></body></html>
        """
    }

    private func summarySection(_ visit: DiagnosticCaseVisit) -> String {
        let snapshot = visit.snapshot
        let attempted = snapshot.diagnosticCoverage.filter { $0.service.status != nil }
        let answered = attempted.filter { $0.state == .success }.count
        let scanTime = snapshot.diagnosticsScannedAt.map(date) ?? text("unknown")
        var result = "<p>\(escaped(text("scanTime"))) <time>\(escaped(scanTime))</time> · \(answered) / \(attempted.count) \(escaped(text("servicesAnswered")))</p>"
        result += "<div class=summary-faults>\(faultTable(Array(snapshot.codes.prefix(6)), visit: visit))</div>"
        if snapshot.codes.count > 3 { result += "<p class=\"muted print-only\">\(escaped(text("summaryLimit")))</p>" }
        if snapshot.codes.count > 6 { result += "<p class=\"muted screen-only\">\(escaped(text("summaryLimit")))</p>" }
        if attempted.isEmpty { result += "<p class=attention>\(escaped(text("noCoverage")))</p>" }
        if attempted.contains(where: { $0.state == .noResponse }) {
            result += "<p class=attention>\(escaped(text("partialCoverage")))</p>"
        }
        let monitors = snapshot.readinessCoverage.filter { $0.state == .success }.flatMap(\.monitors)
        if monitors.isEmpty {
            result += "<p>\(escaped(text("readinessUnknown")))</p>"
        } else {
            result += "<p>\(escaped(text("answeredReadiness"))) · \(monitors.filter(\.complete).count) / \(monitors.count) \(escaped(text("ready")))</p>"
        }
        if let firstError = visit.errors.first {
            result += "<ul class=\"attention screen-only\">" + visit.errors.map { "<li>\(escaped($0))</li>" }.joined() + "</ul>"
            let detail = firstError.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            result += "<p class=\"attention print-only\">\(escaped(String(detail.prefix(180))))\(detail.count > 180 || visit.errors.count > 1 ? "…" : "")</p>"
        }
        result += "<h2>\(escaped(text("nextCheck")))</h2><p>\(escaped(text(attempted.isEmpty || attempted.contains(where: { $0.state == .noResponse }) ? "nextCheck.coverage" : "nextCheck.compare")))</p>"
        return result
    }

    private func faultTable(_ faults: [DiagnosticCode], visit: DiagnosticCaseVisit) -> String {
        table(["code", "status", "ecu", "description"], rows: faults.map {
            [$0.code, text("status." + $0.status.rawValue), $0.ecu,
             visit.faultTitle(code: $0.code, language: language)]
        })
    }

    private func comparisonSection(_ comparison: DiagnosticCaseComparison?, compact: Bool) -> String {
        guard let comparison else { return "" }
        guard comparison.identity == .sameVehicle else {
            return "<h2>\(escaped(text("changes")))</h2><p class=attention>\(escaped(text("identity." + comparison.identity.rawValue)))</p>"
        }
        let faults = compact ? Array(comparison.faultChanges.prefix(6)) : comparison.faultChanges
        let rows = faults.map { finding in
            [finding.code, text("status." + finding.status.rawValue), finding.ecu,
             text("change." + finding.state.rawValue)]
        }
        let changedReadiness = comparison.readinessChanges.filter { $0.state != .unchangedComplete && $0.state != .unchangedIncomplete }
        let monitors = compact ? Array(changedReadiness.prefix(4)) : comparison.readinessChanges
        let readiness = monitors.map {
            [$0.ecu, L10n.text($0.name, language: language), text("readiness." + $0.state.rawValue)]
        }
        let omission = compact && (comparison.faultChanges.count > 6 || changedReadiness.count > 4)
            ? "<p class=\"muted screen-only\">\(escaped(text("summaryLimit")))</p>" : ""
        let printOmission = compact && (comparison.faultChanges.count > 3 || changedReadiness.count > 2)
            ? "<p class=\"muted print-only\">\(escaped(text("summaryLimit")))</p>" : ""
        let faultsClass = compact ? "summary-changes" : "all-changes"
        let readinessClass = compact ? "summary-readiness" : "all-readiness"
        return "<h2>\(escaped(text("changes")))</h2><div class=\(faultsClass)>" + table(["code", "status", "ecu", "change"], rows: rows)
            + "</div>" + (readiness.isEmpty ? "" : "<div class=\(readinessClass)>" + table(["ecu", "monitor", "change"], rows: readiness) + "</div>")
            + omission + printOmission
    }

    private func visitSection(_ visit: DiagnosticCaseVisit, index: Int) -> String {
        let snapshot = visit.snapshot
        let coverage = snapshot.diagnosticCoverage.map {
            [$0.ecu, $0.service.rawValue, text("availability." + $0.state.rawValue), date($0.lastAttemptAt),
             $0.lastSuccessAt.map(date) ?? text("unknown")]
        }
        let readiness = snapshot.readinessCoverage.flatMap { status in
            status.monitors.map {
                [$0.ecu, L10n.text($0.name, language: language), text($0.complete ? "ready" : "incomplete"),
                 status.lastSuccessAt.map(date) ?? text("unknown")]
            }
        }
        let information = snapshot.identity.information.map { [$0.ecu, L10n.text($0.name, language: language), $0.value] }
        let markers = visit.markers.map { [date($0.timestamp), $0.label] }
        let measurements = snapshot.readings.map {
            [$0.ecu, String(format: "%02X", $0.definition.id), $0.definition.name(in: language),
             number($0.value), $0.definition.unit(in: language), date($0.timestamp)]
        }
        let fields = field("source", text("origin." + visit.origin.rawValue))
            + field("retrieved", date(visit.capturedAt))
            + field("adapter", snapshot.identity.adapterName)
            + field("protocol", snapshot.identity.protocolName)
            + field("vin", snapshot.identity.vin ?? text("unknown"))
            + field("decoderVersion", visit.decoderVersion)
            + field("guidanceVersion", visit.guidanceVersion)
            + field("contentVersion", visit.contentVersion ?? text("unknown"))
        return """
        <article class=visit><h3>\(index). \(escaped(visit.label))</h3><dl class=facts>\(fields)</dl>
        <h4>\(escaped(text("faults")))</h4>\(faultTable(snapshot.codes, visit: visit))\(referenceSection(visit))
        <h4>\(escaped(text("coverage")))</h4>\(table(["ecu", "service", "availability", "attempted", "succeeded"], rows: coverage))
        <h4>\(escaped(text("readiness")))</h4>\(table(["ecu", "monitor", "status", "succeeded"], rows: readiness))
        \(freezeFrameSection(visit))
        \(monitorSection(visit))
        \(moduleScanSection(visit))
        <h4>\(escaped(text("vehicleInformation")))</h4>\(table(["ecu", "kind", "value"], rows: information))
        <h4>\(escaped(text("markers")))</h4>\(table(["time", "description"], rows: markers))
        \(CaseGuideReport.section(visit, language: language))
        \(leanGuideSection(visit))
        <h4>\(escaped(text("currentMeasurements")))</h4>\(table(["ecu", "pid", "signal", "value", "unit", "time"], rows: measurements))
        <h4>\(escaped(text("traces")))</h4>\(traceSection(visit.trace))
        \(visit.errors.isEmpty ? "" : "<h4>\(escaped(text("captureErrors")))</h4><ul>" + visit.errors.map { "<li>\(escaped($0))</li>" }.joined() + "</ul>")
        </article>
        """
    }

    private func leanGuideSection(_ visit: DiagnosticCaseVisit) -> String {
        guard !visit.leanWindows.isEmpty else { return "" }
        var result = "<h4>\(escaped(text("guidedCheck")))</h4>"
        result += "<p>\(escaped(L10n.text("applicability", table: "LeanGuide", language: language)))</p>"
        for window in visit.leanWindows {
            let condition = L10n.text("condition." + window.condition.rawValue, table: "LeanGuide", language: language)
            let confirmation = text(window.prerequisitesConfirmed ? "prerequisitesConfirmed" : "prerequisitesUnconfirmed")
            let applicability = CaseLeanGuideWindow.applicability(visit: visit, ecu: window.ecu)
            let scope = L10n.text("applicability." + applicability.rawValue, table: "LeanGuide", language: language)
            let engineConfirmation = text(window.engineApplicabilityConfirmed ? "engineApplicabilityConfirmed" : "engineApplicabilityUnconfirmed")
            result += "<h5>\(escaped(condition)) · \(escaped(window.ecu))</h5><p>\(escaped(date(window.startedAt))) — \(escaped(date(window.endedAt)))</p><p>\(escaped(scope))</p><p>\(escaped(engineConfirmation))</p><p>\(escaped(confirmation))</p>"
            let rows = CaseLeanGuideWindow.supportedPIDs.sorted().compactMap { pid -> [String]? in
                let summary = window.summary(pid: pid)
                guard let mean = summary.mean, let minimum = summary.minimum, let maximum = summary.maximum,
                      let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else { return nil }
                return [L10n.text(definition.name, language: language), number(minimum), number(mean), number(maximum), definition.unit,
                        String(window.samples(pid: pid).count)]
            }
            result += table(["signal", "minimum", "mean", "maximum", "unit", "sampleCount"], rows: rows)
            result += "<details><summary>\(escaped(text("inspectSamples")))</summary>\(traceSection(window.measurements))</details>"
        }
        return result
    }

    private func referenceSection(_ visit: DiagnosticCaseVisit) -> String {
        let links = visit.faultReferences.flatMap { reference in
            reference.sources.filter { $0.scheme == "https" }.map {
                "<li>\(escaped(reference.code)) · <a href=\"\(escaped($0.absoluteString))\">\(escaped($0.absoluteString))</a></li>"
            }
        }.joined()
        guard !links.isEmpty else { return "" }
        return "<p>\(escaped(text("references")))</p><ul>\(links)</ul>"
    }

    private func freezeFrameSection(_ visit: DiagnosticCaseVisit) -> String {
        let heading = "<h4>\(escaped(text("freezeFrame")))</h4>"
        guard let result = visit.freezeFrame else {
            let state = visit.freezeFrameError ?? text(visit.freezeFramePending ? "freeze.pending" : "notRequested")
            return heading + "<p>\(escaped(state))</p>"
        }
        var content = "<p>\(escaped(text("freeze." + result.state.rawValue))) · \(escaped(text("retrieved"))) \(escaped(date(result.timestamp)))</p>"
        if !result.frames.isEmpty { content += "<p class=muted>\(escaped(text("freezeTime")))</p>" }
        for frame in result.frames {
            content += "<p>\(escaped(frame.ecu)) · \(escaped(frame.triggerCode))</p>"
            let fuel = frame.fuelSystems.map { ["03", String(format: L10n.text("fuel.system", table: "DiagnosticsDesk", language: language), $0.system), $0.description(in: language), ""] }
            content += table(["pid", "signal", "value", "unit"], rows: fuel + frame.readings.map {
                [String(format: "%02X", $0.definition.id), $0.definition.name(in: language), number($0.value), $0.definition.unit(in: language)]
            })
        }
        return heading + content
    }

    private func monitorSection(_ visit: DiagnosticCaseVisit) -> String {
        let rows = visit.monitorResults.map { result in
            let verdict = result.passed.map { text($0 ? "passed" : "failed") } ?? text("unknown")
            return [result.ecu, String(format: "%02X / %02X", result.mid, result.testID),
                    String(result.rawValue), String(result.rawMinimum), String(result.rawMaximum), verdict]
        }
        let state = visit.monitorDiscovery.map { text("discovery." + $0.state.rawValue) } ?? text("notRequested")
        let times = field("monitorDiscoveryReadAt", visit.monitorDiscoveryReadAt.map(date) ?? text("unknown"))
            + field("monitorResultsReadAt", visit.monitorResultsReadAt.map(date) ?? text("unknown"))
        return "<h4>\(escaped(text("monitorTests")))</h4><p>\(escaped(state))</p>"
            + "<dl class=facts>\(times)</dl><p class=muted>\(escaped(text("monitorTimeMeaning")))</p>"
            + table(["ecu", "test", "rawValue", "rawMin", "rawMax", "result"], rows: rows)
    }

    /// The all-module scan saved with the visit. Serial numbers and the VIN record are left out.
    private func moduleScanSection(_ visit: DiagnosticCaseVisit) -> String {
        guard let scan = visit.moduleScan else {
            return "<h4>\(escaped(text("moduleScan")))</h4><p class=muted>\(escaped(text("moduleScanNone")))</p>"
        }
        func report(_ key: String) -> String { L10n.text(key, table: "ScanReport", language: language) }
        let rows = scan.modules.map { module -> [String] in
            let memory: String
            switch module.faultMemory {
            case .read: memory = module.codes.isEmpty ? report("memory.empty") : module.codes.map(\.display).joined(separator: ", ")
            case .unsupported: memory = report("memory.unsupported")
            case .refused: memory = report("memory.refused")
            case .noResponse: memory = report("memory.noResponse")
            }
            let identity = [0xF187, 0xF189].compactMap { did in module.record(UInt16(did)).map { $0.text ?? $0.hex } }.joined(separator: " · ")
            return [module.record(0xF197)?.text ?? report("module.unnamed"), "\(module.requestAddress) → \(module.responseID)", identity, memory]
        }
        let note = scan.isComplete ? "" : "<p class=muted>\(escaped(text("moduleScanIncomplete")))</p>"
        return "<h4>\(escaped(text("moduleScan")))</h4><dl class=facts>\(field("moduleScanReadAt", date(scan.completedAt)))</dl>\(note)"
            + table(["moduleName", "moduleAddress", "moduleIdentity", "moduleFaults"], rows: rows)
    }

    private func traceSection(_ measurements: [RecordedMeasurement]) -> String {
        let finite = measurements.filter { $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }
        let groups = Dictionary(grouping: finite) { "\($0.ecu)|\($0.pid)|\($0.customSensorID?.uuidString ?? "")|\($0.unit)" }
        guard !groups.isEmpty else { return "<p class=muted>\(escaped(text("none")))</p>" }
        return groups.keys.sorted().compactMap { key -> String? in
            guard let samples = groups[key]?.sorted(by: { $0.timestamp < $1.timestamp }), let first = samples.first else { return nil }
            let values = samples.map(\.value)
            let title = "\(first.displayName(in: language)) · \(first.ecu) · \(first.channelID.displayUnit(in: language))"
            let summary = "\(samples.count) \(text("samples")) · \(text("minimum")) \(number(values.min()!)) · \(text("maximum")) \(number(values.max()!))"
            let rows = samples.prefix(1000).map { [date($0.timestamp), number($0.value)] }
            let omitted = samples.count > 1000 ? "<p>\(escaped(text("tableLimit")))</p>" : ""
            return "<section class=trace><h5>\(escaped(title))</h5><p>\(escaped(summary))</p>"
                + plot(samples, title: title)
                + "<details><summary>\(escaped(text("inspectSamples")))</summary>"
                + table(["time", "value"], rows: rows) + omitted + "</details></section>"
        }.joined()
    }

    private func plot(_ samples: [RecordedMeasurement], title: String) -> String {
        guard let first = samples.first, let last = samples.last else { return "" }
        let minimum = samples.map(\.value).min()!
        let maximum = samples.map(\.value).max()!
        let duration = max(0.001, last.timestamp.timeIntervalSince(first.timestamp))
        let span = max(0.001, maximum - minimum)
        let analysis = SessionSourceAnalysis(RecordingSignalStream(ecu: first.ecu, measurements: samples))
        let vertices = analysis.chartPoints(in: first.timestamp...last.timestamp)
        let segments = Dictionary(grouping: vertices, by: \.segment)
        let lines = segments.keys.sorted().map { key in
            let segment = segments[key, default: []]
            let points = segment.map { sample in
                let x = 12 + sample.timestamp.timeIntervalSince(first.timestamp) / duration * 716
                let y = 116 - (sample.value - minimum) / span * 104
                return String(format: "%.2f,%.2f", locale: Locale(identifier: "en_US_POSIX"), x, y)
            }.joined(separator: " ")
            if segment.count == 1, let point = points.split(separator: " ").first {
                let coordinate = point.split(separator: ",")
                return "<circle cx=\"\(coordinate[0])\" cy=\"\(coordinate[1])\" r=\"2\"/>"
            }
            return "<polyline points=\"\(points)\"/>"
        }.joined()
        return "<figure><svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 740 128\" role=img aria-label=\"\(escaped(title))\"><g fill=none stroke=\"#236452\" stroke-width=\"1.5\">\(lines)</g></svg><figcaption>\(escaped(date(first.timestamp))) — \(escaped(date(last.timestamp))) · \(escaped(text("plotMeaning")))</figcaption></figure>"
    }

    private static let styles = """
    :root{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;color:#18221f;background:#eef0ee;font-size:14px;line-height:1.5}
    *{box-sizing:border-box}body{margin:0}main{max-width:1000px;margin:32px auto;background:#fff;padding:44px 48px}
    header{display:flex;justify-content:space-between;border-bottom:2px solid #236452;margin-bottom:22px}header p{margin:0 0 12px}.brand{font-weight:800;letter-spacing:3px;color:#236452}
    h1{font-size:29px;line-height:1.2;margin:16px 0 24px}h2{font-size:19px;margin:25px 0 10px}h3{font-size:18px;margin:28px 0 12px}h4{font-size:15px;margin:20px 0 8px}h5{font-size:14px;margin:12px 0 0}
    p{margin:8px 0}.preserve{white-space:pre-wrap;overflow-wrap:anywhere}.print-only{display:none}.facts{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:13px 22px;margin:18px 0}dt{font-size:12px;color:#58665f}dd{margin:2px 0 0;overflow-wrap:anywhere}
    table{width:100%;border-collapse:collapse;font-size:12px}th{text-align:left;color:#53645b;font-weight:600;background:#f3f5f2}th,td{padding:7px 8px;border-bottom:1px solid #dfe5df;vertical-align:top;overflow-wrap:anywhere}.table-wrap{overflow-x:auto}.muted{color:#59675f;font-size:12px}.attention{padding:10px 12px;background:#fff3dc;border-left:3px solid #976c21}
    .supporting{border-top:1px solid #c9d4cd;margin-top:30px;padding-top:12px}.visit+.visit{border-top:1px solid #c9d4cd;margin-top:30px;padding-top:8px}.trace{break-inside:avoid}figure{margin:8px 0 18px}svg{display:block;width:100%;height:auto;background:#f7f9f7;border:1px solid #dfe5df}figcaption{font-size:10px;color:#59675f;margin-top:4px}details{margin:10px 0}summary{cursor:pointer;color:#236452}a{color:#236452}.notes{padding-left:22px}time{font-variant-numeric:tabular-nums}footer{margin-top:32px;padding-top:14px;border-top:1px solid #c9d4cd;color:#59675f;font-size:11px}
    @media(max-width:650px){main{margin:0;padding:24px 18px}.facts{grid-template-columns:repeat(2,minmax(0,1fr))}}
    @media print{
      @page{size:auto;margin:12mm}
      :root,body{background:#fff}body{font-size:8.5pt;line-height:1.35}main{max-width:none;padding:0;margin:0}
      main>section:not(.summary),footer,.screen-only{display:none}.print-only{display:inline}p.print-only{display:block}
      header{margin-bottom:9px}header p{margin-bottom:7px}h1{font-size:19pt;line-height:1.15;margin:10px 0 12px;overflow-wrap:anywhere}
      h2{font-size:10pt;margin:11px 0 4px;break-after:avoid}p{margin:4px 0}.facts{grid-template-columns:repeat(3,minmax(0,1fr));gap:4px 12px;margin:8px 0}
      dt{font-size:7pt}dd{font-size:8pt;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.muted{color:#46524b;font-size:7.5pt;line-height:1.3}
      table{font-size:8pt;table-layout:fixed}th,td{padding:3px 4px;line-height:1.3}tr{break-inside:avoid}thead{display:table-header-group}.table-wrap{overflow:visible}
      .summary-faults tbody tr:nth-child(n+4),.summary-changes tbody tr:nth-child(n+4),.summary-readiness tbody tr:nth-child(n+3){display:none}
      .summary-faults th:nth-child(1),.summary-changes th:nth-child(1){width:18%}.summary-faults th:nth-child(2),.summary-changes th:nth-child(2){width:18%}.summary-faults th:nth-child(3),.summary-changes th:nth-child(3){width:15%}
      .summary-faults td:nth-child(4),.summary-changes td:nth-child(4){white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.attention{padding:6px 8px;background:#fff;border:1px solid #976c21}
    }
    """
}
