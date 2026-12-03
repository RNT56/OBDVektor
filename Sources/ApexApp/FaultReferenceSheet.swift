import ApexCore
import SwiftUI

struct FaultReferenceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [FaultReferenceEntry] = []
    @State private var selection: FaultReferenceEntry?
    @State private var displayedSearch: Search?
    @FocusState private var searching: Bool

    private struct Search: Equatable {
        let term: String
        let language: AppLanguage
    }
    private var search: Search { Search(term: query, language: L10n.language) }

    init(initialCode: String? = nil) {
        _query = State(initialValue: initialCode ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                WorkspaceHeading(title: Cockpit.text("faultGuide"), page: .diagnostics, symbol: "book.pages")
                Spacer()
                SheetCloseButton(title: L10n.text("Done")) { dismiss() }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                TextField(Cockpit.text("findCode"), text: $query)
                    .focused($searching).textFieldStyle(.plain)
                    .accessibilityLabel(Cockpit.text("findCode"))
                    .onKeyPress(.downArrow) { step(by: 1); return .handled }
                    .onKeyPress(.upArrow) { step(by: -1); return .handled }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear search"))
                }
            }.searchFieldSurface(focused: searching)
            HStack(alignment: .top, spacing: 17) {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(results) { match in
                                Button {
                                    selection = FaultReference.shared.entry(code: match.code, language: search.language)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(match.code).font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(selection?.code == match.code ? Palette.accent : Palette.text)
                                        Text(match.title).font(.caption).foregroundStyle(Palette.muted).lineLimit(2)
                                    }
                                    .padding(9)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selection?.code == match.code ? Palette.selectionWash.opacity(0.08) : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain).id(match.code)
                                    .accessibilityAddTraits(selection?.code == match.code ? .isSelected : [])
                            }
                        }
                    }
                    .disabled(displayedSearch != search)
                    .onChange(of: selection?.code) { _, code in
                        if let code { reader.scrollTo(code) }
                    }
                }
                .frame(width: 223)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if displayedSearch != search {
                            ProgressView().controlSize(.small).accessibilityLabel(Cockpit.text("loadingCodes"))
                        } else if let selection {
                            Text(selection.code).font(.system(size: 27, weight: .medium, design: .monospaced))
                                .foregroundStyle(Palette.accent)
                            Text(selection.title).font(.system(size: 18, weight: .semibold))
                            Text(selection.explanation).font(.system(size: 13)).lineSpacing(3).textSelection(.enabled)
                            if !selection.sources.isEmpty {
                                Divider()
                                InstrumentCaption(Cockpit.text("references"))
                                ForEach(Array(selection.sources.enumerated()), id: \.offset) { index, url in
                                    Link("\(index + 1) · \(url.host ?? url.absoluteString)", destination: url)
                                        .font(.caption).tint(Palette.accent)
                                }
                            }
                        } else {
                            Text(Cockpit.text(results.isEmpty ? "noCode" : "selectCode")).foregroundStyle(Palette.muted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(24)
        .frame(width: 745, height: 490)
        .background(Palette.bg).foregroundStyle(Palette.text)
        .onAppear { searching = true }
        .task(id: search) {
            let requested = search
            if displayedSearch != nil { try? await Task.sleep(for: .milliseconds(130)) }
            guard !Task.isCancelled else { return }
            let rows = await Task.detached(priority: .userInitiated) { FaultReference.shared.search(requested.term, language: requested.language) }.value
            guard !Task.isCancelled else { return }
            results = rows
            let choice = displayedSearch?.term == requested.term ? rows.first { $0.code == selection?.code } : nil
            selection = (choice ?? rows.first).flatMap { FaultReference.shared.entry(code: $0.code, language: requested.language) }
            displayedSearch = requested
        }
    }

    private func step(by offset: Int) {
        guard displayedSearch == search, !results.isEmpty else { return }
        let current = results.firstIndex { $0.code == selection?.code }
        let next = current.map { min(max(0, $0 + offset), results.count - 1) } ?? 0
        selection = FaultReference.shared.entry(code: results[next].code, language: search.language)
    }
}
