import ApexCore
import SwiftUI

enum DeskCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "Workspace") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

enum OverviewSection: String, CaseIterable, Identifiable {
    case instruments, modules
    var id: Self { self }
    var title: String { DeskCopy.text("overview." + rawValue) }
}

enum WorkbenchDestination: Hashable {
    case page(AppPage), signal(TelemetryMetric, String?), module(String), reportedFault(String)
    case catalog(String), codeReference(String), parameter(UInt8), connection, settings
    case recording(UUID), diagnosticCase(UUID)

    @MainActor func open(in store: Workbench) {
        switch self {
        case .page(let page):
            store.selectedPage = page
        case let .signal(metric, ecu):
            guard store.supportedPIDs.contains(metric.pid) else { store.selectedPage = .signals; return }
            if store.hiddenMetrics.contains(metric) { store.toggleHidden(metric) }
            store.traceSelection.reconcile(available: store.visibleMetrics, preferred: store.trackedMetrics)
            let selection = store.traceSelection
            let channel = selection.channels.first { $0.metric == metric && $0.ecu == ecu }
                ?? selection.channels.first { $0.metric == metric }
            if let channel {
                selection.setSource(ecu, for: channel.id)
            } else {
                selection.toggle(metric)
                if let newChannel = selection.channels.last(where: { $0.metric == metric }) {
                    selection.setSource(ecu, for: newChannel.id)
                }
            }
            store.selectedMetric = metric
            store.selectedPage = .signals
        case .module(let ecu):
            store.selectedModule = ecu
            store.overviewSection = .modules
            store.selectedPage = .overview
        case .reportedFault(let id):
            store.initialFaultID = id
            store.diagnosticRouteID = UUID()
            store.selectedPage = .diagnostics
        case .catalog(let query):
            store.librarySearchQuery = query
            store.libraryRouteID = UUID()
            store.selectedPage = .library
        case .recording(let id):
            store.initialSessionID = id
            store.sessionRouteID = UUID()
            store.selectedPage = .sessions
        case .diagnosticCase(let id):
            store.selectedCaseID = id
            store.selectedPage = .cases
        case .connection: store.showConnection = true
        case .settings: store.showSettings = true
        case .codeReference, .parameter: break // Presented inside Quick Find so Back preserves the search.
        }
    }
}

struct WorkspaceMatch: Identifiable {
    let target: WorkbenchDestination
    let title: String
    let detail: String
    let icon: String
    let terms: String
    var id: WorkbenchDestination { target }
}

