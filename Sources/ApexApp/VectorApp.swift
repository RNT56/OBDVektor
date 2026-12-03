import ApexCore
import AppKit
import SwiftUI

@main
struct VectorApp: App {
    @StateObject private var store = Workbench()
    @NSApplicationDelegateAdaptor(VectorDelegate.self) private var appDelegate

    var body: some Scene {
        Window("OBDVektor", id: "workbench") {
            WorkbenchView()
                .environmentObject(store)
                .tint(Palette.accent)
                .environment(\.locale, store.localeLanguage.locale)
                .frame(minWidth: 850, minHeight: 575)
                .onAppear { appDelegate.workbench = store }
                .task(id: store.localeLanguage) {
                    await Task.yield()
                    NativeMenuLocalization.apply()
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1360, height: 850)
        .windowResizability(.contentMinSize)
        .commands { WorkbenchCommands(store: store) }
    }
}

private struct WorkbenchCommands: Commands {
    @ObservedObject var store: Workbench

    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .appSettings) {
            Button(L10n.text("Settings…")) { store.showSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu(L10n.text("Vehicle")) {
            Button(ConnectionStudio.text("portable.open")) { store.openPortableWorkspace() }
            Button(L10n.text("Connection…")) { store.showConnection = true }
                .keyboardShortcut("k", modifiers: .command)
            Button(store.status == .connecting ? L10n.text("Cancel connection") : L10n.text("Disconnect")) {
                store.disconnect()
            }
            .disabled(!store.status.reachesModules && store.status != .connecting)
            Divider()
            Button(store.isPaused ? L10n.text("Resume acquisition") : L10n.text("Pause acquisition")) {
                store.togglePause()
            }
            .disabled(!store.status.isConnected)
            Button(diagnosticText("display.clear"), action: store.clearLiveDisplay).disabled(!store.status.isConnected)
            Button(store.isRecording ? L10n.text("Stop recording") : L10n.text("Record drive")) { store.toggleRecording() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.status != .demo && store.status != .live)
        }
        CommandMenu(L10n.text("Navigate")) {
            Button(DeskCopy.text(store.focusMode ? "focus.exit" : "focus.enter")) { store.focusMode.toggle() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button(DeskCopy.text("search.title")) { store.showQuickFind = true }
                .keyboardShortcut("j", modifiers: .command)
            Button(DeskCopy.text("nav.back")) { store.traverseNavigation(backward: true) }
                .keyboardShortcut("[", modifiers: .command).disabled(store.backPages.isEmpty)
            Button(DeskCopy.text("nav.forward")) { store.traverseNavigation(backward: false) }
                .keyboardShortcut("]", modifiers: .command).disabled(store.forwardPages.isEmpty)
            Divider()
            ForEach(Array(AppPage.allCases.filter { !store.hideAI || $0 != .assistant }.enumerated()), id: \.offset) { index, page in
                let bench = BenchPage.allCases
                Button(store.focusMode && bench.indices.contains(index) ? bench[index].title : page.navigationTitle) {
                    if store.focusMode && bench.indices.contains(index) {
                        store.benchPage = bench[index]
                    } else {
                        store.focusMode = false
                        store.selectedPage = page
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String((index + 1) % 10))), modifiers: .command)
            }
        }
    }
}

@MainActor
final class VectorDelegate: NSObject, NSApplicationDelegate {
    weak var workbench: Workbench?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workbench else { return .terminateNow }
        guard !quitting else { return .terminateLater }
        quitting = true
        Task { @MainActor in
            await workbench.flushRecordings()
            await workbench.workshopTools.scope.settle()
            if workbench.unsavedSessionCount > 0 {
                let alert = NSAlert()
                alert.messageText = L10n.text("A drive recording could not be saved.")
                alert.informativeText = L10n.text("You can return to Recordings to retry the save.")
                alert.addButton(withTitle: L10n.text("Return to Recordings"))
                alert.addButton(withTitle: L10n.text("Quit without saving"))
                if alert.runModal() == .alertFirstButtonReturn {
                    workbench.selectedPage = .sessions
                    quitting = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            workbench.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct WorkbenchView: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var queuedDestination: WorkbenchDestination?
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var restoreSidebar = false

    var body: some View {
        GeometryReader { geometry in
            NavigationSplitView(columnVisibility: store.focusMode ? .constant(.detailOnly) : $columns) {
                Group {
                    if store.focusMode { WorkbenchSidebar().toolbar(removing: .sidebarToggle) }
                    else { WorkbenchSidebar() }
                }
                    .navigationSplitViewColumnWidth(min: 186, ideal: 218, max: 265)
            } detail: {
                ZStack {
                    destination
                        .environment(\.focusChartHeight, nil)
                        .disabled(store.focusMode && store.reviewSession == nil)
                        .opacity(store.focusMode ? 0 : 1)
                        .allowsHitTesting(!store.focusMode)
                        .accessibilityHidden(store.focusMode)
                    if store.focusMode { MechanicBenchDisplay() }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(Palette.text)
                    .background(Palette.bg)
                    .navigationTitle(store.focusMode ? DeskCopy.text("bench.title") : store.selectedPage.navigationTitle)
                    .navigationSubtitle(connectionTitle)
                    .toolbar { workbenchToolbar }
            }
            .navigationSplitViewStyle(.balanced)
            .onChange(of: geometry.size.width < 1030, initial: true) { _, narrow in
                if narrow && columns != .detailOnly {
                    restoreSidebar = true
                    columns = .detailOnly
                } else if !narrow && restoreSidebar {
                    columns = .all
                    restoreSidebar = false
                }
            }
            .environment(\.focusChartHeight, focusChartHeight(for: geometry.size.height))
        }
        .overlay(alignment: .bottomTrailing) {
            if let message = store.notification {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(Palette.accent).accessibilityHidden(true)
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button { store.notification = nil } label: {
                        Label(L10n.text("Dismiss notification"), systemImage: "xmark")
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help(L10n.text("Dismiss notification"))
                }
                .padding(.horizontal, 15).padding(.vertical, 11)
                .instrumentPanel(15)
                .frame(maxWidth: 420, alignment: .trailing).padding(16)
                .task(id: message) {
                    AccessibilityNotification.Announcement(message).post()
                    guard !voiceOver else { return }
                    try? await Task.sleep(for: .seconds(6))
                    guard !Task.isCancelled, store.notification == message else { return }
                    store.notification = nil
                }
            }
        }
        .sheet(isPresented: $store.showQuickFind, onDismiss: {
            let destination = queuedDestination
            queuedDestination = nil
            if let destination {
                store.focusMode = false
                destination.open(in: store)
            }
        }) {
            WorkbenchSearchSheet { queuedDestination = $0 }.environmentObject(store)
                .environment(\.locale, L10n.locale)
        }
        .sheet(isPresented: $store.showConnection) {
            ConnectionSheet().environmentObject(store)
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet().environmentObject(store)
        }
        .environment(\.focusChartHeight, focusChartHeight(for: 760))
    }

    private func focusChartHeight(for height: CGFloat) -> CGFloat? {
        store.focusMode ? min(470, max(225, height * 0.43)) : nil
    }

    @ViewBuilder private var destination: some View {
        switch store.selectedPage {
        case .overview: OverviewPage()
        case .signals: SignalsPage()
        case .diagnostics: DiagnosticsPage(initialFaultID: store.initialFaultID).id(store.diagnosticRouteID)
        case .profiles: ProfileBuilderView()
        case .cases: CaseWorkspace()
        case .vehicle: VehicleProfilePage()
        case .sessions: SessionsPage(initialSessionID: store.initialSessionID).id(store.sessionRouteID)
        case .library: VehicleLibraryPage(initialQuery: store.librarySearchQuery).id(store.libraryRouteID)
        case .assistant: AssistantPage()
        case .tools: WorkshopToolsPage(tools: store.workshopTools)
        }
    }

    private var connectionTitle: String {
        if store.isReplay { return Cockpit.text("replay") }
        if store.status == .demo { return L10n.text("Demo drive") }
        return store.status.reachesModules ? store.vehicle.localizedName : store.status.displayName
    }

    @ToolbarContentBuilder private var workbenchToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if !store.focusMode {
                historyButton(backward: true)
                historyButton(backward: false)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            WorkbenchFocusButton(isOn: $store.focusMode)
        }
        if !store.focusMode {
            ToolbarItem(placement: .primaryAction) {
                Button { store.showQuickFind = true } label: {
                    Label(DeskCopy.text("search.title"), systemImage: "magnifyingglass")
                }
                .help(DeskCopy.text("search.title") + " (⌘J)")
            }
        }
        #if compiler(>=6.2)
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            if !store.focusMode || store.accessCeiling != .read {
                Button {
                    store.settingsTab = .general
                    store.showSettings = true
                } label: {
                    Label(DeskCopy.format("toolbar.access", store.accessCeiling.title),
                          systemImage: store.accessCeiling == .read ? "lock.shield" : "shield.lefthalf.filled")
                        .foregroundStyle(store.accessCeiling == .read ? Palette.muted : Palette.amber)
                }
                .help(DeskCopy.format("toolbar.access", store.accessCeiling.title))
            }
            if !store.focusMode || store.isRecording || store.status.isConnected {
                Button { store.toggleRecording() } label: {
                    if store.isRecording {
                        Label(L10n.text("Stop recording"), systemImage: "stop.circle.fill").foregroundStyle(.red)
                    } else {
                        Label(L10n.text("Record"), systemImage: "record.circle")
                    }
                }
                .disabled(!store.status.isConnected && !store.isRecording)
                .help(store.isRecording ? L10n.text("Stop recording") : L10n.text("Record drive (⇧⌘R)"))
            }
        }
        #if compiler(>=6.2)
        if #available(macOS 26, *) { ToolbarSpacer(.fixed, placement: .primaryAction) }
        #endif
        ToolbarItem(placement: .primaryAction) {
            Button { store.showConnection = true } label: {
                Label(L10n.text("Connection"), systemImage: "cable.connector.horizontal")
                    .labelStyle(.titleAndIcon)
            }
            .help(L10n.text("Choose a vehicle connection (⌘K)"))
        }
    }

    private func historyButton(backward: Bool) -> some View {
        let title = DeskCopy.text(backward ? "nav.back" : "nav.forward")
        return Button { store.traverseNavigation(backward: backward) } label: {
            Label(title, systemImage: backward ? "chevron.backward" : "chevron.forward")
        }
        .disabled(backward ? store.backPages.isEmpty : store.forwardPages.isEmpty)
        .help(title)
    }
}

private struct WorkbenchSidebar: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.colorScheme) private var colorScheme

