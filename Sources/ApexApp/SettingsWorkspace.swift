import AppKit
import ApexCore
import SwiftUI

enum Cockpit {
    static func text(_ key: String) -> String { L10n.text(key, table: "Cockpit") }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, providers, agents
    var id: Self { self }
    var title: String { Cockpit.text("settings." + rawValue) }
    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .providers: "key"
        case .agents: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct SettingsSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    private var selection: Binding<SettingsTab?> {
        Binding(get: { store.settingsTab }, set: { if let tab = $0 { store.settingsTab = tab } })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                WorkspaceHeading(title: L10n.text("Settings"), symbol: "gearshape")
                Spacer()
                SheetCloseButton(title: L10n.text("Done")) { dismiss() }
            }
            .padding(.horizontal, 22).padding(.vertical, 15)
            Divider()
            HStack(spacing: 0) {
                List(store.hideAI ? [.general] : SettingsTab.allCases, selection: selection) { tab in
                    Label(tab.title, systemImage: tab.icon)
                        .padding(.vertical, 3)
                        .tag(tab)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .frame(width: 164)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch store.settingsTab {
                        case .general: GeneralSettingsPanel()
                        case .providers: WorkspacePanel { ProviderSettingsView() }
                        case .agents: WorkspacePanel { AgentAccessSettingsContent() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(17)
                }
                .background(Palette.bg)
                .id(store.settingsTab)
            }
        }
        .frame(minWidth: 680, idealWidth: 760, maxWidth: 820, minHeight: 450, idealHeight: 530, maxHeight: 620)
    }
}

struct GeneralSettingsPanel: View {
    @EnvironmentObject private var store: Workbench

    private var creditsURL: URL? {
        let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let filename = store.localeLanguage == .german ? "credits.de.html" : "credits.html"
        return [Bundle.main.resourceURL?.appendingPathComponent("Legal"), workingDirectory]
            .compactMap { $0?.appendingPathComponent("LICENSES").appendingPathComponent(filename) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 13) {
                    Label(DeskCopy.text("settings.display"), systemImage: "display").font(.headline)
                    Divider()
                    Text(L10n.text("Language")).font(.subheadline.weight(.semibold))
                    VectorSegments(L10n.text("Interface language"), selection: $store.localeLanguage,
                                   options: AppLanguage.allCases.map { VectorOption($0, $0.nativeName) })
                    Text(L10n.text("Units")).font(.subheadline.weight(.semibold))
                    VectorSegments(L10n.text("Units"), selection: $store.metricUnits, options: [
                        VectorOption(true, L10n.text("Metric · km/h, °C")),
                        VectorOption(false, L10n.text("US customary · mph, °F"))
                    ])
                    ForEach(DisplayQuantity.allCases, id: \.rawValue) { group in
                        VectorSelect(diagnosticText("units." + group.rawValue), selection: Binding(
                            get: { store.unitOverrides[group.rawValue] ?? "" },
                            set: { store.unitOverrides[group.rawValue] = $0.isEmpty ? nil : $0 }
                        ), options: [VectorOption("", ConnectionStudio.text("automatic"))] + group.options.map { VectorOption($0, $0) }, showsLabel: true)
                    }
                }
            }
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 13) {
                    Label(DeskCopy.text("settings.privacy"), systemImage: "eye.slash").font(.headline)
                    Toggle(L10n.text("Hide full VIN by default"), isOn: $store.hideVINByDefault)
                        .toggleStyle(.switch).font(.body)
                    Divider()
                    Toggle(diagnosticText("display.mute"), isOn: $store.muteNotifications)
                    Toggle(diagnosticText("display.hideAI"), isOn: $store.hideAI)
                    Toggle(diagnosticText("report.auto"), isOn: $store.autosaveFaults)
                    Toggle(ConnectionStudio.text("startup.reconnect"), isOn: $store.reconnectAtLaunch)
                    AccessSettingsSection()
                }
            }
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 9) {
                    Label(L10n.text("Stored on this Mac"), systemImage: "internaldrive").font(.headline)
                    Text(L10n.text("Drive recordings stay in your local library. Export a session whenever you need the underlying measurements."))
                        .font(.body).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    Divider().padding(.vertical, 3)
                    Text(Cockpit.text("settings.licenses")).font(.headline)
                    Text(Cockpit.text("settings.licenseSummary")).font(.body).foregroundStyle(Palette.muted)
                    if let creditsURL {
                        Button(Cockpit.text("settings.openCredits")) { NSWorkspace.shared.open(creditsURL) }
                            .buttonStyle(.link)
                    }
                }
            }
        }
        .foregroundStyle(Palette.text)
    }
}
