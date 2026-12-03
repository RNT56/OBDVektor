import SwiftUI
import ApexCore

struct RawSignalsPanel: View {
    var initialPID: UInt8? = nil
    @State private var consoleInput = ""
    @EnvironmentObject private var store: Workbench
    @Environment(\.locale) private var locale
    @State private var selectedPID: UInt8?
    @State private var lastRequestedPID: UInt8?

    init(initialPID: UInt8? = nil) { self.initialPID = initialPID }

    private var availablePIDs: [UInt8] { store.supportedPIDs.sorted() }
    private var activePID: UInt8? {
        if let selectedPID, store.supportedPIDs.contains(selectedPID) { return selectedPID }
        return availablePIDs.first
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.text("Parameter inspector")).font(.system(size: 16, weight: .medium))
                    Text(L10n.text("Read any parameter advertised by this vehicle and inspect each ECU’s response."))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Spacer()
                Text(L10n.format("%d PIDs", availablePIDs.count))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            if availablePIDs.isEmpty {
                Text(L10n.text("Connect a vehicle to discover its supported parameters."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted).padding(.vertical, 16)
            } else {
                HStack(spacing: 14) {
                    VectorSelect(
                        L10n.text("Parameter"),
                        selection: Binding<UInt8?>(get: { activePID }, set: { selectedPID = $0 }),
                        options: availablePIDs.map { VectorOption(Optional($0), parameterName($0)) },
                        expands: true
                    )
                    .frame(minWidth: 180, idealWidth: 310, maxWidth: 350)
                    .accessibilityLabel(L10n.text("Advertised vehicle parameter"))
                    Button {
                        if let pid = activePID {
                            lastRequestedPID = pid
                            store.inspectSignal(pid)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if store.rawSignalLoading { ProgressView().controlSize(.mini) }
                            Text(store.rawSignalLoading ? L10n.text("Reading…") : L10n.text("Read parameter"))
                        }
                    }
                    .buttonStyle(ControlSurface(appearance: .solid))
                    .disabled(store.rawSignalLoading || !store.status.isConnected)
                    Spacer(minLength: 0)
                }
                if lastRequestedPID == activePID, let error = store.rawSignalError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Palette.amber)
                } else if let result = store.rawSignalResult, result.pid == activePID {
                    resultView(result)
                } else {
                    Text(L10n.text("Choose a parameter to retrieve its current data bytes."))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
            }
            DisclosureGroup(diagnosticText("console.title")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("01 0C", text: $consoleInput)
                            .accessibilityLabel(diagnosticText("console.command"))
                            .onSubmit { store.requestConsoleRead(consoleInput) }
                        Button(diagnosticText("console.read")) { store.requestConsoleRead(consoleInput) }
                            .disabled(store.status != .live || store.consoleBusy || ELM327Session.consoleRead(consoleInput) == nil)
                    }
                    ForEach(store.consoleEntries.reversed()) { entry in
                        Text(L10n.date(entry.date, timeStyle: .standard) + " · " + entry.command + "\n" + entry.response)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(22)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line))
        .foregroundStyle(Palette.text)
        .onAppear {
            selectedPID = initialPID.flatMap { store.supportedPIDs.contains($0) ? $0 : nil }
                ?? availablePIDs.first
        }
        .onChange(of: activePID) { _, _ in lastRequestedPID = nil }
    }

    private func parameterName(_ pid: UInt8) -> String {
        let name = MetricDefinition.catalog.first { $0.id == pid }?.localizedName ?? (pid % 0x20 == 0 ? L10n.text("Supported parameter bitmap") : L10n.text("Raw parameter"))
        return String(format: "%02X", pid) + " · " + name
    }

    private func resultView(_ result: RawSignalResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Rectangle().fill(Palette.line).frame(height: 1)
            HStack {
                Text(L10n.format("MODE 01 · PID %@", String(format: "%02X", result.pid)))
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Palette.accent)
                Spacer()
                Text(result.simulated ? L10n.format("Simulated · %@", L10n.date(result.timestamp, dateStyle: .omitted, timeStyle: .standard)) : L10n.date(result.timestamp, dateStyle: .omitted, timeStyle: .standard))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            if result.responses.isEmpty {
                Text(L10n.text("No matching response returned for this parameter."))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
            } else {
                ForEach(result.responses) { response in
                    HStack(alignment: .firstTextBaseline, spacing: 20) {
                        Text(L10n.format("ECU %@", response.ecu))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                            .frame(width: 105, alignment: .leading)
                        Text(response.hex)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        if let definition = MetricDefinition.catalog.first(where: { $0.id == result.pid }), let value = response.decodedValue {
                            Text(L10n.number(value, decimals: definition.decimals) + " " + L10n.text(definition.unit))
                                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.accent)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Quantizes the simulated drive values to the same bytes returned by standard PIDs.
#if DEBUG
enum DemoRawSignals {
    static func result(pid: UInt8, value: Double?) -> RawSignalResult {
        guard let value, value.isFinite, let data = bytes(pid: pid, value: value) else {
            return RawSignalResult(pid: pid, responses: [], simulated: true)
        }
        return RawSignalResult(pid: pid, responses: [.init(ecu: "7E8", pid: pid, data: data)], simulated: true)
    }

    static func quantizedValue(pid: UInt8, value: Double) -> Double? {
        guard value.isFinite, let payload = bytes(pid: pid, value: value) else { return nil }
        return OBDDecoder.value(pid: pid, data: payload)
    }

    private static func bytes(pid: UInt8, value: Double) -> [UInt8]? {
        let raw: Double
        let word: Bool
        switch pid {
        case 0x04, 0x11, 0x2C, 0x2E, 0x2F, 0x45: raw = value * 255 / 100; word = false
        case 0x05, 0x0F, 0x46, 0x5C: raw = value + 40; word = false
        case 0x06...0x09, 0x2D: raw = (value + 100) * 128 / 100; word = false
        case 0x0A: raw = value / 3; word = false
        case 0x0B, 0x0D, 0x30, 0x33: raw = value; word = false
        case 0x0C: raw = value * 4; word = true
        case 0x0E: raw = (value + 64) * 2; word = false
        case 0x10: raw = value * 100; word = true
        case 0x1F, 0x21, 0x31, 0x63: raw = value; word = true
        case 0x23: raw = value / 10; word = true
        case 0x3C...0x3F: raw = (value + 40) * 10; word = true
        case 0x42: raw = value * 1000; word = true
        case 0x43: raw = value * 255 / 100; word = true
        case 0x44: raw = value * 32768; word = true
        case 0x5D: raw = (value + 210) * 128; word = true
        case 0x5E: raw = value * 20; word = true
        case 0x61, 0x62: raw = value + 125; word = false
        default: return nil
        }
        let bounded = Int(min(word ? 65535 : 255, max(0, raw.rounded())))
        return word ? [UInt8(bounded >> 8), UInt8(bounded & 255)] : [UInt8(bounded)]
    }
}
#endif
