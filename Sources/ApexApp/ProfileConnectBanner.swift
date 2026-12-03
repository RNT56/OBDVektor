import ApexCore
import SwiftUI

/// Precision connect banner shown on Overview and Module Scan when a vehicle's fingerprint
/// is evaluated: prompts to build a profile for new vehicles, confirms active matched profiles,
/// or alerts clearly when module firmware changed so stale profiles are never applied.
struct ProfileConnectBanner: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.colorScheme) private var colorScheme
    var compact: Bool = false

    private var pb: ProfileBuilderController { store.profileBuilder }

    var body: some View {
        if store.status.reachesModules, !store.isReplay, !pb.bannerDismissed, let status = pb.matchStatus {
            content(for: status)
                .padding(compact ? 12 : 15)
                .background(colorScheme == .dark ? AnyShapeStyle(Palette.panel) : AnyShapeStyle(backgroundStyle(for: status)),
                            in: RoundedRectangle(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11)
                        .strokeBorder(borderColor(for: status), lineWidth: 1)
                }
        }
    }

    private func backgroundStyle(for status: VehicleProfileMatch) -> some ShapeStyle {
        switch status {
        case .matched:
            return LinearGradient(colors: [Palette.accent.opacity(0.085), Palette.panel], startPoint: .leading, endPoint: .trailing)
        case .softwareMismatch:
            return LinearGradient(colors: [Palette.amber.opacity(0.10), Palette.panel], startPoint: .leading, endPoint: .trailing)
        case .newVehicle:
            return LinearGradient(colors: [Palette.accent.opacity(0.06), Palette.panel], startPoint: .leading, endPoint: .trailing)
        }
    }

    private func borderColor(for status: VehicleProfileMatch) -> Color {
        switch status {
        case .matched: Palette.accent.opacity(0.32)
        case .softwareMismatch: Palette.amber.opacity(0.45)
        case .newVehicle: Palette.line
        }
    }

    @ViewBuilder private func content(for status: VehicleProfileMatch) -> some View {
        switch status {
        case .newVehicle(let total, let defined):
            HStack(spacing: 14) {
                Image(systemName: "square.stack.3d.up.badge.automatic")
                    .font(.system(size: compact ? 16 : 19, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
                    .background(Palette.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(ProfileCopy.format("banner.new.title", total, defined))
                            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        if let badge = pb.fingerprint?.badgeLabel {
                            WorkspaceTag(text: badge, color: Palette.muted)
                        }
                    }
                    if !compact {
                        Text(ProfileCopy.text("banner.new.subtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    coverageTrack(defined: defined, total: total)
                }
                Spacer(minLength: 10)
                Button {
                    store.openProfileBuilder()
                } label: {
                    Label(ProfileCopy.text("banner.new.action"), systemImage: "wand.and.stars")
                }
                .buttonStyle(ControlSurface(appearance: .solid))
                Button {
                    pb.bannerDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ProfileCopy.text("banner.dismiss"))
            }

        case .matched(let pack):
            HStack(spacing: 14) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: compact ? 16 : 18, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .frame(width: compact ? 34 : 38, height: compact ? 34 : 38)
                    .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(ProfileCopy.format("banner.matched.title", pack.name))
                            .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        if let badge = pack.fingerprint?.badgeLabel {
                            WorkspaceTag(text: badge, color: Palette.accent)
                        }
                    }
                    Text(ProfileCopy.format("banner.matched.subtitle", pack.fingerprint?.modules.count ?? pack.modules.count))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 10)
                Button(ProfileCopy.text("banner.matched.action")) {
                    store.openProfileBuilder()
                }
                .buttonStyle(ControlSurface())
            }

        case .softwareMismatch(let pack, let mismatches):
            let modulesText = mismatches.map { String(format: "0x%03X", $0.request) }.joined(separator: ", ")
            HStack(spacing: 14) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: compact ? 16 : 19, weight: .medium))
                    .foregroundStyle(Palette.amber)
                    .frame(width: compact ? 34 : 40, height: compact ? 34 : 40)
                    .background(Palette.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(ProfileCopy.text("banner.mismatch.title"))
                        .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        .foregroundStyle(Palette.amber)
                    Text(ProfileCopy.format("banner.mismatch.subtitle", pack.name, modulesText))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 10)
                Button(ProfileCopy.text("banner.mismatch.action")) {
                    store.openProfileBuilder()
                }
                .buttonStyle(ControlSurface())
            }
        }
    }

    private func coverageTrack(defined: Int, total: Int) -> some View {
        let count = max(total, 1)
        return HStack(spacing: 3) {
            ForEach(0..<min(count, 20), id: \.self) { idx in
                Capsule()
                    .fill(idx < defined ? Palette.accent : Palette.line.opacity(0.85))
                    .frame(maxWidth: 28)
                    .frame(height: 3.5)
            }
        }
        .padding(.top, 2)
        .accessibilityHidden(true)
    }
}

