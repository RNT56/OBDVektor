import ApexCore
import SwiftUI

/// Offers the guides that match the visit's codes and lets the technician run any other one by hand.
/// `markedPeriods` hosts the P0171 period capture, which needs the live connection and stays with the workspace.
struct CaseGuideSection<MarkedPeriods: View>: View {
    let visit: DiagnosticCaseVisit
    let markedPeriods: MarkedPeriods

    @State private var selectedGuideID = ""

    init(visit: DiagnosticCaseVisit, @ViewBuilder markedPeriods: () -> MarkedPeriods) {
        self.visit = visit
        self.markedPeriods = markedPeriods()
    }

    private var offered: [CaseGuide] { CaseGuideLibrary.guides(for: visit) }
    private var guide: CaseGuide? {
        CaseGuideLibrary.guide(id: selectedGuideID) ?? offered.first
    }

    var body: some View {
        let offered = offered
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Text(GuideCopy.text("Guided checks")).font(.system(size: 18, weight: .semibold))
                Text(offered.isEmpty
                    ? GuideCopy.text("No guide matches the codes of this visit. You can still run any guide by hand.")
                    : GuideCopy.text("These guides match the codes of this visit. You can also run any other guide by hand."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                if !offered.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(offered) { item in
                                Button(item.triggerLabel + " · " + item.title.resolved()) { selectedGuideID = item.id }
                                    .buttonStyle(ControlSurface(appearance: item.id == guide?.id ? .solid : .bordered))
                            }
                        }
                    }
                }
                VectorSelect(GuideCopy.text("Guide"), selection: Binding(get: { guide?.id ?? "" }, set: { selectedGuideID = $0 }),
                    options: CaseGuideLibrary.all.map { item in
                        VectorOption(item.id, item.title.resolved(), icon: "checklist",
                                     detail: offered.contains { $0.id == item.id }
                                         ? GuideCopy.format("%@ · reported in this visit", item.triggerLabel) : item.triggerLabel)
                    }, showsLabel: true, icon: "checklist", expands: true, placeholder: GuideCopy.text("Choose a guide"))
                    .frame(maxWidth: 520, alignment: .leading)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))

            if let guide { CaseGuideView(guide: guide, visit: visit).id(guide.id + visit.id.uuidString) }
            markedPeriods
        }
        .onChange(of: visit.id) { _, _ in selectedGuideID = "" }
    }
}

/// One guide evaluated against one saved visit. Results are recomputed from the evidence, never stored.
struct CaseGuideView: View {
    let guide: CaseGuide
    let visit: DiagnosticCaseVisit

    @State private var selectedECU = ""
    @State private var displacement = ""
    @State private var completed = Set<String>()

    private var ecus: [String] { GuideEvidence.ecus(visit: visit, guide: guide) }
    private var ecu: String { ecus.contains(selectedECU) ? selectedECU : ecus.first ?? "" }
    private var displacementLitres: Double? {
        guard let litres = L10n.decimalInput(displacement),
              (0.2...10).contains(litres) else { return nil }
        return litres
    }
    private var evaluation: GuideEvaluation {
        GuideEngine.evaluate(guide, evidence: GuideEvidence(visit: visit, ecu: ecu, displacementLitres: displacementLitres),
                             completedManualChecks: completed)
    }

