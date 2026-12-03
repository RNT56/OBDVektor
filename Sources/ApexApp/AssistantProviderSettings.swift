import ApexCore
import SwiftUI

struct ProviderSettingsView: View {
    @Environment(\.locale) private var locale
    @ObservedObject private var assistant: AssistantController
    @State private var credential = ""
    @State private var confirmDeletion = false

    init(assistant: AssistantController = .shared) {
        _assistant = ObservedObject(wrappedValue: assistant)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(AssistantCopy.text("provider.title")).font(.system(size: 17, weight: .medium))
                Spacer()
                Image(systemName: "key.horizontal").foregroundStyle(Palette.accent)
            }
            Text(AssistantCopy.text("provider.description")).font(.system(size: 12)).foregroundStyle(Palette.muted).lineSpacing(4)
            VectorSelect(AssistantCopy.text("provider.provider"),
                         selection: Binding(get: { assistant.provider }, set: assistant.selectProvider),
                         options: AIProvider.allCases.map { VectorOption($0, $0.displayName) },
                         showsLabel: true, expands: true)
            HStack(spacing: 8) {
                Image(systemName: assistant.hasKey ? "checkmark.shield" : "key")
                    .foregroundStyle(assistant.hasKey ? Palette.accent : Palette.muted)
                Text(AssistantCopy.text(assistant.hasKey ? "provider.keySaved" : "provider.noKey"))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            SecureField(AssistantCopy.text(assistant.hasKey ? "provider.replaceKey" : "provider.enterKey"), text: $credential)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .onSubmit(save)
                .accessibilityLabel(AssistantCopy.text("provider.apiKey"))
            HStack(spacing: 10) {
                Button(AssistantCopy.text("provider.save"), action: save)
                    .buttonStyle(ControlSurface(appearance: .solid)).disabled(credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if assistant.hasKey {
                    Button(AssistantCopy.text("provider.delete")) { confirmDeletion = true }.buttonStyle(ControlSurface())
                }
                Spacer()
            }
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack {
                Text(AssistantCopy.text("provider.models")).font(.system(size: 13, weight: .medium))
                Spacer()
                if assistant.isLoadingModels { ProgressView().controlSize(.small) }
                Button(AssistantCopy.text("provider.refresh")) { assistant.refreshModels(invalidate: true) }
                    .buttonStyle(ControlSurface()).disabled(!assistant.hasKey || assistant.isLoadingModels || assistant.isSending)
            }
            if !assistant.models.isEmpty {
                VectorSelect(AssistantCopy.text("provider.model"), selection: assistant.modelSelection,
                             options: assistant.modelOptions, showsLabel: true, expands: true,
                             placeholder: AssistantCopy.text("provider.chooseModel"))
                    .disabled(assistant.isSending)
                Text(assistant.models.count == 1 ? AssistantCopy.text("provider.oneModel") : AssistantCopy.format("provider.modelCount", assistant.models.count)).font(.system(size: 10)).foregroundStyle(Palette.muted)
            } else if assistant.settingsIssue == nil {
                Text(AssistantCopy.text(assistant.isLoadingModels ? "provider.loading" : "provider.modelHelp"))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            if let issue = assistant.settingsIssue {
                Label(issue.message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 12)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
            }
            Text(AssistantCopy.text("provider.storage"))
                .font(.system(size: 10)).foregroundStyle(Palette.muted).lineSpacing(3)
        }
        .foregroundStyle(Palette.text)
        .environment(\.locale, locale)
        .onChange(of: assistant.provider) { _, _ in credential = "" }
        .confirmationDialog(AssistantCopy.text("provider.deleteConfirm"), isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button(AssistantCopy.text("provider.delete"), role: .destructive, action: assistant.deleteKey)
            Button(AssistantCopy.text("chat.cancel"), role: .cancel) {}
        }
    }

    private func save() { if assistant.saveKey(credential) { credential = "" } }
}

extension AssistantController {
    var modelSelection: Binding<String> { Binding(get: { self.selectedModelID }, set: self.selectModel) }

    var automaticModelTitle: String {
        automaticModel.map { AssistantCopy.format("provider.automaticModel", $0.displayName) } ?? AssistantCopy.text("provider.chooseModel")
    }

    var modelOptions: [VectorOption<String>] {
        guard let current = automaticModel else { return [] }
        let automatic = VectorOption("", AssistantCopy.format("provider.automaticModel", current.displayName),
                                     icon: "arrow.triangle.2.circlepath", detail: AssistantCopy.text("provider.automaticDetail"))
        return [automatic] + models.map { model in
            VectorOption(model.id, model.displayName, icon: "cpu", detail: model.id == model.displayName ? nil : model.id)
        }
    }
}
