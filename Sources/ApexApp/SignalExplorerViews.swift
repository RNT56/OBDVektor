import ApexCore
import SwiftUI

struct SignalExplorerWorkbench: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var selection: TraceSelection
    @State private var filter = SignalCatalogFilter()
    @State private var selectedPID: UInt8?
    @State private var inspector: SignalCatalogEntry?
    @State private var showsTools = false
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case search, catalog }

    private var sources: [String: Set<UInt8>] {
        var result = store.ecuSupportedPIDs
        for reading in store.rawReadings {
            result[reading.ecu, default: []].insert(reading.definition.id)
        }
        return result
    }

    private var entries: [SignalCatalogEntry] {
        filter.apply(to: SignalCatalogFilter.catalog(advertised: store.supportedPIDs),
                     advertised: store.supportedPIDs, pinned: Set(store.trackedMetrics.map(\.pid)),
                     sources: sources)
    }

    private var selectedEntry: SignalCatalogEntry? {
        selectedPID.flatMap { pid in entries.first { $0.pid == pid } }
    }

    var body: some View {
        let _ = locale
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heading
                SignalComparisonBoard()
                catalog
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
            .frame(maxWidth: 1680).frame(maxWidth: .infinity)
        }
        .foregroundStyle(Palette.text)
        .sheet(item: $inspector) { entry in
            SignalInspectorSheet(entry: entry, selection: selection)
                .environmentObject(store)
        }
        .sheet(isPresented: $showsTools) {
            SignalExplorerToolsSheet().environmentObject(store)
        }
        .background {
            Button(SignalExplorerStrings.text("search.focus")) { focus = .search }
                .keyboardShortcut("f", modifiers: .command)
                .hidden().accessibilityHidden(true)
        }
        .onAppear {
            if store.status.isConnected { reveal(store.selectedMetric) }
            else { filter.scope = .all }
        }
        .onChange(of: store.status.isConnected) { _, connected in
            if connected { reveal(store.selectedMetric) }
            else {
                selectedPID = nil
                if filter.scope == .available { filter.scope = .all }
            }
        }
        .onChange(of: store.selectedMetric) { _, metric in
            if store.status.isConnected { reveal(metric) }
        }
        .onChange(of: entries.map(\.id)) { _, identifiers in
            if selectedPID.map({ !identifiers.contains($0) }) ?? !filter.query.isEmpty {
                selectedPID = identifiers.first
            }
        }
        .onChange(of: sources.keys.sorted()) { _, identifiers in
            if let ecu = filter.ecu, !identifiers.contains(ecu) { filter.ecu = nil }
        }
    }

    private var heading: some View {
        WorkspaceHeaderLayout {
            WorkspaceHeading(title: SignalExplorerStrings.text("title"), subtitle: sourceLabel, page: .signals)
            HStack(spacing: 8) {
                if store.status.isConnected {
                    Button(action: store.togglePause) {
                        Label(SignalExplorerStrings.text(store.isPaused ? "stream.resume" : "stream.pause"),
                              systemImage: store.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(ControlSurface())
                }
                Button { showsTools = true } label: {
                    Label(SignalExplorerStrings.text("tools"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(ControlSurface())
            }
        }
    }

    private var sourceLabel: String {
        if store.isReplay { return SignalExplorerStrings.text("source.replay") }
        if store.status == .demo { return SignalExplorerStrings.text("source.demo") }
        if store.status == .live { return SignalExplorerStrings.text("source.vehicle") }
        return SignalExplorerStrings.text("source.offline")
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                    TextField(SignalExplorerStrings.text("search.placeholder"), text: $filter.query)
                        .textFieldStyle(.plain).font(.system(size: 12))
                        .focused($focus, equals: .search)
                        .accessibilityLabel(SignalExplorerStrings.text("search.label"))
                        .onSubmit { activateSelection(); focus = .catalog }
                    if !filter.query.isEmpty {
                        Button { filter.query = ""; focus = .search } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted)
                            .accessibilityLabel(SignalExplorerStrings.text("search.clear"))
                    }
                    Text("⌘F").font(.system(size: 10)).foregroundStyle(Palette.muted)
                        .accessibilityHidden(true)
                }
                .searchFieldSurface(focused: focus == .search)
                VectorSegments(
                    SignalExplorerStrings.text("scope"), selection: $filter.scope,
                    options: SignalCatalogScope.allCases.map { VectorOption($0, $0.title) }
                )
                .frame(width: 225)
            }
            HStack(spacing: 13) {
                VectorSelect(
                    SignalExplorerStrings.text("system"), selection: $filter.system,
                    options: [VectorOption<SignalSystem?>(nil, SignalExplorerStrings.text("system.all"))]
                        + SignalSystem.allCases.map { VectorOption(Optional($0), $0.title) },
                    icon: "line.3.horizontal.decrease", expands: true
                )
                .frame(minWidth: 140, idealWidth: 180, maxWidth: 205)
                if !sources.isEmpty {
                    VectorSelect(
                        SignalExplorerStrings.text("source"), selection: $filter.ecu,
                        options: [VectorOption<String?>(nil, SignalExplorerStrings.text("source.all"))]
                            + sources.keys.sorted().map { VectorOption(Optional($0), sourceTitle($0)) },
                        icon: "cpu", expands: true
                    )
                    .frame(minWidth: 120, idealWidth: 155, maxWidth: 180)
                }
                Spacer(minLength: 5)
                Text(SignalExplorerStrings.format("results", entries.count))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            if entries.isEmpty {
                emptyCatalog
            } else {
                catalogTable
            }
            HStack(spacing: 14) {
                Text(SignalExplorerStrings.text("keyboard.hint"))
                    .font(.system(size: 10)).foregroundStyle(Palette.muted)
                Spacer()
                Text(SignalExplorerStrings.format("pinned.count", store.trackedMetrics.count))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
        }
        .padding(colorScheme == .dark ? 0 : 18)
        .instrumentPanel(visible: colorScheme == .light)
    }

    private var catalogTable: some View {
        Table(entries, selection: $selectedPID) {
            TableColumn(SignalExplorerStrings.text("column.signal")) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.body.weight(.medium)).lineLimit(1)
                    Text("PID \(entry.hex) · \(entry.system.title)")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.muted)
                }
                .padding(.vertical, 5)
                .help((StandardPIDReference.byPID[entry.pid] ?? []).map { [$0.name, $0.formula, $0.unit].filter { !$0.isEmpty }.joined(separator: " · ") }.joined(separator: "\n"))
            }
            .width(min: 190, ideal: 255, max: .infinity)
            TableColumn(SignalExplorerStrings.text("column.value")) { entry in valueCell(entry) }
                .width(min: 98, ideal: 115, max: 145)
            TableColumn(SignalExplorerStrings.text("column.source")) { entry in sourceCell(entry) }
                .width(min: 100, ideal: 120, max: 150)
            TableColumn(SignalExplorerStrings.text("column.actions")) { entry in actions(entry) }
                .width(152)
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(colorScheme == .dark ? .disabled : .enabled)
        .tint(Palette.controlTint)
        .scrollContentBackground(.hidden)
        .frame(height: min(520, max(230, CGFloat(entries.count) * 54 + 28)))
        .focused($focus, equals: .catalog)
        .onKeyPress(.return) { activateSelection(); return .handled }
        .onKeyPress(" ") {
            guard let metric = selectedEntry?.metric, store.supportedPIDs.contains(metric.pid),
                  !store.isPaused else { return .ignored }
            store.toggleSignalPause(metric)
            return .handled
        }
        .onKeyPress("p") {
            guard let metric = selectedEntry?.metric else { return .ignored }
            pin(metric)
            return .handled
        }
        .onKeyPress("i") {
            guard let entry = selectedEntry else { return .ignored }
            inspector = entry
            return .handled
        }
        .contextMenu(forSelectionType: UInt8.self) { identifiers in
            if let pid = identifiers.first, let entry = entries.first(where: { $0.pid == pid }) {
                if let metric = entry.metric {
                    Button(SignalExplorerStrings.text("action.graph")) { graph(metric, toggle: false) }
                        .disabled(!store.supportedPIDs.contains(metric.pid))
                    Button(SignalExplorerStrings.text(store.trackedMetrics.contains(metric) ? "action.unpin" : "action.pin")) { pin(metric) }
                        .disabled(!canPin(metric))
                    Button(SignalExplorerStrings.text(store.pausedMetrics.contains(metric) ? "action.resume" : "action.pause")) {
                        store.toggleSignalPause(metric)
                    }
                    .disabled(!store.supportedPIDs.contains(metric.pid) || store.isPaused)
                    Divider()
                }
                Button(SignalExplorerStrings.text("action.inspect")) { inspector = entry }
            }
        } primaryAction: { identifiers in
            selectedPID = identifiers.first
            activateSelection()
        }
    }

    private func valueCell(_ entry: SignalCatalogEntry) -> some View {
        let reading = reading(for: entry)
        let status = availability(entry, reading: reading)
        return VStack(alignment: .leading, spacing: 4) {
            if let metric = entry.metric, let reading {
                Text(L10n.number(store.displayNumber(reading.value, for: metric), decimals: metric.decimals)
                     + " " + store.unit(metric))
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).lineLimit(1)
            } else {
                Text("—").font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            Text(status.title).font(.system(size: 9))
                .foregroundStyle(status == .paused ? Palette.amber : Palette.muted)
                .lineLimit(1)
        }
    }

    private func sourceCell(_ entry: SignalCatalogEntry) -> some View {
        let reading = reading(for: entry)
        let sourceIDs = sourceIDs(for: entry)
        let displayedSource = reading?.ecu ?? preferredSource(for: entry) ?? sourceIDs.first
        let graphActions = entry.metric.map { metric in
            sourceIDs.map { ecu in
                VectorMenuAction(
                    SignalExplorerStrings.format("source.graph", sourceTitle(ecu)),
                    icon: "chart.xyaxis.line",
                    enabled: store.supportedPIDs.contains(metric.pid),
                    action: { graph(metric, toggle: false, ecu: ecu) }
                )
            }
        } ?? []
        return VStack(alignment: .leading, spacing: 4) {
            if let displayedSource {
                VectorActionMenu(
                    sourceTitle(displayedSource), appearance: .quiet,
                    items: graphActions + [
                        VectorMenuAction(
                            SignalExplorerStrings.text("action.inspect"), icon: "slider.horizontal.3",
                            action: { inspector = entry }
                        )
                    ]
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("—").foregroundStyle(Palette.muted)
            }
            if let reading {
                Text(L10n.date(reading.timestamp, dateStyle: .omitted, timeStyle: .standard))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
            } else if sourceIDs.count > 1 {
                Text(SignalExplorerStrings.format("source.modules", sourceIDs.count))
                    .font(.system(size: 9)).foregroundStyle(Palette.muted)
            } else if !sourceIDs.isEmpty {
                Text(SignalExplorerStrings.text("source.advertised"))
                    .font(.system(size: 9)).foregroundStyle(Palette.muted)
            }
        }
        .help(SignalExplorerStrings.text("source.help"))
        .accessibilityLabel(SignalExplorerStrings.text("source") + " " + entry.title)
        .accessibilityValue(displayedSource.map(sourceTitle) ?? "—")
    }

    private func actions(_ entry: SignalCatalogEntry) -> some View {
        HStack(spacing: 4) {
            if let metric = entry.metric {
                let graphed = selection.channels.contains {
                    $0.metric == metric && (filter.ecu == nil || $0.ecu == filter.ecu)
                }
                let replacesLast = selection.channels.count >= 4
                    && !selection.channels.contains { $0.metric == metric }
                let graphKey = switch (graphed, replacesLast) {
                case (true, _): "action.removeGraph"
                case (false, true): "action.replaceGraph"
                default: "action.graph"
                }
                actionButton("chart.xyaxis.line",
                             title: SignalExplorerStrings.text(graphKey),
                             highlighted: graphed) { graph(metric, toggle: true) }
                    .disabled(!store.supportedPIDs.contains(metric.pid))
                actionButton(store.trackedMetrics.contains(metric) ? "star.fill" : "star",
                             title: pinTitle(metric),
                             highlighted: store.trackedMetrics.contains(metric)) { pin(metric) }
                    .disabled(!canPin(metric))
                actionButton(store.pausedMetrics.contains(metric) ? "play.fill" : "pause.fill",
                             title: SignalExplorerStrings.text(store.pausedMetrics.contains(metric) ? "action.resume" : "action.pause")) {
                    store.toggleSignalPause(metric)
                }
                .disabled(!store.supportedPIDs.contains(metric.pid) || store.isPaused)
            } else {
                Text(SignalExplorerStrings.text("raw.bytes"))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
                    .frame(width: 92, alignment: .trailing)
            }
            actionButton("slider.horizontal.3", title: SignalExplorerStrings.text("action.configure")) {
                selectedPID = entry.pid
                inspector = entry
            }
        }
    }

    private func actionButton(_ symbol: String, title: String, highlighted: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11))
                .foregroundStyle(highlighted ? Palette.accent : Palette.muted)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var emptyCatalog: some View {
        VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 25, weight: .light)).foregroundStyle(Palette.muted)
            Text(SignalExplorerStrings.text(filter.scope == .pinned ? "empty.pinned" : "empty.search"))
                .font(.system(size: 13)).foregroundStyle(Palette.muted)
            Button(SignalExplorerStrings.text("filters.clear")) {
                filter = SignalCatalogFilter(scope: .all)
                focus = .search
            }.buttonStyle(ControlSurface())
        }
        .frame(maxWidth: .infinity, minHeight: 230)
    }

    private func reading(for entry: SignalCatalogEntry) -> MetricReading? {
        let candidates = store.rawReadings.filter { $0.definition.id == entry.pid && $0.value.isFinite }
        let preferred = preferredSource(for: entry)
        if let preferred, sourceIDs(for: entry).contains(preferred) {
            return candidates.filter { $0.ecu == preferred }.max { $0.timestamp < $1.timestamp }
        }
        return candidates.sorted {
            $0.ecu == $1.ecu ? $0.timestamp > $1.timestamp : $0.ecu < $1.ecu
        }.first
    }

    private func sourceIDs(for entry: SignalCatalogEntry) -> [String] {
        sources.keys.filter { sources[$0]?.contains(entry.pid) == true }.sorted()
    }

    private func preferredSource(for entry: SignalCatalogEntry) -> String? {
        let ecu = filter.ecu ?? selection.channels.first { $0.metric?.pid == entry.pid }?.ecu
        return ecu.flatMap { sourceIDs(for: entry).contains($0) ? $0 : nil }
    }

    private func availability(_ entry: SignalCatalogEntry, reading: MetricReading?) -> SignalAvailability {
        SignalAvailability.resolve(
            connected: store.status.isConnected, advertised: store.supportedPIDs.contains(entry.pid),
            hasReading: reading != nil, paused: store.isPaused || entry.metric.map(store.pausedMetrics.contains) == true,
            hidden: entry.metric.map(store.hiddenMetrics.contains) == true, decoded: entry.metric != nil
        )
    }

    private func sourceTitle(_ ecu: String) -> String { ecu == "ECU" ? ecu : "ECU " + ecu }

    private func canPin(_ metric: TelemetryMetric) -> Bool {
        store.trackedMetrics.contains(metric) || (store.supportedPIDs.contains(metric.pid) && store.trackedMetrics.count < 8)
    }

    private func pinTitle(_ metric: TelemetryMetric) -> String {
        if store.trackedMetrics.contains(metric) { return SignalExplorerStrings.text("action.unpin") }
        return SignalExplorerStrings.text(store.trackedMetrics.count >= 8 ? "pin.limit" : "action.pin")
    }

    private func pin(_ metric: TelemetryMetric) {
        guard canPin(metric) else { return }
        selectedPID = metric.pid
        store.toggleTrack(metric)
    }

    private func graph(_ metric: TelemetryMetric, toggle: Bool, ecu: String? = nil) {
        guard store.supportedPIDs.contains(metric.pid) else { return }
        selectedPID = metric.pid
        if store.hiddenMetrics.contains(metric) { store.toggleHidden(metric) }
        store.selectedMetric = metric
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            let requestedSource = ecu ?? filter.ecu
            let existing = selection.channels.first { $0.metric == metric }
            if toggle, let existing, requestedSource == nil || existing.ecu == requestedSource {
                selection.remove(existing.id)
            } else if existing == nil {
                selection.toggle(metric)
            }
            if let requestedSource, let channel = selection.channels.first(where: { $0.metric == metric }) {
                selection.setSource(requestedSource, for: channel.id)
            }
        }
    }

    private func activateSelection() {
        guard let entry = selectedEntry else { return }
        if let metric = entry.metric, store.supportedPIDs.contains(entry.pid) {
            graph(metric, toggle: false)
        } else {
            inspector = entry
        }
    }

    private func reveal(_ metric: TelemetryMetric) {
        guard selectedPID != metric.pid else { return }
        if !entries.contains(where: { $0.pid == metric.pid }) {
            filter = SignalCatalogFilter(scope: .all)
        }
        selectedPID = metric.pid
    }
}
