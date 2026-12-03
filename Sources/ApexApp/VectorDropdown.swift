import AppKit
import ApexCore
import SwiftUI

struct VectorOption<Value: Hashable>: Identifiable {
    var id: Value { value }
    let value: Value
    let title: String
    let icon: String?
    let detail: String?

    init(_ value: Value, _ title: String, icon: String? = nil, detail: String? = nil) {
        self.value = value
        self.title = title
        self.icon = icon
        self.detail = detail
    }
}

struct VectorMenuAction {
    let title: String
    let icon: String?
    let enabled: Bool
    let action: () -> Void

    init(_ title: String, icon: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.enabled = enabled
        self.action = action
    }
}

struct VectorSelect<Value: Hashable>: View {
    private let label: String
    @Binding private var selection: Value
    private let options: [VectorOption<Value>]
    private let showsLabel: Bool
    private let icon: String?
    private let expands: Bool
    private let placeholder: String?
    @State private var presented = false
    @State private var triggerWidth: CGFloat = 0
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, selection: Binding<Value>, options: [VectorOption<Value>], showsLabel: Bool = false,
         icon: String? = nil, expands: Bool = false, placeholder: String? = nil) {
        self.label = label
        _selection = selection
        self.options = options
        self.showsLabel = showsLabel
        self.icon = icon
        self.expands = expands
        self.placeholder = placeholder
    }

    private var entries: [VectorDropdownEntry<Value>] { VectorDropdownEntries.options(options, selected: selection) }
    private var selected: VectorOption<Value>? { options.first { $0.value == selection } }
    private var displayedTitle: String { selected?.title ?? placeholder ?? VectorControls.text("select.placeholder") }

    var body: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 7) {
                if let symbol = icon ?? selected?.icon { Image(systemName: symbol).resizable().scaledToFit().frame(width: 14, height: 14) }
                if showsLabel { Text(label).foregroundStyle(Palette.muted).lineLimit(1) }
                Text(displayedTitle).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected == nil ? Palette.muted : Palette.text)
                if expands { Spacer(minLength: 4) }
                VectorDropdownChevron(expanded: presented)
            }
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
        }
        .buttonStyle(ControlSurface())
        .background(VectorTriggerMeasurement())
        .onPreferenceChange(VectorTriggerWidthKey.self) { triggerWidth = $0 }
        .popover(isPresented: $presented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VectorDropdownPopover(label: label, entries: entries,
                preferred: VectorDropdownFocus(value: selection), triggerWidth: triggerWidth,
                close: { presented = false }, choose: { value in
                    guard enabled, options.contains(where: { $0.value == value }) else { return }
                    presented = false
                    selection = value
                })
        }
        .onChange(of: enabled) { _, value in if !value { presented = false } }
        .onKeyPress(keys: [.downArrow, .upArrow, .return, .space]) { _ in
            guard enabled, !presented else { return .ignored }
            presented = true
            return .handled
        }
        .accessibilityLabel(label)
        .accessibilityValue(displayedTitle)
        .accessibilityHint(VectorControls.text("select.hint"))
        .help([displayedTitle, selected?.detail].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct VectorActionMenu: View {
    private let label: String
    private let icon: String?
    private let iconOnly: Bool
    private let appearance: ControlSurface.Appearance
    private let items: [VectorMenuAction]
    @State private var presented = false
    @State private var triggerWidth: CGFloat = 0
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, icon: String? = nil, iconOnly: Bool = false,
         appearance: ControlSurface.Appearance = .bordered, items: [VectorMenuAction]) {
        self.label = label
        self.icon = icon
        self.iconOnly = iconOnly
        self.appearance = appearance
        self.items = items
    }

    private var actions: [VectorIdentifiedAction] { VectorIdentifiedAction.identify(items) }
    private var entries: [VectorDropdownEntry<VectorActionIdentity>] {
        actions.map { VectorDropdownEntry(id: $0.id, title: $0.item.title, icon: $0.item.icon,
                                         detail: nil, enabled: $0.item.enabled, selected: false) }
    }

    private var trigger: some View {
        Button { presented.toggle() } label: {
            HStack(spacing: 7) {
                if let icon { Image(systemName: icon).resizable().scaledToFit().frame(width: 14, height: 14) }
                else if iconOnly { Image(systemName: "ellipsis").resizable().scaledToFit().frame(width: 14, height: 14) }
                if !iconOnly {
                    Text(label).lineLimit(1)
                    VectorDropdownChevron(expanded: presented)
                }
            }
        }
    }

    var body: some View {
        trigger
            .buttonStyle(ControlSurface(appearance: appearance, iconOnly: iconOnly))
        .background(VectorTriggerMeasurement())
        .onPreferenceChange(VectorTriggerWidthKey.self) { triggerWidth = $0 }
        .popover(isPresented: $presented, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
            VectorDropdownPopover(label: label, entries: entries, preferred: nil, triggerWidth: triggerWidth,
                close: { presented = false }, choose: { id in
                    guard enabled, let item = actions.first(where: { $0.id == id })?.item, item.enabled else { return }
                    presented = false
                    item.action()
                })
        }
        .onChange(of: enabled) { _, value in if !value { presented = false } }
        .onKeyPress(keys: [.downArrow, .upArrow, .return, .space]) { _ in
            guard enabled, !presented else { return .ignored }
            presented = true
            return .handled
        }
        .accessibilityLabel(label)
        .accessibilityHint(VectorControls.text("menu.hint"))
        .help(label)
    }
}

