import ApexAgentCore
import ApexCore
import Combine
import Foundation

enum ProfileCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "ProfileBuilder") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

/// Simulated physical stimuli active in demo mode so users can test end-to-end stimulus
/// validation and overlay plots without a physical car connected.
struct DemoStimulusOverride: Sendable, Equatable {
    var holdRPM: Double?
    var brakePressed = false
    var headlightsOn = false
    var acCompressorOn = false
    var gearIndex: UInt8?
}

/// Coordinates vehicle fingerprinting, deterministic read-only record discovery, live stimulus
/// capture, candidate validation, profile persistence, and the typed AI/MCP tool executor.
@MainActor
final class ProfileBuilderController: ObservableObject {
    @Published private(set) var fingerprint: VehicleFingerprint?
    @Published private(set) var matchStatus: VehicleProfileMatch?
    @Published private(set) var activeProfilePack: BrandPack?
    @Published private(set) var savedProfiles: [BrandPack] = []
    @Published var bannerDismissed = false

    @Published private(set) var discoveredRecords: [String: DiscoveredRecord] = [:]
    @Published private(set) var sweepProgress: DiscoveryProgress?
    @Published private(set) var isSweeping = false
    @Published private(set) var isBackgroundSweeping = false
    @Published private(set) var sweepError: String?
    @Published var selectedModuleRequest: UInt16?

    @Published private(set) var activeStimulus: StimulusWindow?
    @Published private(set) var stimulusRemainingSeconds: Int = 0
    @Published private(set) var completedStimuli: [StimulusWindow] = []

    @Published private(set) var candidates: [ProfileCandidate] = []
    @Published var selectedCandidateID: UUID?

    @Published private(set) var writeProbeResults: [ExperimentalWriteProbeResult] = []
    @Published private(set) var isProbingWrite = false
    @Published private(set) var probeError: String?
    @Published var pendingWriteProbe: PendingWriteProbe?

    @Published private(set) var lastSavedProfileURL: URL?
    @Published private(set) var statusBannerMessage: String?

    /// Active simulated stimulus hook applied to DemoModules when running in demo mode.
    @Published private(set) var demoStimulusOverride = DemoStimulusOverride()

    struct PendingWriteProbe: Identifiable, Equatable {
        let id = UUID()
        let address: ModuleAddress
        let kind: ExperimentalWriteProbeResult.ProbeKind
        let securityLevel: UInt8
        let codingDID: UInt16

        var tier: AccessTier {
            switch kind {
            case .codingReadCheck: .read
            case .extendedSession: .actuate
            case .securitySeedCheck: .code
            }
        }
    }

    let profileStore: VehicleProfileStore
    private var sweepStopRequested = false
    private var stimulusTask: Task<Void, Never>?
    private var generation = UUID()

    init(profileStore: VehicleProfileStore = .shared) {
        self.profileStore = profileStore
        refreshSavedProfiles()
    }

    func reset() {
        generation = UUID()
        sweepStopRequested = true
        stimulusTask?.cancel()
        stimulusTask = nil
        fingerprint = nil
        matchStatus = nil
        activeProfilePack = nil
        bannerDismissed = false
        discoveredRecords = [:]
        sweepProgress = nil
        isSweeping = false
        isBackgroundSweeping = false
        sweepError = nil
        selectedModuleRequest = nil
        activeStimulus = nil
        stimulusRemainingSeconds = 0
        completedStimuli = []
        candidates = []
        selectedCandidateID = nil
        writeProbeResults = []
        isProbingWrite = false
        probeError = nil
        pendingWriteProbe = nil
        demoStimulusOverride = DemoStimulusOverride()
        statusBannerMessage = nil
    }

    func refreshSavedProfiles() {
        let store = profileStore
        Task { [weak self] in
            let profiles = await store.allProfiles()
            self?.savedProfiles = profiles
        }
    }

    /// Computes a fingerprint from a module scan + optional VIN and matches it against local
    /// fingerprint-scoped profiles and loaded definition packs.
    func evaluateFingerprint(
        from scan: ModuleScanResult,
        vin: String?,
        library: BrandPackLibrary,
        activePackIDs: Set<String>?
    ) async {
        let fp = VehicleFingerprint(scan: scan, vin: vin)
        let token = generation
        let result = await profileStore.match(fingerprint: fp, library: library, activePackIDs: activePackIDs)
        let profiles = await profileStore.allProfiles()
        guard token == generation else { return }
        fingerprint = fp
        matchStatus = result
        savedProfiles = profiles
        bannerDismissed = false
        if selectedModuleRequest == nil {
            selectedModuleRequest = fp.modules.first?.request.word
        }
        switch result {
        case .matched(let pack):
            activeProfilePack = pack
            seedCandidatesIfEmpty(from: pack)
        case .softwareMismatch:
            // Never load a profile when module software versions differ.
            activeProfilePack = nil
        case .newVehicle:
            activeProfilePack = nil
        }
    }

    private func seedCandidatesIfEmpty(from pack: BrandPack) {
        guard candidates.isEmpty else { return }
        var seeded: [ProfileCandidate] = []
        for mod in pack.modules {
            guard let address = mod.canAddress else { continue }
            for param in mod.parameters ?? [] {
                seeded.append(ProfileCandidate(
                    moduleAddress: address, kind: .parameter(param),
                    trust: param.trust ?? .confirmed, confidence: param.confidence ?? 0.9,
                    decision: .accepted, proposedBy: "profile"
                ))
            }
            for act in mod.actuators ?? [] {
                seeded.append(ProfileCandidate(
                    moduleAddress: address, kind: .actuator(act),
                    trust: act.trust ?? .confirmed, confidence: act.confidence ?? 0.85,
                    decision: .accepted, proposedBy: "profile"
                ))
            }
            for rt in mod.routines ?? [] {
                seeded.append(ProfileCandidate(
                    moduleAddress: address, kind: .routine(rt),
                    trust: rt.trust ?? .confirmed, confidence: rt.confidence ?? 0.85,
                    decision: .accepted, proposedBy: "profile"
                ))
            }
            for cod in mod.codings ?? [] {
                seeded.append(ProfileCandidate(
                    moduleAddress: address, kind: .coding(cod),
                    trust: cod.trust ?? .confirmed, confidence: cod.confidence ?? 0.85,
                    decision: .accepted, proposedBy: "profile"
                ))
            }
            if let sec = mod.security {
                seeded.append(ProfileCandidate(
                    moduleAddress: address, kind: .security(sec),
                    trust: sec.trust ?? .confirmed, confidence: 0.85,
                    decision: .accepted, proposedBy: "profile"
                ))
            }
        }
        candidates = seeded
        selectedCandidateID = seeded.first?.id
    }

