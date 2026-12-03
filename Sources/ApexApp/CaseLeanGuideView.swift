import ApexCore
import SwiftUI

/// A leaf for one saved visit, so marked periods from different visits cannot be combined.
struct CaseLeanGuideView: View {
    let visit: DiagnosticCaseVisit
    let canCapture: Bool
    let isCapturing: Bool
    let onCapture: (CaseLeanCondition, String, Bool, Bool) -> Void

    @State private var selectedECU = ""
    @State private var prerequisitesConfirmed = false
    @State private var engineApplicabilityConfirmed = false

    private let trimPIDs: [UInt8] = [0x06, 0x07]
    private let contextPIDs: [UInt8] = [0x04, 0x05, 0x0C, 0x0D]

    private var windows: [CaseLeanGuideWindow] { visit.leanWindows }
    private var reportingECUs: [String] {
        CaseLeanGuideWindow.reportingECUs(snapshot: visit.snapshot, freezeFrame: visit.freezeFrame)
    }

    private var ecus: [String] {
        Array(Set((reportingECUs + windows.map(\.ecu)).map { $0.uppercased() })).sorted()
    }
    private var ecu: String { ecus.contains(selectedECU) ? selectedECU : ecus.first ?? "" }
    private var selectedWindows: [CaseLeanGuideWindow] {
        windows.filter { $0.ecu.uppercased() == ecu }.sorted { $0.capturedAt > $1.capturedAt }
    }
    private var comparison: CaseLeanGuideComparison? {
        guard let idle = selectedWindows.first(where: { $0.condition == .idle }),
              let load = selectedWindows.first(where: { $0.condition == .steadyLoad }) else { return nil }
        return CaseLeanGuideComparison(idle: idle, load: load, visit: visit)
    }
    private var applicability: CaseLeanApplicability { CaseLeanGuideWindow.applicability(visit: visit, ecu: ecu) }
    private var scopeEligible: Bool {
        CaseLeanGuideWindow.isApplicable(visit: visit, ecu: ecu, engineApplicabilityConfirmed: engineApplicabilityConfirmed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LeanGuideCopy.text("title")).font(.system(size: 18, weight: .semibold))
            Text(LeanGuideReference.p0171.applicability).font(.system(size: 12)).foregroundStyle(Palette.muted)

            if !ecus.isEmpty {
                VectorSelect(LeanGuideCopy.text("ecu"), selection: Binding(get: { ecu }, set: {
                    selectedECU = $0
                    prerequisitesConfirmed = false
                    engineApplicabilityConfirmed = false
                }), options: ecus.map { VectorOption($0, $0, icon: "cpu") },
                    showsLabel: true, icon: "cpu", expands: true)
                    .frame(maxWidth: 420, alignment: .leading)
            }

            Text(applicability.explanation).font(.system(size: 12)).foregroundStyle(Palette.muted)
            if applicability == .unconfirmed {
                Toggle(LeanGuideCopy.text("confirm.engine"), isOn: $engineApplicabilityConfirmed)
                    .font(.system(size: 12)).disabled(!canCapture || isCapturing)
            }

            if scopeEligible {
                DisclosureGroup(LeanGuideCopy.text("procedure")) {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(LeanGuideReference.p0171.steps, id: \.self) { step in
                            Text(step).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        sourceLinks
                    }.padding(.top, 8)
                }

                Text(LeanGuideCopy.text("prerequisites")).font(.system(size: 13, weight: .semibold))
                ForEach(LeanGuideReference.p0171.prerequisites, id: \.self) { prerequisite in
                    Text(prerequisite).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Toggle(LeanGuideCopy.text("confirm"), isOn: $prerequisitesConfirmed)
                    .font(.system(size: 12)).disabled(!canCapture || isCapturing)
                HStack {
                    Button(LeanGuideCopy.text("mark.idle")) { capture(.idle) }
                    Button(LeanGuideCopy.text("mark.load")) { capture(.steadyLoad) }
                    if isCapturing { ProgressView().controlSize(.small) }
                }
                .buttonStyle(ControlSurface())
                .disabled(!canCapture || !prerequisitesConfirmed || isCapturing)
            }
            if !canCapture {
                Text(LeanGuideCopy.text("capture.unavailable")).font(.caption).foregroundStyle(Palette.muted)
            }

            Divider()
            comparisonView
            DisclosureGroup(LeanGuideCopy.text("observations")) {
                if selectedWindows.isEmpty {
                    Text(LeanGuideCopy.text("capture.empty")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(selectedWindows) { window in windowView(window) }
                    }.padding(.top, 8)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
        .onChange(of: windows.map(\.id)) { _, _ in prerequisitesConfirmed = false }
        .onChange(of: visit.id) { _, _ in
            prerequisitesConfirmed = false
            engineApplicabilityConfirmed = false
        }
    }

    private func capture(_ condition: CaseLeanCondition) {
        onCapture(condition, ecu, prerequisitesConfirmed, engineApplicabilityConfirmed)
        prerequisitesConfirmed = false
    }

    @ViewBuilder private var comparisonView: some View {
        Text(LeanGuideCopy.text("comparison.title")).font(.system(size: 13, weight: .semibold))
        Text(LeanGuideCopy.text("comparison.latest")).font(.caption).foregroundStyle(Palette.muted)
        if let comparison {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow {
                    Text(LeanGuideCopy.text("comparison.metric"))
                    Text(LeanGuideCopy.text("comparison.idle"))
                    Text(LeanGuideCopy.text("comparison.load"))
                    Text(LeanGuideCopy.text("comparison.change"))
                }.foregroundStyle(Palette.muted)
                ForEach(trimPIDs, id: \.self) { pid in
                    GridRow {
                        Text(metricName(pid))
                        Text(mean(comparison.idle, pid: pid))
                        Text(mean(comparison.load, pid: pid))
                        Text(comparison.meanChange(pid: pid).map {
                            LeanGuideCopy.format("change", L10n.number($0, decimals: 1))
                        } ?? "—")
                    }
                }
            }.font(.system(size: 11))
            Text(LeanGuideCopy.text("comparison.detail")).font(.caption).foregroundStyle(Palette.muted)
        } else {
            Text(LeanGuideCopy.text("comparison.unavailable")).font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
    }

    private func windowView(_ window: CaseLeanGuideWindow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(LeanGuideCopy.format("period", window.condition.title, window.ecu))
                .font(.system(size: 12, weight: .semibold))
            Text(LeanGuideCopy.format("interval", L10n.date(window.startedAt, timeStyle: .standard),
                                     L10n.date(window.endedAt, timeStyle: .standard)))
                .font(.caption).foregroundStyle(Palette.muted)
            if !window.prerequisitesConfirmed {
                Text(LeanGuideCopy.text("confirmation.missing")).font(.caption).foregroundStyle(Palette.amber)
            }
            if applicability == .unconfirmed && !window.engineApplicabilityConfirmed {
                Text(LeanGuideCopy.text("confirmation.engineMissing")).font(.caption).foregroundStyle(Palette.amber)
            }
            if !window.hasBankOneTrims {
                Text(LeanGuideCopy.text("signals.missing")).font(.caption).foregroundStyle(Palette.amber)
            }
            ForEach(trimPIDs + contextPIDs, id: \.self) { pid in
                HStack(alignment: .firstTextBaseline) {
                    Text(metricName(pid)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 12)
                    Text(summary(window, pid: pid)).textSelection(.enabled)
                }.font(.system(size: 11))
            }
        }
    }

    private var sourceLinks: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(LeanGuideCopy.text("sources")).font(.system(size: 11, weight: .semibold))
            ForEach(Array(LeanGuideReference.p0171.sources.enumerated()), id: \.offset) { index, url in
                Link(LeanGuideCopy.format("source", index + 1, url.host ?? url.absoluteString), destination: url)
                    .font(.caption).tint(Palette.accent)
            }
        }.padding(.top, 6)
    }

    private func metricName(_ pid: UInt8) -> String { TelemetryMetric(pid: pid)?.name ?? String(format: "%02X", pid) }

    private func mean(_ window: CaseLeanGuideWindow, pid: UInt8) -> String {
        window.summary(pid: pid).mean.map { L10n.number($0, decimals: 1) + " %" } ?? "—"
    }

    private func summary(_ window: CaseLeanGuideWindow, pid: UInt8) -> String {
        let statistics = window.summary(pid: pid)
        guard let mean = statistics.mean, let minimum = statistics.minimum, let maximum = statistics.maximum,
              let sample = statistics.first else { return LeanGuideCopy.text("samples.empty") }
        return LeanGuideCopy.format("summary", L10n.number(mean, decimals: 1), sample.unit, statistics.count,
                                    L10n.number(minimum, decimals: 1), L10n.number(maximum, decimals: 1))
    }
}
