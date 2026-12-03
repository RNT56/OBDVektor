import ApexCore
import Foundation

/// The guide results for the offline report, recomputed from the exported visit in the report language.
/// Manual ticks are not part of a saved visit, so the report lists the vehicle checks without a state.
enum CaseGuideReport {
    static func section(_ visit: DiagnosticCaseVisit, language: AppLanguage) -> String {
        let guides = CaseGuideLibrary.guides(for: visit)
        guard !guides.isEmpty else { return "" }
        var result = "<h4>\(escaped(GuideCopy.text("Guided checks", language: language)))</h4>"
        for guide in guides {
            for ecu in GuideEvidence.ecus(visit: visit, guide: guide) {
                let evaluation = GuideEngine.evaluate(guide, evidence: GuideEvidence(visit: visit, ecu: ecu))
                result += "<h5>\(escaped(guide.triggerLabel)) · \(escaped(guide.title.resolved(language: language))) · \(escaped(ecu))</h5>"
                result += "<p>\(escaped(guide.introduction.resolved(language: language)))</p>"
                let rows = evaluation.checks.map { check -> String in
                    var details = check.readings.map { GuidePresentation.reading($0, language: language) }
                    if check.readings.count > 1, let value = GuidePresentation.value(check, language: language) { details.insert(value, at: 0) }
                    if let note = check.note { details.append(note.resolved(language: language)) }
                    details += check.gaps.map { GuidePresentation.gap($0, language: language) }
                    return "<tr><td>\(escaped(check.check.title.resolved(language: language)))</td>"
                        + "<td>\(escaped(GuidePresentation.verdict(check.verdict, language: language)))</td>"
                        + "<td>\(details.map(escaped).joined(separator: "<br>"))</td>"
                        + "<td>\(escaped(check.check.ruleOfThumb.resolved(language: language)))</td></tr>"
                }.joined()
                result += "<div class=table-wrap><table><thead><tr><th scope=col>\(escaped(GuideCopy.text("Check", language: language)))</th><th scope=col>\(escaped(GuideCopy.text("Verdict", language: language)))</th>"
                    + "<th scope=col>\(escaped(GuideCopy.text("Measured", language: language)))</th><th scope=col>\(escaped(GuideCopy.text("Rule of thumb", language: language)))</th></tr></thead><tbody>\(rows)</tbody></table></div>"
                let order = evaluation.evidenceWeighted
                    ? escaped(GuideCopy.text("Ordered by typical frequency and weighted by the evidence above.", language: language))
                    : escaped(GuideCopy.text("Typical order. No evidence in this visit shifts it yet.", language: language))
                result += "<p><strong>\(escaped(GuideCopy.text("Likely causes", language: language)))</strong> · \(order)</p><ol>"
                    + evaluation.causes.map { "<li>\(escaped($0.cause.title.resolved(language: language)))</li>" }.joined() + "</ol>"
                result += "<p><strong>\(escaped(GuideCopy.text("Checks on the vehicle", language: language)))</strong></p><ul>"
                    + evaluation.manualChecks.map { "<li>\(escaped($0.title.resolved(language: language)))</li>" }.joined() + "</ul>"
                result += "<p><strong>\(escaped(guide.closing.resolved(language: language)))</strong></p>"
            }
        }
        return result + "<p class=muted>\(escaped(GuidePresentation.conditionsNote(language: language)))</p>"
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
