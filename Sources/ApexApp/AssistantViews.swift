import ApexCore
import AppKit
import SwiftUI

struct AssistantPage: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @ObservedObject private var assistant: AssistantController
    @State private var showPreview = false
    @State private var inspectedTurnID: UUID?
    @State private var detailsExpanded = false
    @State private var hoveredTurnID: UUID?
    @State private var followsResponse = true
    @State private var jumpToLatest = 0
    @FocusState private var composerFocused: Bool

    init(assistant: AssistantController = .shared) {
        _assistant = ObservedObject(wrappedValue: assistant)
    }

    private var shortcuts: [AssistantQuestionShortcut] {
        if let scope = store.assistantSavedVisit {
            let snapshot = scope.visit.snapshot
            let evidence = AssistantQuestionEvidence(
                faults: snapshot.codes.map { code in
                    VehicleFault(id: code.id, code: code.code, title: scope.visit.faultTitle(code: code.code),
                        status: code.status.rawValue, ecu: code.ecu, detail: "")
                },
                readiness: snapshot.monitors.map { ReadinessItem(id: $0.id, name: $0.name, complete: $0.complete, ecu: $0.ecu) },
                readings: snapshot.readings,
                selectedPID: snapshot.readings.first?.definition.id ?? 0x0C,
                freezeFrames: scope.visit.freezeFrame?.frames ?? [], monitorResults: scope.visit.monitorResults,
                diagnosticCoverage: snapshot.diagnosticCoverage)
            return AssistantQuestions.shortcuts(evidence)
        }
        return AssistantQuestions.shortcuts(AssistantQuestionEvidence.capture(store))
    }

    private var currentMeasurementTime: Date? {
        guard store.assistantSavedVisit == nil else { return nil }
        return (store.rawReadings.map(\.timestamp) + store.customSensorReadings.map(\.timestamp)).max()
    }

    private var contextName: String {
        if let scope = store.assistantSavedVisit { return scope.visit.vehicleName }
        if store.status.isConnected { return store.vehicle.localizedName }
        return AssistantCopy.text("studio.noVehicle")
    }

    private var canStartNewChat: Bool {
        !assistant.turns.isEmpty || assistant.isSending || !assistant.draft.isEmpty || assistant.detailedSignal != nil
    }

    private var headerActions: [VectorMenuAction] {
        [
            VectorMenuAction(AssistantCopy.text("provider.title"), icon: "key.horizontal", action: openProviderSettings),
            VectorMenuAction(AssistantCopy.text("provider.refresh"), icon: "arrow.clockwise",
                enabled: assistant.hasKey && !assistant.isLoadingModels && !assistant.isSending,
                action: { assistant.refreshModels(invalidate: true) })
        ]
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 780
            let inset: CGFloat = compact ? 22 : 36
            VStack(spacing: 0) {
                header(compact: compact)
                if store.assistantSavedVisit != nil { savedVisitBanner.padding(.horizontal, inset).padding(.bottom, 14) }
                if store.profileBuilder.activeStimulus != nil && store.assistantSavedVisit == nil {
                    InlineStimulusBanner()
                        .frame(maxWidth: 920)
                        .padding(.horizontal, inset)
                        .padding(.bottom, 12)
                }
                conversation(compact: compact, inset: inset)
                composer(compact: compact, inset: inset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.bg)
        .sheet(isPresented: $showPreview) { AssistantContextSheet().environmentObject(assistant) }
        .sheet(isPresented: Binding(get: { inspectedTurnID != nil }, set: { if !$0 { inspectedTurnID = nil } })) {
            if let turnID = inspectedTurnID { AssistantAnswerContextSheet(turnID: turnID, assistant: assistant) }
        }
        .background {
            Button(AssistantCopy.text("chat.focus")) { composerFocused = true }
                .keyboardShortcut("l", modifiers: .command).hidden().frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onExitCommand {
            if assistant.isSending { assistant.stopResponse() }
            else if detailsExpanded { detailsExpanded = false }
        }
        .onAppear { assistant.synchronizeVehicle(store) }
        .task(id: assistant.provider) { assistant.loadModelsIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            assistant.loadModelsIfNeeded()
        }
        .onChange(of: store.connectionStartedAt) { _, _ in synchronizeContext() }
        .onChange(of: store.vehicle.vin) { _, _ in synchronizeContext() }
        .onChange(of: store.status) { _, _ in synchronizeContext() }
        .onChange(of: store.assistantSavedVisit?.sessionKey) { _, _ in synchronizeContext() }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 14) {
            WorkspaceHeading(title: AppPage.assistant.navigationTitle, subtitle: contextName, page: .assistant)
            Spacer(minLength: 10)
            Button {
                assistant.clear()
                detailsExpanded = false
                composerFocused = true
            } label: {
                Label(AssistantCopy.text("chat.clear"), systemImage: "square.and.pencil")
            }
            .buttonStyle(ControlSurface(appearance: .quiet)).disabled(!canStartNewChat)
            .keyboardShortcut("n", modifiers: [.command, .shift]).help(AssistantCopy.text("chat.newShortcut"))
            VectorActionMenu(AssistantCopy.text("studio.chatActions"), icon: "ellipsis", iconOnly: true, items: headerActions)
        }
        .padding(.horizontal, compact ? 22 : 28).padding(.top, 18).padding(.bottom, 13)
    }

    private var savedVisitBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(Palette.muted)
                .frame(width: 36, height: 36)
                .background(Palette.text.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
            if let scope = store.assistantSavedVisit {
                VStack(alignment: .leading, spacing: 5) {
                    Text(scope.caseTitle + " · " + scope.visit.label)
                        .font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        .help(scope.caseTitle + " · " + scope.visit.label)
                    Text(AssistantCopy.format("studio.savedTimestamp", L10n.date(scope.visit.capturedAt, timeStyle: .standard))
                         + " · " + CaseCopy.text("origin." + scope.visit.origin.rawValue))
                        .font(.system(size: 10)).foregroundStyle(Palette.muted)
                }
            }
            Spacer(minLength: 8)
            Button {
                store.returnToLiveAssistant(using: assistant)
                detailsExpanded = false
            } label: {
                Label(AssistantCopy.text("studio.returnLive"), systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(ControlSurface()).help(AssistantCopy.text("saved.returnLive"))
        }
        .padding(12)
        .background(Palette.panel.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line.opacity(0.65)))
        .frame(maxWidth: 920)
    }

    private func conversation(compact: Bool, inset: CGFloat) -> some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    if assistant.turns.isEmpty {
                        introduction(compact: compact)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: max(0, viewport.size.height - 44), alignment: .center)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 34) {
                            ForEach(assistant.turns) { turn in message(turn, compact: compact).id(turn.id) }
                            if let reply = assistant.liveReply {
                                message(reply, compact: compact, phase: assistant.generationPhase).id(reply.id)
                            }
                        }
                        .padding(.top, 24)
                    }
                    if let issue = assistant.chatIssue { requestIssue(issue) }
                }
                .padding(.horizontal, inset).padding(.bottom, 24)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(alignment: .topLeading) {
                    if !assistant.turns.isEmpty {
                        AssistantTranscriptScroll(replyID: assistant.liveReply?.id, jump: jumpToLatest) {
                            followsResponse = $0
                        }
                        .frame(width: 0, height: 0).accessibilityHidden(true)
                    }
                }
            }
            .onChange(of: assistant.turns.isEmpty) { _, empty in
                if empty { followsResponse = true }
            }
            .overlay(alignment: .bottomTrailing) {
                if !followsResponse && (assistant.isSending || assistant.turns.last?.role == .assistant || assistant.chatIssue != nil) {
                    Button { jumpToLatest += 1 } label: {
                        Label(AssistantCopy.text(assistant.chatIssue == nil ? "studio.latestReply" : "studio.latestRequest"),
                              systemImage: "arrow.down")
                    }
                    .buttonStyle(ControlSurface()).padding(.trailing, inset).padding(.bottom, 12)
                }
            }
        }
    }

    private func introduction(compact: Bool) -> some View {
        VStack(spacing: 21) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 32, weight: .medium)).symbolRenderingMode(.hierarchical)
                .foregroundStyle(AppPage.assistant.tint).frame(width: 69, height: 69)
                .background(colorScheme == .dark ? Palette.panel : AppPage.assistant.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 19))
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(AssistantCopy.text("chat.welcome"))
                    .font(.system(size: compact ? 27 : 32, weight: .medium)).tracking(-0.9)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: 620)
            if shortcuts.isEmpty {
                if store.assistantSavedVisit == nil && !store.status.isConnected {
                    Button(AssistantCopy.text("studio.connect")) { store.showConnection = true }
                        .buttonStyle(ControlSurface())
                }
            } else {
                VehicleFilterLayout(minimumWidth: 175, spacing: 10) {
                    ForEach(Array(shortcuts.prefix(3))) { shortcut in shortcutCard(shortcut) }
                }.padding(.top, 9)
            }
            HStack(spacing: 10) {
                Button(action: previewContext) {
                    Label(AssistantCopy.text("context.preview"), systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(ControlSurface())
                if !assistant.hasKey {
                    Button(action: openProviderSettings) {
                        Label(AssistantCopy.text("provider.configure"), systemImage: "key.horizontal")
                    }
                    .buttonStyle(ControlSurface(appearance: .quiet))
                }
            }
        }
        .padding(.vertical, 22)
        .frame(maxWidth: 750)
    }

    private func shortcutCard(_ shortcut: AssistantQuestionShortcut) -> some View {
        Button { useShortcut(shortcut) } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .top, spacing: 8) {
                    Text(shortcut.title).font(.system(size: 12, weight: .medium))
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up.left").font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.muted)
                }
                Text(shortcut.evidence).font(.system(size: 10)).foregroundStyle(Palette.muted)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, minHeight: 69, alignment: .topLeading)
            .padding(14).contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(AssistantSuggestionStyle()).help(shortcut.prompt)
        .accessibilityLabel(shortcut.title + ". " + shortcut.evidence)
    }

    @ViewBuilder private func message(_ turn: AssistantTurn, compact: Bool, phase: AssistantGenerationPhase? = nil) -> some View {
        if turn.role == .user {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(AssistantCopy.text("chat.you")).font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1.2)
                    Spacer(minLength: 0)
                    Text(turn.timestamp, style: .time).font(.system(size: 10, design: .monospaced))
                    copyButton(turn)
                }.foregroundStyle(Palette.muted)
                Text(turn.text).font(.system(size: 14)).lineSpacing(5)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(17)
            .frame(maxWidth: compact ? 560 : 680, alignment: .leading)
            .background(Palette.text.opacity(0.035), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.text.opacity(0.035)))
            .padding(.leading, compact ? 28 : 70)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .onHover { hoveredTurnID = $0 ? turn.id : nil }
        } else {
            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 10) {
                    AssistantIdentityMark()
                    Text("OBDVEKTOR").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.6)
                    if let evidence = turn.evidence {
                        Text(evidence.modelName).font(.system(size: 10)).foregroundStyle(Palette.muted)
                            .lineLimit(1).truncationMode(.middle).help(evidence.modelID ?? evidence.modelName)
                    }
                    Spacer(minLength: 8)
                    if phase == nil, turn.evidence != nil {
                        Button { inspectedTurnID = turn.id } label: {
                            Image(systemName: "doc.text.magnifyingglass").font(.system(size: 12)).frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain).foregroundStyle(Palette.muted)
                        .help(AssistantCopy.text("evidence.inspect")).accessibilityLabel(AssistantCopy.text("evidence.inspect"))
                    }
                    if phase == nil { copyButton(turn) }
                }
                if !turn.toolCalls.isEmpty {
                    AssistantToolTraceStrip(toolCalls: turn.toolCalls) {
                        store.openProfileBuilder()
                    }
                }
                if !turn.text.isEmpty {
                    AssistantReplyView(text: turn.text, language: L10n.language).equatable()
                }
                if let phase {
                    AssistantGenerationIndicator(phase: phase)
                } else if turn.isPartial {
                    Label(AssistantCopy.text("chat.partial"), systemImage: "ellipsis.message")
                        .font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
                if phase == nil, let evidence = turn.evidence {
                    AssistantEvidenceStamp(evidence: evidence,
                        newerMeasurements: evidence.hasNewerMeasurements(currentMeasurementTime),
                        newerDiagnostics: store.assistantSavedVisit == nil && evidence.hasNewerDiagnostics(store.diagnosticsScannedAt),
                        onInspect: { inspectedTurnID = turn.id })
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hoveredTurnID = $0 ? turn.id : nil }
        }
    }

    private func copyButton(_ turn: AssistantTurn) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(turn.text, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc").font(.system(size: 11)).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain).foregroundStyle(Palette.muted)
        .opacity(hoveredTurnID == turn.id ? 1 : 0.65)
        .help(AssistantCopy.text("reply.copy")).accessibilityLabel(AssistantCopy.text("reply.copy"))
    }

    private func requestIssue(_ issue: AssistantIssue) -> some View {
        let stopped: Bool
        if case .stopped = issue { stopped = true } else { stopped = false }
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: stopped ? "stop.circle" : "exclamationmark.circle")
                .font(.system(size: 15)).foregroundStyle(stopped ? Palette.muted : Palette.amber)
            Text(issue.message).font(.system(size: 12)).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if assistant.canRetry {
                Button(AssistantCopy.text("chat.retry")) {
                    assistant.send(store, language: locale.language.languageCode?.identifier ?? "de", retry: true)
                }.buttonStyle(ControlSurface()).disabled(assistant.isSending)
            }
        }
        .padding(15)
        .background(Palette.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line.opacity(0.7)))
    }

    private func composer(compact: Bool, inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let issue = assistant.settingsIssue {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.amber)
                    Text(issue.message).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                    Button(AssistantCopy.text("provider.title"), action: openProviderSettings)
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Palette.accent)
                }.padding(.horizontal, 4)
            }
            AssistantComposer(assistant: assistant, detailsExpanded: $detailsExpanded, focus: $composerFocused,
                compact: compact, shortcuts: shortcuts, onPreview: previewContext,
                onSettings: openProviderSettings, onShortcut: useShortcut,
                onSend: { assistant.send(store, language: locale.language.languageCode?.identifier ?? "de") })
            HStack {
                Text(AssistantCopy.format("studio.sendCaption", assistant.provider.displayName))
                    .font(.system(size: 9)).foregroundStyle(Palette.muted.opacity(0.8))
                Spacer()
                Text(assistant.isSending ? AssistantCopy.text("studio.stopShortcut") : "⌘↩ " + AssistantCopy.text("chat.send"))
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted.opacity(0.65))
            }.padding(.horizontal, 4)
        }
        .padding(.horizontal, inset).padding(.top, 9).padding(.bottom, compact ? 15 : 23)
        .frame(maxWidth: 920)
        .frame(maxWidth: .infinity)
    }

    private func previewContext() {
        assistant.preview(store)
        showPreview = assistant.context != nil
    }

    private func useShortcut(_ shortcut: AssistantQuestionShortcut) {
        assistant.draft = shortcut.prompt
        if let signal = shortcut.detailedSignal { assistant.detailedSignal = signal }
        composerFocused = true
    }

    private func synchronizeContext() {
        assistant.synchronizeVehicle(store)
        guard store.assistantSavedVisit == nil else { return }
        inspectedTurnID = nil
        detailsExpanded = false
        followsResponse = true
        jumpToLatest += 1
    }

    private func openProviderSettings() {
        store.settingsTab = .providers
        store.showSettings = true
    }
}