    /// Computes live per-module coverage summaries for the Profile Builder module rail.
    func moduleCoverages(library: BrandPackLibrary, activePackIDs: Set<String>?) -> [ModuleCoverageSummary] {
        guard let fingerprint else { return [] }
        return fingerprint.modules.compactMap { mod in
            guard let address = mod.canAddress else { return nil }
            let caps = library.capabilities(for: address, packIDs: activePackIDs, fingerprint: fingerprint)
            let specificParams = caps.parameters.filter { $0.packID != "iso-standard" }.count
            let actions = caps.actuators.count + caps.routines.count + caps.codings.count
            let modRecords = discoveredRecords.values.filter { $0.moduleAddress == address }
            let modCandidates = candidates.filter { $0.moduleAddress == address }
            return ModuleCoverageSummary(
                address: address,
                name: mod.systemName ?? caps.name?.text ?? String(format: "ECU %03X", address.request),
                partNumber: mod.partNumber,
                hardwareVersion: mod.hardwareVersion,
                softwareVersion: mod.softwareVersion,
                definedParameters: specificParams,
                definedActions: actions,
                discoveredRecords: modRecords.count,
                changingRecords: modRecords.filter(\.isDynamic).count,
                validatedCandidates: modCandidates.filter { $0.trust == .validated && $0.decision != .rejected }.count,
                confirmedCandidates: modCandidates.filter { $0.decision == .accepted }.count,
                pendingCandidates: modCandidates.filter { $0.decision == .pending }.count
            )
        }
    }

    func records(for address: ModuleAddress) -> [DiscoveredRecord] {
        discoveredRecords.values
            .filter { $0.moduleAddress == address }
            .sorted { $0.identifier.text < $1.identifier.text }
    }

    func record(for address: ModuleAddress, did: HexBytes) -> DiscoveredRecord? {
        let svc: DiscoveryService = did.bytes.count == 1 ? .kwp21 : .uds22
        let key = "\(address.label):\(svc.rawValue):\(did.text)"
        return discoveredRecords[key]
    }

    func mergeDiscovered(_ incoming: [DiscoveredRecord]) {
        for rec in incoming {
            if var existing = discoveredRecords[rec.id] {
                for sample in rec.samples { existing.append(sample) }
                discoveredRecords[rec.id] = existing
            } else {
                discoveredRecords[rec.id] = rec
            }
        }
    }

    func stopSweep() { sweepStopRequested = true }

    /// Runs a prioritised deterministic read-only sweep on one module using the provided DiagnosticLink.
    func runSweep(
        moduleAddress: ModuleAddress,
        link: any DiagnosticLink,
        vin: String?,
        deep: Bool,
        isDemo: Bool,
        samplesPerHit: Int = 3
    ) async {
        guard !isSweeping else { return }
        isSweeping = true
        isBackgroundSweeping = deep
        sweepStopRequested = false
        sweepError = nil
        let token = generation

        // Build ordered deduplicated identifier list: knowledge candidates + prioritised ranges
        var identifiers: [(DiscoveryService, HexBytes)] = []
        var seen = Set<String>()
        func add(_ service: DiscoveryService, _ id: HexBytes) {
            if seen.insert("\(service.rawValue):\(id.text)").inserted {
                identifiers.append((service, id))
            }
        }
        // In demo mode, keep quick sweep focused on responsive ranges so results appear immediately.
        let ranges: [DiscoveryRange]
        if isDemo && !deep {
            ranges = [
                DiscoveryRange(service: .uds22, start: 0xF400, end: 0xF44F, label: "OBD-II Mirrors", priority: 0),
                DiscoveryRange(service: .uds22, start: 0x0100, end: 0x011F, label: "OEM Live Block", priority: 1),
            ]
        } else {
            ranges = RecordDiscoveryEngine.prioritisedRanges(for: moduleAddress, vin: vin, includeDeepRanges: deep)
        }
        for (svc, id) in RecordDiscoveryEngine.knowledgeCandidateIdentifiers(for: moduleAddress, vin: vin).prefix(48) {
            add(svc, id)
        }
        for range in ranges {
            for id in range.identifiers { add(range.service, id) }
        }

        let delay: Duration = isDemo ? .milliseconds(8) : .milliseconds(25)
        let client = UDSClient(link: link, address: moduleAddress)
        do {
            let found = try await RecordDiscoveryEngine.sweep(
                client: client,
                identifiers: identifiers,
                samplesPerHit: samplesPerHit,
                interRequestDelay: delay,
                onProgress: { [weak self] progress in
                    await MainActor.run {
                        guard let self, self.generation == token else { return false }
                        self.sweepProgress = progress
                        return !self.sweepStopRequested
                    }
                },
                onDiscovered: { [weak self] record in
                    await MainActor.run {
                        guard let self, self.generation == token else { return }
                        self.mergeDiscovered([record])
                    }
                }
            )
            guard token == generation else { return }
            mergeDiscovered(found)
        } catch {
            guard token == generation else { return }
            if !(error is CancellationError) {
                sweepError = L10n.error(error)
            }
        }
        if token == generation {
            isSweeping = false
            isBackgroundSweeping = false
            sweepProgress = nil
        }
    }

    /// Runs a single bounded sweep (max 256 identifiers) requested by the AI analyst or custom range UI.
    func runBoundedSweep(
        moduleAddress: ModuleAddress,
        service: DiscoveryService,
        start: UInt16,
        end: UInt16,
        samplesPerHit: Int,
        link: any DiagnosticLink,
        isDemo: Bool
    ) async throws -> [DiscoveredRecord] {
        guard !isSweeping else { throw DiagnosticError.sessionBusy }
        isSweeping = true
        sweepStopRequested = false
        sweepError = nil
        let token = generation
        defer {
            if token == generation {
                isSweeping = false
                sweepProgress = nil
            }
        }
        let client = UDSClient(link: link, address: moduleAddress)
        let delay: Duration = isDemo ? .milliseconds(6) : .milliseconds(25)
        let found = try await RecordDiscoveryEngine.boundedSweep(
            client: client,
            service: service,
            start: start,
            end: end,
            samplesPerHit: samplesPerHit,
            interRequestDelay: delay,
            onProgress: { [weak self] progress in
                await MainActor.run {
                    guard let self, self.generation == token else { return false }
                    self.sweepProgress = progress
                    return !self.sweepStopRequested
                }
            }
        )
        guard token == generation else { return [] }
        mergeDiscovered(found)
        return found
    }

    // MARK: - Stimulus prompts

    @discardableResult
    func queueStimulus(
        prompt: String,
        moduleAddress: ModuleAddress,
        dids: [HexBytes],
        expectedDirection: StimulusDirection = .change,
        durationSeconds: Int = 6
    ) -> StimulusWindow {
        let window = StimulusWindow(
            prompt: prompt,
            moduleAddress: moduleAddress,
            dids: dids,
            expectedDirection: expectedDirection,
            durationSeconds: durationSeconds,
            status: .pending
        )
        activeStimulus = window
        stimulusRemainingSeconds = window.durationSeconds
        return window
    }