/// Boxing makes a focused nil option different from having no focused row.
struct VectorDropdownFocus<ID: Hashable>: Hashable {
    let value: ID
}

struct VectorDropdownEntry<ID: Hashable>: Identifiable, Equatable {
    let id: ID
    let title: String
    let icon: String?
    let detail: String?
    let enabled: Bool
    let selected: Bool
    var identity: VectorDropdownFocus<ID> { VectorDropdownFocus(value: id) }
}

enum VectorDropdownEntries {
    static func options<Value: Hashable>(_ options: [VectorOption<Value>], selected: Value) -> [VectorDropdownEntry<Value>] {
        var seen = Set<Value>()
        return options.compactMap { option in
            guard seen.insert(option.value).inserted else { return nil }
            return VectorDropdownEntry(id: option.value, title: option.title, icon: option.icon, detail: option.detail,
                                       enabled: true, selected: option.value == selected)
        }
    }
}

@MainActor
final class VectorDropdownSearchCache<ID: Hashable> {
    private var entries: [VectorDropdownEntry<ID>] = []
    private var query: String?
    private var locale: String?
    private var result: [VectorDropdownEntry<ID>] = []
    private(set) var searchCount = 0
    nonisolated init() {}

    func filter(_ entries: [VectorDropdownEntry<ID>], query: String, locale: Locale) -> [VectorDropdownEntry<ID>] {
        if self.query == query, self.locale == locale.identifier, self.entries == entries { return result }
        self.entries = entries
        self.query = query
        self.locale = locale.identifier
        result = VectorDropdownNavigation.filter(entries, query: query, locale: locale)
        searchCount += 1
        return result
    }
}

struct VectorActionIdentity: Hashable {
    let title: String
    let icon: String?
    let occurrence: Int
}

struct VectorIdentifiedAction: Identifiable {
    let id: VectorActionIdentity
    let item: VectorMenuAction

    static func identify(_ items: [VectorMenuAction]) -> [Self] {
        struct Base: Hashable {
            let title: String
            let icon: String?
        }
        var counts: [Base: Int] = [:]
        return items.map { item in
            let base = Base(title: item.title, icon: item.icon)
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            return Self(id: VectorActionIdentity(title: item.title, icon: item.icon, occurrence: occurrence), item: item)
        }
    }
}

struct VectorDropdownNavigation<ID: Hashable> {
    private(set) var focus: VectorDropdownFocus<ID>?
    private var buffer = ""
    private var lastTypedAt: TimeInterval?
    private(set) var scrollRequest = 0

    mutating func revealFocus() { scrollRequest += 1 }

    mutating func reconcile(_ entries: [VectorDropdownEntry<ID>], preferred: VectorDropdownFocus<ID>? = nil) {
        if let focus, entries.contains(where: { $0.id == focus.value && $0.enabled }) { return }
        if let preferred, entries.contains(where: { $0.id == preferred.value && $0.enabled }) { focus = preferred }
        else { focus = entries.first(where: \.enabled)?.identity }
    }

    mutating func focus(_ entry: VectorDropdownEntry<ID>) {
        guard entry.enabled else { return }
        focus = entry.identity
    }

