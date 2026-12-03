import ApexCore
import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

enum CaseCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "CaseWorkspace") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

/// A completed disk save may arrive while the user is already editing again.
/// Only synchronize the field when its current contents have been saved.
struct CaseOutcomeDraft {
    var text = ""
    private(set) var savedText = ""

    mutating func receiveSavedText(_ value: String) {
        if text == savedText || text.trimmingCharacters(in: .whitespacesAndNewlines) == value {
            text = value
        }
        savedText = value
    }

    var hasChanges: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines) != savedText
    }
}

struct CaseOverviewEntry: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        WorkspaceRoute(title: CaseCopy.text("entry.title"), detail: CaseCopy.text("entry.detail"),
                       symbol: AppPage.cases.symbolName, tint: AppPage.cases.tint) { store.selectedPage = .cases }
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CaseWorkspace: View {
    @EnvironmentObject private var store: Workbench
    @State private var showNewCase = false
    @State private var search = ""
    @FocusState private var searching: Bool

    private var selectedCase: DiagnosticCase? {
        store.diagnosticCases.first { $0.id == store.selectedCaseID }
    }
    private var visibleCases: [DiagnosticCase] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.diagnosticCases.filter { $0.matchesSearch(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WorkspaceHeaderLayout {
                WorkspaceHeading(title: CaseCopy.text("title"), subtitle: CaseCopy.text("subtitle"), page: .cases)
                if !store.diagnosticCases.isEmpty {
                    newCaseButton
                }
            }
            if let message = store.caseStatusMessage {
                HStack {
                    Label(message, systemImage: "info.circle")
                        .font(.system(size: 12)).foregroundStyle(Palette.amber).textSelection(.enabled)
                    Spacer()
                    Button(CaseCopy.text("reload")) { Task { await store.loadDiagnosticCases() } }
                        .buttonStyle(ControlSurface()).disabled(store.caseCaptureInProgress)
                }
            }
            ForEach(store.caseLibraryWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Palette.amber)
            }
            if store.diagnosticCases.isEmpty {
                WorkspaceFeature(title: CaseCopy.text("empty.title"), detail: CaseCopy.text("empty.detail"),
                                 illustration: .caseFolder) { newCaseButton }
                Spacer()
            } else {
                GeometryReader { geometry in
                    let compact = geometry.size.width < 700
                    HSplitView {
                        if !compact { caseLibrary.frame(minWidth: 230, idealWidth: 270, maxWidth: 340) }
                        VStack(alignment: .leading, spacing: 12) {
                            if compact {
                                VectorSelect(CaseCopy.text("select.title"), selection: $store.selectedCaseID,
                                    options: store.diagnosticCases.map { VectorOption(Optional($0.id), $0.title, detail: $0.symptom) },
                                    icon: "folder", expands: true)
                            }
                            if let selectedCase {
                                CaseDetail(diagnosticCase: selectedCase).id(selectedCase.id)
                            } else {
                                WorkspaceEmpty(symbol: "folder", title: CaseCopy.text("select.title"), description: CaseCopy.text("select.detail"))
                            }
                        }
                        .frame(minWidth: compact ? 0 : 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .padding(24).background(Palette.bg).foregroundStyle(Palette.text)
        .sheet(isPresented: $showNewCase) { NewDiagnosticCaseSheet().environmentObject(store) }
        .task { await store.loadDiagnosticCases() }
    }

    private var newCaseButton: some View {
        Button { showNewCase = true } label: {
            Label(CaseCopy.text("new"), systemImage: "plus")
        }.buttonStyle(ControlSurface(appearance: .solid)).disabled(store.caseCaptureInProgress)
    }

    private var caseLibrary: some View {
        VStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField(CaseCopy.text("search"), text: $search)
                    .textFieldStyle(.plain).focused($searching).accessibilityLabel(CaseCopy.text("search"))
                if !search.isEmpty {
                    Button { search = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Palette.muted)
                        .help(L10n.text("Clear search")).accessibilityLabel(L10n.text("Clear search"))
                }
            }
            .searchFieldSurface(focused: searching)
            .padding(.trailing, 12)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(visibleCases) { diagnosticCase in
                        CaseLibraryRow(diagnosticCase: diagnosticCase,
                            selected: store.selectedCaseID == diagnosticCase.id) {
                                store.selectedCaseID = diagnosticCase.id
                            }
                    }
                }.padding(.trailing, 12)
                if visibleCases.isEmpty { Text(CaseCopy.text("search.empty")).foregroundStyle(Palette.muted).padding() }
            }
        }
    }
}