/// Track the native viewport so a growing message cannot be mistaken for the reader scrolling away.
private struct AssistantTranscriptScroll: NSViewRepresentable {
    let replyID: UUID?
    let jump: Int
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.changed = changed
        view.attach()
        if (replyID != nil && replyID != view.replyID) || jump != view.jump {
            view.followLatest()
        }
        view.replyID = replyID
        view.jump = jump
    }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.detach() }

    final class Observer: NSView {
        var changed: ((Bool) -> Void)?
        var replyID: UUID?
        var jump = 0
        private weak var scroll: NSScrollView?
        private var following = true
        private var adjusting = false
        private var lastOrigin: CGFloat = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        func attach() {
            guard let next = enclosingScrollView, next !== scroll, let document = next.documentView else { return }
            detach()
            scroll = next
            lastOrigin = next.contentView.bounds.minY
            document.postsFrameChangedNotifications = true
            next.contentView.postsBoundsChangedNotifications = true
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(documentResized), name: NSView.frameDidChangeNotification, object: document)
            center.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: next.contentView)
            documentResized()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            scroll = nil
        }

        func followLatest() {
            setFollowing(true)
            documentResized()
        }

        @objc private func documentResized() {
            guard following, let scroll, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let end = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            var bounds = clip.bounds
            bounds.origin.y = end
            let target = clip.constrainBoundsRect(bounds).origin
            guard abs(clip.bounds.minY - target.y) > 0.5 else { return }
            adjusting = true
            clip.scroll(to: target)
            scroll.reflectScrolledClipView(clip)
            lastOrigin = clip.bounds.minY
            adjusting = false
        }

        @objc private func viewportChanged() {
            guard !adjusting, let scroll, let doc = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            let origin = scroll.contentView.bounds.minY
            let distance = doc.isFlipped ? doc.bounds.maxY - visible.maxY : visible.minY - doc.bounds.minY
            if distance <= 12 {
                setFollowing(true)
            } else if (doc.isFlipped ? lastOrigin - origin : origin - lastOrigin) > 0.5 {
                setFollowing(false)
            }
            lastOrigin = origin
        }

        private func setFollowing(_ value: Bool) {
            guard value != following else { return }
            following = value
            Task { @MainActor [weak self] in
                guard let self, self.following == value else { return }
                self.changed?(value)
            }
        }
    }
}