    mutating func move(_ direction: Int, entries: [VectorDropdownEntry<ID>]) {
        guard direction != 0 else { return }
        let eligible = entries.filter(\.enabled)
        guard !eligible.isEmpty else { focus = nil; return }
        let current = focus.flatMap { value in eligible.firstIndex { $0.id == value.value } }
        let next: Int
        if let current { next = (current + (direction < 0 ? eligible.count - 1 : 1)) % eligible.count }
        else { next = direction < 0 ? eligible.count - 1 : 0 }
        focus = eligible[next].identity
        revealFocus()
    }

    mutating func boundary(last: Bool, entries: [VectorDropdownEntry<ID>]) {
        focus = (last ? entries.last(where: \.enabled) : entries.first(where: \.enabled))?.identity
        revealFocus()
    }

    mutating func type(_ text: String, entries: [VectorDropdownEntry<ID>], now: TimeInterval, locale: Locale) {
        let text = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
        guard !text.isEmpty else { return }
        let continuing = lastTypedAt.map { now >= $0 && now - $0 < 0.8 } ?? false
        buffer = continuing ? buffer + text : text
        lastTypedAt = now
        let repeating = buffer.count > 1 && buffer.allSatisfy { $0 == buffer.first }
        let query = repeating ? text : buffer
        let eligible = entries.filter(\.enabled)
        guard !eligible.isEmpty else { focus = nil; return }
        let start = repeating || query.count == 1 ? focus.flatMap { selected in eligible.firstIndex { $0.id == selected.value } }.map { ($0 + 1) % eligible.count } ?? 0 : 0
        for offset in 0..<eligible.count {
            let entry = eligible[(start + offset) % eligible.count]
            if entry.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale).hasPrefix(query) {
                focus = entry.identity
                revealFocus()
                return
            }
        }
    }

    static func filter(_ entries: [VectorDropdownEntry<ID>], query: String, locale: Locale) -> [VectorDropdownEntry<ID>] {
        let words = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let content = (entry.title + " " + (entry.detail ?? "")).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            return words.allSatisfy { content.contains($0) }
        }
    }
}

struct VectorDropdownLayout: Equatable {
    let width: CGFloat
    let maximumHeight: CGFloat
    init(triggerWidth: CGFloat, screen: CGSize, contentWidth: CGFloat = 0) {
        width = min(max(240, min(460, max(triggerWidth, contentWidth))), max(1, screen.width - 32))
        maximumHeight = min(390, max(1, screen.height * 0.65))
    }
}

struct VectorDropdownPresentation<ID: Hashable> {
    let layout: VectorDropdownLayout
    let reservesIcons: Bool
}

@MainActor
final class VectorDropdownMeasurements<ID: Hashable> {
    private var entries: [VectorDropdownEntry<ID>] = []
    private var triggerWidth: CGFloat?
    private var screen: CGSize?
    private var result: VectorDropdownPresentation<ID>?
    private var heights: [ID: CGFloat] = [:]
    private(set) var measurementCount = 0
    private(set) var rowMeasurementCount = 0
    nonisolated init() {}

    func presentation(_ entries: [VectorDropdownEntry<ID>], triggerWidth: CGFloat, screen: CGSize) -> VectorDropdownPresentation<ID> {
        if self.entries == entries, self.triggerWidth == triggerWidth, self.screen == screen, let result { return result }
        let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let detailFont = NSFont.systemFont(ofSize: 10)
        let icons = entries.contains { $0.icon != nil }
        let horizontalCost: CGFloat = icons ? 92 : 68
        var preferredWidth = max(240, triggerWidth)
        for entry in entries {
            preferredWidth = max(preferredWidth, (entry.title as NSString).size(withAttributes: [.font: titleFont]).width + horizontalCost)
            if let detail = entry.detail {
                preferredWidth = max(preferredWidth, (detail as NSString).size(withAttributes: [.font: detailFont]).width + horizontalCost)
            }
            if preferredWidth >= 460 { break }
        }
        let layout = VectorDropdownLayout(triggerWidth: triggerWidth, screen: screen, contentWidth: ceil(preferredWidth))
        let presentation = VectorDropdownPresentation<ID>(layout: layout, reservesIcons: icons)
        heights = [:]
        self.entries = entries
        self.triggerWidth = triggerWidth
        self.screen = screen
        result = presentation
        measurementCount += 1
        return presentation
    }

