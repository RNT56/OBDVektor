import AppKit
import ApexCore
import SwiftUI

struct AssistantListItem: Equatable {
    let marker: String
    let text: String
}

enum AssistantReplyBlock: Equatable {
    case paragraph(String)
    case heading(String, Int)
    case quote(String)
    case list([AssistantListItem])
    case code(String, String?)
    case table([String], [[String]])
}

enum AssistantReplyParser {
    @MainActor
    private static let imagePattern = try? NSRegularExpression(pattern: "!\\[([^\\]]*)\\]\\(([^\\)]*)\\)")

    static func parse(_ text: String) -> [AssistantReplyBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [AssistantReplyBlock] = []
        var paragraph: [String] = []
        var index = 0
        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { flushParagraph(); index += 1; continue }
            if let opening = fence(trimmed) {
                flushParagraph()
                index += 1
                var code: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    let closingCount = candidate.prefix(while: { $0 == opening.character }).count
                    if closingCount >= opening.count, candidate.dropFirst(closingCount).allSatisfy(\.isWhitespace) {
                        index += 1
                        break
                    }
                    code.append(lines[index])
                    index += 1
                }
                result.append(.code(code.joined(separator: "\n"), opening.language))
                continue
            }
            if line.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]),
               cells(line).count == cells(lines[index + 1]).count {
                flushParagraph()
                let start = index
                var headers = cells(line)
                index += 2
                var rows: [[String]] = []
                while index < lines.count, lines[index].contains("|"), !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                let columns = max(headers.count, rows.map(\.count).max() ?? 0)
                if columns > 12 || rows.count > 200 {
                    result.append(.code(lines[start..<index].joined(separator: "\n"), nil))
                } else {
                    headers += Array(repeating: "", count: columns - headers.count)
                    result.append(.table(headers, rows.map { $0 + Array(repeating: "", count: columns - $0.count) }))
                }
                continue
            }
            let level = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), trimmed.dropFirst(level).first == " " {
                flushParagraph()
                result.append(.heading(String(trimmed.dropFirst(level + 1)), level))
                index += 1
                continue
            }
            if trimmed.hasPrefix("> ") {
                flushParagraph()
                var quote: [String] = []
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("> ") {
                    quote.append(String(lines[index].trimmingCharacters(in: .whitespaces).dropFirst(2)))
                    index += 1
                }
                result.append(.quote(quote.joined(separator: "\n")))
                continue
            }
            if let item = listItem(trimmed) {
                flushParagraph()
                var items = [item]
                index += 1
                while index < lines.count, let next = listItem(lines[index].trimmingCharacters(in: .whitespaces)) {
                    items.append(next)
                    index += 1
                }
                result.append(.list(items))
                continue
            }
            paragraph.append(line)
            index += 1
        }
        flushParagraph()
        return result
    }

    @MainActor
    static func inertInline(_ text: String) -> AttributedString {
        let source = imagePattern?.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                            withTemplate: "$1 ($2)") ?? text
        var value = (try? AttributedString(markdown: source,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
        let links = value.runs.compactMap { run -> (Range<AttributedString.Index>, URL)? in
            guard let url = run.link else { return nil }
            return (run.range, url)
        }
        for (range, _) in links { value[range].link = nil }
        var seen = Set<String>()
        let visibleText = String(value.characters)
        let destinations = links.map { $0.1.absoluteString }.filter {
            !visibleText.contains($0) && seen.insert($0).inserted
        }
        if !destinations.isEmpty { value.append(AttributedString(" (" + destinations.joined(separator: ", ") + ")")) }
        return value
    }

    private static func fence(_ line: String) -> (character: Character, count: Int, language: String?)? {
        guard let character = line.first, character == "`" || character == "~" else { return nil }
        let count = line.prefix(while: { $0 == character }).count
        guard count >= 3 else { return nil }
        let language = String(line.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        return (character, count, language.isEmpty ? nil : String(language.prefix(32)))
    }

    private static func cells(_ line: String) -> [String] {
        let line = line.trimmingCharacters(in: .whitespaces)
        var result: [String] = []
        var value = ""
        var escaped = false
        for character in line {
            if escaped {
                if character != "|" { value.append("\\") }
                value.append(character)
                escaped = false
            } else if character == "\\" { escaped = true }
            else if character == "|" { result.append(value.trimmingCharacters(in: .whitespaces)); value = "" }
            else { value.append(character) }
        }
        if escaped { value.append("\\") }
        result.append(value.trimmingCharacters(in: .whitespaces))
        if line.hasPrefix("|"), result.first == "" { result.removeFirst() }
        if line.hasSuffix("|"), result.last == "" { result.removeLast() }
        return result
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let values = cells(line)
        return !values.isEmpty && values.allSatisfy { cell in
            let dashes = cell.replacingOccurrences(of: ":", with: "")
            return dashes.count >= 3 && dashes.allSatisfy { $0 == "-" }
        }
    }

    private static func listItem(_ line: String) -> AssistantListItem? {
        if ["- ", "* ", "+ "].contains(where: { line.hasPrefix($0) }) {
            return .init(marker: "•", text: String(line.dropFirst(2)))
        }
        let digits = line.prefix(while: \.isNumber)
        let remainder = line.dropFirst(digits.count)
        guard !digits.isEmpty, let marker = remainder.first, marker == "." || marker == ")",
              remainder.dropFirst().first == " " else { return nil }
        return .init(marker: String(digits) + String(marker), text: String(remainder.dropFirst(2)))
    }
}

struct AssistantReplyView: View, Equatable {
  let text: String
  let language: AppLanguage

  nonisolated static func == (left: AssistantReplyView, right: AssistantReplyView) -> Bool {
    left.text == right.text && left.language.rawValue == right.language.rawValue
  }

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 18) {
      ForEach(Array(AssistantReplyParser.parse(text).enumerated()), id: \.offset) { _, block in
        blockView(block)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .environment(\.openURL, OpenURLAction { _ in .discarded })
  }

  @ViewBuilder private func blockView(_ block: AssistantReplyBlock) -> some View {
    switch block {
    case .paragraph(let value): inline(value)
    case .heading(let value, let level):
      Text(AssistantReplyParser.inertInline(value))
        .font(.system(size: level == 1 ? 21 : (level == 2 ? 18 : 15), weight: .semibold))
        .tracking(-0.3).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 3)
    case .quote(let value):
      inline(value).foregroundStyle(Palette.muted)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
          Rectangle().fill(Palette.muted.opacity(0.5)).frame(width: 2)
        }
    case .list(let items):
      VStack(alignment: .leading, spacing: 10) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 11) {
            Text(item.marker).font(.system(size: 12, design: .monospaced))
              .foregroundStyle(Palette.muted).frame(minWidth: 17, alignment: .trailing)
              .fixedSize(horizontal: true, vertical: true)
            inline(item.text)
          }
        }
      }
    case .code(let value, let language): AssistantReplyCode(text: value, language: language)
    case .table(let headers, let rows): AssistantReplyTable(headers: headers, rows: rows)
    }
  }

  private func inline(_ value: String) -> some View {
    Text(AssistantReplyParser.inertInline(value)).font(.system(size: 13.5)).lineSpacing(5)
      .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct AssistantReplyCode: View {
  @Environment(\.locale) private var locale
  let text: String
  let language: String?
  private var lineCount: Int { text.components(separatedBy: "\n").count }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Text(language ?? assistantContent("code"))
          .font(.system(size: 10, weight: .medium, design: .monospaced))
          .lineLimit(2).textSelection(.enabled)
        Spacer(minLength: 0)
        Text(assistantContentFormat(lineCount == 1 ? "lines.one" : "lines", lineCount)).font(
          .system(size: 10, design: .monospaced))
        AssistantContentCopyButton(text: text, label: assistantContent("copy.code"))
      }
      .foregroundStyle(Palette.muted).padding(.horizontal, 14).padding(.vertical, 10)
      Divider().overlay(Palette.line)
      ScrollView([.horizontal, .vertical]) {
        Text(verbatim: text).font(.system(size: 12.5, design: .monospaced)).lineSpacing(5)
          .textSelection(.enabled).fixedSize(horizontal: true, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading).padding(14)
      }
      .frame(height: min(384, max(52, CGFloat(lineCount) * 20 + 28)))
      .scrollBounceBehavior(.basedOnSize)
      .accessibilityLabel(assistantContent("code"))
    }
    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 9))
    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.8)))
    .environment(\.locale, locale)
  }
}