    private var selection: Binding<AppPage?> {
        Binding(get: { store.selectedPage }, set: { if let page = $0 { store.selectedPage = page } })
    }

    var body: some View {
        List(selection: selection) {
            Section(L10n.text("Vehicle")) {
                destinations([.overview, .signals, .diagnostics])
            }
            Section(DeskCopy.text("nav.workshop")) {
                destinations(store.hideAI ? [.profiles, .tools] : [.profiles, .tools, .assistant])
            }
            Section(L10n.text("Library")) {
                destinations([.vehicle, .library, .sessions, .cases])
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 9) {
                OBDVektorIcon().frame(width: 37, height: 37)
                Text("OBDVektor").font(.title3.weight(.bold)).tracking(-0.65)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .accessibilityElement(children: .combine)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 5) {
                Button { store.showConnection = true } label: {
                    HStack(spacing: 9) {
                        Image(systemName: store.isReplay ? "play.rectangle" : (store.status == .demo ? "cpu" : "cable.connector"))
                            .font(.body.weight(.medium))
                            .foregroundStyle(Palette.accent)
                            .frame(width: 31, height: 31)
                            .background(Palette.selectionWash.opacity(0.07), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.isReplay ? Cockpit.text("replay") : L10n.text(store.status == .demo ? "Drive simulator" : "Vehicle adapter"))
                                .font(.callout.weight(.semibold))
                            Text(store.isReplay ? Cockpit.text("offline") : store.status.sourceLabel)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("Choose connection"))
                .accessibilityLabel(L10n.text("Choose connection"))
                .accessibilityValue(store.isReplay ? Cockpit.text("replay") : store.status.sourceLabel)

                Button { store.showSettings = true } label: {
                    Label(L10n.text("Settings"), systemImage: "gearshape")
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .help(L10n.text("Settings (⌘,)"))
            }
            .padding(14)
        }
    }

    private func destinations(_ pages: [AppPage]) -> some View {
        ForEach(pages) { page in
            Label {
                Text(page.navigationTitle)
            } icon: {
                Image(systemName: page.symbolName).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(store.selectedPage == page ? AnyShapeStyle(.primary) : AnyShapeStyle(colorScheme == .dark ? Palette.muted : page.tint))
            }
            .font(.body.weight(.medium)).padding(.vertical, 4)
                .tag(page)
        }
    }
}

extension ConnectionState {
    var sourceLabel: String {
        switch self {
        case .demo: L10n.text("Simulated adapter")
        case .live: L10n.text("Connected")
        case .connecting: L10n.text("Connecting…")
        case .disconnected: L10n.text("Disconnected")
        case .failed: L10n.text("Connection failed")
        case .ethernet: L10n.text("Connected · Ethernet")
        }
    }
}