    func rowHeight(_ entry: VectorDropdownEntry<ID>) -> CGFloat {
        if let height = heights[entry.id] { return height }
        guard let result else { return entry.detail == nil ? 32 : 46 }
        let horizontalCost: CGFloat = result.reservesIcons ? 92 : 68
        let availableWidth = max(1, result.layout.width - horizontalCost)
        let manager = NSLayoutManager()
        func height(_ text: String, font: NSFont) -> CGFloat {
            let lineHeight = manager.defaultLineHeight(for: font)
            let wraps = text.contains(where: \.isNewline) || (text as NSString).size(withAttributes: [.font: font]).width > availableWidth
            return ceil(lineHeight * (wraps ? 2 : 1))
        }
        let titleHeight = height(entry.title, font: .systemFont(ofSize: 12, weight: .semibold))
        let detailHeight = entry.detail.map { height($0, font: .systemFont(ofSize: 10)) + 3 } ?? 0
        let height = max(entry.detail == nil ? 32 : 46, titleHeight + detailHeight + 16)
        heights[entry.id] = height
        rowMeasurementCount += 1
        return height
    }

}

enum VectorDropdownKeyCommand: Equatable {
    case previous, next, choose, cancel, first, last, type(String)

    static func route(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags,
                      editing: Bool, composing: Bool) -> Self? {
        guard !composing, modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        if [125, 126, 36, 76, 49, 53, 115, 119].contains(keyCode) {
            guard !modifiers.contains(.shift) else { return nil }
            switch keyCode {
            case 125: return .next
            case 126: return .previous
            case 36, 76: return .choose
            case 53: return .cancel
            case 49: return editing ? nil : .choose
            case 115: return editing ? nil : .first
            case 119: return editing ? nil : .last
            default: return nil
            }
        }
        guard !editing, let characters, !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
              }) else { return nil }
        return .type(characters)
    }
}