    func cancelStimulus() {
        stimulusTask?.cancel()
        stimulusTask = nil
        if var stim = activeStimulus {
            stim.status = .cancelled
            activeStimulus = nil
        }
        stimulusRemainingSeconds = 0
        demoStimulusOverride = DemoStimulusOverride()
    }

    /// Runs a 3-phase timed stimulus capture (Baseline -> Active Stimulus -> Post-Stimulus)
    /// and re-validates all candidates associated with the captured DIDs.
    func startActiveStimulus(
        link: any DiagnosticLink,
        isDemo: Bool,
        referenceProvider: @escaping @MainActor (String?) -> (points: [ValidationPoint], label: String?, unit: String?)
    ) {
        guard var window = activeStimulus, window.status == .pending else { return }
        let token = generation
        let client = UDSClient(link: link, address: window.moduleAddress)
        let durationSec = window.durationSeconds
        let dids = window.dids
        let promptLower = window.prompt.lowercased()

        stimulusTask?.cancel()
        stimulusTask = Task { [weak self] in
            guard let self else { return }
            let interval: Duration = isDemo ? .milliseconds(200) : .milliseconds(300)
            let baselineRounds = isDemo ? 6 : 5
            let activeRounds = max(4, durationSec * (isDemo ? 5 : 3))
            let postRounds = isDemo ? 5 : 4

            // Phase 1: Baseline
            window.status = .baseline
            window.baselineStartedAt = Date()
            self.activeStimulus = window
            self.demoStimulusOverride = DemoStimulusOverride()
            let baseSamples = (try? await RecordDiscoveryEngine.sampleRecords(
                client: client, identifiers: dids, rounds: baselineRounds, interval: interval
            )) ?? [:]
            guard !Task.isCancelled, self.generation == token else { return }
            self.mergeSamples(baseSamples, into: &window)

            // Phase 2: Active stimulus
            window.status = .active
            window.stimulusStartedAt = Date()
            self.activeStimulus = window
            if isDemo {
                self.demoStimulusOverride = Self.simulatedOverride(for: promptLower)
            }
            let startTime = Date()
            let activeSamples = (try? await RecordDiscoveryEngine.sampleRecords(
                client: client, identifiers: dids, rounds: activeRounds, interval: interval,
                onRound: { [weak self] _, _ in
                    await MainActor.run {
                        guard let self, self.generation == token else { return false }
                        let elapsed = Int(Date().timeIntervalSince(startTime))
                        self.stimulusRemainingSeconds = max(0, durationSec - elapsed)
                        return self.activeStimulus?.status == .active
                    }
                }
            )) ?? [:]
            guard !Task.isCancelled, self.generation == token else { return }
            window.stimulusEndedAt = Date()
            self.mergeSamples(activeSamples, into: &window)

            // Phase 3: Post-stimulus return
            window.status = .post
            self.activeStimulus = window
            self.demoStimulusOverride = DemoStimulusOverride()
            let postSamples = (try? await RecordDiscoveryEngine.sampleRecords(
                client: client, identifiers: dids, rounds: postRounds, interval: interval
            )) ?? [:]
            guard !Task.isCancelled, self.generation == token else { return }
            window.postEndedAt = Date()
            self.mergeSamples(postSamples, into: &window)

            window.status = .completed
            self.activeStimulus = nil
            self.stimulusRemainingSeconds = 0
            self.completedStimuli.insert(window, at: 0)

            // Merge captured samples into discovery records and re-validate matching candidates.
            for did in dids {
                if let list = window.samplesByDID[did.text], !list.isEmpty {
                    let svc: DiscoveryService = did.bytes.count == 1 ? .kwp21 : .uds22
                    self.mergeDiscovered([DiscoveredRecord(moduleAddress: window.moduleAddress, service: svc, identifier: did, samples: list)])
                }
            }
            self.revalidateCandidates(for: window.moduleAddress, stimulus: window, referenceProvider: referenceProvider)
        }
    }

    private func mergeSamples(_ incoming: [String: [RecordSample]], into window: inout StimulusWindow) {
        for (key, samples) in incoming {
            window.samplesByDID[key, default: []].append(contentsOf: samples)
        }
    }

    private static func simulatedOverride(for promptLower: String) -> DemoStimulusOverride {
        var override = DemoStimulusOverride()
        if promptLower.contains("rpm") || promptLower.contains("throttle") || promptLower.contains("rev") || promptLower.contains("drehzahl") || promptLower.contains("gas") {
            override.holdRPM = 2600
        }
        if promptLower.contains("brake") || promptLower.contains("bremse") {
            override.brakePressed = true
        }
        if promptLower.contains("light") || promptLower.contains("headlight") || promptLower.contains("licht") || promptLower.contains("scheinwerfer") {
            override.headlightsOn = true
        }
        if promptLower.contains("a/c") || promptLower.contains("ac ") || promptLower.contains("klima") {
            override.acCompressorOn = true
        }
        if promptLower.contains("gear") || promptLower.contains("reverse") || promptLower.contains("gang") {
            override.gearIndex = 1
        }
        if override == DemoStimulusOverride() {
            // Default realistic response for custom prompts in demo mode
            override.holdRPM = 2500
            override.headlightsOn = true
        }
        return override
    }

    // MARK: - Candidate submission, validation & review

    @discardableResult
    func submitParameterDraft(
        _ rawParameter: ParameterDefinition,
        moduleAddress: ModuleAddress,
        referencePID: String? = nil,
        stimulusID: UUID? = nil,
        proposedBy: String = "ai",
        referenceProvider: (String?) -> (points: [ValidationPoint], label: String?, unit: String?)
    ) -> ProfileCandidate {
        let stimulus = stimulusID.flatMap { id in completedStimuli.first { $0.id == id } }
            ?? completedStimuli.first { $0.moduleAddress == moduleAddress && $0.dids.contains(rawParameter.did) }

        var samples = record(for: moduleAddress, did: rawParameter.did)?.samples ?? []
        if let stimSamples = stimulus?.samplesByDID[rawParameter.did.text] {
            let existingTimes = Set(samples.map(\.timestamp))
            samples.append(contentsOf: stimSamples.filter { !existingTimes.contains($0.timestamp) })
        }

        let effectiveRefPID = referencePID ?? rawParameter.evidence?.referencePID
        let ref = referenceProvider(effectiveRefPID)
        let report = DefinitionValidator.validate(
            parameter: rawParameter,
            samples: samples,
            reference: ref.points,
            referenceLabel: ref.label,
            referenceUnit: ref.unit,
            stimulus: stimulus
        )

        var param = rawParameter
        param.trust = report.recommendedTrust
        param.confidence = report.confidence
        param.evidence = DefinitionValidator.attachEvidence(
            to: param.evidence,
            report: report,
            referencePID: effectiveRefPID,
            stimulus: stimulus,
            aiDrafted: proposedBy == "ai" || proposedBy == "mcp"
        )

        if let index = candidates.firstIndex(where: { $0.moduleAddress == moduleAddress && $0.definitionID == param.id && !$0.isWriteAction }) {
            let existingDecision = candidates[index].decision
            var updated = candidates[index]
            updated.kind = .parameter(param)
            updated.trust = existingDecision == .accepted ? .confirmed : report.recommendedTrust
            updated.confidence = report.confidence
            updated.validation = report
            updated.updatedAt = Date()
            candidates[index] = updated
            if selectedCandidateID == nil { selectedCandidateID = updated.id }
            return updated
        } else {
            let candidate = ProfileCandidate(
                moduleAddress: moduleAddress,
                kind: .parameter(param),
                trust: report.recommendedTrust,
                confidence: report.confidence,
                validation: report,
                decision: .pending,
                proposedBy: proposedBy
            )
            candidates.insert(candidate, at: 0)
            selectedCandidateID = candidate.id
            return candidate
        }
    }