    var body: some View {
        let evaluation = evaluation
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(guide.title.resolved()).font(.system(size: 18, weight: .semibold))
                WorkspaceTag(text: guide.triggerLabel, color: evaluation.activeCodes.isEmpty ? Palette.muted : Palette.accent)
            }
            Text(evaluation.activeCodes.isEmpty
                 ? GuideCopy.text("None of this guide's codes is reported in this visit. The guide is running by hand and shows every check.")
                 : GuideCopy.format("Reported in this visit: %@", evaluation.activeCodes.joined(separator: ", ")))
                .font(.caption).foregroundStyle(Palette.muted)
            Text(guide.introduction.resolved()).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)

            if ecus.count > 1 {
                VectorSelect(GuideCopy.text("Control unit"), selection: Binding(get: { ecu }, set: { selectedECU = $0 }),
                    options: ecus.map { VectorOption($0, $0, icon: "cpu") }, showsLabel: true, icon: "cpu", expands: true)
                    .frame(maxWidth: 420, alignment: .leading)
            }
            if guide.needsDisplacement {
                HStack(spacing: 10) {
                    Text(GuideCopy.text("Displacement in litres")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    TextField(GuideCopy.text("e.g. 2.0"), text: $displacement).textFieldStyle(.roundedBorder).frame(width: 90)
                    Text(GuideCopy.text("Only used for the rough air-mass check; not reported by the vehicle."))
                        .font(.caption).foregroundStyle(Palette.muted)
                }
            }

            Divider()
            Text(GuideCopy.text("What the recorded evidence says")).font(.system(size: 13, weight: .semibold))
            ForEach(evaluation.checks) { result in checkView(result) }

            Divider()
            Text(GuideCopy.text("Checks on the vehicle")).font(.system(size: 13, weight: .semibold))
            Text(GuideCopy.text("Tick a check once it is done without a finding; the causes it rules out move down the list."))
                .font(.caption).foregroundStyle(Palette.muted)
            ForEach(evaluation.manualChecks) { check in
                Toggle(isOn: Binding(get: { completed.contains(check.id) },
                                     set: { if $0 { completed.insert(check.id) } else { completed.remove(check.id) } })) {
                    Text(check.title.resolved()).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }.toggleStyle(.checkbox)
            }

            Divider()
            Text(GuideCopy.text("Likely causes")).font(.system(size: 13, weight: .semibold))
            Text(evaluation.evidenceWeighted
                ? GuideCopy.text("Ordered by typical frequency and weighted by the evidence above.")
                : GuideCopy.text("Typical order. No evidence in this visit shifts it yet."))
                .font(.caption).foregroundStyle(Palette.muted)
            ForEach(Array(evaluation.causes.enumerated()), id: \.element.id) { index, cause in
                causeView(cause, rank: index + 1, evaluation: evaluation)
            }

            Divider()
            Label(guide.closing.resolved(), systemImage: "exclamationmark.shield")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.amber)
                .fixedSize(horizontal: false, vertical: true)
            Text(GuidePresentation.conditionsNote()).font(.caption).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
    }

    private func color(_ verdict: GuideVerdict) -> Color {
        switch verdict {
        case .supports: Palette.accent
        case .contradicts: Palette.amber
        case .inconclusive, .notEnoughData: Palette.muted
        }
    }

    private func checkView(_ result: GuideCheckResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(result.check.title.resolved()).font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                WorkspaceTag(text: GuidePresentation.verdict(result.verdict), color: color(result.verdict))
            }
            if let value = GuidePresentation.value(result), result.readings.count > 1 {
                Text(value).font(.system(size: 11, weight: .medium)).textSelection(.enabled)
            }
            ForEach(Array(result.readings.enumerated()), id: \.offset) { _, reading in
                Text(GuidePresentation.reading(reading)).font(.system(size: 11)).textSelection(.enabled)
            }
            if let note = result.note {
                Text(note.resolved()).font(.system(size: 11)).foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(result.gaps.enumerated()), id: \.offset) { _, gap in
                Text(GuidePresentation.gap(gap)).font(.system(size: 11)).foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(result.check.ruleOfThumb.resolved()).font(.caption).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func causeView(_ cause: GuideCauseResult, rank: Int, evaluation: GuideEvaluation) -> some View {
        let titles = Dictionary(evaluation.checks.map { ($0.id, $0.check.title.resolved()) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(rank).").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.muted)
                Text(cause.cause.title.resolved()).font(.system(size: 12, weight: rank == 1 && evaluation.evidenceWeighted ? .semibold : .regular))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(cause.strengthenedBy, id: \.self) { id in
                Text(GuideCopy.format("More likely: %@", titles[id] ?? id)).font(.caption).foregroundStyle(Palette.accent)
            }
            ForEach(cause.weakenedBy, id: \.self) { id in
                Text(GuideCopy.format("Less likely: %@", titles[id] ?? id)).font(.caption).foregroundStyle(Palette.muted)
            }
            if cause.ruledOutManually {
                Text(GuideCopy.text("Checked on the vehicle without a finding.")).font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }
}
