import ApexCore
import SwiftUI

private enum FocusChartHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    /// A focused workbench gives plots a share of the available window height.
    var focusChartHeight: CGFloat? {
        get { self[FocusChartHeightKey.self] }
        set { self[FocusChartHeightKey.self] = newValue }
    }
}

private struct WorkbenchArtwork: ViewModifier {
    @Environment(\.focusChartHeight) private var focusHeight

    @ViewBuilder func body(content: Content) -> some View {
        if focusHeight == nil { content }
    }
}

extension View {
    func workbenchArtwork() -> some View { modifier(WorkbenchArtwork()) }
}

struct WorkbenchFocusButton: View {
    @Binding var isOn: Bool

    var body: some View {
        let title = DeskCopy.text(isOn ? "focus.exit" : "focus.enter")
        Button { isOn.toggle() } label: {
            Label(title, systemImage: isOn ? "scope" : "viewfinder")
                .labelStyle(.iconOnly)
                .foregroundStyle(isOn ? Palette.accent : .primary)
        }
        .help(title + " (⇧⌘F)")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension TraceSeries {
    /// Only actual measurements in this window belong on its range scale.
    func positionInObservedRange(_ sample: PlotSample?) -> Double? {
        guard let sample, sample.timestamp >= start, sample.timestamp <= end,
              let minimum, let maximum, sample.value >= minimum, sample.value <= maximum else { return nil }
        guard maximum > minimum else { return 0.5 }
        let span = maximum - minimum
        if span.isFinite { return (sample.value - minimum) / span }
        return (sample.value / 2 - minimum / 2) / (maximum / 2 - minimum / 2)
    }

    /// The preceding observation must belong to the same uninterrupted acquisition segment.
    func changeSincePrevious(_ sample: PlotSample?) -> ChartMeasuredDelta? {
        guard let sample, let index = indexed.lastIndex(where: { $0.sample.timestamp <= sample.timestamp }),
              index > 0, indexed[index].sample == sample, indexed[index - 1].segment == indexed[index].segment else { return nil }
        let delta = ChartMeasuredDelta(first: indexed[index - 1].sample, second: sample)
        return delta.value.isFinite && delta.duration.isFinite && delta.duration > 0 ? delta : nil
    }
}

/// A range rail and a paired sample delta for the same signal, unit and time window as the plot.
struct FocusSignalInstruments: View {
    let series: TraceSeries
    let sample: PlotSample?
    let decimals: Int
    let unit: String
    let tint: Color

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 26) {
                range.frame(minWidth: 200)
                Divider()
                change.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 12) {
                range
                change
            }
        }
        .padding(.top, 5)
    }

    private func number(_ value: Double?) -> String {
        value.map { L10n.number($0, decimals: decimals) } ?? "—"
    }

    private var range: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(DeskCopy.text("focus.range")).font(.subheadline.weight(.semibold))
            GeometryReader { proxy in
                let diameter: CGFloat = 9
                let width = max(0, proxy.size.width - diameter)
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line).frame(height: 3)
                    if let position = series.positionInObservedRange(sample) {
                        Circle().fill(tint).frame(width: diameter, height: diameter)
                            .offset(x: width * CGFloat(position))
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 12).accessibilityHidden(true)
            HStack {
                Text("\(ChartStudio.text("stat.min")) \(number(series.minimum))")
                Spacer(minLength: 4)
                Text("\(ChartStudio.text("stat.mean")) \(number(series.mean))")
                Spacer(minLength: 4)
                Text("\(ChartStudio.text("stat.max")) \(number(series.maximum))")
            }.font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(series.positionInObservedRange(sample) == nil ? "—" : "\(number(sample?.value)) \(unit)")
    }

    private var change: some View {
        let delta = series.changeSincePrevious(sample)
        return VStack(alignment: .leading, spacing: 4) {
            Text(DeskCopy.text("focus.change")).font(.subheadline.weight(.semibold))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(delta.map { ($0.value > 0 ? "+" : "") + number($0.value) } ?? "—")
                    .font(.title3.weight(.semibold).monospacedDigit())
                if let delta {
                    Text(unit).font(.callout)
                    Text(DeskCopy.format("focus.interval", L10n.number(delta.duration, decimals: 3)))
                        .font(.caption.monospacedDigit()).foregroundStyle(Palette.muted)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