private struct AssistantTableViewportLayout: Layout {
  let columns: Int
  let rows: Int

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = max(0, proposal.width ?? 640)
    let stacked = width < 560 && columns > 2
    let contentHeight = stacked ? CGFloat(rows * max(1, columns)) * 43 : CGFloat(rows + 1) * 46
    return CGSize(width: width, height: min(480, max(stacked ? 140 : 104, contentHeight)))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: bounds.origin, anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

private struct AssistantReplyTable: View {
  @Environment(\.locale) private var locale
  let headers: [String]
  let rows: [[String]]
  private func columnWidth(in width: CGFloat) -> CGFloat {
    let available =
      (width - 28 - CGFloat(max(0, headers.count - 1)) * 16) / CGFloat(max(1, headers.count))
    return headers.count <= 3 ? max(140, available) : min(280, max(140, available))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Text(assistantContent("table")).font(.system(size: 11, weight: .medium))
        Text(
          assistantContentFormat(rows.count == 1 ? "rows.one" : "rows", rows.count) + " · "
            + assistantContentFormat(headers.count == 1 ? "columns.one" : "columns", headers.count)
        )
        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
        Spacer(minLength: 0)
        AssistantContentCopyButton(
          text: AssistantContentCopy.table(headers: headers, rows: rows),
          label: assistantContent("copy.table"))
      }.padding(.horizontal, 14).padding(.vertical, 10)
      Divider().overlay(Palette.line)
      if headers.count <= 3 && rows.count <= 8 {
        naturalRows
      } else {
        AssistantTableViewportLayout(columns: headers.count, rows: rows.count) {
          GeometryReader { proxy in
            if proxy.size.width < 560 && headers.count > 2 {
              stackedRows
            } else {
              gridRows(width: proxy.size.width)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.bg, in: RoundedRectangle(cornerRadius: 9))
    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.line.opacity(0.8)))
    .environment(\.locale, locale)
  }

