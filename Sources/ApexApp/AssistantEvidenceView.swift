import ApexCore
import SwiftUI

struct AssistantEvidenceStamp: View {
  @Environment(\.locale) private var locale
  let evidence: AssistantAnswerEvidence
  let newerMeasurements: Bool
  let newerDiagnostics: Bool
  let onInspect: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          sourceAndTime
          Spacer(minLength: 0)
          inspect
        }
        VStack(alignment: .leading, spacing: 8) {
          sourceAndTime
          inspect
        }
      }
      Text(evidence.providerName + " · " + (evidence.modelID ?? evidence.modelName))
        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      if newerMeasurements || newerDiagnostics {
        HStack(alignment: .top, spacing: 7) {
          Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
          Text(
            assistantContent(
              newerMeasurements && newerDiagnostics
                ? "stamp.newerBoth"
                : (newerMeasurements ? "stamp.newerMeasurements" : "stamp.newerDiagnostics")))
        }.font(.system(size: 10)).foregroundStyle(Palette.muted)
      }
    }
    .environment(\.locale, locale)
  }
  private var sourceAndTime: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(evidence.contentSourceLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(
        Palette.accent)
      Text(
        AssistantCopy.format(
          "evidence.capturedAt", L10n.date(evidence.snapshot.capturedAt, timeStyle: .standard))
      )
      .font(.system(size: 10)).foregroundStyle(Palette.muted)
      .help(AssistantContentCopy.timestamp(evidence.snapshot.capturedAt))
    }
  }
  private var inspect: some View {
    Button(action: onInspect) {
      Label(assistantContent("evidence.inspect"), systemImage: "doc.text.magnifyingglass")
        .font(.system(size: 11, weight: .medium))
    }
    .buttonStyle(.plain).foregroundStyle(Palette.accent)
    .accessibilityHint(assistantContent("evidence.inspectHint"))
  }
}

struct AssistantAnswerContextSheet: View {
  let turnID: UUID
  @ObservedObject private var assistant: AssistantController
  @Environment(\.locale) private var locale
  @Environment(\.dismiss) private var dismiss

  init(turnID: UUID, assistant: AssistantController = .shared) {
    self.turnID = turnID
    _assistant = ObservedObject(wrappedValue: assistant)
  }

  private var evidence: AssistantAnswerEvidence? {
    assistant.turns.first { $0.id == turnID }?.evidence
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Text(assistantContent("evidence.title")).font(.system(size: 24, weight: .semibold))
          .tracking(-0.5)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button(AssistantCopy.text("common.done")) { dismiss() }
          .buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
      }
      if let evidence {
        provenance(evidence)
        Rectangle().fill(Palette.line).frame(height: 1)
        AssistantEvidenceBrowser(json: evidence.snapshot.json)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack(spacing: 10) {
          Text(
            assistantContentFormat(
              "evidence.bytes", L10n.integer(evidence.snapshot.json.utf8.count))
          )
          .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
          Spacer()
          Text(assistantContent("copy.snapshot")).font(.system(size: 11)).foregroundStyle(
            Palette.muted)
          AssistantContentCopyButton(
            text: evidence.snapshot.json, label: assistantContent("copy.snapshot"))
        }
      } else {
        ContentUnavailableView(
          assistantContent("evidence.unavailable"), systemImage: "doc.questionmark"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .padding(26)
    .frame(
      minWidth: 600, idealWidth: 940, maxWidth: 1120, minHeight: 580, idealHeight: 720,
      maxHeight: 860
    )
    .background(Palette.bg).foregroundStyle(Palette.text)
    .environment(\.locale, locale)
    .onChange(of: assistant.turns.map(\.id)) { _, ids in if !ids.contains(turnID) { dismiss() } }
  }

  private func provenance(_ evidence: AssistantAnswerEvidence) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 5) {
          Text(evidence.providerName).font(.system(size: 12, weight: .medium))
          Text(evidence.modelID ?? evidence.modelName).font(.system(size: 11, design: .monospaced))
            .textSelection(.enabled)
          if let id = evidence.modelID, id != evidence.modelName {
            Text(evidence.modelName).font(.system(size: 10)).foregroundStyle(Palette.muted)
              .textSelection(.enabled)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        WorkspaceTag(text: evidence.contentSourceLabel)
      }
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 230), spacing: 15)], alignment: .leading, spacing: 12
      ) {
        timeField("time.snapshot", value: evidence.snapshot.capturedAt)
        timeField("time.measurement", value: evidence.snapshot.latestMeasurementAt)
        timeField("time.diagnostics", value: evidence.snapshot.diagnosticsScannedAt)
      }
      HStack(spacing: 14) {
        Text(
          AssistantContentCopy.countSummary(
            measurements: evidence.snapshot.measurementCount,
            historySeries: evidence.snapshot.historySignalCount))
        if evidence.snapshot.acquisitionPaused {
          Text(
            assistantContent(
              evidence.snapshot.source.hasPrefix("archived_")
                ? "evidence.savedVisit" : "evidence.paused"))
        }
      }.font(.system(size: 10)).foregroundStyle(Palette.muted)
      if evidence.identifiersRemoved {
        Label(AssistantCopy.text("evidence.identifiersRemoved"), systemImage: "lock.shield")
          .font(.system(size: 11)).foregroundStyle(Palette.muted)
      }
    }
  }

  private func timeField(_ title: String, value: Date?) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(assistantContent(title)).font(.system(size: 9, weight: .medium)).foregroundStyle(
        Palette.muted)
      Text(value.map(AssistantContentCopy.timestamp) ?? assistantContent("time.unavailable"))
        .font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
        .help(
          value.map { L10n.date($0, timeStyle: .standard) } ?? assistantContent("time.unavailable"))
    }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
  }
}