/// The field editor consumes arrow commands before SwiftUI focus handlers. Intercept only this popup's local events.
private struct VectorDropdownKeyboardCapture: NSViewRepresentable {
    let handle: (VectorDropdownKeyCommand) -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView(handle: handle) }
    func updateNSView(_ view: CaptureView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.stop() }

    final class CaptureView: NSView {
        var handle: (VectorDropdownKeyCommand) -> Void
        private var monitor: Any?

        init(handle: @escaping (VectorDropdownKeyCommand) -> Void) {
            self.handle = handle
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { return nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let consumed = MainActor.assumeIsolated {
                    guard let self, let window = self.window, window.isVisible else { return false }
                    let dispatchWindow = event.window ?? NSApp.window(withWindowNumber: event.windowNumber)
                    let dispatchedResponder = dispatchWindow?.firstResponder
                    let ownsWindow = dispatchWindow === window
                    let ownsResponder = (dispatchedResponder as? NSView)?.window === window
                    guard ownsWindow || ownsResponder else { return false }
                    let editor = (dispatchedResponder as? NSTextView) ?? (window.firstResponder as? NSTextView)
                    guard let command = VectorDropdownKeyCommand.route(keyCode: event.keyCode, characters: event.characters,
                        modifiers: event.modifierFlags, editing: editor?.isFieldEditor == true, composing: editor?.hasMarkedText() == true) else { return false }
                    self.handle(command)
                    return true
                }
                return consumed ? nil : event
            }
        }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

struct VectorDropdownPointerGate {
    private var blockedAt: CGPoint?
    init(blockedAt: CGPoint? = nil) { self.blockedAt = blockedAt }
    mutating func suppress(at point: CGPoint) { blockedAt = point }
    mutating func allows(_ point: CGPoint) -> Bool {
        guard let blockedAt else { return true }
        guard abs(point.x - blockedAt.x) >= 0.5 || abs(point.y - blockedAt.y) >= 0.5 else { return false }
        self.blockedAt = nil
        return true
    }
}

private enum VectorDropdownArea: Hashable { case search, list }

private struct VectorDropdownPopover<ID: Hashable>: View {
    let label: String
    let entries: [VectorDropdownEntry<ID>]
    let preferred: VectorDropdownFocus<ID>?
    let triggerWidth: CGFloat
    let close: () -> Void
    let choose: (ID) -> Void
    @State private var query = ""
    @State private var navigation = VectorDropdownNavigation<ID>()
    @State private var searchCache = VectorDropdownSearchCache<ID>()
    @State private var activating = false
    @State private var measurements = VectorDropdownMeasurements<ID>()
    @State private var scrollTarget: VectorDropdownFocus<ID>?
    @State private var centersOpening = true
    @State private var pointerGate = VectorDropdownPointerGate()
    @FocusState private var focusedArea: VectorDropdownArea?
    init(label: String, entries: [VectorDropdownEntry<ID>], preferred: VectorDropdownFocus<ID>?, triggerWidth: CGFloat,
         close: @escaping () -> Void, choose: @escaping (ID) -> Void) {
        self.label = label
        self.entries = entries
        self.preferred = preferred
        self.triggerWidth = triggerWidth
        self.close = close
        self.choose = choose
        var initial = VectorDropdownNavigation<ID>()
        initial.reconcile(entries, preferred: preferred)
        _navigation = State(initialValue: initial)
        _scrollTarget = State(initialValue: initial.focus)
        _pointerGate = State(initialValue: VectorDropdownPointerGate(blockedAt: NSEvent.mouseLocation))
    }

    private var searchable: Bool { entries.count >= 10 }
    private var visible: [VectorDropdownEntry<ID>] { searchCache.filter(entries, query: query, locale: L10n.locale) }
    private var presentation: VectorDropdownPresentation<ID> {
        measurements.presentation(entries, triggerWidth: triggerWidth,
            screen: NSScreen.main?.visibleFrame.size ?? CGSize(width: 1024, height: 768))
    }
    private func listHeight(_ visible: [VectorDropdownEntry<ID>], presentation: VectorDropdownPresentation<ID>) -> CGFloat {
        let available = max(1, presentation.layout.maximumHeight - (searchable ? 50 : 12))
        if visible.isEmpty { return min(86, available) }
        var height: CGFloat = 0
        for entry in visible {
            height += measurements.rowHeight(entry)
            if height >= available { return available }
        }
        return max(1, height)
    }

    var body: some View {
        let presentation = self.presentation
        let visible = self.visible
        let viewportHeight = listHeight(visible, presentation: presentation)
        VStack(spacing: 6) {
            if searchable { searchField }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if visible.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: query.isEmpty ? "tray" : "magnifyingglass")
                            Text(VectorControls.text(query.isEmpty ? "empty.options" : "empty.search"))
                        }
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 82)
                    }
                    ForEach(visible, id: \.identity) { entry in
                        VectorDropdownRow(entry: entry, active: navigation.focus == entry.identity, reservesIconSpace: presentation.reservesIcons,
                            rowHeight: measurements.rowHeight(entry), hover: {
                                if pointerGate.allows(NSEvent.mouseLocation) { navigation.focus(entry) }
                            }, activate: { activate(entry) })
                            .id(entry.identity)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $scrollTarget, anchor: centersOpening ? .center : nil)
            .scrollIndicators(.visible)
            .frame(height: viewportHeight)
            .focusable().focused($focusedArea, equals: .list).focusEffectDisabled()
            .onChange(of: navigation.scrollRequest) { _, _ in
                pointerGate.suppress(at: NSEvent.mouseLocation)
                centersOpening = false
                scrollTarget = navigation.focus
            }

        }
        .padding(6)
        .frame(width: presentation.layout.width)
        .background {
            VectorDropdownKeyboardCapture(handle: handleNative)
                .frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .home, .end, .return, .space, .escape]) { key in
            guard key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
            return handle(key.key)
        }
        .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)) { key in
            guard focusedArea != .search, key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
            pointerGate.suppress(at: NSEvent.mouseLocation)
            if searchable { query += key.characters; focusedArea = .search }
            else { navigation.type(key.characters, entries: visible, now: Date.timeIntervalSinceReferenceDate, locale: L10n.locale) }
            return .handled
        }
        .onChange(of: query) { _, _ in
            pointerGate.suppress(at: NSEvent.mouseLocation)
            navigation.reconcile(visible, preferred: preferred)
            navigation.revealFocus()
        }
        .onChange(of: entries) { _, _ in
            let previous = navigation.focus
            navigation.reconcile(visible, preferred: preferred)
            if navigation.focus != previous { navigation.revealFocus() }
        }
        .task {
            query = ""
            activating = false
            pointerGate.suppress(at: NSEvent.mouseLocation)
            navigation.reconcile(entries, preferred: preferred)
            await Task.yield()
            guard !Task.isCancelled else { return }
            focusedArea = searchable ? .search : .list
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
            TextField(VectorControls.text("search.placeholder"), text: $query)
                .textFieldStyle(.plain).focused($focusedArea, equals: .search)
                .onSubmit { activateFocused() }
                .accessibilityLabel(VectorControls.text("search.label"))
            if !query.isEmpty {
                Button { query = ""; focusedArea = .search } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }
                    .buttonStyle(.plain).accessibilityLabel(VectorControls.text("search.clear"))
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 32)
        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line))
    }

    private func activate(_ entry: VectorDropdownEntry<ID>) {
        guard entry.enabled, !activating else { return }
        activating = true
        choose(entry.id)
    }
    private func activateFocused() {
        let visible = self.visible
        navigation.reconcile(visible, preferred: preferred)
        guard let focus = navigation.focus, let entry = visible.first(where: { $0.id == focus.value }), entry.enabled else { return }
        activate(entry)
    }
    private func handleNative(_ command: VectorDropdownKeyCommand) {
        pointerGate.suppress(at: NSEvent.mouseLocation)
        switch command {
        case .previous: navigation.move(-1, entries: visible)
        case .next: navigation.move(1, entries: visible)
        case .choose: activateFocused()
        case .cancel: close()
        case .first: navigation.boundary(last: false, entries: visible)
        case .last: navigation.boundary(last: true, entries: visible)
        case .type(let text):
            if searchable { query += text; focusedArea = .search }
            else { navigation.type(text, entries: visible, now: Date.timeIntervalSinceReferenceDate, locale: L10n.locale) }
        }
    }

    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        pointerGate.suppress(at: NSEvent.mouseLocation)
        switch key {
        case .escape: close()
        case .upArrow: navigation.move(-1, entries: visible)
        case .downArrow: navigation.move(1, entries: visible)
        case .home, .end:
            guard focusedArea != .search else { return .ignored }
            navigation.boundary(last: key == .end, entries: visible)
        case .return: activateFocused()
        case .space:
            guard focusedArea != .search else { return .ignored }
            activateFocused()
        default: return .ignored
        }
        return .handled
    }
}

