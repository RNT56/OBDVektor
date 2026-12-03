import SwiftUI
import ApexCore

struct SessionsPage: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Section { case library, capture }
    @State private var section = Section.library
    @State private var selectedID: UUID?
    @State private var hoveredSessionID: UUID?
    @State private var pendingDeletion: DriveSession?
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var source = "*"
    private let initialSessionID: UUID?

    init(initialSessionID: UUID? = nil) {
        self.initialSessionID = initialSessionID
        _selectedID = State(initialValue: initialSessionID)
    }

    private var visibleSessions: [DriveSession] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.sessions.filter { session in
            (source == "*" || session.exportSource == source)
                && (query.isEmpty || session.localizedVehicleName.localizedStandardContains(query)
                    || L10n.date(session.startedAt).localizedStandardContains(query)
                    || session.id.uuidString.localizedStandardContains(query))
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    WorkspaceHeaderLayout {
                        WorkspaceHeading(title: L10n.text("Drive sessions"), subtitle: L10n.text("Recorded measurements, ready to review and export."), page: .sessions)
                        if store.isRecording || (store.status.isConnected && !store.sessions.isEmpty) {
                            Button(action: store.toggleRecording) {
                                Label(store.isRecording ? L10n.text("Finish recording") : L10n.text("Record a drive"),
                                      systemImage: store.isRecording ? "stop.fill" : "record.circle")
                            }.buttonStyle(ControlSurface(appearance: .solid))
                        } else if section == .library && store.sessions.isEmpty {
                            Button { Task { await store.refreshSessions() } } label: {
                                Label(L10n.text("library.refresh", table: "SessionReview"), systemImage: "arrow.clockwise")
                            }.buttonStyle(ControlSurface()).disabled(store.loadingSessions)
                        }
                    }

                    if store.isRecording {
                        WorkspacePanel {
                            HStack(spacing: 16) {
                                Circle().fill(Color.red.opacity(0.9)).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(L10n.format("Recording %@", store.vehicle.localizedName)).font(.system(size: 14, weight: .medium))
                                    Text(L10n.text("Finish recording to save this drive to your library.")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                                }
                                if store.isReplay { WorkspaceTag(text: L10n.text("Offline replay", table: "CaptureReplay")) }
                                Spacer()
                                Text(store.recordingElapsed).font(.system(size: 21, weight: .light, design: .monospaced))
                            }
                        }
                    }

                    if store.unsavedSessionCount > 0 {
                        WorkspacePanel {
                            HStack(spacing: 14) {
                                Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.amber)
                                Text(L10n.plural(store.unsavedSessionCount, one: "1 recording awaiting save", other: "%d recordings awaiting save"))
                                    .font(.system(size: 12)).foregroundStyle(Palette.text)
                                Spacer()
                                Button(L10n.text("Retry save"), action: store.retryUnsavedSessions).buttonStyle(ControlSurface())
                            }
                        }
                    }

                    VectorSegments(AppPage.sessions.navigationTitle, selection: $section, options: [
                        VectorOption(Section.library, L10n.text("Session library"), icon: "clock.arrow.circlepath"),
                        VectorOption(Section.capture, DeskCopy.text("sessions.captureTab"), icon: "arrow.triangle.2.circlepath")
                    ]).controlSize(.large)
                    VStack(spacing: 0) {
                        if section == .library {
                            if store.sessions.isEmpty && !store.loadingSessions && store.unreadableRecordingCount == 0 {
                                if !store.isRecording {
                                    WorkspaceFeature(title: L10n.text("Your first drive starts here"),
                                                     detail: store.status.isConnected ? DeskCopy.text("session.startConnected") :
                                                        L10n.text("Connect a vehicle and record a drive to add it to your library."),
                                                     illustration: .recording) {
                                        if store.status.isConnected {
                                            Button(action: store.toggleRecording) {
                                                Label(L10n.text("Record a drive"), systemImage: "record.circle")
                                            }.buttonStyle(ControlSurface(appearance: .solid))
                                        } else {
                                            Button { store.showConnection = true } label: {
                                                Label(L10n.text("Connect a vehicle"), systemImage: "cable.connector")
                                            }.buttonStyle(ControlSurface(appearance: .solid))
                                        }
                                    }
                                }
                            } else { sessionLibrary }
                        }
                        CaptureReplayPanel()
                            .frame(height: section == .capture ? nil : 0, alignment: .top)
                            .clipped().opacity(section == .capture ? 1 : 0)
                            .disabled(section != .capture).accessibilityHidden(section != .capture)
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(maxWidth: 1680).frame(maxWidth: .infinity)
            }
            .foregroundStyle(Palette.text)
            .task { await store.refreshSessions() }
            .task(id: initialSessionID) {
                guard let initialSessionID else { return }
                section = .library
                selectedID = initialSessionID
                search = ""
                source = "*"
                await Task.yield()
                proxy.scrollTo(initialSessionID, anchor: .top)
            }
            .onChange(of: store.sessions.map(\.id)) { _, ids in
                if let initialSessionID, selectedID == initialSessionID, ids.contains(initialSessionID) {
                    proxy.scrollTo(initialSessionID, anchor: .top)
                }
            }
        }
        .sheet(item: $store.reviewSession) {
            RecordingReviewSheet(store: store, session: $0)
                .environment(\.focusChartHeight, store.focusMode ? 340 : nil)
        }
        .confirmationDialog(L10n.text("Delete this drive session?"), isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Delete session"), role: .destructive) {
                if let session = pendingDeletion {
                    store.deleteSession(session)
                    if selectedID == session.id { selectedID = nil }
                }
                pendingDeletion = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) { pendingDeletion = nil }
        }
    }

    private var sessionLibrary: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(L10n.text("Session library")).font(.system(size: 16, weight: .medium))
                    Spacer()
                    Text(L10n.format("%d SAVED", store.sessions.count)).font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
                    if store.loadingSessions {
                        ProgressView().controlSize(.small).accessibilityLabel(L10n.text("library.loading", table: "SessionReview"))
                    } else {
                        Button { Task { await store.refreshSessions() } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(ControlSurface()).help(L10n.text("library.refresh", table: "SessionReview"))
                            .accessibilityLabel(L10n.text("library.refresh", table: "SessionReview"))
                    }
                }
                if store.unreadableRecordingCount > 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.format(store.unreadableRecordingCount == 1 ? "library.unreadableOne" : "library.unreadable", table: "SessionReview", store.unreadableRecordingCount),
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
                        Link(L10n.text("library.openFolder", table: "SessionReview"), destination: store.recordingsDirectory)
                    }
                }
                if !store.sessions.isEmpty {
                    libraryFilters
                    if visibleSessions.isEmpty {
                        WorkspaceEmpty(symbol: "magnifyingglass", title: L10n.text("library.noMatches", table: "SessionReview"), description: L10n.text("library.searchHint", table: "SessionReview"))
                        Button(L10n.text("Clear search")) { search = ""; source = "*" }
                            .buttonStyle(ControlSurface())
                    }
                    HStack {
                        Text(L10n.text("VEHICLE / DATE")).frame(maxWidth: .infinity, alignment: .leading)
                        Text(L10n.text("DURATION")).frame(width: 90, alignment: .trailing)
                        Text(L10n.text("library.frames", table: "SessionReview")).frame(width: 90, alignment: .trailing)
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)

                    LazyVStack(spacing: 0) {
                        ForEach(visibleSessions) { session in
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selectedID = selectedID == session.id ? nil : session.id }
                            } label: {
                                HStack(spacing: 18) {
                                    Image(systemName: "waveform.path")
                                        .foregroundStyle(selectedID == session.id ? Palette.accent : Palette.muted)
                                        .font(.system(size: 20, weight: .light))
                                        .frame(width: 36, height: 40)
                                        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 8) {
                                            Text(session.localizedVehicleName).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                                            if session.isDemo { WorkspaceTag(text: L10n.text("Demo"), color: Palette.muted) }
                                            if session.isReplay == true { WorkspaceTag(text: L10n.text("Offline replay", table: "CaptureReplay"), color: Palette.accent) }
                                        }
                                        Text(L10n.date(session.startedAt))
                                            .font(.system(size: 11)).foregroundStyle(Palette.muted)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(duration(session.duration)).frame(width: 90, alignment: .trailing)
                                    Text(L10n.integer(session.sampleCount)).frame(width: 90, alignment: .trailing)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10)).frame(width: 20)
                                        .rotationEffect(.degrees(selectedID == session.id ? 180 : 0))
                                }
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(Palette.muted)
                                .padding(.vertical, 16)
                                .padding(.horizontal, 10)
                                .background(selectedID == session.id ? Palette.selectionWash.opacity(0.045) : (hoveredSessionID == session.id ? Palette.text.opacity(0.05) : .clear), in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(session.id)
                            .onHover { hovering in
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { hoveredSessionID = hovering ? session.id : nil }
                            }
                            .accessibilityLabel(L10n.format("%@, %@, duration %@, %d samples%@", session.localizedVehicleName, L10n.date(session.startedAt), duration(session.duration), session.sampleCount, session.isReplay == true ? ", " + L10n.text("Offline replay", table: "CaptureReplay") : (session.isDemo ? L10n.text(", demo") : "")))
                            .accessibilityValue(selectedID == session.id ? L10n.text("Expanded") : L10n.text("Collapsed"))
                            .accessibilityHint(selectedID == session.id ? L10n.text("Hide session details") : L10n.text("Show session details and export options"))
                            .accessibilityAddTraits(selectedID == session.id ? .isSelected : [])
                            if selectedID == session.id {
                                sessionDetail(session)
                                    .padding(18)
                                    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 9))
                                    .padding(.bottom, 14)
                                    .transition(.opacity)
                            }
                            if session.id != visibleSessions.last?.id { Rectangle().fill(Palette.line.opacity(0.6)).frame(height: 1) }
                        }
                    }
                }
            }
        }
    }

    private var libraryFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                sessionSearch.frame(minWidth: 180)
                sourceFilter
            }
            VStack(alignment: .leading, spacing: 12) {
                sessionSearch
                sourceFilter
            }
        }
    }

    private var sessionSearch: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
            TextField(L10n.text("library.search", table: "SessionReview"), text: $search)
                .textFieldStyle(.plain).font(.system(size: 12))
                .focused($searching)
                .accessibilityLabel(L10n.text("library.search", table: "SessionReview"))
            if !search.isEmpty {
                Button { search = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear search"))
            }
        }
        .searchFieldSurface(focused: searching)
    }

    private var sourceFilter: some View {
        VectorSegments(L10n.text("source", table: "SessionReview"), selection: $source, options: [
            VectorOption("*", L10n.text("allSources", table: "SessionReview")),
            VectorOption("vehicle", L10n.text("origin.vehicle", table: "SessionReview")),
            VectorOption("demo", L10n.text("origin.demo", table: "SessionReview")),
            VectorOption("replay", L10n.text("origin.replay", table: "SessionReview"))
        ])
    }

    private func sessionDetail(_ session: DriveSession) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(L10n.text("Session detail")).font(.system(size: 14, weight: .medium))
                    Spacer(minLength: 18)
                    sessionActions(session)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.text("Session detail")).font(.system(size: 14, weight: .medium))
                    sessionActions(session)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 18) {
                sessionStatistic(L10n.text("library.captureDuration", table: "SessionReview"), value: duration(session.duration), unit: "")
                sessionStatistic(L10n.text("library.frames", table: "SessionReview"), value: L10n.integer(session.sampleCount), unit: "")
                sessionStatistic(L10n.text("library.origin", table: "SessionReview"), value: L10n.text("origin." + session.exportSource, table: "SessionReview"), unit: "")
            }
            Text("\(L10n.date(session.startedAt, timeStyle: .standard)) — \(L10n.date(session.endedAt, dateStyle: .omitted, timeStyle: .standard))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
        }
    }

    private func sessionActions(_ session: DriveSession) -> some View {
        HStack(spacing: 10) {
            Button { store.reviewRecording(session) } label: { Label(L10n.text("library.explore", table: "SessionReview"), systemImage: "waveform.path.ecg") }
                .buttonStyle(ControlSurface(appearance: .solid))
            Button { store.exportSession(session) } label: { Label(L10n.text("Export CSV"), systemImage: "square.and.arrow.up") }
                .buttonStyle(ControlSurface())
            Button { pendingDeletion = session } label: {
                Image(systemName: "trash").frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(Palette.muted).help(L10n.text("Delete session"))
            .accessibilityLabel(L10n.text("Delete selected session"))
        }
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    private func sessionStatistic(_ title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1).foregroundStyle(Palette.muted)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 29, weight: .light, design: .monospaced))
                Text(unit).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
    }
}