    enum WriteDraftError: LocalizedError, Equatable {
        case aiWriteDraftsDisabled
        case missingCitedSource

        var errorDescription: String? {
            switch self {
            case .aiWriteDraftsDisabled:
                ProfileCopy.text("error.aiWriteDisabled")
            case .missingCitedSource:
                ProfileCopy.text("error.aiWriteUncited")
            }
        }
    }

    @discardableResult
    func submitWriteDraft(
        kind: ProfileCandidate.Kind,
        moduleAddress: ModuleAddress,
        allowAIWriteDrafts: Bool,
        allowExperimentalWriteDiscovery: Bool,
        proposedBy: String = "ai"
    ) throws -> ProfileCandidate {
        let isAI = proposedBy == "ai" || proposedBy == "mcp"
        if isAI && !allowAIWriteDrafts {
            throw WriteDraftError.aiWriteDraftsDisabled
        }
        let hasCitation: Bool
        switch kind {
        case .actuator(let item): hasCitation = item.hasCitedSource
        case .routine(let item): hasCitation = item.hasCitedSource
        case .coding(let item): hasCitation = item.hasCitedSource
        case .security(let item): hasCitation = item.hasCitedSource
        case .parameter: hasCitation = true
        }
        if isAI && !hasCitation && !allowExperimentalWriteDiscovery {
            throw WriteDraftError.missingCitedSource
        }

        let candidate = ProfileCandidate(
            moduleAddress: moduleAddress,
            kind: kind,
            trust: .hypothesis,
            confidence: hasCitation ? 0.50 : 0.20,
            validation: nil,
            decision: .pending,
            proposedBy: proposedBy
        )
        candidates.insert(candidate, at: 0)
        selectedCandidateID = candidate.id
        return candidate
    }

    func revalidateCandidates(
        for moduleAddress: ModuleAddress,
        stimulus: StimulusWindow? = nil,
        referenceProvider: (String?) -> (points: [ValidationPoint], label: String?, unit: String?)
    ) {
        for idx in candidates.indices where candidates[idx].moduleAddress == moduleAddress {
            guard case .parameter(let param) = candidates[idx].kind else { continue }
            _ = submitParameterDraft(
                param,
                moduleAddress: moduleAddress,
                referencePID: param.evidence?.referencePID,
                stimulusID: stimulus?.id,
                proposedBy: candidates[idx].proposedBy,
                referenceProvider: referenceProvider
            )
        }
    }

    func acceptCandidate(_ id: UUID) {
        guard let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        candidates[idx].decision = .accepted
        candidates[idx].trust = .confirmed
        candidates[idx].updatedAt = Date()
    }

    func rejectCandidate(_ id: UUID) {
        guard let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        candidates[idx].decision = .rejected
        candidates[idx].updatedAt = Date()
    }

    func resetCandidateDecision(_ id: UUID) {
        guard let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        candidates[idx].decision = .pending
        candidates[idx].trust = candidates[idx].validation?.recommendedTrust ?? .hypothesis
        candidates[idx].updatedAt = Date()
    }

    func updateCandidateParameter(
        _ id: UUID,
        updated: ParameterDefinition,
        referencePID: String?,
        referenceProvider: (String?) -> (points: [ValidationPoint], label: String?, unit: String?)
    ) {
        guard let idx = candidates.firstIndex(where: { $0.id == id }) else { return }
        let address = candidates[idx].moduleAddress
        let proposedBy = candidates[idx].proposedBy
        let prevDecision = candidates[idx].decision
        let stimulus = completedStimuli.first { $0.moduleAddress == address && $0.dids.contains(updated.did) }
        let samples = record(for: address, did: updated.did)?.samples ?? []
        let ref = referenceProvider(referencePID)
        let report = DefinitionValidator.validate(
            parameter: updated,
            samples: samples,
            reference: ref.points,
            referenceLabel: ref.label,
            referenceUnit: ref.unit,
            stimulus: stimulus
        )
        var finalParam = updated
        finalParam.trust = prevDecision == .accepted ? .confirmed : report.recommendedTrust
        finalParam.confidence = report.confidence
        finalParam.evidence = DefinitionValidator.attachEvidence(
            to: updated.evidence,
            report: report,
            referencePID: referencePID,
            stimulus: stimulus
        )
        candidates[idx].kind = .parameter(finalParam)
        candidates[idx].trust = finalParam.trust ?? report.recommendedTrust
        candidates[idx].confidence = report.confidence
        candidates[idx].validation = report
        candidates[idx].updatedAt = Date()
        _ = proposedBy
    }

    /// Saves all accepted candidates as a fingerprint-scoped BrandPack JSON file and activates it immediately.
    @discardableResult
    func saveProfile(name: String) async throws -> BrandPack {
        guard let fingerprint else { throw BrandPackError.invalid("No vehicle fingerprint captured yet.") }
        let packID = VehicleProfileStore.sanitizePackID("profile-\(fingerprint.vinPrefix ?? "car")-\(fingerprint.shortDigest)")
        let pack = VehicleProfileStore.buildPack(
            id: packID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Vehicle \(fingerprint.badgeLabel)" : name,
            fingerprint: fingerprint,
            candidates: candidates
        )
        let url = try await profileStore.save(pack)
        lastSavedProfileURL = url
        activeProfilePack = pack
        matchStatus = .matched(pack)
        savedProfiles = await profileStore.allProfiles()
        statusBannerMessage = ProfileCopy.format("saved.banner", pack.name)
        return pack
    }