/// Inline stimulus request card rendered in both the Profile Builder and Diagnostic Chat
/// whenever an analyst tool or user requests a timed physical action on the vehicle.
struct InlineStimulusBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var store: Workbench

    private var pb: ProfileBuilderController { store.profileBuilder }

    var body: some View {
        if let stimulus = pb.activeStimulus {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: phaseSymbol(stimulus.status))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(stimulus.status == .active ? Palette.amber : Palette.accent)
                        .frame(width: 38, height: 38)
                        .background((stimulus.status == .active ? Palette.amber : Palette.accent).opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            InstrumentCaption(ProfileCopy.text("stimulus.title"), tint: stimulus.status == .active ? Palette.amber : Palette.accent)
                            WorkspaceTag(text: stimulus.moduleAddress.label, color: Palette.muted)
                            WorkspaceTag(text: ProfileCopy.text("stimulus.dir." + stimulus.expectedDirection.rawValue), color: Palette.amber)
                        }
                        Text(stimulus.prompt)
                            .font(.system(size: 15, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Text(phaseText(stimulus))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(stimulus.status == .active ? Palette.amber : Palette.muted)
                            Text("·").foregroundStyle(Palette.line)
                            Text(stimulus.dids.map(\.text).joined(separator: ", "))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Palette.muted)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        if stimulus.status == .pending {
                            Button {
                                store.startProfileStimulus()
                            } label: {
                                Label(
                                    ProfileCopy.text(store.status == .demo ? "stimulus.startDemo" : "stimulus.start"),
                                    systemImage: "play.fill"
                                )
                            }
                            .buttonStyle(ControlSurface(appearance: .solid))
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Button(ProfileCopy.text("stimulus.cancel")) {
                            pb.cancelStimulus()
                        }
                        .buttonStyle(ControlSurface(appearance: .quiet))
                    }
                }

                // 3-phase capture timeline bar
                HStack(spacing: 4) {
                    phaseSegment(active: stimulus.status == .baseline, done: stimulus.status == .active || stimulus.status == .post, tint: Palette.muted)
                    phaseSegment(active: stimulus.status == .active, done: stimulus.status == .post, tint: Palette.amber)
                    phaseSegment(active: stimulus.status == .post, done: false, tint: Palette.accent)
                }
                .frame(height: 4)
            }
            .padding(16)
            .background(
                LinearGradient(
                    colors: [colorScheme == .dark ? Palette.panel : (stimulus.status == .active ? Palette.amber : Palette.accent).opacity(0.08), Palette.panel],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder((stimulus.status == .active ? Palette.amber : Palette.accent).opacity(0.42), lineWidth: 1)
            }
        }
    }

    private func phaseSegment(active: Bool, done: Bool, tint: Color) -> some View {
        Capsule()
            .fill(done ? Palette.accent : (active ? tint : Palette.line.opacity(0.6)))
            .frame(maxWidth: .infinity)
    }

    private func phaseSymbol(_ status: StimulusWindow.Status) -> String {
        switch status {
        case .pending: "hand.tap"
        case .baseline: "waveform.path.ecg"
        case .active: "bolt.circle.fill"
        case .post: "checkmark.circle"
        case .completed, .cancelled: "checkmark.circle"
        }
    }

    private func phaseText(_ stimulus: StimulusWindow) -> String {
        switch stimulus.status {
        case .pending: ProfileCopy.text("stimulus.phase.pending")
        case .baseline: ProfileCopy.text("stimulus.phase.baseline")
        case .active: ProfileCopy.format("stimulus.phase.active", pb.stimulusRemainingSeconds)
        case .post: ProfileCopy.text("stimulus.phase.post")
        case .completed, .cancelled: ""
        }
    }
}