private struct VectorDropdownRow<ID: Hashable>: View {
    let entry: VectorDropdownEntry<ID>
    let active: Bool
    let reservesIconSpace: Bool
    let rowHeight: CGFloat
    let hover: () -> Void
    let activate: () -> Void

    var body: some View {
        Button(action: activate) {
            HStack(spacing: 8) {
                if reservesIconSpace {
                    Group {
                        if let icon = entry.icon { Image(systemName: icon).resizable().scaledToFit() }
                        else { Color.clear }
                    }.frame(width: 16, height: 16).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.system(size: 12, weight: entry.selected ? .semibold : .medium)).lineLimit(2)
                    if let detail = entry.detail {
                        Text(detail).font(.system(size: 10)).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(entry.selected ? Palette.accent : .clear).frame(width: 14)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(VectorDropdownRowStyle(active: active, selected: entry.selected))
        .disabled(!entry.enabled)
        .onContinuousHover { phase in if case .active = phase { hover() } }
        .accessibilityLabel(entry.title)
        .accessibilityValue(entry.detail ?? "")
        .accessibilityAddTraits(entry.selected ? .isSelected : [])
        .help([entry.title, entry.detail].compactMap { $0 }.joined(separator: "\n"))
    }
}

private struct VectorDropdownRowStyle: ButtonStyle {
    let active: Bool
    let selected: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.text)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(active || configuration.isPressed ? Palette.selectionWash.opacity(configuration.isPressed ? 0.18 : 0.105) : selected ? Palette.selectionWash.opacity(0.035) : .clear)
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Palette.selectionWash.opacity(0.2) : .clear))
            .opacity(enabled ? 1 : 0.38)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.07), value: configuration.isPressed)
    }
}

private struct VectorDropdownChevron: View {
    let expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.muted)
            .rotationEffect(.degrees(expanded && !reduceMotion ? 180 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: expanded)
            .accessibilityHidden(true)
    }
}

private struct VectorTriggerWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct VectorTriggerMeasurement: View {
    var body: some View { GeometryReader { proxy in Color.clear.preference(key: VectorTriggerWidthKey.self, value: proxy.size.width) } }
}
private enum VectorControls {
    static func text(_ key: String) -> String { L10n.text(key, table: "VectorControls") }
}
