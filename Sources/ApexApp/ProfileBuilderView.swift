import ApexCore
import SwiftUI

private enum ProfileBuilderTab: String, CaseIterable, Identifiable {
    case candidates, records, writes
    var id: Self { self }
    var title: String { ProfileCopy.text("tab." + rawValue) }
    var icon: String {
        switch self {
        case .candidates: "checkmark.seal"
        case .records: "waveform.path.ecg.rectangle"
        case .writes: "wrench.and.screwdriver"
        }
    }
}

private enum CandidateFilter: String, CaseIterable, Identifiable {
    case all, validated, pending, accepted, writes
    var id: Self { self }
    var title: String { ProfileCopy.text("filter." + rawValue) }
}

struct ProfileBuilderView: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var activeTab: ProfileBuilderTab = .candidates
    @State private var candidateFilter: CandidateFilter = .all
    @State private var showSaveSheet = false
    @State private var saveProfileName = ""
    @State private var showCustomStimulus = false
    @State private var customStimulusPrompt = ""
    @State private var customStimulusDirection: StimulusDirection = .change
    @State private var showEditDecoder = false

    private var pb: ProfileBuilderController { store.profileBuilder }

    private var coverages: [ModuleCoverageSummary] {
        pb.moduleCoverages(library: store.activeLibrary, activePackIDs: nil)
    }

    private var selectedModule: ModuleCoverageSummary? {
        if let req = pb.selectedModuleRequest, let match = coverages.first(where: { $0.address.request == req }) {
            return match
        }
        return coverages.first
    }

    private var filteredCandidates: [ProfileCandidate] {
        var list = pb.candidates
        if let mod = selectedModule {
            list = list.filter { $0.moduleAddress.request == mod.address.request }
        }
        switch candidateFilter {
        case .all: break
        case .validated: list = list.filter { $0.trust >= .validated }
        case .pending: list = list.filter { $0.decision == .pending }
        case .accepted: list = list.filter { $0.decision == .accepted }
        case .writes: list = list.filter(\.isWriteAction)
        }
        return list.sorted { lhs, rhs in
            if lhs.decision != rhs.decision {
                let order: [ProfileCandidate.Decision: Int] = [.pending: 0, .accepted: 1, .rejected: 2]
                return (order[lhs.decision] ?? 3) < (order[rhs.decision] ?? 3)
            }
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private var selectedCandidate: ProfileCandidate? {
        if let id = pb.selectedCandidateID, let found = pb.candidates.first(where: { $0.id == id }) {
            return found
        }
        return filteredCandidates.first
    }

    private var acceptedCount: Int { pb.candidates.filter { $0.decision == .accepted }.count }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 1040
            let showThreeColumns = proxy.size.width >= 1180
            VStack(spacing: 0) {
                headerBar(wide: wide)
                Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1)

                if !store.status.reachesModules || store.isReplay {
                    emptyConnectState
                } else if pb.fingerprint == nil {
                    emptyFingerprintState
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let savedBanner = pb.statusBannerMessage {
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.accent)
                                    Text(savedBanner).font(.system(size: 12, weight: .medium))
                                    Spacer()
                                }
                                .padding(12)
                                .background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.accent.opacity(0.32)) }
                            }

                            InlineStimulusBanner()
                            quickStimulusStrip

                            if showThreeColumns {
                                HStack(alignment: .top, spacing: 16) {
                                    moduleRail.frame(width: 264)
                                    centerWorkspace.frame(maxWidth: .infinity)
                                    candidateInspector.frame(width: 400)
                                }
                            } else if wide {
                                HStack(alignment: .top, spacing: 16) {
                                    moduleRail.frame(width: 250)
                                    VStack(spacing: 16) {
                                        centerWorkspace
                                        candidateInspector
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            } else {
                                VStack(spacing: 16) {
                                    moduleRail
                                    centerWorkspace
                                    candidateInspector
                                }
                            }
                        }
                        .padding(.horizontal, wide ? 26 : 20)
                        .padding(.vertical, 20)
                        .frame(maxWidth: 1680)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .background(Palette.bg)
            .foregroundStyle(Palette.text)
        }
        .sheet(isPresented: $showSaveSheet) { saveProfileSheet }
        .sheet(isPresented: $showCustomStimulus) { customStimulusSheet }
        .alert(
            pb.pendingWriteProbe.map { ProfileCopy.format("writes.probe.confirmTitle", $0.address.label) } ?? "",
            isPresented: Binding(get: { pb.pendingWriteProbe != nil }, set: { if !$0 { store.cancelExperimentalWriteProbe() } })
        ) {
            Button(ProfileCopy.text("writes.probe.confirmRun"), role: .destructive) { store.confirmExperimentalWriteProbe() }
            Button(accessText("action.cancel"), role: .cancel) { store.cancelExperimentalWriteProbe() }
        } message: {
            if let probe = pb.pendingWriteProbe {
                Text(ProfileCopy.format("writes.probe.confirmMessage", ProfileCopy.text("probe." + probe.kind.rawValue), probe.address.label))
            }
        }
        .onChange(of: pb.selectedCandidateID) { _, _ in showEditDecoder = false }
    }

    // MARK: - Header

    private func headerBar(wide: Bool) -> some View {
        WorkspaceHeaderLayout {
            VStack(alignment: .leading, spacing: 6) {
                WorkspaceHeading(title: ProfileCopy.text("page.title"), subtitle: ProfileCopy.text("page.subtitle"), page: .profiles)
                if pb.fingerprint != nil || store.status == .demo {
                    HStack(spacing: 7) {
                        if let fp = pb.fingerprint { WorkspaceTag(text: fp.badgeLabel, color: Palette.accent) }
                        if store.status == .demo { WorkspaceTag(text: diagnosticText("origin.simulation"), color: Palette.muted) }
                    }.padding(.leading, 58)
                }
            }
            if store.status.reachesModules && !store.isReplay {
                HStack(spacing: 8) {
                    Button {
                        store.startModuleScan()
                        store.openModuleScan()
                    } label: {
                        Label(ProfileCopy.text("header.scan"), systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(ControlSurface())
                    .disabled(!store.status.reachesModules || store.isReplay || store.moduleScanLoading)

                    if !store.hideAI {
                    Button {
                        launchAIAnalysis()
                    } label: {
                        Label(ProfileCopy.text("header.aiAnalyze"), systemImage: "sparkles")
                    }
                    .buttonStyle(ControlSurface())
                    .disabled(pb.fingerprint == nil)
                    }

                    Button {
                        saveProfileName = store.vehicle.localizedName
                        showSaveSheet = true
                    } label: {
                        Label(ProfileCopy.text("header.save"), systemImage: "checkmark.shield")
                    }
                    .buttonStyle(ControlSurface(appearance: .solid))
                    .disabled(pb.fingerprint == nil || acceptedCount == 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, wide ? 26 : 20)
        .padding(.vertical, 16)
    }

    private func launchAIAnalysis() {
        let assistant = AssistantController.shared
        if assistant.hasKey && assistant.selectedModel != nil {
            assistant.synchronizeVehicle(store)
            store.selectedPage = .assistant
            assistant.analyzeVehicleProfile(
                store,
                moduleRequest: selectedModule?.address.request,
                language: locale.language.languageCode?.identifier ?? "en"
            )
        } else {
            store.settingsTab = .providers
            store.showSettings = true
        }
    }

    // MARK: - Quick Stimulus Bar

    private var quickStimulusStrip: some View {
        HStack(spacing: 8) {
            InstrumentCaption(ProfileCopy.text("stimulus.quickBar"), tint: Palette.amber)
            presetStimulusButton("stimulus.preset.rpm", direction: .increase, dids: ["0100", "F40C", "0102"])
            presetStimulusButton("stimulus.preset.brake", direction: .toggle, dids: ["0104", "0111"])
            presetStimulusButton("stimulus.preset.headlights", direction: .toggle, dids: ["0104"])
            Spacer(minLength: 4)
            Button {
                customStimulusPrompt = ""
                showCustomStimulus = true
            } label: {
                Label(ProfileCopy.text("stimulus.custom"), systemImage: "plus.circle")
            }
            .buttonStyle(ControlSurface(appearance: .quiet))
            .disabled(selectedModule == nil || pb.activeStimulus != nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Palette.panel.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line.opacity(0.65)) }
    }

    private func presetStimulusButton(_ key: String, direction: StimulusDirection, dids: [String]) -> some View {
        Button(ProfileCopy.text(key)) {
            guard let mod = selectedModule else { return }
            let resolvedDIDs = dids.compactMap(HexBytes.init(text:))
            let discoveredDynamic = pb.records(for: mod.address).filter(\.isDynamic).prefix(4).map(\.identifier)
            let targets = resolvedDIDs.isEmpty ? Array(discoveredDynamic) : resolvedDIDs
            guard !targets.isEmpty else { return }
            pb.queueStimulus(prompt: ProfileCopy.text(key), moduleAddress: mod.address, dids: targets, expectedDirection: direction, durationSeconds: 5)
        }
        .buttonStyle(ControlSurface(appearance: .quiet))
        .disabled(selectedModule == nil || pb.activeStimulus != nil)
    }

    // MARK: - Left Module Rail

    private var moduleRail: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        InstrumentCaption(ProfileCopy.text("rail.modules"), tint: Palette.accent)
                        Spacer()
                        Text("\(coverages.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                    }
                    VStack(spacing: 8) {
                        ForEach(coverages) { mod in
                            moduleRow(mod)
                        }
                    }
                }
            }

            WorkspacePanel {
                VStack(alignment: .leading, spacing: 10) {
                    InstrumentCaption(ProfileCopy.text("rail.savedProfiles"))
                    if pb.savedProfiles.isEmpty {
                        Text(ProfileCopy.text("rail.noProfiles"))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(pb.savedProfiles) { pack in
                            HStack(spacing: 8) {
                                Image(systemName: pb.activeProfilePack?.id == pack.id ? "checkmark.shield.fill" : "doc.text")
                                    .font(.system(size: 11))
                                    .foregroundStyle(pb.activeProfilePack?.id == pack.id ? Palette.accent : Palette.muted)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pack.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                                    Text(pack.fingerprint?.badgeLabel ?? pack.id)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(Palette.muted)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        }
    }

    private func moduleRow(_ mod: ModuleCoverageSummary) -> some View {
        let selected = selectedModule?.address.request == mod.address.request
        let sweepingThis = pb.isSweeping && pb.sweepProgress?.moduleAddress.request == mod.address.request
        return Button {
            pb.selectedModuleRequest = mod.address.request
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle()
                        .fill(sweepingThis ? Palette.amber : (mod.hasDefinitions || mod.validatedCandidates > 0 ? Palette.accent : Palette.line))
                        .frame(width: 6, height: 6)
                    Text(mod.name)
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Palette.text : Palette.text.opacity(0.9))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(mod.address.label)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(selected ? Palette.accent : Palette.muted)
                }

                if mod.partNumber != nil || mod.softwareVersion != nil {
                    HStack(spacing: 8) {
                        if let pn = mod.partNumber {
                            Text(ProfileCopy.format("rail.partLabel", pn))
                        }
                        if let sw = mod.softwareVersion {
                            Text(ProfileCopy.format("rail.swLabel", sw))
                        }
                    }
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                }

                // Precision coverage bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.line.opacity(0.55))
                        Capsule()
                            .fill(mod.coverageFraction >= 0.7 ? Palette.accent : (mod.coverageFraction > 0 ? Palette.accent.opacity(0.75) : Palette.muted.opacity(0.35)))
                            .frame(width: max(mod.coverageFraction > 0 ? 6 : 0, geo.size.width * mod.coverageFraction))
                    }
                }
                .frame(height: 4)

                HStack(spacing: 8) {
                    Text(ProfileCopy.format("rail.moduleStats", mod.definedParameters + mod.confirmedCandidates, mod.discoveredRecords))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                    Spacer(minLength: 2)
                    if mod.changingRecords > 0 {
                        Text(ProfileCopy.format("rail.changingBadge", mod.changingRecords))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.accent)
                    }
                    if mod.pendingCandidates > 0 {
                        Text(ProfileCopy.format("rail.pendingBadge", mod.pendingCandidates))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Palette.amber)
                    }
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.selectionWash.opacity(0.075) : Palette.bg.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Palette.selectionWash.opacity(0.48) : Palette.line.opacity(0.45), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Center Workspace

    private var centerWorkspace: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 15) {
                // Top control bar: tabs + sweep controls
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        tabSegments
                        Spacer(minLength: 8)
                        sweepControls
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        tabSegments
                        sweepControls
                    }
                }

                // Live sweep progress banner
                if pb.isSweeping, let progress = pb.sweepProgress {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(ProfileCopy.format("sweep.progress", progress.currentIdentifier, progress.probed, progress.total, progress.responded))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(Palette.accent)
                            Spacer()
                            Button(ProfileCopy.text("sweep.stop")) { pb.stopSweep() }
                                .buttonStyle(ControlSurface(appearance: .quiet))
                        }
                        ProgressView(value: progress.fraction).tint(Palette.accent)
                        if pb.isBackgroundSweeping {
                            Text(ProfileCopy.text("sweep.backgroundHint"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .padding(12)
                    .background(Palette.bg.opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.accent.opacity(0.32)) }
                }

                if let sweepError = pb.sweepError {
                    Label(sweepError, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.amber)
                }

                switch activeTab {
                case .candidates: candidatesPane
                case .records: recordsPane
                case .writes: writesPane
                }
            }
        }
    }

    private var tabSegments: some View {
        VectorSegments(
            ProfileCopy.text("page.title"),
            selection: $activeTab,
            options: ProfileBuilderTab.allCases.map { VectorOption($0, $0.title, icon: $0.icon) }
        )
    }

    private var sweepControls: some View {
        HStack(spacing: 7) {
            if let mod = selectedModule {
                Button {
                    store.runProfileSweep(moduleAddress: mod.address, deep: false)
                } label: {
                    Label(ProfileCopy.text("sweep.quick"), systemImage: "bolt.horizontal")
                }
                .buttonStyle(ControlSurface())
                .disabled(pb.isSweeping)

                Button {
                    store.runProfileSweep(moduleAddress: mod.address, deep: true)
                } label: {
                    Label(ProfileCopy.text("sweep.deep"), systemImage: "waveform.and.magnifyingglass")
                }
                .buttonStyle(ControlSurface(appearance: .quiet))
                .disabled(pb.isSweeping)

                Button {
                    pb.autoCorrelateDiscovered(for: mod.address) { store.profileReferenceSeries(for: $0) }
                } label: {
                    Label(ProfileCopy.text("sweep.correlate"), systemImage: "link")
                }
                .buttonStyle(ControlSurface(appearance: .quiet))
                .disabled(pb.records(for: mod.address).isEmpty)
            }
        }
    }

    private var candidatesPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            VectorSegments(
                ProfileCopy.text("tab.candidates"),
                selection: $candidateFilter,
                options: CandidateFilter.allCases.map { VectorOption($0, $0.title) }
            )

            if filteredCandidates.isEmpty {
                WorkspaceEmpty(
                    symbol: "checkmark.seal",
                    title: ProfileCopy.text("candidate.empty.title"),
                    description: ProfileCopy.text("candidate.empty.detail")
                )
            } else {
                LazyVStack(spacing: 9) {
                    ForEach(filteredCandidates) { candidate in
                        candidateRow(candidate)
                    }
                }
            }
        }
    }

    private func candidateRow(_ candidate: ProfileCandidate) -> some View {
        let isSelected = selectedCandidate?.id == candidate.id
        return Button {
            pb.selectedCandidateID = candidate.id
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(candidate.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(isSelected ? Palette.accent : Palette.text)
                        .lineLimit(1)
                    WorkspaceTag(text: candidate.identifierText, color: Palette.muted)
                    if candidate.isWriteAction {
                        WorkspaceTag(text: ProfileCopy.text("kind." + candidate.kind.kindName), color: Palette.amber)
                    }
                    if candidate.isAIDrafted {
                        WorkspaceTag(text: ProfileCopy.text("origin." + candidate.proposedBy), color: Palette.muted)
                    }
                    Spacer(minLength: 6)
                    trustPill(candidate.trust)
                }

                HStack(spacing: 12) {
                    if let latest = candidate.validation?.latestFormattedValue {
                        Text(latest)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(candidate.trust.isNamedValueEligible ? Palette.text : Palette.muted)
                    }
                    if let corr = candidate.validation?.correlation {
                        Text(String(format: "r = %.2f", locale: L10n.locale, corr))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(abs(corr) >= 0.85 ? Palette.accent : Palette.muted)
                    }
                    if let delta = candidate.validation?.stimulusDelta {
                        Text(String(format: "Δ %+.1f", locale: L10n.locale, delta))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(candidate.validation?.stimulusMatched == true ? Palette.accent : Palette.amber)
                    }
                    Spacer(minLength: 4)
                    confidenceMeter(candidate.confidence)
                }

                HStack(spacing: 8) {
                    decisionBadge(candidate.decision)
                    Spacer()
                    if candidate.decision != .accepted {
                        Button {
                            pb.acceptCandidate(candidate.id)
                        } label: {
                            Label(ProfileCopy.text("candidate.accept"), systemImage: "checkmark")
                        }
                        .buttonStyle(ControlSurface(appearance: .quiet))
                    }
                    if candidate.decision != .rejected {
                        Button {
                            pb.rejectCandidate(candidate.id)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(ControlSurface(appearance: .quiet))
                        .accessibilityLabel(ProfileCopy.text("candidate.reject"))
                    }
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Palette.selectionWash.opacity(0.06) : Palette.bg.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(isSelected ? Palette.selectionWash.opacity(0.55) : Palette.line.opacity(0.5), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    private func trustPill(_ trust: DefinitionTrust) -> some View {
        let color: Color
        switch trust {
        case .hypothesis: color = Palette.muted
        case .answered: color = Palette.cyan
        case .validated: color = Palette.accent
        case .confirmed: color = Palette.accent
        }
        return WorkspaceTag(text: ProfileCopy.text("trust." + trust.rawValue), color: color)
    }

    private func decisionBadge(_ decision: ProfileCandidate.Decision) -> some View {
        let color: Color = decision == .accepted ? Palette.accent : (decision == .rejected ? Palette.amber : Palette.muted)
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(ProfileCopy.text("decision." + decision.rawValue))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(color)
        }
    }

    private func confidenceMeter(_ value: Double) -> some View {
        let pct = Int((min(max(value, 0), 1) * 100).rounded())
        let color: Color = value >= 0.72 ? Palette.accent : (value >= 0.4 ? Palette.amber : Palette.muted)
        return HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.line.opacity(0.6)).frame(width: 44, height: 4)
                Capsule().fill(color).frame(width: max(3, 44 * min(max(value, 0), 1)), height: 4)
            }
            Text("\(pct)%")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }

    // MARK: - Discovered Records Tab

    private var recordsPane: some View {
        let list = selectedModule.map { pb.records(for: $0.address) } ?? []
        return VStack(alignment: .leading, spacing: 10) {
            if list.isEmpty {
                WorkspaceEmpty(
                    symbol: "waveform.path.ecg.rectangle",
                    title: ProfileCopy.text("sweep.empty.title"),
                    description: ProfileCopy.text("sweep.empty.detail")
                )
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(list) { rec in
                        discoveredRecordRow(rec)
                    }
                }
            }
        }
    }

    private func discoveredRecordRow(_ rec: DiscoveredRecord) -> some View {
        let changingSet = Set(rec.changingByteIndices)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("\(rec.service.rawValue) \(rec.identifier.text)")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(rec.isDynamic ? Palette.accent : Palette.text)
                WorkspaceTag(text: ProfileCopy.format("record.bytes", rec.byteLength), color: Palette.muted)
                WorkspaceTag(
                    text: ProfileCopy.text(rec.isDynamic ? "record.changing" : "record.static"),
                    color: rec.isDynamic ? Palette.accent : Palette.muted
                )
                Text(ProfileCopy.format("record.samples", rec.samples.count))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Spacer(minLength: 6)
                Button(ProfileCopy.text("record.stimulus")) {
                    pb.queueStimulus(
                        prompt: ProfileCopy.text("stimulus.preset.rpm"),
                        moduleAddress: rec.moduleAddress,
                        dids: [rec.identifier],
                        expectedDirection: .change,
                        durationSeconds: 5
                    )
                }
                .buttonStyle(ControlSurface(appearance: .quiet))
                .disabled(pb.activeStimulus != nil)

                Button(ProfileCopy.text("record.draft")) {
                    draftFromRecord(rec)
                }
                .buttonStyle(ControlSurface(appearance: .quiet))
            }

            // Per-byte volatility strip: highlights changing bytes in Palette.accent
            if let latest = rec.samples.last?.bytes, !latest.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(latest.prefix(16).enumerated()), id: \.offset) { idx, byte in
                        let dynamic = changingSet.contains(idx)
                        Text(String(format: "%02X", byte))
                            .font(.system(size: 10.5, weight: dynamic ? .bold : .regular, design: .monospaced))
                            .foregroundStyle(dynamic ? Palette.onAccent : Palette.muted)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 3)
                            .background(dynamic ? Palette.accent : Palette.panel, in: RoundedRectangle(cornerRadius: 4))
                    }
                    if latest.count > 16 {
                        Text("+\(latest.count - 16)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    if let ascii = rec.asciiPreview {
                        Text(ascii)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(12)
        .background(Palette.bg.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.line.opacity(0.45)) }
    }

    private func draftFromRecord(_ rec: DiscoveredRecord) {
        let firstChanging = rec.changingByteIndices.first ?? 0
        let length = min(max(rec.byteLength - firstChanging, 1), 2)
        let slug = "rec-" + rec.identifier.text.replacingOccurrences(of: " ", with: "").lowercased()
        let param = ParameterDefinition(
            id: slug,
            name: LocalizedName(en: "Signal \(rec.identifier.text)", de: "Signal \(rec.identifier.text)"),
            did: rec.identifier,
            offset: firstChanging,
            length: length,
            scale: 1,
            bias: 0,
            decimals: 1,
            evidence: DefinitionEvidence(source: "Drafted from discovered record \(rec.identifier.text)", aiDrafted: false)
        )
        let cand = pb.submitParameterDraft(param, moduleAddress: rec.moduleAddress, proposedBy: "user") {
            store.profileReferenceSeries(for: $0)
        }
        pb.selectedCandidateID = cand.id
        activeTab = .candidates
        showEditDecoder = true
    }

    // MARK: - Opt-In Write & Experimental Probes Tab

    private var writesPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                        .font(.system(size: 16))
                        .foregroundStyle(store.allowExperimentalWriteDiscovery ? Palette.amber : Palette.accent)
                    Text(ProfileCopy.text("writes.title"))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button(ProfileCopy.text("writes.openSettings")) {
                        store.settingsTab = .general
                        store.showSettings = true
                    }
                    .buttonStyle(ControlSurface(appearance: .quiet))
                }
                Text(ProfileCopy.text("writes.disclaimerBox"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    statusChip(
                        title: ProfileCopy.text("writes.aiDraftStatus"),
                        enabled: store.allowAIWriteDrafts
                    )
                    statusChip(
                        title: ProfileCopy.text("writes.experimentalStatus"),
                        enabled: store.allowExperimentalWriteDiscovery
                    )
                }
            }
            .padding(14)
            .background(Palette.bg.opacity(0.68), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.65)) }

            if let mod = selectedModule {
                VStack(alignment: .leading, spacing: 10) {
                    InstrumentCaption(ProfileCopy.text("writes.probeSection"), tint: Palette.amber)
                    HStack(spacing: 8) {
                        Button(ProfileCopy.text("writes.probe.extended")) {
                            pb.requestExperimentalProbe(
                                address: mod.address, kind: .extendedSession,
                                allowExperimentalWriteDiscovery: store.allowExperimentalWriteDiscovery,
                                accessCeiling: store.accessCeiling
                            )
                        }
                        .buttonStyle(ControlSurface())
                        .disabled(!store.allowExperimentalWriteDiscovery || pb.isProbingWrite || store.accessCeiling < .actuate)

                        Button(ProfileCopy.text("writes.probe.coding")) {
                            pb.requestExperimentalProbe(
                                address: mod.address, kind: .codingReadCheck, codingDID: 0x0600,
                                allowExperimentalWriteDiscovery: store.allowExperimentalWriteDiscovery,
                                accessCeiling: store.accessCeiling
                            )
                        }
                        .buttonStyle(ControlSurface())
                        .disabled(!store.allowExperimentalWriteDiscovery || pb.isProbingWrite)

                        Button(ProfileCopy.text("writes.probe.seed")) {
                            pb.requestExperimentalProbe(
                                address: mod.address, kind: .securitySeedCheck, securityLevel: 0x01,
                                allowExperimentalWriteDiscovery: store.allowExperimentalWriteDiscovery,
                                accessCeiling: store.accessCeiling
                            )
                        }
                        .buttonStyle(ControlSurface())
                        .disabled(!store.allowExperimentalWriteDiscovery || pb.isProbingWrite || store.accessCeiling < .code)
                    }
                    if let err = pb.probeError {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.amber)
                    }
                }
                .padding(14)
                .background(Palette.bg.opacity(0.68), in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.5)) }
            }

            if !pb.writeProbeResults.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    InstrumentCaption(ProfileCopy.text("writes.probe.results"))
                    ForEach(Array(pb.writeProbeResults.prefix(8).enumerated()), id: \.offset) { _, result in
                        HStack(spacing: 10) {
                            WorkspaceTag(text: result.moduleAddress.label, color: Palette.muted)
                            Text(result.target).font(.system(size: 11, design: .monospaced))
                            Spacer()
                            if result.supported {
                                Text(ProfileCopy.text("writes.probe.supported") + (result.responseHex.map { " · \($0)" } ?? ""))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Palette.accent)
                            } else {
                                Text(ProfileCopy.format("writes.probe.refused", Int(result.negativeResponseCode ?? 0)))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Palette.amber)
                            }
                        }
                        .padding(10)
                        .background(Palette.bg.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
    }

    private func statusChip(title: String, enabled: Bool) -> some View {
        HStack(spacing: 7) {
            Circle().fill(enabled ? Palette.amber : Palette.muted).frame(width: 6, height: 6)
            Text(title).font(.system(size: 11, weight: .medium))
            Text(ProfileCopy.text(enabled ? "writes.enabled" : "writes.disabled"))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(enabled ? Palette.amber : Palette.muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(enabled ? Palette.amber.opacity(0.45) : Palette.line) }
    }

    // MARK: - Right Candidate Inspector

    private var candidateInspector: some View {
        WorkspacePanel {
            if let candidate = selectedCandidate {
                VStack(alignment: .leading, spacing: 15) {
                    // Header
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(candidate.displayName)
                                .font(.system(size: 17, weight: .semibold))
                            HStack(spacing: 6) {
                                WorkspaceTag(text: candidate.moduleAddress.label, color: Palette.muted)
                                WorkspaceTag(text: candidate.identifierText, color: Palette.accent)
                                WorkspaceTag(text: ProfileCopy.text("origin." + candidate.proposedBy), color: Palette.muted)
                            }
                        }
                        Spacer()
                        confidenceMeter(candidate.confidence)
                    }

                    // 4-step Trust Ladder track
                    trustLadderTrack(current: candidate.trust)

                    if case .parameter(let param) = candidate.kind {
                        if !candidate.trust.isNamedValueEligible && candidate.decision != .accepted {
                            Label(ProfileCopy.text("candidate.rawOnlyNotice"), systemImage: "eye.slash")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        // Dual-trace Overlay Plot
                        if let report = candidate.validation {
                            ProfileOverlayPlot(
                                overlay: report.overlay,
                                candidateLabel: param.name.text,
                                candidateUnit: param.unit,
                                candidateDecimals: param.decimals ?? 1,
                                correlation: report.correlation
                            )
                            validationScorecard(report)
                        }

                        // Collapsible inline Decoder Editor
                        DisclosureGroup(isExpanded: $showEditDecoder) {
                            ParameterDecoderEditor(
                                candidateID: candidate.id,
                                parameter: param,
                                initialReferencePID: param.evidence?.referencePID
                            ) { updatedParam, refPID in
                                pb.updateCandidateParameter(candidate.id, updated: updatedParam, referencePID: refPID) {
                                    store.profileReferenceSeries(for: $0)
                                }
                            }
                            .padding(.top, 10)
                        } label: {
                            Label(ProfileCopy.text("candidate.edit"), systemImage: "slider.horizontal.3")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Palette.accent)
                        }
                    } else {
                        // Write candidate inspector
                        writeCandidateDetail(candidate)
                    }

                    Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 1)

                    // Accept / Reject / Reset action footer
                    HStack(spacing: 8) {
                        Button {
                            pb.acceptCandidate(candidate.id)
                        } label: {
                            Label(ProfileCopy.text("candidate.acceptConfirm"), systemImage: "checkmark.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(ControlSurface(appearance: .solid))
                        .disabled(candidate.decision == .accepted)

                        Button {
                            pb.rejectCandidate(candidate.id)
                        } label: {
                            Label(ProfileCopy.text("candidate.reject"), systemImage: "xmark.circle")
                        }
                        .buttonStyle(ControlSurface())
                        .disabled(candidate.decision == .rejected)

                        if candidate.decision != .pending {
                            Button(ProfileCopy.text("candidate.reset")) {
                                pb.resetCandidateDecision(candidate.id)
                            }
                            .buttonStyle(ControlSurface(appearance: .quiet))
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Palette.muted)
                    Text(ProfileCopy.text("candidate.selectPrompt"))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 56)
            }
        }
    }

    private func trustLadderTrack(current: DefinitionTrust) -> some View {
        let stages: [DefinitionTrust] = [.hypothesis, .answered, .validated, .confirmed]
        return HStack(spacing: 6) {
            ForEach(stages, id: \.self) { stage in
                let reached = current >= stage
                VStack(spacing: 4) {
                    Capsule()
                        .fill(reached ? (stage >= .validated ? Palette.accent : Palette.cyan) : Palette.line.opacity(0.65))
                        .frame(height: 3.5)
                    Text(ProfileCopy.text("trust." + stage.rawValue))
                        .font(.system(size: 9, weight: reached ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(reached ? Palette.text : Palette.muted.opacity(0.75))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func validationScorecard(_ report: ValidationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentCaption(ProfileCopy.text("validator.title"))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                scoreTile(
                    ProfileCopy.text("validator.correlation"),
                    value: report.correlation.map { L10n.number($0, decimals: 2) } ?? "—",
                    accent: (report.correlation ?? 0) >= 0.85
                )
                scoreTile(
                    ProfileCopy.text("validator.nrmse"),
                    value: report.normalizedRMSE.map { $0.formatted(.percent.precision(.fractionLength(1)).locale(L10n.locale)) } ?? "—",
                    accent: (report.normalizedRMSE ?? 1) <= 0.15
                )
                scoreTile(
                    ProfileCopy.text("validator.range"),
                    value: (report.minObserved != nil && report.maxObserved != nil)
                        ? "\(L10n.number(report.minObserved!, decimals: 1))…\(L10n.number(report.maxObserved!, decimals: 1))"
                        : "—",
                    accent: report.plausible
                )
                scoreTile(
                    ProfileCopy.text("validator.stimulusDelta"),
                    value: report.stimulusDelta.map { String(format: "%+.2f", locale: L10n.locale, $0) } ?? "—",
                    accent: report.stimulusMatched == true
                )
            }

            if !report.reasons.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentCaption(ProfileCopy.text("validator.evidence"))
                    ForEach(report.reasons, id: \.self) { reason in
                        HStack(alignment: .top, spacing: 6) {
                            Circle().fill(Palette.accent.opacity(0.75)).frame(width: 4, height: 4).padding(.top, 5)
                            Text(reason)
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func scoreTile(_ title: String, value: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.muted)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent ? Palette.accent : Palette.text)
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.bg.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
    }

    private func writeCandidateDetail(_ candidate: ProfileCandidate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(ProfileCopy.text("candidate.writeNotice"), systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.amber)
                .fixedSize(horizontal: false, vertical: true)

            if let cited = candidate.evidence?.citedSource, !cited.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentCaption(ProfileCopy.text("candidate.citedSource"))
                    Text(cited)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.bg.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            } else {
                Text(ProfileCopy.text("candidate.unsourcedWarning"))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Empty States & Sheets

    private var emptyConnectState: some View {
        VStack(alignment: .leading) {
            WorkspaceFeature(title: ProfileCopy.text("empty.connect.title"), detail: ProfileCopy.text("empty.connect.detail"),
                             illustration: .controlUnit) {
                Button { store.showConnection = true } label: {
                    Label(L10n.text("Connection"), systemImage: "cable.connector")
                }.buttonStyle(ControlSurface(appearance: .solid))
            }
            Spacer(minLength: 0)
        }.padding(24)
    }

    private var emptyFingerprintState: some View {
        VStack(alignment: .leading) {
            WorkspaceFeature(title: ProfileCopy.text("empty.scan.title"), detail: ProfileCopy.text("empty.scan.detail"),
                             illustration: .controlUnit) {
                Button {
                    store.startModuleScan()
                    store.openModuleScan()
                } label: {
                    Label(ProfileCopy.text("header.scan"), systemImage: "point.3.connected.trianglepath.dotted")
                }.buttonStyle(ControlSurface(appearance: .solid))
            }
            Spacer(minLength: 0)
        }.padding(24)
    }

    private var saveProfileSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(ProfileCopy.text("save.sheet.title"))
                .font(.system(size: 20, weight: .semibold))
            Text(ProfileCopy.format("save.sheet.detail", acceptedCount, pb.fingerprint?.badgeLabel ?? "—"))
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                InstrumentCaption(ProfileCopy.text("save.sheet.name"))
                TextField(ProfileCopy.text("save.sheet.name"), text: $saveProfileName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(10)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
            }
            HStack {
                Spacer()
                Button(accessText("action.cancel")) { showSaveSheet = false }
                    .buttonStyle(ControlSurface())
                Button(ProfileCopy.text("save.sheet.confirm")) {
                    let name = saveProfileName
                    showSaveSheet = false
                    Task { _ = try? await pb.saveProfile(name: name) }
                }
                .buttonStyle(ControlSurface(appearance: .solid))
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Palette.bg)
        .foregroundStyle(Palette.text)
    }

    private var customStimulusSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ProfileCopy.text("stimulus.title")).font(.system(size: 19, weight: .semibold))
            VStack(alignment: .leading, spacing: 6) {
                InstrumentCaption(ProfileCopy.text("stimulus.customPrompt"))
                TextField(ProfileCopy.text("stimulus.preset.headlights"), text: $customStimulusPrompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(10)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
            }
            VStack(alignment: .leading, spacing: 6) {
                InstrumentCaption(ProfileCopy.text("stimulus.customDirection"))
                VectorSegments(
                    ProfileCopy.text("stimulus.customDirection"),
                    selection: $customStimulusDirection,
                    options: StimulusDirection.allCases.map { VectorOption($0, ProfileCopy.text("stimulus.dir." + $0.rawValue)) }
                )
            }
            HStack {
                Spacer()
                Button(accessText("action.cancel")) { showCustomStimulus = false }
                    .buttonStyle(ControlSurface())
                Button(ProfileCopy.text("stimulus.queue")) {
                    guard let mod = selectedModule else { return }
                    let dids = Array(pb.records(for: mod.address).prefix(4).map(\.identifier))
                    let targets = dids.isEmpty ? [HexBytes([0x01, 0x04])] : dids
                    pb.queueStimulus(
                        prompt: customStimulusPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                        moduleAddress: mod.address,
                        dids: targets,
                        expectedDirection: customStimulusDirection,
                        durationSeconds: 6
                    )
                    showCustomStimulus = false
                }
                .buttonStyle(ControlSurface(appearance: .solid))
                .disabled(customStimulusPrompt.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Palette.bg)
        .foregroundStyle(Palette.text)
    }
}

// MARK: - Inline Parameter Decoder Editor

private struct ParameterDecoderEditor: View {
    let candidateID: UUID
    let parameter: ParameterDefinition
    let initialReferencePID: String?
    let onApply: (ParameterDefinition, String?) -> Void

    @State private var nameEn = ""
    @State private var nameDe = ""
    @State private var offsetText = "0"
    @State private var lengthText = "1"
    @State private var littleEndian = false
    @State private var useBitfield = false
    @State private var bitOffsetText = "0"
    @State private var bitLengthText = "1"
    @State private var signed = false
    @State private var scaleText = "1"
    @State private var biasText = "0"
    @State private var unitText = ""
    @State private var decimalsText = "1"
    @State private var enumsText = ""
    @State private var referencePID: String? = nil

    private var referenceOptions: [VectorOption<String?>] {
        let metrics: [TelemetryMetric] = [.rpm, .speed, .coolant, .throttle, .voltage, .engineLoad]
        return [VectorOption<String?>(nil, ProfileCopy.text("editor.referenceNone"))] + metrics.map { metric in
            let pid = String(format: "%02X", metric.pid)
            return VectorOption(Optional(pid), "\(metric.name) (\(pid))")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                field(ProfileCopy.text("editor.nameEn"), text: $nameEn)
                field(ProfileCopy.text("editor.nameDe"), text: $nameDe)
            }
            HStack(spacing: 8) {
                field(ProfileCopy.text("editor.offset"), text: $offsetText)
                field(ProfileCopy.text("editor.length"), text: $lengthText)
                field(ProfileCopy.text("editor.decimals"), text: $decimalsText)
            }
            HStack(spacing: 8) {
                field(ProfileCopy.text("editor.scale"), text: $scaleText)
                field(ProfileCopy.text("editor.bias"), text: $biasText)
                field(ProfileCopy.text("editor.unit"), text: $unitText)
            }
            HStack(spacing: 12) {
                VectorSegments(
                    ProfileCopy.text("editor.endian"),
                    selection: $littleEndian,
                    options: [
                        VectorOption(false, ProfileCopy.text("editor.bigEndian")),
                        VectorOption(true, ProfileCopy.text("editor.littleEndian"))
                    ]
                )
                Toggle(ProfileCopy.text("editor.signed"), isOn: $signed)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }
            Toggle(ProfileCopy.text("editor.bitfield"), isOn: $useBitfield)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
            if useBitfield {
                HStack(spacing: 8) {
                    field(ProfileCopy.text("editor.bitOffset"), text: $bitOffsetText)
                    field(ProfileCopy.text("editor.bitLength"), text: $bitLengthText)
                }
            }
            field(ProfileCopy.text("editor.enums"), text: $enumsText)
            VectorSelect(
                ProfileCopy.text("editor.reference"),
                selection: $referencePID,
                options: referenceOptions,
                showsLabel: true,
                icon: "waveform.path",
                expands: true
            )
            Button(ProfileCopy.text("editor.apply")) { applyChanges() }
                .buttonStyle(ControlSurface())
                .disabled(L10n.decimalInput(scaleText) == nil || L10n.decimalInput(biasText) == nil)
        }
        .onAppear { loadFromParameter() }
        .onChange(of: candidateID) { _, _ in loadFromParameter() }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(Palette.muted)
            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .padding(7)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line.opacity(0.6)) }
        }
    }

    private func loadFromParameter() {
        nameEn = parameter.name.en
        nameDe = parameter.name.de ?? ""
        offsetText = String(parameter.offset ?? 0)
        lengthText = String(parameter.length ?? 1)
        littleEndian = parameter.littleEndian ?? false
        useBitfield = parameter.bitOffset != nil || parameter.bitLength != nil
        bitOffsetText = String(parameter.bitOffset ?? 0)
        bitLengthText = String(parameter.bitLength ?? 1)
        signed = parameter.signed ?? false
        scaleText = L10n.editableDecimal(parameter.scale ?? 1)
        biasText = L10n.editableDecimal(parameter.bias ?? 0)
        unitText = parameter.unit ?? ""
        decimalsText = String(parameter.decimals ?? 1)
        referencePID = initialReferencePID
        if let vals = parameter.values, !vals.isEmpty {
            enumsText = vals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.en)" }.joined(separator: ", ")
        } else {
            enumsText = ""
        }
    }

    private func applyChanges() {
        guard let scale = L10n.decimalInput(scaleText), let bias = L10n.decimalInput(biasText) else { return }
        let len = min(max(Int(lengthText) ?? (parameter.length ?? 1), 1), 4)
        let off = max(Int(offsetText) ?? (parameter.offset ?? 0), 0)
        var parsedEnums: [String: LocalizedName]?
        let rawPairs = enumsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !rawPairs.isEmpty {
            var dict: [String: LocalizedName] = [:]
            for pair in rawPairs {
                let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty {
                    dict[parts[0]] = LocalizedName(en: parts[1], de: parameter.values?[parts[0]]?.de)
                }
            }
            if !dict.isEmpty { parsedEnums = dict }
        }
        let bitOff = useBitfield ? max(Int(bitOffsetText) ?? 0, 0) : nil
        let bitLen = useBitfield ? min(max(Int(bitLengthText) ?? 1, 1), len * 8) : nil
        let updated = ParameterDefinition(
            id: parameter.id,
            name: LocalizedName(en: nameEn.isEmpty ? parameter.name.en : nameEn, de: nameDe.isEmpty ? nil : nameDe),
            did: parameter.did,
            offset: off,
            length: len,
            littleEndian: littleEndian ? true : nil,
            bitOffset: bitOff,
            bitLength: bitLen,
            text: parameter.text,
            signed: signed ? true : nil,
            scale: scale,
            bias: bias,
            unit: unitText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : unitText.trimmingCharacters(in: .whitespaces),
            decimals: min(max(Int(decimalsText) ?? 1, 0), 6),
            values: parsedEnums,
            trust: parameter.trust,
            confidence: parameter.confidence,
            evidence: parameter.evidence,
            expectedMin: parameter.expectedMin,
            expectedMax: parameter.expectedMax
        )
        onApply(updated, referencePID)
    }
}