private struct CaseLibraryRow: View {
    let diagnosticCase: DiagnosticCase
    let selected: Bool
    let select: () -> Void

    private var background: Color {
        selected ? Palette.selectionWash.opacity(0.10) : Palette.panel
    }
    private var border: Color { selected ? Palette.selectionWash.opacity(0.5) : Palette.line }

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 7) {
                Text(diagnosticCase.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Text(diagnosticCase.symptom).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
                HStack {
                    Text(L10n.date(diagnosticCase.updatedAt, timeStyle: .omitted))
                    Spacer()
                    Text(CaseCopy.format("visits.count", diagnosticCase.visits.count))
                }.font(.system(size: 10)).foregroundStyle(Palette.muted)
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(border) }
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NewDiagnosticCaseSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var symptom = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            WorkspaceHeading(title: CaseCopy.text("new"), subtitle: CaseCopy.text("new.detail"))
            VStack(alignment: .leading, spacing: 8) {
                Text(CaseCopy.text("field.title")).font(.headline)
                TextField(CaseCopy.text("field.title.placeholder"), text: $title).textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(CaseCopy.text("field.symptom")).font(.headline)
                Text(CaseCopy.text("field.symptom.detail")).font(.callout).foregroundStyle(Palette.muted)
                TextEditor(text: $symptom).font(.body).frame(height: 110)
                    .padding(7).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(CaseCopy.text("field.symptom"))
            }
            if let message = store.caseStatusMessage {
                Text(message).font(.callout).foregroundStyle(Palette.amber)
            }
            HStack {
                Button(L10n.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(CaseCopy.text("create")) {
                    Task {
                        let previousSelection = store.selectedCaseID
                        await store.createDiagnosticCase(title: title, symptom: symptom)
                        if store.selectedCaseID != previousSelection { dismiss() }
                    }
                }
                .buttonStyle(ControlSurface(appearance: .solid))
                .disabled(store.caseCaptureInProgress || symptom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 540).foregroundStyle(Palette.text).background(Palette.bg)
    }
}

private struct CaseDetail: View {
    @EnvironmentObject private var store: Workbench
    let diagnosticCase: DiagnosticCase
    @State private var selectedVisitID: UUID?
    @State private var note = ""
    @State private var includeIdentifiers = false
    @State private var outcomeDraft = CaseOutcomeDraft()
    @State private var operatingCondition = ""
    @State private var identityConfirmationLabel: String?

    private var selectedVisit: DiagnosticCaseVisit? {
        diagnosticCase.visits.first { $0.id == selectedVisitID } ?? diagnosticCase.visits.last
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                WorkspacePanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(CaseCopy.text("field.symptom")).font(.headline)
                        Text(diagnosticCase.symptom).font(.body).textSelection(.enabled)
                        if diagnosticCase.exampleVersion != nil {
                            Label(CaseCopy.text("example.saved"), systemImage: "cpu").font(.caption).foregroundStyle(Palette.amber)
                        } else if diagnosticCase.visits.isEmpty {
                            captureActions
                        } else {
                            DisclosureGroup(CaseCopy.text("capture.followUp")) { captureActions.padding(.top, 12) }
                                .font(.callout)
                        }
                    }
                }
                if let visit = selectedVisit {
                    visitPicker
                    if let first = diagnosticCase.visits.first, first.id != visit.id {
                        CaseComparisonView(baseline: first, followUp: visit)
                    }
                    Button {
                        store.askAboutCaseVisit(caseID: diagnosticCase.id, visitID: visit.id)
                    } label: {
                        Label(CaseCopy.text("assistant.ask"), systemImage: "bubble.left.and.text.bubble.right")
                    }.buttonStyle(ControlSurface()).disabled(store.caseCaptureInProgress)
                    CaseVisitEvidence(visit: visit)
                    leanGuide(visit: visit)
                } else {
                    WorkspacePanel {
                        Text(CaseCopy.text("baseline.empty")).font(.callout).foregroundStyle(Palette.muted)
                    }
                }
                notes
                outcome
                handoff
            }.padding(.leading, 18).padding(.bottom, 24)
        }
        .onAppear { outcomeDraft.receiveSavedText(diagnosticCase.outcome) }
        .onChange(of: diagnosticCase.outcome) { _, value in outcomeDraft.receiveSavedText(value) }
        .alert(CaseCopy.text("identity.title"), isPresented: Binding(get: { identityConfirmationLabel != nil }, set: { if !$0 { identityConfirmationLabel = nil } })) {
            Button(L10n.text("Cancel"), role: .cancel) { identityConfirmationLabel = nil }
            Button(CaseCopy.text("identity.confirm")) {
                guard let label = identityConfirmationLabel else { return }
                identityConfirmationLabel = nil
                Task { await store.captureCaseVisit(caseID: diagnosticCase.id, label: label, confirmVehicle: true) }
            }
        } message: { Text(CaseCopy.text("identity.detail")) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(diagnosticCase.title).font(.system(size: 25, weight: .semibold)).textSelection(.enabled)
            Text(CaseCopy.format("created", L10n.date(diagnosticCase.createdAt, timeStyle: .shortened)))
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
            Button(action: export) {
                Label(CaseCopy.text("handoff.export"), systemImage: "square.and.arrow.up")
            }.buttonStyle(ControlSurface()).disabled(diagnosticCase.visits.isEmpty || store.caseCaptureInProgress)
        }
    }

    private var captureActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(CaseCopy.text("capture.detail")).font(.callout).foregroundStyle(Palette.muted)
            TextField(CaseCopy.text("capture.condition"), text: $operatingCondition).textFieldStyle(.roundedBorder)
                .accessibilityLabel(CaseCopy.text("capture.condition"))
            HStack {
                Button {
                    let kind = CaseCopy.text(diagnosticCase.visits.isEmpty ? "baseline" : "followUp")
                    let condition = operatingCondition.trimmingCharacters(in: .whitespacesAndNewlines)
                    captureVisit(label: condition.isEmpty ? kind : kind + " · " + condition)
                } label: {
                    Label(CaseCopy.text(store.caseCaptureInProgress ? "capture.busy" : (diagnosticCase.visits.isEmpty ? "capture.baseline" : "capture.followUp")), systemImage: "waveform.path.ecg")
                }
                .buttonStyle(ControlSurface(appearance: .solid))
                .disabled(!store.status.isConnected || store.caseCaptureInProgress)
                if store.status.isConnected {
                    WorkspaceTag(text: CaseCopy.text(store.isReplay ? "origin.replay" : (store.status == .demo ? "origin.simulation" : "origin.vehicle")), color: store.status == .demo || store.isReplay ? Palette.amber : Palette.accent)
                }
                if store.caseCaptureInProgress { ProgressView().controlSize(.small) }
            }
            if !store.status.isConnected {
                ViewThatFits(in: .horizontal) {
                    HStack { connectionButtons }
                    VStack(alignment: .leading) { connectionButtons }
                }
                .disabled(store.status == .connecting || store.caseCaptureInProgress)
            }
        }
    }

    @ViewBuilder private var connectionButtons: some View {
        Button(CaseCopy.text("connect")) { store.showConnection = true }.buttonStyle(ControlSurface())
        if store.lastSuccessfulConnection != nil {
            Button(CaseCopy.text("reconnect")) { store.reconnectLastAdapter() }.buttonStyle(ControlSurface())
        }
    }

    private var visitPicker: some View {
        VectorSelect(CaseCopy.text("visit"), selection: Binding(get: { selectedVisit?.id }, set: { selectedVisitID = $0 }),
            options: diagnosticCase.visits.map { visit in
                VectorOption(Optional(visit.id), visit.label + " · " + L10n.date(visit.capturedAt, timeStyle: .shortened), icon: "clock")
            }, showsLabel: true, icon: "clock.arrow.circlepath", expands: true)
    }

    private var notes: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(CaseCopy.text("notes.title")).font(.headline)
                ForEach(diagnosticCase.notes) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.text).font(.callout).textSelection(.enabled)
                        Text(L10n.date(entry.createdAt, timeStyle: .shortened)).font(.caption).foregroundStyle(Palette.muted)
                    }
                    Divider()
                }
                TextField(CaseCopy.text("notes.placeholder"), text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...5)
                Button(CaseCopy.text("notes.add")) {
                    Task {
                        let previousCount = diagnosticCase.notes.count
                        let submittedNote = note
                        await store.addCaseNote(caseID: diagnosticCase.id, text: submittedNote)
                        if let saved = store.diagnosticCases.first(where: { $0.id == diagnosticCase.id }),
                           saved.notes.count > previousCount, note == submittedNote { note = "" }
                    }
                }.buttonStyle(ControlSurface()).disabled(store.caseCaptureInProgress || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var outcome: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(CaseCopy.text("outcome.title")).font(.headline)
                Text(CaseCopy.text("outcome.detail")).font(.callout).foregroundStyle(Palette.muted)
                TextField(CaseCopy.text("outcome.placeholder"), text: $outcomeDraft.text, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(3...7)
                    .accessibilityLabel(CaseCopy.text("outcome.title"))
                Button(CaseCopy.text("outcome.save")) {
                    let submittedText = outcomeDraft.text
                    Task { await store.setCaseOutcome(caseID: diagnosticCase.id, text: submittedText) }
                }.buttonStyle(ControlSurface()).disabled(store.caseCaptureInProgress || !outcomeDraft.hasChanges)
            }
        }
    }

    private var handoff: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(CaseCopy.text("handoff.title")).font(.headline)
                Text(CaseCopy.text("handoff.detail")).font(.callout).foregroundStyle(Palette.muted)
                Toggle(CaseCopy.text("handoff.identifiers"), isOn: $includeIdentifiers).font(.callout)
                Button(action: export) {
                    Label(CaseCopy.text("handoff.export"), systemImage: "square.and.arrow.up")
                }.buttonStyle(ControlSurface()).disabled(diagnosticCase.visits.isEmpty || store.caseCaptureInProgress)
            }
        }
    }

    private func captureVisit(label: String) {
        if store.caseNeedsIdentityConfirmation(caseID: diagnosticCase.id) {
            identityConfirmationLabel = label
        } else {
            Task { await store.captureCaseVisit(caseID: diagnosticCase.id, label: label) }
        }
    }

    @ViewBuilder private func leanGuide(visit: DiagnosticCaseVisit) -> some View {
        let ecus = Set(visit.snapshot.codes.filter { $0.code == "P0171" }.map(\.ecu)
            + (visit.freezeFrame?.frames.filter { $0.triggerCode == "P0171" }.map(\.ecu) ?? [])).sorted()
        CaseGuideSection(visit: visit) {
        if !ecus.isEmpty || !visit.leanWindows.isEmpty {
            CaseLeanGuideView(visit: visit,
                canCapture: store.canCaptureLeanWindow(caseID: diagnosticCase.id, visitID: visit.id),
                isCapturing: store.caseCaptureInProgress) { condition, ecu, confirmed, applicabilityConfirmed in
                    Task {
                        await store.captureLeanWindow(caseID: diagnosticCase.id, visitID: visit.id,
                            condition: condition, ecu: ecu, prerequisitesConfirmed: confirmed,
                            engineApplicabilityConfirmed: applicabilityConfirmed)
                    }
                }
        }
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.title = CaseCopy.text("handoff.export")
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = "OBDVektor-case-\(diagnosticCase.id.uuidString.prefix(8)).html"
        panel.canCreateDirectories = true
        NativeMenuLocalization.localizePanel(panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await store.exportDiagnosticCase(caseID: diagnosticCase.id, to: url, includeIdentifiers: includeIdentifiers) }
    }
}