struct AssistantGenerationIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let phase: AssistantGenerationPhase

    var body: some View {
        HStack(spacing: 9) {
            if reduceMotion {
                dots(at: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                    dots(at: tick.date.timeIntervalSinceReferenceDate)
                }
            }
            Text(phase.label).font(.system(size: 12)).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase.label)
    }

    private func dots(at time: TimeInterval?) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<3) { index in
                let beat = ((time ?? 0) + 1.2 - Double(index) * 0.14)
                    .truncatingRemainder(dividingBy: 1.2)
                let lift = time != nil && beat < 0.48 ? sin(.pi * beat / 0.48) : 0
                Circle().fill(Palette.accent).frame(width: 4, height: 4)
                    .opacity(0.65 + 0.35 * lift).offset(y: -3 * lift)
            }
        }
        .frame(height: 14)
    }
}

private struct AssistantIdentityMark: View {
    var body: some View {
        OBDVektorIcon().frame(width: 30, height: 30)
    }
}

private struct AssistantSuggestionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration) }

    private struct Surface: View {
        let configuration: Configuration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(Palette.text.opacity(hovering ? 0.045 : 0.02), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(hovering ? Palette.muted.opacity(0.45) : Palette.line.opacity(0.75)))
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

private struct AssistantToolTraceStrip: View {
    let toolCalls: [AIToolCallRecord]
    let onOpenProfile: () -> Void
    @State private var expanded = false

    private var summary: String {
        toolCalls.count == 1
            ? AssistantCopy.text("tools.used.one")
            : AssistantCopy.format("tools.used", toolCalls.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                        Text(summary)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.text)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line.opacity(0.75)) }
                }
                .buttonStyle(.plain)

                if toolCalls.contains(where: { $0.name == "vector_submit_draft" || $0.name == "vector_request_sweep" || $0.name == "vector_request_stimulus" }) {
                    Button(action: onOpenProfile) {
                        Label(AssistantCopy.text("tools.openProfile"), systemImage: "square.stack.3d.up")
                    }
                    .buttonStyle(ControlSurface(appearance: .quiet))
                }
            }

            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(toolCalls) { call in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(call.isError ? Palette.amber : Palette.accent)
                                    .frame(width: 5, height: 5)
                                Text(call.name)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                if call.isError {
                                    WorkspaceTag(text: AssistantCopy.text("tools.error"), color: Palette.amber)
                                }
                                Spacer()
                                Text(call.timestamp, format: .dateTime.hour().minute().second())
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(Palette.muted)
                            }
                            if call.argumentsJSON != "{}" {
                                Text(call.argumentsJSON)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Palette.muted)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.bg.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                .padding(10)
                .background(Palette.panel.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.6)) }
            }
        }
    }
}