    /// Deterministic auto-correlation pass that inspects discovered records on the selected module
    /// against live OBD-II mirrors (F4xx) and known demo/OEM patterns to draft initial candidates immediately.
    func autoCorrelateDiscovered(
        for moduleAddress: ModuleAddress,
        referenceProvider: (String?) -> (points: [ValidationPoint], label: String?, unit: String?)
    ) {
        let standardMirrors: [(did: String, pid: String, id: String, en: String, de: String, len: Int, scale: Double, bias: Double, unit: String, dec: Int)] = [
            ("F4 0C", "0C", "engine-rpm", "Engine speed", "Motordrehzahl", 2, 0.25, 0, "rpm", 0),
            ("F4 05", "05", "coolant-temp", "Coolant temperature", "Kühlmitteltemperatur", 1, 1, -40, "°C", 0),
            ("F4 0D", "0D", "vehicle-speed", "Vehicle speed", "Fahrzeuggeschwindigkeit", 1, 1, 0, "km/h", 0),
            ("F4 11", "11", "throttle-pos", "Throttle position", "Drosselklappe", 1, 100.0 / 255.0, 0, "%", 1),
            ("F4 42", "42", "control-voltage", "Control module voltage", "Steuergerätespannung", 2, 0.001, 0, "V", 2),
            ("F4 04", "04", "engine-load", "Calculated engine load", "Motorlast", 1, 100.0 / 255.0, 0, "%", 1),
            ("F4 0F", "0F", "intake-air-temp", "Intake air temperature", "Ansauglufttemperatur", 1, 1, -40, "°C", 0),
            ("F4 46", "46", "ambient-temp", "Ambient air temperature", "Außentemperatur", 1, 1, -40, "°C", 0),
        ]
        for mirror in standardMirrors {
            guard let did = HexBytes(text: mirror.did), record(for: moduleAddress, did: did) != nil else { continue }
            let param = ParameterDefinition(
                id: mirror.id,
                name: LocalizedName(en: mirror.en, de: mirror.de),
                did: did, offset: 0, length: mirror.len, scale: mirror.scale, bias: mirror.bias,
                unit: mirror.unit, decimals: mirror.dec,
                evidence: DefinitionEvidence(source: "ISO 14229 OBD-II mirror \(mirror.did)", referencePID: mirror.pid, aiDrafted: false)
            )
            submitParameterDraft(param, moduleAddress: moduleAddress, referencePID: mirror.pid, proposedBy: "auto", referenceProvider: referenceProvider)
        }

        // Also correlate any dynamic 2-byte OEM records against live RPM / Speed / Coolant / Voltage!
        let oemDynamic = records(for: moduleAddress).filter { $0.isDynamic && !($0.identifier.word.map { (0xF400...0xF4FF).contains($0) } ?? false) }
        let refCandidates: [(pid: String, scale: Double, bias: Double, unit: String, len: Int, nameEN: String, nameDE: String)] = [
            ("0C", 0.25, 0, "rpm", 2, "Correlated engine speed", "Korrelierte Drehzahl"),
            ("0D", 1.0, 0, "km/h", 1, "Correlated vehicle speed", "Korrelierte Geschwindigkeit"),
            ("05", 1.0, -40, "°C", 1, "Correlated temperature", "Korrelierte Temperatur"),
            ("42", 0.001, 0, "V", 2, "Correlated supply voltage", "Korrelierte Versorgungsspannung"),
        ]
        for rec in oemDynamic {
            var bestParam: (ParameterDefinition, String, Double)?
            for candidate in refCandidates where rec.byteLength >= candidate.len {
                let ref = referenceProvider(candidate.pid)
                guard ref.points.count >= 4 else { continue }
                let testParam = ParameterDefinition(
                    id: "did-\(rec.identifier.text.replacingOccurrences(of: " ", with: "").lowercased())",
                    name: LocalizedName(en: "\(candidate.nameEN) (\(rec.identifier.text))", de: "\(candidate.nameDE) (\(rec.identifier.text))"),
                    did: rec.identifier, offset: 0, length: candidate.len, scale: candidate.scale, bias: candidate.bias,
                    unit: candidate.unit, decimals: candidate.scale < 1 ? 1 : 0,
                    evidence: DefinitionEvidence(source: "Auto-correlated against OBD PID \(candidate.pid)", referencePID: candidate.pid, aiDrafted: false)
                )
                let report = DefinitionValidator.validate(parameter: testParam, samples: rec.samples, reference: ref.points, referenceLabel: ref.label, referenceUnit: ref.unit)
                if report.recommendedTrust == .validated, report.confidence > (bestParam?.2 ?? 0) {
                    bestParam = (testParam, candidate.pid, report.confidence)
                }
            }
            if let (param, pid, _) = bestParam {
                submitParameterDraft(param, moduleAddress: moduleAddress, referencePID: pid, proposedBy: "auto", referenceProvider: referenceProvider)
            }
        }
    }

    // MARK: - Experimental Opt-In Write Probe

    func requestExperimentalProbe(
        address: ModuleAddress, kind: ExperimentalWriteProbeResult.ProbeKind,
        securityLevel: UInt8 = 0x01, codingDID: UInt16 = 0x0600,
        allowExperimentalWriteDiscovery: Bool, accessCeiling: AccessTier
    ) {
        probeError = nil
        guard allowExperimentalWriteDiscovery else {
            probeError = L10n.error(RecordDiscoveryError.experimentalWriteDiscoveryDisabled)
            return
        }
        let probe = PendingWriteProbe(address: address, kind: kind, securityLevel: securityLevel, codingDID: codingDID)
        guard accessCeiling >= probe.tier else {
            probeError = accessText("blocked.tier")
            return
        }
        pendingWriteProbe = probe
    }

    func executeExperimentalProbe(
        _ probe: PendingWriteProbe,
        link: any DiagnosticLink,
        authorization: AccessAuthorization,
        auditLog: WriteAuditLog,
        vin: String?,
        allowExperimentalWriteDiscovery: Bool,
        accessCeiling: AccessTier
    ) async {
        isProbingWrite = true
        probeError = nil
        defer { isProbingWrite = false }

        var failure: (any Error)?
        var outcome: ExperimentalWriteProbeResult?
        var grantID: UUID?
        do {
            guard allowExperimentalWriteDiscovery else { throw RecordDiscoveryError.experimentalWriteDiscoveryDisabled }
            if probe.tier > .read {
                guard accessCeiling >= probe.tier else { throw TransportError.accessDenied(probe.tier) }
                grantID = try await authorization.grant(probe.tier, operation: "profile.experimentalProbe", duration: 20)
            }
            let client = UDSClient(link: link, address: probe.address)
            outcome = try await RecordDiscoveryEngine.probeWriteCapability(
                client: client,
                kind: probe.kind,
                securityLevel: probe.securityLevel,
                codingDID: probe.codingDID,
                allowExperimentalWriteDiscovery: allowExperimentalWriteDiscovery
            )
        } catch {
            failure = error
        }
        var logFailure: String?
        if probe.tier > .read {
            // A refused grant belongs to an action that is still running and must not be ended here.
            if let grantID { await authorization.revoke(grantID) }
            let auditOutcome: WriteAuditRecord.Outcome = failure == nil ? (outcome?.supported == true ? .completed : .declined) : .failed
            let record = WriteAuditRecord(
                tier: probe.tier,
                operation: "profile.experimentalProbe",
                target: probe.address.label,
                vin: vin,
                commands: [outcome?.target ?? probe.kind.rawValue],
                outcome: auditOutcome,
                detail: failure.map(L10n.error) ?? outcome?.responseHex
            )
            do { try await auditLog.append(record) } catch { logFailure = L10n.error(error) }
        }
        if let outcome {
            writeProbeResults.insert(outcome, at: 0)
        } else if let failure {
            probeError = L10n.error(failure)
        }
        // The probe reached the vehicle, so a log that could not be written is said out loud.
        if let logFailure { probeError = L10n.format("The action log could not be written · %@", logFailure) }
    }
}

