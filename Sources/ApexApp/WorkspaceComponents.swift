import SwiftUI
import ApexCore

struct SheetCloseButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "xmark")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ControlSurface(appearance: .glass, iconOnly: true))
        .keyboardShortcut(.cancelAction)
        .help(title)
    }
}

extension View {
    func searchFieldSurface(focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(minHeight: 34)
            .background(Palette.panel, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Palette.accent : Palette.line, lineWidth: focused ? 1.5 : 0.75)
                    .allowsHitTesting(false)
            }
    }
}

struct WorkspaceHeading: View {
    @Environment(\.focusChartHeight) private var focusHeight
    let title: String
    var subtitle: String = ""
    var page: AppPage?
    var symbol: String?

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if focusHeight == nil, let icon = symbol ?? page?.symbolName { WorkspaceSymbol(symbol: icon, tint: page?.tint ?? Palette.accent, size: 44) }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 28, weight: .semibold)).tracking(-0.8)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.body).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct WorkspaceSymbol: View {
    @Environment(\.colorScheme) private var colorScheme
    let symbol: String
    let tint: Color
    var size: CGFloat = 40

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * (colorScheme == .dark ? 0.55 : 0.47), weight: .medium))
            .symbolRenderingMode(.hierarchical).foregroundStyle(colorScheme == .dark ? Palette.muted : tint)
            .frame(width: size, height: size)
            .background { if colorScheme == .light { shape.fill(tint.opacity(0.10)) } }
            .overlay { if colorScheme == .light { shape.strokeBorder(tint.opacity(0.22), lineWidth: 0.8) } }
            .accessibilityHidden(true)
    }
}

/// Keeps the heading and actions in reading order when long labels need a second line.
struct WorkspaceHeaderLayout: Layout {
    var spacing: CGFloat = 16

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else {
            return subviews.prefix(1).map { CGRect(origin: .zero, size: $0.sizeThatFits(.init(width: width, height: nil))) }
        }
        let actions = subviews[1].sizeThatFits(.unspecified)
        let titleWidth = width - actions.width - spacing
        let naturalTitle = subviews[0].sizeThatFits(.unspecified)
        if titleWidth >= min(naturalTitle.width, 340), actions.width <= width {
            let title = subviews[0].sizeThatFits(.init(width: titleWidth, height: nil))
            let height = max(title.height, actions.height)
            return [CGRect(x: 0, y: (height - title.height) / 2, width: titleWidth, height: title.height),
                    CGRect(x: width - actions.width, y: (height - actions.height) / 2, width: actions.width, height: actions.height)]
        }
        let full = ProposedViewSize(width: width, height: nil)
        let title = subviews[0].sizeThatFits(full)
        let controls = subviews[1].sizeThatFits(full)
        return [CGRect(origin: .zero, size: title), CGRect(origin: CGPoint(x: 0, y: title.height + 12), size: controls)]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil }
            ?? subviews.reduce(CGFloat.zero) { $0 + $1.sizeThatFits(.unspecified).width } + spacing
        return CGSize(width: width, height: frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, rect) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                          anchor: .topLeading, proposal: .init(rect.size))
        }
    }
}

struct WorkspaceRoute: View {
    let title: String
    let detail: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                WorkspaceSymbol(symbol: symbol, tint: tint).workbenchArtwork()
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(Palette.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                    .foregroundStyle(hovering ? tint : Palette.muted).accessibilityHidden(true)
            }
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .instrumentPanel(15)
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(hovering ? tint.opacity(0.65) : .clear) }
            .contentShape(RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityHint(detail)
        .accessibilityAddTraits(.isButton)
    }
}

struct WorkspaceFeature<Actions: View>: View {
    @Environment(\.focusChartHeight) private var focusHeight
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let detail: String
    let illustration: WorkspaceIllustration.Subject
    private var tint: Color { illustration.tint }
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.system(size: 25, weight: .semibold)).tracking(-0.6)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Text(detail).font(.body).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460, alignment: .leading)
                actions().padding(.top, 4)
            }
            Spacer(minLength: 0)
            if focusHeight == nil {
                WorkspaceIllustration(subject: illustration).frame(width: 149)
            }
        }
        .padding(focusHeight == nil ? 24 : 14).frame(maxWidth: .infinity, minHeight: focusHeight == nil ? 160 : nil, alignment: .leading)
        .background {
            if focusHeight == nil && colorScheme == .light {
                LinearGradient(colors: [.clear, tint.opacity(0.09)], startPoint: .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .instrumentPanel(18, visible: focusHeight == nil)
    }
}

struct WorkspacePanel<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .instrumentPanel()
    }
}

struct WorkspaceEmpty<Action: View>: View {
    let symbol: String
    let title: String
    let description: String
    @ViewBuilder var action: () -> Action

    init(symbol: String, title: String, description: String, @ViewBuilder action: @escaping () -> Action = { EmptyView() }) {
        self.symbol = symbol
        self.title = title
        self.description = description
        self.action = action
    }

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title).accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Palette.accent).workbenchArtwork()
                    .accessibilityHidden(true)
            }
        } description: {
            Text(description)
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: 390)
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            action()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}

struct WorkspaceTag: View {
    let text: String
    var color: Color = Palette.accent

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.10), in: Capsule())
    }
}