private struct CaseVisitEvidence: View {
    let visit: DiagnosticCaseVisit

    private var missingEvidence: [String] {
        var missing = visit.errors
        if visit.snapshot.diagnosticCoverage.isEmpty { missing.append(CaseCopy.text("missing.diagnostics")) }
        if visit.snapshot.readinessCoverage.isEmpty { missing.append(CaseCopy.text("missing.readiness")) }
        if visit.freezeFrame == nil { missing.append(freezeMissingText) }
        if visit.monitorDiscovery == nil { missing.append(CaseCopy.text("missing.monitors")) }
        if visit.trace.isEmpty { missing.append(CaseCopy.text("missing.trace")) }
        return missing
    }

    private var freezeMissingText: String {
        if visit.freezeFramePending { return CaseCopy.text("freeze.pending") }
        if let error = visit.freezeFrameError { return error }
        return CaseCopy.text(visit.freezeFrameAttempted ? "missing.freeze" : "freeze.notRequested")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(visit.vehicleName).font(.headline)
                        Spacer()
                        WorkspaceTag(text: CaseCopy.text("origin." + visit.origin.rawValue), color: visit.origin == .vehicle ? Palette.accent : Palette.amber)
                    }
                    Text(CaseCopy.format("captured", L10n.date(visit.capturedAt, timeStyle: .standard))).font(.caption).foregroundStyle(Palette.muted)
                    Text(visit.snapshot.identity.protocolName).font(.system(.caption, design: .monospaced)).foregroundStyle(Palette.muted)
                    Text(CaseCopy.format("evidence.count", visit.snapshot.readings.count, visit.trace.count, visit.monitorResults.count))
                        .font(.callout).foregroundStyle(Palette.muted)
                    if let first = visit.trace.map(\.timestamp).min(), let last = visit.trace.map(\.timestamp).max() {
                        Text(CaseCopy.format("trace.range", L10n.date(first, timeStyle: .standard), L10n.date(last, timeStyle: .standard)))
                            .font(.caption).foregroundStyle(Palette.muted)
                    }
                    if visit.snapshot.codes.isEmpty {
                        Text(CaseCopy.text(visit.snapshot.diagnosticCoverage.contains { $0.service.status != nil && $0.state == .success } ? "faults.empty" : "faults.unknown")).font(.callout)
                    } else {
                        ForEach(visit.snapshot.codes) { code in
                            HStack(alignment: .top) {
                                Text(code.code).font(.system(.body, design: .monospaced)).foregroundStyle(Palette.accent)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(visit.faultTitle(code: code.code)).font(.callout)
                                    Text(code.ecu + " · " + CaseCopy.text("memory." + code.status.rawValue)).font(.caption).foregroundStyle(Palette.muted)
                                    if let reference = visit.faultReferences.first(where: { $0.code == code.code }) {
                                        ForEach(reference.sources, id: \.absoluteString) { source in
                                            Link(CaseCopy.format("reference.source", source.host ?? source.absoluteString), destination: source)
                                                .font(.caption).foregroundStyle(Palette.accent)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if !visit.trace.isEmpty { CaseTraceEvidence(measurements: visit.trace) }
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(CaseCopy.text("coverage.title")).font(.headline)
                    ForEach(visit.snapshot.diagnosticCoverage) { coverage in
                        HStack {
                            Text(CaseCopy.format("coverage.service", coverage.ecu, coverage.service.rawValue))
                            Spacer()
                            Text(CaseCopy.text("coverage." + coverage.state.rawValue))
                                .foregroundStyle(coverage.state == .success ? Palette.muted : Palette.amber)
                        }.font(.callout)
                    }
                    ForEach(visit.snapshot.readinessCoverage) { readiness in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(CaseCopy.format("readiness.ecu", readiness.ecu, CaseCopy.text("coverage." + readiness.state.rawValue)))
                                .font(.callout).foregroundStyle(readiness.state == .success ? Palette.text : Palette.amber)
                            ForEach(readiness.monitors) { monitor in
                                HStack {
                                    Text(L10n.text(monitor.name))
                                    Spacer()
                                    Text(CaseCopy.text(monitor.complete ? "readiness.complete" : "readiness.incomplete"))
                                        .foregroundStyle(monitor.complete ? Palette.muted : Palette.amber)
                                }.font(.caption)
                            }
                        }
                    }
                }
            }
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 12) {
                    Text(CaseCopy.text("freeze.title")).font(.headline)
                    if let freeze = visit.freezeFrame {
                        Text(CaseCopy.text("freeze." + freeze.state.rawValue)).font(.callout).foregroundStyle(Palette.muted)
                        ForEach(freeze.frames) { frame in
                            Text(frame.triggerCode + " · " + frame.ecu).font(.system(.callout, design: .monospaced))
                            ForEach(frame.readings) { reading in
                                HStack {
                                    Text(reading.definition.localizedName)
                                    Spacer()
                                    Text(L10n.number(reading.value, decimals: reading.definition.decimals) + " " + reading.definition.localizedUnit).monospacedDigit()
                                }.font(.caption).foregroundStyle(Palette.muted)
                            }
                        }
                    } else {
                        Text(freezeMissingText).font(.callout).foregroundStyle(Palette.muted)
                    }
                    Divider()
                    Text(CaseCopy.text("monitors.title")).font(.headline)
                    if let discovery = visit.monitorDiscovery {
                        Text(CaseCopy.text("monitors." + discovery.state.rawValue)).font(.callout).foregroundStyle(Palette.muted)
                        if let retrievedAt = visit.monitorDiscoveryReadAt {
                            Text(CaseCopy.format("monitors.discoveryRetrieved", L10n.date(retrievedAt, timeStyle: .standard)))
                                .font(.caption).foregroundStyle(Palette.muted)
                        }
                    }
                    if let retrievedAt = visit.monitorResultsReadAt {
                        Text(CaseCopy.format("monitors.resultsRetrieved", L10n.date(retrievedAt, timeStyle: .standard)))
                            .font(.caption).foregroundStyle(Palette.muted)
                    }
                    ForEach(visit.monitorResults) { result in
                        HStack {
                            Text(String(format: "%@ · MID %02X · TID %02X", result.ecu, result.mid, result.testID))
                                .font(.system(.caption, design: .monospaced))
                            Spacer()
                            Text(CaseCopy.text(result.passed.map { $0 ? "monitors.within" : "monitors.outside" } ?? "monitors.uninterpreted"))
                                .font(.caption).foregroundStyle(result.passed == false ? Palette.amber : Palette.muted)
                        }
                    }
                }
            }
            if !missingEvidence.isEmpty {
                WorkspacePanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(CaseCopy.text("missing.title"), systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(Palette.amber)
                        ForEach(Array(missingEvidence.enumerated()), id: \.offset) { _, message in
                            Text(message).font(.callout).foregroundStyle(Palette.muted).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}

private struct CaseComparisonView: View {
    let baseline: DiagnosticCaseVisit
    let followUp: DiagnosticCaseVisit

    private var comparison: DiagnosticCaseComparison {
        DiagnosticCaseComparison(baseline: baseline, followUp: followUp, confirmedSameVehicle: followUp.sameVehicleConfirmed)
    }

    var body: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 14) {
                Text(CaseCopy.text("comparison.title")).font(.headline)
                Text(CaseCopy.format("comparison.dates", L10n.date(baseline.capturedAt, timeStyle: .shortened), L10n.date(followUp.capturedAt, timeStyle: .shortened)))
                    .font(.caption).foregroundStyle(Palette.muted)
                if comparison.identity != .sameVehicle {
                    Text(CaseCopy.text("comparison." + comparison.identity.rawValue)).font(.callout).foregroundStyle(Palette.amber)
                } else {
                    if comparison.faultChanges.isEmpty { Text(CaseCopy.text("comparison.empty")).font(.callout).foregroundStyle(Palette.muted) }
                    ForEach(comparison.faultChanges) { change in
                        HStack(alignment: .top) {
                            Text(change.code + " · " + change.ecu + " · " + CaseCopy.text("memory." + change.status.rawValue))
                                .font(.system(.caption, design: .monospaced))
                            Spacer()
                            Text(CaseCopy.text("change." + change.state.rawValue)).font(.callout)
                                .foregroundStyle(change.state == .notRechecked || change.state == .reportedWithUnknownBaseline ? Palette.amber : Palette.muted)
                        }
                    }
                    ForEach(comparison.readinessChanges) { change in
                        HStack(alignment: .top) {
                            Text(L10n.text(change.name) + " · " + change.ecu).font(.callout)
                            Spacer()
                            Text(CaseCopy.text("readinessChange." + change.state.rawValue)).font(.callout)
                                .foregroundStyle(change.state == .notRechecked ? Palette.amber : Palette.muted)
                        }
                    }
                    Text(CaseCopy.text("comparison.detail")).font(.caption).foregroundStyle(Palette.muted)
                }
            }
        }
    }
}

