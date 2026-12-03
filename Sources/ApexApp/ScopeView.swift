import AppKit
import ApexCore
import SwiftUI

enum ScopePalette {
    private static let colors: [Color] = [
        Palette.accent, Palette.amber,
        Palette.cyan, Palette.adaptive(light: 0xA42877, dark: 0xEF8ACF),
        Palette.violet, Palette.adaptive(light: 0xA44127, dark: 0xFC9679)
    ]
    static func color(_ index: Int) -> Color { colors[index % colors.count] }
}

/// The oscilloscope workspace: bring a trace in, look at it, measure it, annotate it.
struct ScopeView: View {
    @ObservedObject private var controller: ScopeController
    @State private var pendingDelete: WaveformSummary?

    init(controller: ScopeController) { self.controller = controller }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    WorkspaceHeading(
                        title: ScopeCopy.text("Scope traces"),
                        subtitle: ScopeCopy.text("Put a scope trace next to the OBD data: import an export file or fetch the screen of a network oscilloscope."))
                    HStack(spacing: 10) {
                        Button { Task { await controller.importFile() } } label: {
                            Label(ScopeCopy.text("Import file…"), systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(ControlSurface(appearance: .solid))
                    }
                    .disabled(controller.isBusy)
                    if let message = controller.errorMessage { errorBanner(message) }
                    if geometry.size.width >= 1_060 {
                        HStack(alignment: .top, spacing: 18) {
                            VStack(spacing: 18) {
                                connection
                                library
                            }.frame(width: 290)
                            detail
                        }
                    } else {
                        if controller.waveform == nil { compactControls }
                        detail
                        if controller.waveform != nil { compactControls }
                    }
                }
                .padding(28)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.bg)
        .task { await controller.reload() }
        .alert(ScopeCopy.text("Delete this capture?"),
               isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button(ScopeCopy.text("Delete"), role: .destructive) {
                if let id = pendingDelete?.id { Task { await controller.delete(id) } }
                pendingDelete = nil
            }
            Button(ScopeCopy.text("Cancel"), role: .cancel) { pendingDelete = nil }
        } message: {
            Text(ScopeCopy.text("The trace and its notes are removed from this Mac. This cannot be undone."))
        }
    }

    private var compactControls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), alignment: .top)], alignment: .leading, spacing: 18) {
            connection
            library
        }
    }

    @ViewBuilder private var detail: some View {
        if let waveform = controller.waveform {
            ScopeDetail(controller: controller, waveform: waveform).id(waveform.id)
        } else {
            WorkspacePanel {
                WorkspaceEmpty(
                    symbol: "waveform.path",
                    title: ScopeCopy.text("No captures yet"),
                    description: ScopeCopy.text("Import a CSV export or fetch a trace from a network oscilloscope. Captures are stored on this Mac."))
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.amber).accessibilityHidden(true)
            Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { controller.errorMessage = nil } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                .buttonStyle(.plain).foregroundStyle(Palette.muted).help(ScopeCopy.text("Dismiss"))
                .accessibilityLabel(ScopeCopy.text("Dismiss"))
        }
        .padding(14)
        .background(Palette.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.amber.opacity(0.35)) }
    }

    private var connection: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentCaption(ScopeCopy.text("Network oscilloscope"), tint: Palette.accent)
                HStack(spacing: 8) {
                    field(ScopeCopy.text("Host or IP address"), text: $controller.host)
                    field(ScopeCopy.text("Port"), text: $controller.port).frame(width: 62)
                }
                Button {
                    Task { await controller.capture() }
                } label: {
                    HStack(spacing: 7) {
                        if controller.isBusy { ProgressView().controlSize(.small) }
                        Text(ScopeCopy.text(controller.isBusy ? "Fetching…" : "Fetch trace"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(ControlSurface())
                .disabled(controller.isBusy || controller.host.trimmingCharacters(in: .whitespaces).isEmpty)
                if let instrument = controller.instrument {
                    Text(ScopeCopy.format("Last instrument: %@", instrument))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.text)
                }
                Text(ScopeCopy.text("Rigol DS/MSO (port 5555) and Siglent SDS (port 5025) over LXI. Only read queries are sent to the instrument."))
                    .font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
            .padding(.horizontal, 9).frame(height: VectorControlMetrics.height)
            .background(Palette.bg, in: RoundedRectangle(cornerRadius: VectorControlMetrics.radius))
            .overlay { RoundedRectangle(cornerRadius: VectorControlMetrics.radius).strokeBorder(Palette.line) }
            .accessibilityLabel(title)
    }

    private var library: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 10) {
                InstrumentCaption(ScopeCopy.text("Saved captures"))
                if controller.captures.isEmpty {
                    Text(ScopeCopy.text("No captures yet")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                ForEach(controller.captures) { capture in
                    let selected = capture.id == controller.waveform?.id
                    HStack(spacing: 6) {
                        Button { Task { await controller.select(capture.id) } } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(capture.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                Text("\(L10n.date(capture.capturedAt)) · \(channelCount(capture.channels.count))")
                                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        Button { pendingDelete = capture } label: { Image(systemName: "trash").frame(width: 22, height: 22) }
                            .buttonStyle(.plain).foregroundStyle(Palette.muted)
                            .help(ScopeCopy.text("Delete capture")).accessibilityLabel(ScopeCopy.text("Delete capture"))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(selected ? Palette.selectionWash.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Palette.selectionWash.opacity(0.4) : Palette.line.opacity(0.6)) }
                }
            }
        }
        .disabled(controller.isBusy)
    }

    private func channelCount(_ count: Int) -> String {
        count == 1 ? ScopeCopy.text("1 channel") : ScopeCopy.format("%d channels", count)
    }
}

/// One capture: plot with cursors, measurement table, notes.
private struct ScopeDetail: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @ObservedObject var controller: ScopeController
    let waveform: Waveform
    /// The visible part of the time axis, in seconds.
    @State private var window: ClosedRange<Double> = 0...1

    private var full: ClosedRange<Double> {
        let start = waveform.startTime, end = waveform.endTime
        return start...(end > start ? end : start + 1)
    }

    var body: some View {
        VStack(spacing: 18) {
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    legend
                    ScopeTracePlot(waveform: waveform, extents: controller.extents, hidden: controller.hiddenChannels,
                                   full: full, window: $window, cursorA: $controller.cursorA, cursorB: $controller.cursorB)
                        .frame(height: 320)
                    cursorReadout
                }
            }
            WorkspacePanel { measurementTable }
            WorkspacePanel { notes }
        }
        .onAppear { window = full }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                TextField(ScopeCopy.text("Title"), text: Binding(get: { waveform.title }, set: { controller.setTitle($0) }))
                    .textFieldStyle(.plain).font(.system(size: 18, weight: .medium))
                    .accessibilityLabel(ScopeCopy.text("Title"))
                Text("\(waveform.source) · \(L10n.date(waveform.capturedAt))")
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted).lineLimit(1)
            }
            HStack(spacing: 8) {
                if waveform.id == ScopeController.legacyExampleID { WorkspaceTag(text: ScopeCopy.text("Simulation")) }
                Spacer()
                iconButton("minus.magnifyingglass", ScopeCopy.text("Zoom out")) { zoom(by: 2) }
                iconButton("plus.magnifyingglass", ScopeCopy.text("Zoom in")) { zoom(by: 0.5) }
                iconButton("arrow.left.and.right", ScopeCopy.text("Show all")) { window = full }
                iconButton("xmark.circle", ScopeCopy.text("Clear cursors")) {
                    controller.cursorA = nil
                    controller.cursorB = nil
                }
                .disabled(controller.cursorA == nil && controller.cursorB == nil)
            }
        }
    }

    private func iconButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(ControlSurface()).help(title).accessibilityLabel(title)
    }

    private func zoom(by factor: Double) {
        window = ScopeTracePlot.zoomed(window, by: factor, around: (window.lowerBound + window.upperBound) / 2, within: full)
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(Array(waveform.channels.enumerated()), id: \.offset) { index, channel in
                let visible = !controller.hiddenChannels.contains(index)
                Button { controller.toggleChannel(index) } label: {
                    HStack(spacing: 6) {
                        if visible {
                            Path { path in
                                path.move(to: CGPoint(x: 1, y: 6))
                                path.addLine(to: CGPoint(x: 23, y: 6))
                            }
                            .stroke(ScopePalette.color(index), style: InstrumentTraceStroke.style(channel: index, differentiate: differentiate, width: 2))
                            .frame(width: 24, height: 12)
                        } else {
                            Image(systemName: "eye.slash").font(.caption).foregroundStyle(Palette.muted).frame(width: 24)
                        }
                        Text(channel.unit.isEmpty ? channel.name : "\(channel.name) (\(channel.unit))")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(visible ? Palette.text : Palette.muted)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Palette.text.opacity(visible ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ScopeCopy.format("Show or hide %@", channel.name))
                .accessibilityLabel(ScopeCopy.format("Show or hide %@", channel.name))
                .accessibilityAddTraits(visible ? .isSelected : [])
            }
        }
    }

    private var cursorReadout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                InstrumentCaption(ScopeCopy.text("Cursors"))
                Spacer()
                Button(ScopeCopy.text("Measure visible range")) {
                    controller.cursorA = window.lowerBound
                    controller.cursorB = window.upperBound
                }
                .buttonStyle(ControlSurface())
            }
            HStack(spacing: 18) {
                readout("A", controller.cursorA.map { WaveformFormat.engineering($0, unit: "s", digits: 4) }, tint: Palette.text)
                readout("B", controller.cursorB.map { WaveformFormat.engineering($0, unit: "s", digits: 4) }, tint: Palette.amber)
                let delta = controller.cursorRange.map { $0.upperBound - $0.lowerBound }
                readout("Δt", delta.map { WaveformFormat.engineering($0, unit: "s", digits: 4) }, tint: Palette.accent)
                readout("1/Δt", delta.map { WaveformFormat.engineering(1 / $0, unit: "Hz", digits: 4) }, tint: Palette.accent)
                Spacer()
            }
            if controller.cursorA != nil { cursorSlider("A", value: $controller.cursorA) }
            if controller.cursorB != nil { cursorSlider("B", value: $controller.cursorB) }
            Text(ScopeCopy.text("Click sets cursor A, ⌥-click sets cursor B. Drag to pan, pinch or use the buttons to zoom."))
                .font(.system(size: 10)).foregroundStyle(Palette.muted)
        }
    }

    private func cursorSlider(_ label: String, value: Binding<Double?>) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced)).frame(width: 12)
            Slider(value: Binding(get: { min(max(value.wrappedValue ?? full.lowerBound, full.lowerBound), full.upperBound) },
                                  set: { value.wrappedValue = $0 }), in: full)
                .accessibilityLabel(ScopeCopy.format("Cursor %@", label))
                .accessibilityValue(value.wrappedValue.map { WaveformFormat.engineering($0, unit: "s", digits: 4) } ?? "–")
        }
    }

    private func readout(_ label: String, _ value: String?, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundStyle(tint)
            Text(value ?? "–").font(.system(size: 11, design: .monospaced)).foregroundStyle(value == nil ? Palette.muted : Palette.text)
        }
        .accessibilityElement(children: .combine)
    }

    private var measurementTable: some View {
        let rows: [(String, (WaveformMeasurements, String) -> String?)] = [
            (ScopeCopy.text("Min"), { WaveformFormat.engineering($0.minimum, unit: $1) }),
            (ScopeCopy.text("Max"), { WaveformFormat.engineering($0.maximum, unit: $1) }),
            (ScopeCopy.text("Peak-peak"), { WaveformFormat.engineering($0.peakToPeak, unit: $1) }),
            (ScopeCopy.text("Mean"), { WaveformFormat.engineering($0.mean, unit: $1) }),
            (ScopeCopy.text("RMS"), { WaveformFormat.engineering($0.rms, unit: $1) }),
            (ScopeCopy.text("Frequency"), { m, _ in m.frequency.map { WaveformFormat.engineering($0, unit: "Hz") } }),
            (ScopeCopy.text("Period"), { m, _ in m.period.map { WaveformFormat.engineering($0, unit: "s") } }),
            (ScopeCopy.text("Duty cycle"), { m, _ in m.dutyCycle.map(WaveformFormat.percent) }),
            (ScopeCopy.text("Pulse width"), { m, _ in m.pulseWidth.map { WaveformFormat.engineering($0, unit: "s") } }),
            (ScopeCopy.text("Rise time"), { m, _ in m.riseTime.map { WaveformFormat.engineering($0, unit: "s") } })
        ]
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                InstrumentCaption(ScopeCopy.text("Measurements"), tint: Palette.accent)
                Spacer()
                WorkspaceTag(text: ScopeCopy.text(controller.cursorRange == nil ? "Whole capture" : "Between cursors"),
                             color: controller.cursorRange == nil ? Palette.muted : Palette.accent)
            }
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                    GridRow {
                        Text(ScopeCopy.text("Channel")).foregroundStyle(Palette.muted)
                        ForEach(Array(waveform.channels.enumerated()), id: \.offset) { index, channel in
                            Text(channel.name).foregroundStyle(ScopePalette.color(index)).lineLimit(1)
                        }
                    }
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    Divider().overlay(Palette.line)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(row.0).font(.system(size: 11)).foregroundStyle(Palette.muted)
                            ForEach(Array(waveform.channels.enumerated()), id: \.offset) { index, channel in
                                let value = controller.measurements.indices.contains(index)
                                    ? controller.measurements[index].flatMap { row.1($0, channel.unit) } : nil
                                Text(value ?? "–").font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(value == nil ? Palette.muted : Palette.text)
                                    .accessibilityLabel("\(channel.name), \(row.0)")
                                    .accessibilityValue(value ?? "–")
                            }
                        }
                    }
                }
            }
            ForEach(Array(waveform.channels.enumerated()), id: \.offset) { _, channel in
                if channel.decimation > 1 {
                    footnote("\(channel.name): " + ScopeCopy.format("Reduced %d× to a min/max envelope on import. Time measurements are not available for this channel.", channel.decimation))
                }
                if channel.overRangeCount > 0 {
                    footnote("\(channel.name): " + ScopeCopy.format("%d samples were over range and are shown at the measured limit.", channel.overRangeCount))
                }
            }
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 10) {
            InstrumentCaption(ScopeCopy.text("Notes"))
            TextEditor(text: Binding(get: { waveform.notes }, set: { controller.setNotes($0) }))
                .font(.system(size: 13)).scrollContentBackground(.hidden).frame(height: 96)
                .padding(7).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(ScopeCopy.text("Notes"))
                .help(ScopeCopy.text("Probe position, engine state, what the trace shows…"))
        }
    }
}

