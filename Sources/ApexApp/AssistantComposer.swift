import ApexCore
import AppKit
import SwiftUI

struct AssistantComposer: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var assistant: AssistantController
    @Binding var detailsExpanded: Bool
    @State private var measuredWidth: CGFloat = 0
    let focus: FocusState<Bool>.Binding
    let compact: Bool
    let shortcuts: [AssistantQuestionShortcut]
    let onPreview: () -> Void
    let onSettings: () -> Void
    let onShortcut: (AssistantQuestionShortcut) -> Void
    let onSend: () -> Void

    private var sourceLabel: String {
        if store.assistantSavedVisit != nil { return AssistantCopy.text("context.saved") }
        if store.isReplay { return AssistantCopy.text("studio.replay") }
        if store.status == .demo { return AssistantCopy.text("studio.demo") }
        return AssistantCopy.text(store.status == .live ? "studio.live" : "studio.noVehicle")
    }

    private var sourceIcon: String {
        store.assistantSavedVisit != nil ? "archivebox" : (store.isReplay ? "play.rectangle" : "car.side")
    }

    private var providerOptions: [VectorOption<AIProvider>] {
        AIProvider.allCases.map { provider in
            VectorOption(provider, provider.displayName,
                icon: assistant.savedKeys[provider] == true ? "checkmark.shield" : "key.horizontal",
                detail: AssistantCopy.text(assistant.savedKeys[provider] == true ? "studio.keyAvailable" : "studio.keyRequired"))
        }
    }

    private var detailedOptions: [VectorOption<AssistantDetailedSignal?>] {
        let channels = AssistantDetailedSignals.options(store)
        var result = [VectorOption<AssistantDetailedSignal?>(nil, AssistantCopy.text("context.summariesOnly"), icon: "line.3.horizontal")]
        result += channels.map { option in
            VectorOption(Optional(option.selection), option.name, icon: "waveform.path",
                detail: AssistantCopy.format(option.sampleCount == 1 ? "studio.channelDetailSingle" : "studio.channelDetail", option.ecu, option.sampleCount))
        }
        if let selection = assistant.detailedSignal, !channels.contains(where: { $0.selection == selection }) {
            result.append(VectorOption(Optional(selection), AssistantCopy.text("context.detailedUnavailable"), icon: "exclamationmark.circle"))
        }
        return result
    }

    private var editorHeight: CGFloat {
        let maximum: CGFloat = detailsExpanded && compact ? 90 : 150
        return AssistantComposerSizing.editorHeight(text: assistant.draft,
            composerWidth: measuredWidth > 0 ? measuredWidth : (compact ? 640 : 850), maximum: maximum)
    }

    private var modelTriggerWidth: CGFloat {
        let title = assistant.selectedModelID.isEmpty ? assistant.automaticModelTitle
            : assistant.selectedModel?.displayName ?? AssistantCopy.text("provider.model")
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let accessoriesWidth = 2 * VectorControlMetrics.horizontalInset + 14 + 2 * 7 + 16
        return min(compact ? 230 : 340, max(108, ceil(titleWidth) + accessoriesWidth + 4))
    }

    var body: some View {
        VStack(spacing: 0) {
            sourceBar
            if detailsExpanded { requestDetails.transition(.opacity.combined(with: .move(edge: .top))) }
            input
            toolbar
        }
        .instrumentPanel(19)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: AssistantComposerWidth.self, value: geometry.size.width)
            }
        }
        .onPreferenceChange(AssistantComposerWidth.self) { width in
            if abs(width - measuredWidth) > 0.5 { measuredWidth = width }
        }
        .overlay {
            if focus.wrappedValue {
                RoundedRectangle(cornerRadius: 19).strokeBorder(Palette.accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: detailsExpanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focus.wrappedValue)
    }

    private var sourceBar: some View {
        HStack(spacing: 10) {
            Button {
                detailsExpanded.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: sourceIcon).font(.system(size: 12))
                    Text(sourceLabel).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(detailsExpanded ? 180 : 0))
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 10).frame(height: VectorControlMetrics.height)
                .background(Palette.text.opacity(detailsExpanded ? 0.045 : 0.025), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain).help(AssistantCopy.text("studio.requestDetails"))
            .accessibilityLabel(AssistantCopy.text("studio.requestDetails"))
            .accessibilityValue(sourceLabel)
            if assistant.includeVIN {
                Text(AssistantCopy.text("studio.vinIncluded"))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(Palette.amber)
            }
            if assistant.detailedSignal != nil && store.assistantSavedVisit == nil {
                Image(systemName: "waveform.path").font(.system(size: 11)).foregroundStyle(Palette.accent)
                    .help(AssistantDetailedSignals.options(store).first { $0.selection == assistant.detailedSignal }?.label
                          ?? AssistantCopy.text("context.detailedUnavailable"))
            }
            Spacer(minLength: 0)
            if !shortcuts.isEmpty {
                VectorActionMenu(AssistantCopy.text("question.menu"), icon: "text.bubble", iconOnly: compact,
                    items: shortcuts.map { shortcut in
                        VectorMenuAction(shortcut.title, icon: "arrow.up.left", action: { onShortcut(shortcut) })
                    })
            }
            Button(action: onPreview) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 13))
                    .foregroundStyle(Palette.muted).frame(width: VectorControlMetrics.height, height: VectorControlMetrics.height)
            }
            .buttonStyle(.plain).help(AssistantCopy.text("context.preview"))
            .accessibilityLabel(AssistantCopy.text("context.preview"))
        }
        .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4)
    }

    private var requestDetails: some View {
        VStack(alignment: .leading, spacing: 13) {
            if store.assistantSavedVisit == nil {
                VectorSelect(AssistantCopy.text("context.detailedSignal"), selection: $assistant.detailedSignal,
                    options: detailedOptions, showsLabel: true, icon: "waveform.path", expands: true)
                    .disabled(assistant.isSending).help(AssistantCopy.text("context.detailedHelp"))
            }
            Toggle(AssistantCopy.text("context.includeVIN"), isOn: $assistant.includeVIN)
                .toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(Palette.muted)
            Text(AssistantCopy.format("context.disclosure", assistant.provider.displayName))
                .font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Palette.bg.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
    }

    private var input: some View {
        ZStack(alignment: .topLeading) {
            if assistant.draft.isEmpty {
                Text(AssistantCopy.text("chat.placeholder"))
                    .font(.system(size: 14)).foregroundStyle(Palette.muted.opacity(0.8))
                    .padding(.horizontal, 5).padding(.top, 8).allowsHitTesting(false)
            }
            TextEditor(text: $assistant.draft)
                .font(.system(size: 14)).lineSpacing(5).scrollContentBackground(.hidden)
                .focused(focus).frame(height: editorHeight)
                .accessibilityLabel(AssistantCopy.text("chat.placeholder"))
                .help(AssistantCopy.text("chat.focusShortcut"))
        }.padding(.horizontal, 17).padding(.top, 6)
    }

    private var toolbar: some View {
        HStack(alignment: .center, spacing: 8) {
            VectorSelect(AssistantCopy.text("provider.provider"),
                selection: Binding(get: { assistant.provider }, set: assistant.selectProvider),
                options: providerOptions)
                .fixedSize(horizontal: true, vertical: false)
            modelControl
            Spacer(minLength: 0)
            if assistant.draft.count > 6_000 {
                Text("\(L10n.integer(assistant.draft.count))/\(L10n.integer(AssistantController.promptCharacterLimit))")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(assistant.draft.count > AssistantController.promptCharacterLimit ? Palette.amber : Palette.muted)
            }
            if assistant.isSending {
                Button(action: assistant.stopResponse) {
                    Image(systemName: "stop.fill").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(ControlSurface(appearance: .glass, iconOnly: true))
                .help(AssistantCopy.text("studio.stopShortcut")).accessibilityLabel(AssistantCopy.text("studio.stop"))
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(ControlSurface(appearance: .solid, iconOnly: true))
                .keyboardShortcut(.return, modifiers: .command).disabled(!assistant.canSend)
                .help(AssistantCopy.text("chat.sendShortcut")).accessibilityLabel(AssistantCopy.text("chat.send"))
            }
        }.padding(.horizontal, 13).padding(.bottom, 12).padding(.top, 7)
    }

    @ViewBuilder private var modelControl: some View {
        if assistant.isLoadingModels {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text(AssistantCopy.text("studio.loadingModels")).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else if !assistant.hasKey {
            Button(AssistantCopy.text("provider.configure"), action: onSettings)
                .buttonStyle(ControlSurface(appearance: .quiet)).frame(maxWidth: .infinity, alignment: .leading)
        } else if assistant.models.isEmpty {
            Button(AssistantCopy.text(assistant.settingsIssue == nil ? "provider.loadModels" : "provider.refresh")) { assistant.refreshModels() }
                .buttonStyle(ControlSurface()).disabled(assistant.isSending)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VectorSelect(AssistantCopy.text("provider.model"), selection: assistant.modelSelection,
                options: assistant.modelOptions, icon: "cpu", placeholder: AssistantCopy.text("provider.chooseModel"))
                .disabled(assistant.isSending).frame(width: modelTriggerWidth, alignment: .leading)
        }
    }
}

private struct AssistantComposerWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
