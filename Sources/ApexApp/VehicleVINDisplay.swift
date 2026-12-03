import ApexCore
import SwiftUI

/// A reveal applies to this presentation and resets when its vehicle or display preference changes.
struct VINDisplayState: Equatable {
    private struct VisibilityOverride: Equatable {
        let vin: String
        let hidingByDefault: Bool
        let visible: Bool
    }
    private var visibilityOverride: VisibilityOverride?
    init() {}

    func isVisible(for vin: String, hidingByDefault: Bool) -> Bool {
        guard let visibilityOverride, visibilityOverride.vin == vin,
              visibilityOverride.hidingByDefault == hidingByDefault else { return !hidingByDefault }
        return visibilityOverride.visible
    }

    mutating func toggle(for vin: String, hidingByDefault: Bool) {
        visibilityOverride = VisibilityOverride(vin: vin, hidingByDefault: hidingByDefault,
                                               visible: !isVisible(for: vin, hidingByDefault: hidingByDefault))
    }

    mutating func reset() { visibilityOverride = nil }

    func value(for vin: String, hidingByDefault: Bool) -> String {
        guard !isVisible(for: vin, hidingByDefault: hidingByDefault) else { return vin }
        let visibleCount = vin.count > 4 ? 4 : 0
        return String(repeating: "•", count: vin.count - visibleCount) + String(vin.suffix(visibleCount))
    }

    func accessibilityValue(for vin: String, hidingByDefault: Bool) -> String {
        if isVisible(for: vin, hidingByDefault: hidingByDefault) { return vin }
        return vin.count > 4 ? L10n.format("VIN ending in %@", String(vin.suffix(4))) : L10n.text("VIN hidden")
    }
}

struct VehicleVINDisplay: View {
    @EnvironmentObject private var store: Workbench
    @State private var presentation = VINDisplayState()
    let vin: String?
    var fontSize: CGFloat = 12

    var body: some View {
        Group {
            if let vin, !vin.isEmpty {
                HStack(spacing: 8) {
                    Text(presentation.value(for: vin, hidingByDefault: store.hideVINByDefault))
                        .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel(L10n.text("Vehicle identification number"))
                        .accessibilityValue(presentation.accessibilityValue(for: vin, hidingByDefault: store.hideVINByDefault))
                    Button {
                        presentation.toggle(for: vin, hidingByDefault: store.hideVINByDefault)
                    } label: {
                        Image(systemName: presentation.isVisible(for: vin, hidingByDefault: store.hideVINByDefault) ? "eye.slash" : "eye")
                            .font(.system(size: 11)).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.muted)
                    .help(L10n.text(presentation.isVisible(for: vin, hidingByDefault: store.hideVINByDefault) ? "Hide full VIN" : "Show full VIN"))
                    .accessibilityLabel(L10n.text(presentation.isVisible(for: vin, hidingByDefault: store.hideVINByDefault) ? "Hide full VIN" : "Show full VIN"))
                }
            } else {
                Text(L10n.text("Unavailable"))
                    .font(.system(size: fontSize, weight: .medium, design: .monospaced))
            }
        }
        .onChange(of: vin) { _, _ in presentation.reset() }
        .onChange(of: store.hideVINByDefault) { _, _ in presentation.reset() }
    }
}

/// Keeps lookup inputs editable while honoring the same explicit VIN reveal preference.
struct VehicleVINInput: View {
    @EnvironmentObject private var store: Workbench
    @Binding var vin: String
    let placeholder: String
    @State private var visibilityOverride: Bool?

    private var visible: Bool { visibilityOverride ?? !store.hideVINByDefault }
    private var visibilityLabel: String { L10n.text(visible ? "Hide full VIN" : "Show full VIN") }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if visible {
                    TextField(placeholder, text: $vin)
                } else {
                    SecureField(placeholder, text: $vin)
                        .accessibilityValue(L10n.text("VIN hidden"))
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 15, weight: .medium, design: .monospaced))
            .accessibilityLabel(L10n.text("Vehicle identification number"))
            Button {
                visibilityOverride = !visible
            } label: {
                Image(systemName: visible ? "eye.slash" : "eye")
                    .font(.system(size: 11)).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain).foregroundStyle(Palette.muted)
            .help(visibilityLabel).accessibilityLabel(visibilityLabel)
        }
        .onChange(of: store.hideVINByDefault) { _, _ in visibilityOverride = nil }
        .onChange(of: store.vehicle.vin) { _, _ in visibilityOverride = nil }
    }
}