/// All visible channels over a shared time axis. Each channel is scaled to its own vertical
/// extent, so a 5 V sensor and a 60 V injector spike are both readable in one plot.
struct ScopeTracePlot: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    let waveform: Waveform
    let extents: [ClosedRange<Double>]
    let hidden: Set<Int>
    let full: ClosedRange<Double>
    @Binding var window: ClosedRange<Double>
    @Binding var cursorA: Double?
    @Binding var cursorB: Double?
    @State private var gestureOrigin: ClosedRange<Double>?

    private static let gutter: CGFloat = 78

    var body: some View {
        GeometryReader { geometry in
            let plot = CGRect(x: 0, y: 8, width: max(geometry.size.width - Self.gutter, 1), height: max(geometry.size.height - 30, 1))
            Canvas { context, _ in
                drawGrid(context: &context, plot: plot)
                var traces = context
                traces.clip(to: Path(plot))
                for (index, channel) in waveform.channels.enumerated() where !hidden.contains(index) {
                    draw(channel, index: index, context: &traces, plot: plot)
                }
                if let cursorB { drawCursor(cursorB, label: "B", color: Palette.amber, dash: [5, 4], context: &context, plot: plot) }
                if let cursorA { drawCursor(cursorA, label: "A", color: Palette.text, dash: [], context: &context, plot: plot) }
                drawScales(context: &context, plot: plot)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { value in
                    let origin = gestureOrigin ?? window
                    gestureOrigin = origin
                    let span = origin.upperBound - origin.lowerBound
                    let shift = -Double(value.translation.width / plot.width) * span
                    let start = min(max(origin.lowerBound + shift, full.lowerBound), full.upperBound - span)
                    window = start...(start + span)
                }
                .onEnded { _ in gestureOrigin = nil })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let origin = gestureOrigin ?? window
                    gestureOrigin = origin
                    let anchor = origin.lowerBound + (origin.upperBound - origin.lowerBound) * Double(value.startAnchor.x)
                    window = Self.zoomed(origin, by: 1 / max(Double(value.magnification), 0.01), around: anchor, within: full)
                }
                .onEnded { _ in gestureOrigin = nil })
            .onTapGesture { location in
                guard plot.contains(location) else { return }
                let time = window.lowerBound + (window.upperBound - window.lowerBound) * Double((location.x - plot.minX) / plot.width)
                if NSEvent.modifierFlags.contains(.option) { cursorB = time } else { cursorA = time }
            }
            .accessibilityElement()
            .accessibilityLabel(ScopeCopy.text("Scope trace plot"))
            .accessibilityValue(waveform.channels.map(\.name).joined(separator: ", "))
        }
    }

    /// A window `factor` times as wide that keeps `anchor` where it is, held inside the capture.
    static func zoomed(_ window: ClosedRange<Double>, by factor: Double, around anchor: Double,
                       within full: ClosedRange<Double>) -> ClosedRange<Double> {
        let limit = full.upperBound - full.lowerBound
        let span = min(max((window.upperBound - window.lowerBound) * factor, limit * 1e-7), limit)
        guard span > 0, span.isFinite else { return full }
        let fraction = (anchor - window.lowerBound) / max(window.upperBound - window.lowerBound, .leastNonzeroMagnitude)
        let start = min(max(anchor - span * min(max(fraction, 0), 1), full.lowerBound), full.upperBound - span)
        return start...(start + span)
    }

    private func x(_ time: Double, plot: CGRect) -> CGFloat {
        plot.minX + plot.width * CGFloat((time - window.lowerBound) / (window.upperBound - window.lowerBound))
    }

    private func scale(_ index: Int) -> ClosedRange<Double> {
        let extent = extents.indices.contains(index) ? extents[index] : 0...1
        let span = extent.upperBound - extent.lowerBound
        let margin = span > 0 ? span * 0.08 : max(abs(extent.lowerBound) * 0.1, 0.5)
        return (extent.lowerBound - margin)...(extent.upperBound + margin)
    }

    private func drawGrid(context: inout GraphicsContext, plot: CGRect) {
        context.stroke(Path(roundedRect: plot, cornerRadius: 0), with: .color(Palette.line.opacity(0.7)), lineWidth: 0.6)
        for index in 1..<4 {
            let y = plot.minY + plot.height * CGFloat(index) / 4
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: y))
            line.addLine(to: CGPoint(x: plot.maxX, y: y))
            context.stroke(line, with: .color(Palette.line.opacity(0.7)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 4]))
        }
        for index in 0...4 {
            let position = plot.minX + plot.width * CGFloat(index) / 4
            if index > 0 && index < 4 {
                var line = Path()
                line.move(to: CGPoint(x: position, y: plot.minY))
                line.addLine(to: CGPoint(x: position, y: plot.maxY))
                context.stroke(line, with: .color(Palette.line.opacity(0.7)), style: StrokeStyle(lineWidth: 0.6, dash: [2, 4]))
            }
            let time = window.lowerBound + (window.upperBound - window.lowerBound) * Double(index) / 4
            let label = Text(WaveformFormat.engineering(time, unit: "s", digits: 4))
                .font(.system(size: 8, design: .monospaced)).foregroundStyle(Palette.muted)
            context.draw(label, at: CGPoint(x: position, y: plot.maxY + 13), anchor: index == 0 ? .leading : index == 4 ? .trailing : .center)
        }
    }

    /// Top and bottom of each visible channel's own scale, in its colour.
    private func drawScales(context: inout GraphicsContext, plot: CGRect) {
        var row: CGFloat = 0
        for (index, channel) in waveform.channels.enumerated() where !hidden.contains(index) {
            guard row < 6 else { break }
            let range = scale(index)
            func label(_ value: Double) -> Text {
                Text(WaveformFormat.engineering(value, unit: channel.unit)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(ScopePalette.color(index))
            }
            context.draw(label(range.upperBound), at: CGPoint(x: plot.maxX + 8, y: plot.minY + 5 + row * 12), anchor: .leading)
            context.draw(label(range.lowerBound), at: CGPoint(x: plot.maxX + 8, y: plot.maxY - 5 - row * 12), anchor: .leading)
            row += 1
        }
    }

    private func draw(_ channel: WaveformChannel, index: Int, context: inout GraphicsContext, plot: CGRect) {
        guard channel.sampleInterval > 0, !channel.samples.isEmpty else { return }
        let range = Self.sampleRange(for: channel, in: window)
        guard !range.isEmpty else { return }
        let envelope = WaveformDecimator.envelope(channel.samples, range: range, buckets: max(Int(plot.width), 1))
        let vertical = scale(index)
        func y(_ value: Float) -> CGFloat {
            plot.minY + plot.height * CGFloat(1 - (Double(value) - vertical.lowerBound) / (vertical.upperBound - vertical.lowerBound))
        }
        var path = Path()
        for bucket in 0..<envelope.count {
            let sample = Double(envelope.firstIndex) + (Double(bucket) + (envelope.samplesPerBucket > 1 ? 0.5 : 0)) * envelope.samplesPerBucket
            let position = x(channel.time(at: 0) + sample * channel.sampleInterval, plot: plot)
            let low = CGPoint(x: position, y: y(envelope.minimum[bucket]))
            if bucket == 0 { path.move(to: low) } else { path.addLine(to: low) }
            if envelope.samplesPerBucket > 1 { path.addLine(to: CGPoint(x: position, y: y(envelope.maximum[bucket]))) }
        }
        let color = ScopePalette.color(index)
        context.stroke(path, with: .color(color), style: InstrumentTraceStroke.style(channel: index, differentiate: differentiate, width: 1.5))
        if envelope.count == 1 {
            let point = CGPoint(x: x(channel.time(at: envelope.firstIndex), plot: plot), y: y(envelope.minimum[0]))
            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.7, y: point.y - 1.7, width: 3.4, height: 3.4)), with: .color(color))
        }
    }

    /// Include a neighboring sample at each edge while allowing channels with different time ranges.
    static func sampleRange(for channel: WaveformChannel, in window: ClosedRange<Double>) -> Range<Int> {
        channel.indexRange(from: window.lowerBound - channel.sampleInterval,
                           to: window.upperBound + channel.sampleInterval)
    }

    private func drawCursor(_ time: Double, label: String, color: Color, dash: [CGFloat], context: inout GraphicsContext, plot: CGRect) {
        guard window.contains(time) else { return }
        let position = x(time, plot: plot)
        var guide = Path()
        guide.move(to: CGPoint(x: position, y: plot.minY))
        guide.addLine(to: CGPoint(x: position, y: plot.maxY))
        context.stroke(guide, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 0.9, dash: dash))
        let tag = Text(label).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(color)
        context.draw(tag, at: CGPoint(x: position + 4, y: plot.minY + 7), anchor: .leading)
    }
}
