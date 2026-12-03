import ApexAgentCore
import ApexCore
import SwiftUI

struct AgentAccessSettingsContent: View {
    @EnvironmentObject private var workbench: Workbench
    var body: some View {
        AgentAccessPanel(controller: workbench.agentAccess)
    }
}

private struct AgentAccessPanel: View {
    @EnvironmentObject private var workbench: Workbench
    @ObservedObject var controller: AgentAccessController
    @Environment(\.locale) private var locale
    @State private var copied = false

    private func text(_ key: String) -> String { L10n.text(key, table: "AgentAccess") }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(get: { controller.isEnabled }, set: controller.setEnabled)) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(text(controller.isEnabled ? "access_on" : "access_off")).font(.system(size: 14, weight: .semibold))
                        Text(text("access_description")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                }.toggleStyle(.switch).tint(Palette.accent)
                Toggle(text("share_vin"), isOn: $controller.includeVIN)
                    .font(.system(size: 12)).toggleStyle(.checkbox)
                Toggle(text("direct_clear"), isOn: Binding(get: { workbench.agentEmissionAccess != nil },
                                                            set: workbench.setAgentEmissionPermission))
                    .toggleStyle(.switch).disabled(!workbench.canAuthorizeAgentEmissions)
                Text(text("direct_clear_detail")).font(.caption).foregroundStyle(Palette.muted)
                Text(text("expiry_description")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                if let error = controller.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(Palette.amber).accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(18).background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 12) {
                Text(text("connect_client")).font(.system(size: 14, weight: .semibold))
                VectorSelect(text("client"), selection: $controller.selectedClient,
                               options: AgentClient.allCases.map { VectorOption($0, $0.title) })
                    .onChange(of: controller.selectedClient) { _, _ in copied = false }
                Text(text("instructions_\(controller.selectedClient.rawValue)")).font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                ScrollView([.horizontal, .vertical]) {
                    Text(controller.configuration).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.frame(height: 150).background(Palette.panel, in: RoundedRectangle(cornerRadius: 10))
                HStack {
                    Text(text("tools_scope")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    Spacer(minLength: 12)
                    Button {
                        controller.copyConfiguration()
                        copied = true
                    } label: {
                        Label(text(copied ? "copied" : "copy_config"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.buttonStyle(.bordered)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(text("activity")).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if controller.isEnabled {
                        Button(text("stop_access"), role: .destructive) { controller.stopAccess() }
                            .buttonStyle(.borderless)
                    }
                }
                if controller.activities.isEmpty {
                    Text(text("no_activity")).font(.system(size: 12)).foregroundStyle(Palette.muted).padding(.vertical, 12)
                } else {
                    ForEach(controller.activities.prefix(8)) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Circle().fill(event.outcome == "served" ? Palette.accent : Palette.amber).frame(width: 5, height: 5)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.method).font(.system(size: 11, design: .monospaced))
                                Text(event.client + " · " + text("outcome_\(event.outcome)")).font(.system(size: 10)).foregroundStyle(Palette.muted)
                            }
                            Spacer()
                            Text(event.timestamp, format: .dateTime.hour().minute().second().locale(locale)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                    }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(locale.identifier)
    }
}