@MainActor
enum WorkspaceSearch {
    static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func matches(query: String, in store: Workbench) -> [WorkspaceMatch] {
        let phrase = normalize(query)
        var entries = AppPage.allCases.map { page in
            WorkspaceMatch(target: .page(page), title: page.navigationTitle, detail: DeskCopy.text("search.workspace"),
                           icon: page.symbolName, terms: page.rawValue)
        }
        entries += [
            WorkspaceMatch(target: .connection, title: L10n.text("Connection"), detail: DeskCopy.text("search.workspace"),
                           icon: "cable.connector", terms: "adapter wifi usb bluetooth obd verbindung"),
            WorkspaceMatch(target: .settings, title: L10n.text("Settings"), detail: DeskCopy.text("search.workspace"),
                           icon: "gearshape", terms: "api key sprache language einstellungen preferences")
        ]
        for fault in store.faults {
            entries.append(WorkspaceMatch(target: .reportedFault(fault.id), title: fault.code,
                detail: "\(fault.localizedStatus) · ECU \(fault.ecu) · \(fault.localizedTitle)",
                icon: "exclamationmark.triangle", terms: fault.localizedTitle))
        }
        for ecu in store.vehicle.ecuAddresses.sorted() {
            let ecuName = store.vehicle.information.first { $0.ecu == ecu && $0.kind == .ecuName }?.value ?? ""
            entries.append(WorkspaceMatch(target: .module(ecu), title: "ECU " + ecu,
                                          detail: ecuName.isEmpty ? DeskCopy.text("search.controlUnit") : ecuName,
                                          icon: "cpu", terms: "steuergerät module controller ecu " + ecuName))
        }
        let metrics = phrase.isEmpty ? store.trackedMetrics.filter(store.visibleMetrics.contains) : store.supportedMetrics
        for metric in metrics {
            let pid = String(format: "%02X", metric.pid)
            entries.append(WorkspaceMatch(target: .signal(metric, nil), title: metric.name,
                detail: "PID \(pid) · \(store.unit(metric))", icon: metric.symbol,
                terms: "\(metric.definition.name) \(metric.rawValue) \(metric.shortName) pid\(pid) 01\(pid) 0x\(pid)"))
        }
        if !phrase.isEmpty {
            for item in store.diagnosticCases {
                entries.append(WorkspaceMatch(target: .diagnosticCase(item.id), title: item.title,
                    detail: DeskCopy.text("search.case"), icon: AppPage.cases.symbolName, terms: item.symptom))
            }
            for session in store.sessions {
                let date = L10n.date(session.startedAt)
                entries.append(WorkspaceMatch(target: .recording(session.id), title: session.localizedVehicleName,
                    detail: DeskCopy.text("search.recording") + " · " + date, icon: AppPage.sessions.symbolName,
                    terms: session.exportSource + " " + session.id.uuidString))
            }
            let ecuMatches = store.ecuSupportedPIDs.filter { phrase.contains(normalize($0.key)) }
            for (ecu, supported) in ecuMatches.sorted(by: { $0.key < $1.key }) {
                for metric in metrics where supported.contains(metric.pid) {
                    let pid = String(format: "%02X", metric.pid)
                    entries.append(WorkspaceMatch(target: .signal(metric, ecu), title: metric.name,
                        detail: "ECU \(ecu) · PID \(pid) · \(store.unit(metric))", icon: metric.symbol,
                        terms: "\(metric.definition.name) \(metric.rawValue) pid\(pid) 01\(pid)"))
                }
            }
            let visible = Set(metrics.map(\.pid))
            for pid in store.supportedPIDs.sorted() where !visible.contains(pid) {
                let hex = String(format: "%02X", pid)
                let name = TelemetryMetric(pid: pid)?.name ?? DeskCopy.text("network.rawParameter")
                entries.append(WorkspaceMatch(target: .parameter(pid), title: "PID " + hex,
                    detail: name, icon: "number", terms: "01\(hex) pid\(hex) 0x\(hex)"))
            }
        }
        guard !phrase.isEmpty else { return Array(entries.prefix(14)) }
        let tokens = phrase.split(whereSeparator: \.isWhitespace)
        let ranked = entries.enumerated().compactMap { index, entry -> (Int, Int, WorkspaceMatch)? in
            let title = normalize(entry.title)
            let fields = normalize(entry.title + " " + entry.detail + " " + entry.terms)
            guard tokens.allSatisfy(fields.contains) else { return nil }
            let rank = title == phrase ? 0 : (title.hasPrefix(phrase) ? 1 : (title.contains(phrase) ? 2 : 3))
            return (rank, index, entry)
        }.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        return Array(ranked.prefix(15).map { $0.2 })
    }
}