  private var naturalRows: some View {
    VStack(alignment: .leading, spacing: 0) {
      naturalRow(headers, isHeader: true)
        .background(Palette.panel)
      ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
        naturalRow(row, isHeader: false)
          .background(index.isMultiple(of: 2) ? Palette.panel.opacity(0.35) : .clear)
          .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.line.opacity(0.5)).frame(height: 1)
          }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func naturalRow(_ cells: [String], isHeader: Bool) -> some View {
    HStack(alignment: .top, spacing: 16) {
      ForEach(Array(headers.enumerated()), id: \.offset) { index, _ in
        let value = cells.indices.contains(index) ? cells[index] : ""
        Text(AssistantReplyParser.inertInline(isHeader ? header(value, at: index) : value))
          .font(.system(size: isHeader ? 11 : 12, weight: isHeader ? .semibold : .regular))
          .lineSpacing(4).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(minWidth: 100, maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14).padding(.vertical, 11)
  }

  private func gridRows(width: CGFloat) -> some View {
    let columnWidth = columnWidth(in: width)
    let tableWidth = max(
      width, CGFloat(headers.count) * columnWidth + CGFloat(max(0, headers.count - 1)) * 16 + 28)
    return ScrollView([.horizontal, .vertical]) {
      LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
        Section {
          ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
            HStack(alignment: .top, spacing: 16) {
              ForEach(Array(headers.enumerated()), id: \.offset) { column, _ in
                Text(
                  AssistantReplyParser.inertInline(row.indices.contains(column) ? row[column] : "")
                )
                .font(.system(size: 12)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: columnWidth, alignment: .leading)
              }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(index.isMultiple(of: 2) ? Palette.panel.opacity(0.35) : .clear)
            .overlay(alignment: .bottom) {
              Rectangle().fill(Palette.line.opacity(0.5)).frame(height: 1)
            }
          }
        } header: {
          HStack(alignment: .top, spacing: 16) {
            ForEach(Array(headers.enumerated()), id: \.offset) { index, value in
              Text(AssistantReplyParser.inertInline(header(value, at: index)))
                .font(.system(size: 11, weight: .semibold)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(
                  width: columnWidth, alignment: .leading)
            }
          }.padding(.horizontal, 14).padding(.vertical, 11).background(Palette.panel)
        }
      }
      .frame(width: tableWidth, alignment: .topLeading)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private var stackedRows: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          VStack(alignment: .leading, spacing: 13) {
            ForEach(Array(headers.enumerated()), id: \.offset) { index, value in
              VStack(alignment: .leading, spacing: 4) {
                Text(AssistantReplyParser.inertInline(header(value, at: index)))
                  .font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
                Text(
                  AssistantReplyParser.inertInline(row.indices.contains(index) ? row[index] : "")
                )
                .font(.system(size: 12.5)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
          }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
        }
      }
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func header(_ value: String, at index: Int) -> String {
    value.isEmpty ? assistantContentFormat("table.column", index + 1) : value
  }
}

struct AssistantContentCopyButton: View {
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let text: String
  let label: String
  @State private var copied = false

  var body: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { copied = true }
    } label: {
      Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)).frame(
        width: 26, height: 26)
    }
    .buttonStyle(.plain).foregroundStyle(copied ? Palette.accent : Palette.muted)
    .help(copied ? assistantContent("copied") : label)
    .accessibilityLabel(copied ? assistantContent("copied") : label)
    .environment(\.locale, locale)
    .task(id: copied) {
      guard copied else { return }
      do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { copied = false }
    }
  }
}
