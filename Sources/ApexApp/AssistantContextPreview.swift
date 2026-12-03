import ApexCore
import SwiftUI

private func previewText(_ key: String) -> String { L10n.text(key, table: "AssistantPreview") }

/// The fields displayed here are decoded from the same bounded preview the user can copy.
private struct RequestPreview: Decodable {
    struct Message: Decodable {
        let role: AIRole
        let text: String
    }
    let provider: String
    let model: String
    let vinConsent: Bool
    let conversation: [Message]

    enum CodingKeys: String, CodingKey {
        case provider, model, conversation
        case vinConsent = "vin_consent"
    }
}

struct AssistantContextSheet: View {
    private enum Section { case vehicle, conversation }
    @EnvironmentObject private var assistant: AssistantController
    @Environment(\.dismiss) private var dismiss
    @State private var section = Section.vehicle

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(previewText("title")).font(.system(size: 23, weight: .semibold)).tracking(-0.65)
                        .accessibilityAddTraits(.isHeader)
                    if let context = assistant.context {
                        Text(L10n.date(context.capturedAt, timeStyle: .standard))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                    }
                }
                Spacer()
                if let payload = assistant.outgoingPreview {
                    AssistantContentCopyButton(text: payload, label: previewText("copy"))
                }
                Button(AssistantCopy.text("common.done")) { dismiss() }
                    .buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
            }
            if let issue = assistant.chatIssue {
                switch issue {
                case .contextLimit, .detailedContextLimit, .detailedSignalUnavailable, .detailedSignalInvalid, .contextEncoding:
                    Label(issue.message, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(Palette.amber)
                default: EmptyView()
                }
            }
            if let context = assistant.context, let json = assistant.outgoingPreview,
               let preview = try? JSONDecoder().decode(RequestPreview.self, from: Data(json.utf8)) {
                recipient(preview)
                VectorSegments(previewText("contents"), selection: $section, options: [
                    VectorOption(.vehicle, previewText("vehicle"), icon: "car.side"),
                    VectorOption(.conversation, previewText("conversation") + " · " + L10n.integer(preview.conversation.count), icon: "bubble.left.and.text.bubble.right")
                ])
                switch section {
                case .vehicle:
                    AssistantEvidenceBrowser(json: context.json)
                    HStack {
                        Text(AssistantContentCopy.countSummary(measurements: context.measurementCount,
                                                               historySeries: context.historySignalCount))
                        Spacer()
                        Text(previewText(context.source.hasPrefix("archived_") ? "capture.saved" : "capture.send"))
                    }.font(.system(size: 10)).foregroundStyle(Palette.muted)
                case .conversation:
                    conversation(preview.conversation)
                }
            } else {
                ContentUnavailableView(previewText("unavailable"), systemImage: "doc.questionmark")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(22)
        .frame(minWidth: 560, idealWidth: 780, maxWidth: 970, minHeight: 470, idealHeight: 590, maxHeight: 800)
        .background(Palette.bg).foregroundStyle(Palette.text)
    }

    private func recipient(_ preview: RequestPreview) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.up.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(previewText("recipient")).font(.caption).foregroundStyle(Palette.muted)
                Text(verbatim: preview.provider + " · " + (preview.model == "none" ? previewText("noModel") : preview.model))
                    .font(.system(size: 13, weight: .semibold)).textSelection(.enabled).lineLimit(2)
            }
            Spacer(minLength: 8)
            Label(previewText(preview.vinConsent ? "vin.on" : "vin.off"), systemImage: preview.vinConsent ? "eye" : "eye.slash")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted).fixedSize()
        }
        .padding(12).instrumentPanel(9)
    }

    @ViewBuilder private func conversation(_ messages: [RequestPreview.Message]) -> some View {
        if messages.isEmpty {
            ContentUnavailableView(previewText("emptyConversation"), systemImage: "bubble.left")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(previewText("role." + message.role.rawValue)).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(message.role == .user ? Palette.muted : Palette.accent)
                            Text(verbatim: message.text).font(.system(size: 13)).lineSpacing(3)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).instrumentPanel(10)
        }
    }
}