struct AssistantEvidenceBrowser: View {
  @Environment(\.locale) private var locale
  let json: String
  @State private var document: AssistantEvidenceDocument?
  @State private var selectedSectionID: String?
  @State private var query = ""
  @State private var page = 0

  init(json: String) { self.json = json }

  private var currentDocument: AssistantEvidenceDocument? {
    guard document?.rawJSON == json else { return nil }
    return document
  }
  private var filteredSections: [AssistantEvidenceSection] {
    (currentDocument?.sections ?? []).filter {
      query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
        || $0.id.localizedCaseInsensitiveContains(query)
        || $0.json.localizedCaseInsensitiveContains(query)
    }
  }
  private var selectedSection: AssistantEvidenceSection? {
    filteredSections.first { $0.id == selectedSectionID } ?? filteredSections.first
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      search
      if currentDocument == nil {
        ProgressView(assistantContent("evidence.preparing")).frame(
          maxWidth: .infinity, maxHeight: .infinity)
      } else if filteredSections.isEmpty {
        ContentUnavailableView(
          assistantContent(query.isEmpty ? "evidence.empty" : "evidence.noMatches"),
          systemImage: query.isEmpty ? "doc" : "magnifyingglass"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        GeometryReader { proxy in
          if proxy.size.width >= 760 {
            HStack(alignment: .top, spacing: 16) {
              sectionList.frame(width: 210)
              sectionContent.frame(width: max(0, proxy.size.width - 226), height: proxy.size.height)
            }
          } else {
            VStack(alignment: .leading, spacing: 12) {
              sectionPicker
              sectionContent
            }
          }
        }
      }
    }
    .frame(minHeight: 260)
    .environment(\.locale, locale)
    .task(id: json) {
      let source = json
      let prepared = await Task.detached(priority: .userInitiated) {
        AssistantEvidenceDocument(json: source)
      }.value
      guard !Task.isCancelled else { return }
      document = prepared
      page = 0
      if !prepared.sections.contains(where: { $0.id == selectedSectionID }) {
        selectedSectionID = prepared.sections.first?.id
      }
    }
    .onChange(of: query) { _, _ in
      selectedSectionID = filteredSections.first?.id
      page = selectedSection?.firstMatchingPage(query) ?? 0
    }
    .onChange(of: selectedSectionID) { _, _ in page = selectedSection?.firstMatchingPage(query) ?? 0
    }
  }

  private var search: some View {
    HStack(spacing: 9) {
      Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
      TextField(assistantContent("evidence.search"), text: $query).textFieldStyle(.plain).font(
        .system(size: 12))
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
        }
        .buttonStyle(.plain).accessibilityLabel(assistantContent("evidence.clearSearch"))
      }
    }.padding(11).background(Palette.panel, in: RoundedRectangle(cornerRadius: 8))
  }
  private var sectionList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 5) {
        ForEach(filteredSections) { section in
          Button {
            selectedSectionID = section.id
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(section.title).font(.system(size: 12, weight: .medium))
              Text(assistantContentFormat("evidence.entries", section.count)).font(
                .system(size: 9, design: .monospaced)
              ).foregroundStyle(Palette.muted)
            }
            .padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(selectedSection?.id == section.id ? Palette.accent : Palette.text)
            .background(
              selectedSection?.id == section.id ? Palette.selectionWash.opacity(0.065) : .clear,
              in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(
            selectedSection?.id == section.id ? .isSelected : [])
        }
      }
    }
  }
  private var sectionPicker: some View {
    VectorSelect(
      assistantContent("evidence.section"),
      selection: Binding(get: { selectedSection?.id ?? "" }, set: { selectedSectionID = $0 }),
      options: filteredSections.map {
        VectorOption($0.id, $0.title, detail: assistantContentFormat("evidence.entries", $0.count))
      },
      icon: "list.bullet.indent", expands: true)
  }
  @ViewBuilder private var sectionContent: some View {
    if let section = selectedSection {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 4) {
            Text(section.title).font(.system(size: 13, weight: .semibold))
            Text(section.id == "$metadata" ? assistantContent("section.$metadata") : section.id)
              .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
              .textSelection(.enabled)
          }
          Spacer(minLength: 0)
          AssistantContentCopyButton(text: section.json, label: assistantContent("copy.section"))
        }.padding(13)
        Divider()
        ScrollView([.horizontal, .vertical]) {
          Text(verbatim: section.page(page)).font(.system(size: 11, design: .monospaced))
            .lineSpacing(4)
            .textSelection(.enabled).fixedSize(horizontal: true, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }.scrollBounceBehavior(.basedOnSize)
        Divider()
        HStack(spacing: 8) {
          Text(
            assistantContentFormat(
              "evidence.lineRange", min(section.lines.count, page * 120 + 1),
              min(section.lines.count, (page + 1) * 120), section.lines.count)
          )
          .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted)
          Spacer()
          Button {
            page = max(0, page - 1)
          } label: {
            Image(systemName: "chevron.left").frame(width: 24, height: 24)
          }
          .buttonStyle(.plain).disabled(page == 0).accessibilityLabel(
            assistantContent("evidence.previousLines"))
          Button {
            page += 1
          } label: {
            Image(systemName: "chevron.right").frame(width: 24, height: 24)
          }
          .buttonStyle(.plain).disabled((page + 1) * 120 >= section.lines.count).accessibilityLabel(
            assistantContent("evidence.nextLines"))
        }.padding(.horizontal, 12).padding(.vertical, 7)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Palette.panel, in: RoundedRectangle(cornerRadius: 9))
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line))
      .environment(\.openURL, OpenURLAction { _ in .discarded })
    }
  }
}
