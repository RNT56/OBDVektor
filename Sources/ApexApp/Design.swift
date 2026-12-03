import ApexCore
import AppKit
import SwiftUI

enum Palette {
    static let bg = adaptive(light: 0xF2F4F6, dark: 0x191919)
    static let sidebar = adaptive(light: 0xE9EDEF, dark: 0x1C1C1C)
    static let panel = adaptive(light: 0xFFFFFF, dark: 0x202020)
    static let inset = adaptive(light: 0xF4F6F7, dark: 0x202020)
    static let line = adaptive(light: 0xD3D9DC, dark: 0x383838, lightHigh: 0x69757A, darkHigh: 0x909090)
    static let text = Color.primary
    static let muted = adaptive(light: 0x515E65, dark: 0xB5B5B5, lightHigh: 0x303A40, darkHigh: 0xE5E5E5)
    static let selectionWash = adaptive(light: 0x416A18, dark: 0xFFFFFF)
    static let controlTint = adaptive(light: 0x416A18, dark: 0xBDBDBD)
    static let accent = adaptive(light: 0x416A18, dark: 0xC6F56D, lightHigh: 0x294D08, darkHigh: 0xD8FF91)
    static let amber = adaptive(light: 0x855006, dark: 0xFFC26C)
    static let cyan = adaptive(light: 0x006981, dark: 0x75D9ED)
    static let violet = adaptive(light: 0x7546A7, dark: 0xC5ACFA)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x142006)

    static func adaptive(light: UInt32, dark: UInt32, lightHigh: UInt32? = nil, darkHigh: UInt32? = nil) -> Color {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                    blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let daylight = rgb(light), night = rgb(dark)
        let contrastDay = lightHigh.map(rgb) ?? daylight, contrastNight = darkHigh.map(rgb) ?? night
        return Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua: night
            case .accessibilityHighContrastDarkAqua: contrastNight
            case .accessibilityHighContrastAqua: contrastDay
            default: daylight
            }
        })
    }
}

struct OBDVektorIcon: View {
    private static let artwork: NSImage = {
        guard let url = Bundle.module.url(forResource: "OBDVektorIcon", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return NSApplication.shared.applicationIconImage }
        return image
    }()

    var body: some View {
        Image(nsImage: Self.artwork).renderingMode(.original)
            .resizable().interpolation(.high).scaledToFit().accessibilityHidden(true)
    }
}

struct InstrumentCaption: View {
    let title: String
    var tint: Color = Palette.muted

    init(_ title: String, tint: Color = Palette.muted) {
        self.title = title
        self.tint = tint
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
    }
}

enum InstrumentTraceStroke {
    private static let patterns: [[CGFloat]] = [[], [6, 3], [1, 3], [6, 3, 1, 3], [10, 4], [3, 3], [9, 3, 3, 3], [2, 2, 2, 5]]

    static func style(channel: Int, differentiate: Bool, width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round,
                    dash: differentiate ? patterns[channel % patterns.count] : [])
    }
}

enum VectorControlMetrics {
    static let height: CGFloat = 32
    static let radius: CGFloat = 9
    static let horizontalInset: CGFloat = 12
}

struct ControlSurface: PrimitiveButtonStyle {
    enum Appearance { case solid, bordered, quiet, glass }
    var appearance: Appearance = .bordered
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        styled(Button(configuration))
            .buttonBorderShape(iconOnly ? .circle : .capsule)
            .controlSize(.large)
            .font(.system(size: 12, weight: .medium))
    }

    @ViewBuilder private func styled(_ button: some View) -> some View {
        switch appearance {
        case .solid, .glass:
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                if appearance == .solid {
                    button.buttonStyle(.glassProminent).tint(Palette.accent)
                } else {
                    button.buttonStyle(.glass).tint(nil)
                }
            } else {
                classic(button)
            }
            #else
            classic(button)
            #endif
        case .bordered: button.buttonStyle(.bordered).tint(Palette.controlTint)
        case .quiet: button.buttonStyle(.borderless).tint(Palette.controlTint)
        }
    }

    @ViewBuilder private func classic(_ button: some View) -> some View {
        if appearance == .solid {
            button.buttonStyle(.borderedProminent).tint(Palette.accent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

extension View {
    func instrumentPanel(_ radius: CGFloat = 16, visible: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            if visible { shape.fill(Palette.panel).shadow(color: .black.opacity(0.065), radius: 5, y: 2) }
        }
        .overlay { if visible { shape.strokeBorder(Palette.line, lineWidth: 0.75).allowsHitTesting(false) } }
    }
}

extension AppPage {
    var tint: Color {
        switch self {
        case .overview, .profiles: Palette.accent
        case .signals, .vehicle, .library: Palette.cyan
        case .diagnostics, .tools: Palette.amber
        case .assistant, .cases, .sessions: Palette.violet
        }
    }

    var navigationTitle: String {
        switch self {
        case .overview: L10n.text("Overview")
        case .signals: L10n.text("Live signals")
        case .diagnostics: L10n.text("Diagnostics")
        case .profiles: ProfileCopy.text("nav.title")
        case .cases: CaseCopy.text("title")
        case .vehicle: L10n.text("Vehicle profile")
        case .sessions: L10n.text("Recordings")
        case .assistant: Cockpit.text("analysis")
        case .library: Cockpit.text("garage")
        case .tools: ToolsCopy.text("Workshop tools")
        }
    }

    var symbolName: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .signals: "waveform.path.ecg"
        case .diagnostics: "stethoscope"
        case .profiles: "square.stack.3d.up"
        case .cases: "folder.badge.plus"
        case .vehicle: "car.side"
        case .sessions: "clock.arrow.circlepath"
        case .assistant: "bubble.left.and.text.bubble.right"
        case .library: "books.vertical"
        case .tools: "wrench.and.screwdriver"
        }
    }
}
