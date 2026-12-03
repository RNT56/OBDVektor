import ApexCore
import SwiftUI

private enum SignalToolsTab: String, CaseIterable, Identifiable {
    case collection, custom, raw
    var id: String { rawValue }
    var title: String { SignalExplorerStrings.text("tools." + rawValue) }
}

struct SignalExplorerToolsSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var section = SignalToolsTab.collection

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            HStack {
                WorkspaceHeading(title: SignalExplorerStrings.text("tools.title"), page: .signals, symbol: "slider.horizontal.3")
                Spacer()
                SheetCloseButton(title: SignalExplorerStrings.text("done")) { dismiss() }
            }
            .padding(22)
            VectorSegments(
                SignalExplorerStrings.text("tools.section"), selection: $section,
                options: SignalToolsTab.allCases.map { VectorOption($0, $0.title) }
            )
            .padding(.horizontal, 22).padding(.bottom, 16)
            ScrollView {
                Group {
                    switch section {
                    case .collection: SignalsToolsPanel(content: .collection)
                    case .custom: SignalsToolsPanel(content: .custom)
                    case .raw: RawSignalsPanel()
                    }
                }
                .padding(.horizontal, 22).padding(.bottom, 22)
            }
        }
        .frame(width: 720, height: 650)
        .background(Palette.bg).foregroundStyle(Palette.text)
    }
}

struct SignalInspectorSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let entry: SignalCatalogEntry
    @ObservedObject var selection: TraceSelection
    @State private var showsDecoder = false

    private var advertised: Bool { store.supportedPIDs.contains(entry.pid) }
    private var readings: [MetricReading] {
        store.rawReadings.filter { $0.definition.id == entry.pid && $0.value.isFinite }
            .sorted { $0.ecu < $1.ecu }
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 13) {
                Image(systemName: entry.metric?.symbol ?? "curlybraces")
                    .font(.system(size: 19, weight: .light)).foregroundStyle(Palette.accent)
                    .frame(width: 30, height: 34)
                VStack(alignment: .leading, spacing: 7) {
                    Text(entry.title).font(.system(size: 22, weight: .semibold)).tracking(-0.5)
                    Text(SignalExplorerStrings.format("inspector.identifier", entry.hex, entry.system.title))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 10)
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(SignalExplorerStrings.text("done"))
            }
            .padding(24)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let metric = entry.metric {
                        collectionControls(metric)
                    }
                    observedSources
                    if advertised {
                        RawSignalsPanel(initialPID: entry.pid)
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(SignalExplorerStrings.text("decoder.title"))
                                    .font(.system(size: 13, weight: .medium))
                                Text(SignalExplorerStrings.text("decoder.help"))
                                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                            }
                            Spacer(minLength: 10)
                            Button(SignalExplorerStrings.text("decoder.add")) { showsDecoder = true }
                                .buttonStyle(ControlSurface())
                                .disabled(!store.status.isConnected || store.customSensors.count >= 64)
                        }
                        .padding(18).instrumentPanel()
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
            HStack {
                Spacer()
                Button(SignalExplorerStrings.text("done")) { dismiss() }
                    .buttonStyle(ControlSurface(appearance: .solid))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 720, height: 680)
        .background(Palette.bg).foregroundStyle(Palette.text)
        .sheet(isPresented: $showsDecoder) {
            CustomSensorEditor(initialPID: entry.pid).environmentObject(store)
        }
    }

    private func collectionControls(_ metric: TelemetryMetric) -> some View {
        HStack(spacing: 10) {
            Button { graph(metric) } label: {
                Label(SignalExplorerStrings.text(
                    selection.channels.count >= 4 && !selection.channels.contains { $0.metric == metric }
                        ? "action.replaceGraph" : "action.graph"
                ), systemImage: "chart.xyaxis.line")
            }
            .buttonStyle(ControlSurface()).disabled(!advertised)
            Button { store.toggleTrack(metric) } label: {
                Label(SignalExplorerStrings.text(store.trackedMetrics.contains(metric) ? "action.unpin" : "action.pin"),
                      systemImage: store.trackedMetrics.contains(metric) ? "star.fill" : "star")
            }
            .buttonStyle(ControlSurface())
            .disabled(!store.trackedMetrics.contains(metric) && (!advertised || store.trackedMetrics.count >= 8))
            Button { store.toggleSignalPause(metric) } label: {
                Label(SignalExplorerStrings.text(store.pausedMetrics.contains(metric) ? "action.resume" : "action.pause"),
                      systemImage: store.pausedMetrics.contains(metric) ? "play.fill" : "pause.fill")
            }
            .buttonStyle(ControlSurface()).disabled(!advertised || store.isPaused)
            VectorActionMenu(
                SignalExplorerStrings.text("action.configure"),
                icon: store.hiddenMetrics.contains(metric) ? "eye.slash" : "ellipsis",
                iconOnly: true,
                items: [
                    VectorMenuAction(
                        SignalExplorerStrings.text(store.hiddenMetrics.contains(metric) ? "action.show" : "action.hide"),
                        icon: store.hiddenMetrics.contains(metric) ? "eye" : "eye.slash",
                        action: { store.toggleHidden(metric) }
                    )
                ]
            )
            .fixedSize()
        }
    }

    private var observedSources: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(SignalExplorerStrings.text("observations.title"))
                .font(.system(size: 14, weight: .medium))
            if readings.isEmpty {
                let key = store.status.isConnected
                    ? (advertised ? "observations.waiting" : "observations.unsupported")
                    : "observations.disconnected"
                Text(SignalExplorerStrings.text(key))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else {
                ForEach(readings) { reading in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(reading.ecu == "ECU" ? reading.ecu : "ECU " + reading.ecu)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                            Text(L10n.date(reading.timestamp, dateStyle: .omitted, timeStyle: .standard))
                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                        Spacer()
                        if let metric = entry.metric {
                            Text(L10n.number(store.displayNumber(reading.value, for: metric), decimals: metric.decimals)
                                 + " " + store.unit(metric))
                                .font(.system(size: 15, weight: .medium, design: .monospaced))
                            Button { graph(metric, ecu: reading.ecu) } label: {
                                Image(systemName: "chart.xyaxis.line")
                            }
                            .buttonStyle(ControlSurface())
                            .help(SignalExplorerStrings.format("source.graph", "ECU " + reading.ecu))
                            .accessibilityLabel(SignalExplorerStrings.format("source.graph", "ECU " + reading.ecu))
                        }
                    }
                    .padding(12)
                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
        .padding(18).instrumentPanel()
    }

    private func graph(_ metric: TelemetryMetric, ecu: String? = nil) {
        guard advertised else { return }
        if store.hiddenMetrics.contains(metric) { store.toggleHidden(metric) }
        store.selectedMetric = metric
        if !selection.channels.contains(where: { $0.metric == metric }) {
            selection.toggle(metric)
        }
        if let ecu, let channel = selection.channels.first(where: { $0.metric == metric }) {
            selection.setSource(ecu, for: channel.id)
        }
    }
}