// MARK: - Unified Profile Tool Executor (MCP Inbox + In-App Chat)

/// Executes typed analyst tool calls against the running `Workbench` and `ProfileBuilderController`.
/// Used identically by both the MCP inbox poller (`AgentAccessController`) and in-app chat (`AssistantController`).
@MainActor
enum ProfileToolExecutor {
    static func assistantTools() -> [AIToolDefinition] {
        AgentToolCatalog.all
            .filter { AgentToolCatalog.analystToolNames.contains($0.name) }
            .map { AIToolDefinition(name: $0.name, description: $0.description, schemaJSON: $0.schemaJSON) }
    }

    static func execute(
        tool name: String,
        arguments: [String: Any],
        workbench: Workbench,
        includeVIN: Bool,
        source: String
    ) async -> (json: String, isError: Bool) {
        if let validationError = AgentToolCatalog.validate(tool: name, arguments: arguments) {
            return (errorJSON(validationError), true)
        }

        let pb = workbench.profileBuilder
        let knownVINs = Set([workbench.vehicle.vin].compactMap { $0 })
        func redact(_ text: String) -> String {
            includeVIN ? text : AssistantPrivacy.redact(text, knownVINs: knownVINs)
        }

        func parseAddress(_ raw: Any?) -> ModuleAddress? {
            guard let text = raw as? String else { return nil }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            guard let req = UInt16(clean, radix: 16), AdapterCommandPolicy.diagnosticRequestIDs.contains(req), req != 0x7DF else { return nil }
            if let fpMod = pb.fingerprint?.modules.first(where: { $0.request.word == req }), let addr = fpMod.canAddress {
                return addr
            }
            if let scanMod = workbench.moduleScan?.modules.first(where: { $0.requestID == req }),
               let res = UInt16(scanMod.responseID, radix: 16) {
                return ModuleAddress(request: req, response: res)
            }
            return ModuleAddress(request: req, response: req + 8)
        }

        switch name {
        case "vector_profile_fingerprint":
            let fp = pb.fingerprint
            let coverages = pb.moduleCoverages(library: workbench.activeLibrary, activePackIDs: nil)
            let statusStr: String
            switch pb.matchStatus {
            case .matched(let pack)?: statusStr = "matched:\(pack.id)"
            case .softwareMismatch(let pack, _)?: statusStr = "software_mismatch:\(pack.id)"
            case .newVehicle(let total, let defined)?: statusStr = "new_vehicle:\(defined)/\(total)_defined"
            case nil: statusStr = "not_scanned"
            }
            var dict: [String: Any] = [
                "connection_state": workbench.status.rawValue,
                "is_demo": workbench.status == .demo,
                "match_status": statusStr,
                "fingerprint_badge": fp?.badgeLabel ?? "none",
                "vin_make_prefix": fp?.vinPrefix as Any? ?? NSNull(),
                "allow_ai_write_drafts": workbench.allowAIWriteDrafts,
                "allow_experimental_write_discovery": workbench.allowExperimentalWriteDiscovery,
                "modules": coverages.map { mod -> [String: Any] in
                    [
                        "request": String(format: "%04X", mod.address.request),
                        "response": String(format: "%04X", mod.address.response),
                        "name": redact(mod.name),
                        "part_number": mod.partNumber.map(redact) as Any? ?? NSNull(),
                        "hardware_version": mod.hardwareVersion.map(redact) as Any? ?? NSNull(),
                        "software_version": mod.softwareVersion.map(redact) as Any? ?? NSNull(),
                        "defined_parameters": mod.definedParameters,
                        "discovered_records": mod.discoveredRecords,
                        "changing_records": mod.changingRecords,
                        "validated_candidates": mod.validatedCandidates,
                        "confirmed_candidates": mod.confirmedCandidates,
                        "coverage_fraction": mod.coverageFraction
                    ]
                }
            ]
            if includeVIN, let vin = workbench.vehicle.vin { dict["vin"] = vin }
            return (encode(dict), false)

        case "vector_discovery_results":
            let filterAddr = parseAddress(arguments["module_request"])
            let onlyChanging = (arguments["only_changing"] as? Bool) ?? false
            let limit = (arguments["limit"] as? Int) ?? 80
            var records = Array(pb.discoveredRecords.values)
            if let filterAddr { records = records.filter { $0.moduleAddress.request == filterAddr.request } }
            if onlyChanging { records = records.filter(\.isDynamic) }
            records.sort { ($0.isDynamic ? 0 : 1, $0.moduleAddress.request, $0.identifier.text) < ($1.isDynamic ? 0 : 1, $1.moduleAddress.request, $1.identifier.text) }
            let formatter = ISO8601DateFormatter()
            let items: [[String: Any]] = records.prefix(limit).map { rec in
                var entry: [String: Any] = [
                    "module_request": String(format: "%04X", rec.moduleAddress.request),
                    "service": rec.service.rawValue,
                    "did": rec.identifier.text,
                    "byte_length": rec.byteLength,
                    "sample_count": rec.samples.count,
                    "distinct_values": rec.distinctSampleCount,
                    "is_dynamic": rec.isDynamic,
                    "changing_byte_indices": rec.changingByteIndices,
                    "byte_min": rec.byteMin.map { Int($0) },
                    "byte_max": rec.byteMax.map { Int($0) },
                    "latest_hex": rec.latestHex,
                    "recent_samples": rec.samples.suffix(8).map { [
                        "at": formatter.string(from: $0.timestamp),
                        "hex": HexBytes($0.bytes).text
                    ] }
                ]
                if let ascii = rec.asciiPreview { entry["ascii_preview"] = redact(ascii) }
                return entry
            }
            return (encode(["total_matching": records.count, "records": items]), false)

        case "vector_request_sweep":
            guard workbench.status.reachesModules, !workbench.isReplay else {
                return (errorJSON("A live or simulated vehicle connection is required to run a sweep."), true)
            }
            guard let address = parseAddress(arguments["module_request"]) else {
                return (errorJSON("Invalid module_request."), true)
            }
            let svcRaw = (arguments["service"] as? String) ?? "22"
            let service: DiscoveryService = svcRaw == "21" ? .kwp21 : .uds22
            guard let startHex = (arguments["start_did"] as? String).flatMap(HexBytes.init(text:)),
                  let endHex = (arguments["end_did"] as? String).flatMap(HexBytes.init(text:)) else {
                return (errorJSON("Invalid start_did or end_did."), true)
            }
            let startVal: UInt16 = startHex.bytes.count == 2 ? (UInt16(startHex.bytes[0]) << 8 | UInt16(startHex.bytes[1])) : UInt16(startHex.bytes[0])
            let endVal: UInt16 = endHex.bytes.count == 2 ? (UInt16(endHex.bytes[0]) << 8 | UInt16(endHex.bytes[1])) : UInt16(endHex.bytes[0])
            let samplesPerHit = (arguments["samples_per_did"] as? Int) ?? 2
            do {
                let found = try await workbench.runProfileBoundedSweep(
                    moduleAddress: address, service: service, start: startVal, end: endVal, samplesPerHit: samplesPerHit
                )
                return (encode([
                    "module_request": String(format: "%04X", address.request),
                    "service": service.rawValue,
                    "probed_count": Int(max(startVal, endVal)) - Int(min(startVal, endVal)) + 1,
                    "responded_count": found.count,
                    "records": found.map { rec -> [String: Any] in
                        [
                            "did": rec.identifier.text,
                            "byte_length": rec.byteLength,
                            "is_dynamic": rec.isDynamic,
                            "changing_byte_indices": rec.changingByteIndices,
                            "latest_hex": rec.latestHex
                        ]
                    }
                ]), false)
            } catch {
                return (errorJSON(L10n.error(error)), true)
            }

        case "vector_request_stimulus":
            guard let prompt = arguments["prompt"] as? String,
                  let address = parseAddress(arguments["module_request"]),
                  let rawDIDs = arguments["dids"] as? [String] else {
                return (errorJSON("Invalid stimulus parameters."), true)
            }
            let dids = rawDIDs.compactMap { HexBytes(text: $0) }
            guard !dids.isEmpty else { return (errorJSON("No valid DIDs provided."), true) }
            let dir = (arguments["expected_direction"] as? String).flatMap(StimulusDirection.init(rawValue:)) ?? .change
            let dur = (arguments["duration_seconds"] as? Int) ?? 6
            let window = pb.queueStimulus(prompt: prompt, moduleAddress: address, dids: dids, expectedDirection: dir, durationSeconds: dur)
            return (encode([
                "stimulus_id": window.id.uuidString,
                "status": window.status.rawValue,
                "prompt": window.prompt,
                "module_request": String(format: "%04X", address.request),
                "dids": dids.map(\.text),
                "duration_seconds": window.durationSeconds,
                "note": "Stimulus prompt is now displayed inline to the user in OBDVektor. Once the user completes the capture, re-read discovery results or submit a draft referencing stimulus_id."
            ]), false)

        case "vector_submit_draft":
            guard let address = parseAddress(arguments["module_request"]),
                  let id = arguments["id"] as? String,
                  let nameEN = arguments["name_en"] as? String else {
                return (errorJSON("Missing module_request, id, or name_en."), true)
            }
            let nameDE = arguments["name_de"] as? String
            let localized = LocalizedName(en: nameEN, de: nameDE)
            let kind = (arguments["kind"] as? String) ?? "parameter"
            let evidence = DefinitionEvidence(
                source: arguments["source"] as? String,
                citedSource: arguments["cited_source"] as? String,
                referencePID: arguments["reference_pid"] as? String,
                notes: arguments["notes"] as? String,
                aiDrafted: true,
                recordedAt: Date()
            )

            switch kind {
            case "parameter":
                guard let didText = arguments["did"] as? String, let did = HexBytes(text: didText) else {
                    return (errorJSON("Parameter draft requires a valid hex did."), true)
                }
                var enumMap: [String: LocalizedName]?
                if let rawMap = arguments["values"] as? [String: String], !rawMap.isEmpty {
                    enumMap = rawMap.mapValues { LocalizedName(en: $0) }
                }
                let param = ParameterDefinition(
                    id: id,
                    name: localized,
                    did: did,
                    offset: arguments["offset"] as? Int,
                    length: arguments["length"] as? Int,
                    littleEndian: arguments["little_endian"] as? Bool,
                    bitOffset: arguments["bit_offset"] as? Int,
                    bitLength: arguments["bit_length"] as? Int,
                    text: arguments["text"] as? Bool,
                    signed: arguments["signed"] as? Bool,
                    scale: (arguments["scale"] as? NSNumber)?.doubleValue,
                    bias: (arguments["bias"] as? NSNumber)?.doubleValue,
                    unit: arguments["unit"] as? String,
                    decimals: arguments["decimals"] as? Int,
                    values: enumMap,
                    evidence: evidence,
                    expectedMin: (arguments["expected_min"] as? NSNumber)?.doubleValue,
                    expectedMax: (arguments["expected_max"] as? NSNumber)?.doubleValue
                )
                let stimUUID = (arguments["stimulus_id"] as? String).flatMap(UUID.init(uuidString:))
                let candidate = pb.submitParameterDraft(
                    param,
                    moduleAddress: address,
                    referencePID: arguments["reference_pid"] as? String,
                    stimulusID: stimUUID,
                    proposedBy: source,
                    referenceProvider: { workbench.profileReferenceSeries(for: $0) }
                )
                let report = candidate.validation
                return (encode([
                    "candidate_id": candidate.id.uuidString,
                    "definition_id": candidate.definitionID,
                    "trust": candidate.trust.rawValue,
                    "confidence": candidate.confidence,
                    "answered": report?.answered ?? false,
                    "sufficient_length": report?.sufficientLength ?? false,
                    "plausible": report?.plausible ?? false,
                    "correlation": report?.correlation as Any? ?? NSNull(),
                    "normalized_rmse": report?.normalizedRMSE as Any? ?? NSNull(),
                    "stimulus_delta": report?.stimulusDelta as Any? ?? NSNull(),
                    "stimulus_matched": report?.stimulusMatched as Any? ?? NSNull(),
                    "latest_value": report?.latestFormattedValue as Any? ?? NSNull(),
                    "reasons": report?.reasons ?? []
                ]), false)

            case "actuator":
                guard let did = (arguments["did"] as? String).flatMap(HexBytes.init(text:)),
                      let state = (arguments["state"] as? String).flatMap(HexBytes.init(text:)),
                      let seconds = arguments["seconds"] as? Int else {
                    return (errorJSON("Actuator draft requires did, state, and seconds."), true)
                }
                let def = ActuatorDefinition(id: id, name: localized, did: did, state: state, seconds: seconds, note: (arguments["notes"] as? String).map { LocalizedName(en: $0) }, trust: .hypothesis, evidence: evidence)
                do {
                    let candidate = try pb.submitWriteDraft(
                        kind: .actuator(def), moduleAddress: address,
                        allowAIWriteDrafts: workbench.allowAIWriteDrafts,
                        allowExperimentalWriteDiscovery: workbench.allowExperimentalWriteDiscovery,
                        proposedBy: source
                    )
                    return (encode(["candidate_id": candidate.id.uuidString, "kind": "actuator", "trust": candidate.trust.rawValue, "requires_user_confirmation": true]), false)
                } catch {
                    return (errorJSON(L10n.error(error)), true)
                }

            case "routine":
                guard let rid = (arguments["rid"] as? String).flatMap(HexBytes.init(text:)) else {
                    return (errorJSON("Routine draft requires a 2-byte hex rid."), true)
                }
                let paramsHex = (arguments["parameters"] as? String).flatMap { $0.isEmpty ? nil : HexBytes(text: $0) }
                let def = RoutineDefinition(
                    id: id, name: localized, rid: rid, parameters: paramsHex,
                    results: arguments["results"] as? Bool, extendedSession: arguments["extended_session"] as? Bool,
                    security: arguments["security"] as? Bool, note: (arguments["notes"] as? String).map { LocalizedName(en: $0) },
                    trust: .hypothesis, evidence: evidence
                )
                do {
                    let candidate = try pb.submitWriteDraft(
                        kind: .routine(def), moduleAddress: address,
                        allowAIWriteDrafts: workbench.allowAIWriteDrafts,
                        allowExperimentalWriteDiscovery: workbench.allowExperimentalWriteDiscovery,
                        proposedBy: source
                    )
                    return (encode(["candidate_id": candidate.id.uuidString, "kind": "routine", "trust": candidate.trust.rawValue, "requires_user_confirmation": true]), false)
                } catch {
                    return (errorJSON(L10n.error(error)), true)
                }

            case "coding":
                guard let did = (arguments["did"] as? String).flatMap(HexBytes.init(text:)) else {
                    return (errorJSON("Coding draft requires a 2-byte hex did."), true)
                }
                let def = CodingDefinition(
                    id: id, name: localized, did: did, security: arguments["security"] as? Bool,
                    note: (arguments["notes"] as? String).map { LocalizedName(en: $0) },
                    trust: .hypothesis, evidence: evidence
                )
                do {
                    let candidate = try pb.submitWriteDraft(
                        kind: .coding(def), moduleAddress: address,
                        allowAIWriteDrafts: workbench.allowAIWriteDrafts,
                        allowExperimentalWriteDiscovery: workbench.allowExperimentalWriteDiscovery,
                        proposedBy: source
                    )
                    return (encode(["candidate_id": candidate.id.uuidString, "kind": "coding", "trust": candidate.trust.rawValue, "requires_user_confirmation": true]), false)
                } catch {
                    return (errorJSON(L10n.error(error)), true)
                }

            case "security":
                guard let level = arguments["security_level"] as? Int,
                      let algRaw = arguments["security_algorithm"] as? String,
                      let alg = SecurityDefinition.Algorithm(rawValue: algRaw),
                      let constant = (arguments["security_constant"] as? String).flatMap(HexBytes.init(text:)) else {
                    return (errorJSON("Security draft requires security_level, security_algorithm, and security_constant."), true)
                }
                let def = SecurityDefinition(level: UInt8(level), algorithm: alg, constant: constant, trust: .hypothesis, evidence: evidence)
                do {
                    let candidate = try pb.submitWriteDraft(
                        kind: .security(def), moduleAddress: address,
                        allowAIWriteDrafts: workbench.allowAIWriteDrafts,
                        allowExperimentalWriteDiscovery: workbench.allowExperimentalWriteDiscovery,
                        proposedBy: source
                    )
                    return (encode(["candidate_id": candidate.id.uuidString, "kind": "security", "trust": candidate.trust.rawValue, "requires_user_confirmation": true]), false)
                } catch {
                    return (errorJSON(L10n.error(error)), true)
                }

            default:
                return (errorJSON("Unsupported draft kind."), true)
            }

        case "vector_knowledge_lookup":
            let query = arguments["query"] as? String
            let vinPrefix = (arguments["vin_prefix"] as? String) ?? (includeVIN ? workbench.vehicle.vin : pb.fingerprint?.vinPrefix)
            let knowledge = DiagnosticKnowledge.shared
            var out: [String: Any] = [:]
            if let mod = parseAddress(arguments["module_request"]) {
                let records = knowledge.ovmsRecords(request: mod.request).prefix(30).map { entry -> [String: Any] in
                    [
                        "vehicle": entry.vehicle,
                        "request": entry.record.request,
                        "response": entry.record.response,
                        "service": entry.record.service,
                        "identifier": entry.record.identifier,
                        "comment": entry.record.comment,
                        "decode": entry.record.decode as Any? ?? NSNull()
                    ]
                }
                out["ovms_records_for_address"] = records
            }
            let briefingJSON = knowledge.briefing(vin: vinPrefix, query: query, limit: 24_000)
            if let obj = try? JSONSerialization.jsonObject(with: Data(briefingJSON.utf8)) {
                out["briefing"] = obj
            }
            return (encode(out), false)

        case "vector_list_candidates":
            let filterAddr = parseAddress(arguments["module_request"])
            let filterDec = (arguments["decision"] as? String).flatMap(ProfileCandidate.Decision.init(rawValue:))
            var list = pb.candidates
            if let filterAddr { list = list.filter { $0.moduleAddress.request == filterAddr.request } }
            if let filterDec { list = list.filter { $0.decision == filterDec } }
            let encoded = list.map { cand -> [String: Any] in
                [
                    "candidate_id": cand.id.uuidString,
                    "module_request": String(format: "%04X", cand.moduleAddress.request),
                    "kind": cand.kind.kindName,
                    "definition_id": cand.definitionID,
                    "name": cand.displayName,
                    "identifier": cand.identifierText,
                    "trust": cand.trust.rawValue,
                    "confidence": cand.confidence,
                    "decision": cand.decision.rawValue,
                    "ai_drafted": cand.isAIDrafted,
                    "has_cited_source": cand.hasCitedSource,
                    "latest_value": cand.validation?.latestFormattedValue as Any? ?? NSNull(),
                    "correlation": cand.validation?.correlation as Any? ?? NSNull()
                ]
            }
            return (encode(["count": encoded.count, "candidates": encoded]), false)

        default:
            return (errorJSON("Tool '\(name)' is not supported by the inbox executor."), true)
        }
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func errorJSON(_ message: String) -> String {
        encode(["error": message])
    }
}