private struct CaseTraceEvidence: View {
    let measurements: [RecordedMeasurement]
    @State private var selectedID = ""

    private var channels: [RecordingSignalID] {
        Array(Set(measurements.map(\.channelID))).sorted { $0.rawValue < $1.rawValue }
    }
    private var selected: RecordingSignalID? {
        channels.first { $0.rawValue == selectedID } ?? channels.first
    }
    private var samples: [RecordedMeasurement] {
        measurements.filter { $0.channelID == selected }
    }
    private var sources: [SessionSourceAnalysis] {
        let grouped = Dictionary(grouping: samples, by: \.ecu)
        return grouped.keys.sorted().map {
            SessionSourceAnalysis(RecordingSignalStream(ecu: $0, measurements: grouped[$0] ?? []))
        }
    }

    var body: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                Text(CaseCopy.text("trace.title")).font(.headline)
                VectorSelect(CaseCopy.text("trace.signal"), selection: Binding(get: { selected?.rawValue ?? "" }, set: { selectedID = $0 }),
                    options: channels.map { channel in
                        let sample = measurements.first { $0.channelID == channel }
                        return VectorOption(channel.rawValue, (sample.map { $0.displayName(in: L10n.language) } ?? channel.rawValue) + " · " + channel.displayUnit(in: L10n.language), icon: "waveform.path", detail: channel.rawValue)
                    }, showsLabel: true, icon: "waveform.path", expands: true)
                Chart {
                    ForEach(sources) { source in
                        if let first = source.samples.first, let last = source.samples.last {
                            ForEach(source.chartPoints(in: first.timestamp...last.timestamp, maximumPoints: 300)) { point in
                                LineMark(x: .value(CaseCopy.text("trace.time"), point.timestamp),
                                         y: .value(selected?.displayUnit(in: L10n.language) ?? "", point.value),
                                         series: .value("segment", source.ecu + "-" + String(point.segment)))
                                    .foregroundStyle(by: .value(CaseCopy.text("trace.ecu"), source.ecu))
                                    .interpolationMethod(.linear)
                                if source.samples.count == 1 {
                                    PointMark(x: .value(CaseCopy.text("trace.time"), point.timestamp),
                                              y: .value(selected?.displayUnit(in: L10n.language) ?? "", point.value))
                                        .foregroundStyle(by: .value(CaseCopy.text("trace.ecu"), source.ecu))
                                }
                            }
                        }
                    }
                }
                .frame(height: 180)
                .chartYAxisLabel(selected?.displayUnit(in: L10n.language) ?? "")
                .chartLegend(position: .bottom)
                Text(CaseCopy.text("trace.detail")).font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }
}