struct WorkbenchSearchSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    let choose: (WorkbenchDestination) -> Void
    @State private var query = ""
    @State private var results: [WorkspaceMatch] = []
    @State private var selected: WorkbenchDestination?
    @State private var displayedTerm: String?
    @State private var reference: String?
    @State private var parameter: UInt8?
    @FocusState private var focused: Bool

    private struct SearchKey: Equatable {
        let term: String
        let session: Date?
        let scan: Date?
        let visible: [UInt8]
        let language: AppLanguage
        let recordingCount: Int
        let latestRecording: UUID?
        let caseCount: Int
        let caseRevision: Int
    }

    var body: some View {
        Group {
            if let reference {
                VStack(alignment: .leading, spacing: 0) {
                    Button { self.reference = nil; focused = true } label: {
                        Label(DeskCopy.text("search.back"), systemImage: "chevron.left")
                    }.buttonStyle(.plain).padding(.leading, 24).padding(.top, 14)
                    FaultReferenceSheet(initialCode: reference)
                }
            } else if let parameter {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Button { self.parameter = nil; focused = true } label: {
                            Label(DeskCopy.text("search.back"), systemImage: "chevron.left")
                        }.buttonStyle(.plain)
                        Spacer()
                        Button(L10n.text("Done")) { dismiss() }.buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
                    }
                    ScrollView { RawSignalsPanel(initialPID: parameter) }
                }.padding(20).frame(width: 650, height: 465)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(Palette.accent)
                        TextField(DeskCopy.text("search.placeholder"), text: $query)
                            .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                            .accessibilityLabel(DeskCopy.text("search.title"))
                            .onSubmit { activateSelection() }
                            .onKeyPress(.downArrow) { step(by: 1); return .handled }
                            .onKeyPress(.upArrow) { step(by: -1); return .handled }
                        SheetCloseButton(title: L10n.text("Done")) { dismiss() }
                    }.padding(18)
                    Divider()
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                if results.isEmpty && displayedTerm == term && !term.isEmpty {
                                    WorkspaceEmpty(symbol: "magnifyingglass", title: DeskCopy.text("search.noMatches"),
                                                   description: DeskCopy.text("search.tryAnother"))
                                }
                                ForEach(results) { match in
                                    Button { activate(match.target) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: match.icon).font(.system(size: 14, weight: .medium))
                                                .frame(width: 26).foregroundStyle(selected == match.id ? Palette.accent : Palette.muted)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(match.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                                Text(match.detail).font(.callout).lineLimit(2).foregroundStyle(Palette.muted)
                                            }
                                            Spacer()
                                            if selected == match.id { Image(systemName: "return").font(.caption).foregroundStyle(Palette.muted) }
                                        }
                                        .padding(9).contentShape(Rectangle())
                                        .background(selected == match.id ? Palette.selectionWash.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    }.buttonStyle(.plain).id(match.id).disabled(displayedTerm != term)
                                    .accessibilityAddTraits(selected == match.id ? .isSelected : [])
                                }
                            }.padding(8)
                        }
                        .onChange(of: selected) { _, value in if let value { reader.scrollTo(value) } }
                    }
                    Divider()
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(DeskCopy.text("search.select"))
                        Image(systemName: "return").padding(.leading, 14)
                        Text(DeskCopy.text("search.open"))
                        Spacer()
                        Text(DeskCopy.text("search.offline"))
                    }.font(.caption).foregroundStyle(Palette.muted).padding(.horizontal, 15).padding(.vertical, 9)
                }.frame(width: 650, height: 465)
            }
        }
        .background(Palette.bg).foregroundStyle(Palette.text)
        .onAppear { focused = true }
        .task { if store.diagnosticCases.isEmpty { await store.loadDiagnosticCases() } }
        .task(id: SearchKey(term: query, session: store.connectionStartedAt, scan: store.diagnosticsScannedAt,
                            visible: store.visibleMetrics.map(\.pid), language: store.localeLanguage,
                            recordingCount: store.sessions.count, latestRecording: store.sessions.first?.id,
                            caseCount: store.diagnosticCases.count, caseRevision: store.caseLibraryRevision)) { await update() }
    }

    private func activateSelection() {
        if displayedTerm != term { refreshLocalResults() }
        guard let selected else { return }
        activate(selected)
    }
    private func activate(_ target: WorkbenchDestination) {
        if case .codeReference(let code) = target { reference = code }
        else if case .parameter(let pid) = target { parameter = pid }
        else { choose(target); dismiss() }
    }
    private func step(by count: Int) {
        if displayedTerm != term { refreshLocalResults() }
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selected } ?? 0
        selected = results[min(max(0, current + count), results.count - 1)].id
    }
    private var term: String { String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }

    private func referenceMatch(_ code: String, _ title: String) -> WorkspaceMatch {
        WorkspaceMatch(target: .codeReference(code), title: code, detail: Cockpit.text("faultGuide") + " · " + title,
                       icon: "book.pages", terms: "")
    }

    private func refreshLocalResults() {
        let sameQuery = displayedTerm == term
        let local = WorkspaceSearch.matches(query: term, in: store)
        var matches = local
        if let entry = FaultReference.shared.entry(code: term, language: store.localeLanguage) {
            matches.insert(referenceMatch(entry.code, entry.title), at: local.first?.title == entry.code ? 1 : 0)
        }
        if !term.isEmpty {
            matches.append(WorkspaceMatch(target: .catalog(term), title: DeskCopy.format("search.catalogQuery", term),
                                          detail: Cockpit.text("garage"), icon: "books.vertical", terms: ""))
        }
        if sameQuery {
            let localIDs = Set(matches.map(\.id))
            matches += results.filter { row in
                if case .codeReference = row.target { return !localIDs.contains(row.id) }
                return false
            }
        }
        results = matches
        if !sameQuery || !matches.contains(where: { $0.id == selected }) { selected = matches.first?.id }
        displayedTerm = term
    }

    private func update() async {
        let term = self.term
        refreshLocalResults()
        guard term.count >= 2 else { return }
        try? await Task.sleep(for: .milliseconds(130))
        guard !Task.isCancelled else { return }
        let language = store.localeLanguage
        let references = await Task.detached(priority: .userInitiated) {
            FaultReference.shared.search(term, language: language).prefix(4).map { ($0.code, $0.title) }
        }.value
        guard !Task.isCancelled, self.term == term else { return }
        results.removeAll { row in
            if case .codeReference(let code) = row.target { return code != term.uppercased() }
            return false
        }
        results += references.filter { $0.0 != term.uppercased() }.map(referenceMatch)
        if !results.contains(where: { $0.id == selected }) { selected = results.first?.id }
    }
}
