import AppKit
import ApexCore
import SwiftUI
import UniformTypeIdentifiers

enum ScopeCopy {
    static func text(_ key: String) -> String { L10n.text(key, table: "Oscilloscope") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

/// Owns the oscilloscope workspace: stored captures, the one on screen, its cursors and measurements.
@MainActor
final class ScopeController: ObservableObject {
    // Previously saved example traces retain their simulation label.
    nonisolated static let legacyExampleID = UUID(uuidString: "5C09E000-0000-4000-8000-000000000001") ?? UUID()
    typealias Connect = @Sendable (String, UInt16) throws -> any ByteStream

    @Published private(set) var captures: [WaveformSummary] = []
    @Published private(set) var waveform: Waveform?
    /// One entry per channel: over the cursor range when both cursors are set, else the whole capture.
    @Published private(set) var measurements: [WaveformMeasurements?] = []
    /// Vertical extent of each channel over the whole capture, for a stable plot scale while zooming.
    @Published private(set) var extents: [ClosedRange<Double>] = []
    @Published private(set) var isBusy = false
    @Published private(set) var instrument: String?
    @Published var errorMessage: String?
    @Published var host = ""
    @Published var port = String(ScopeFamily.rigol.defaultPort)
    @Published var hiddenChannels: Set<Int> = []
    @Published var cursorA: Double? { didSet { if cursorA != oldValue { refreshMeasurements() } } }
    @Published var cursorB: Double? { didSet { if cursorB != oldValue { refreshMeasurements() } } }

    private let store: WaveformStore
    private let connect: Connect
    private var measureTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    init(directory: URL, connect: @escaping Connect = { try SCPIScope.tcpStream(host: $0, port: $1) }) {
        store = WaveformStore(directory: directory)
        self.connect = connect
    }

    var cursorRange: ClosedRange<Double>? {
        guard let cursorA, let cursorB, cursorA != cursorB else { return nil }
        return min(cursorA, cursorB)...max(cursorA, cursorB)
    }

    func reload() async {
        captures = await store.list()
    }

    func importFile() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = ScopeCopy.text("Choose a CSV export from PicoScope, Rigol, Siglent or another oscilloscope.")
        NativeMenuLocalization.localizePanel(panel)
        guard await panel.begin() == .OK, let url = panel.url else { return }
        await importFile(at: url)
    }

    func importFile(at url: URL) async {
        await run {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            // Parsing a deep capture takes a moment; keep it off the main actor.
            return try await Task.detached(priority: .userInitiated) { try WaveformImporter.load(url) }.value
        }
    }

    /// Connects, reads what the scope shows and disconnects again. Nothing stays open in between.
    func capture() async {
        let host = host, connect = connect
        guard let port = UInt16(port.trimmingCharacters(in: .whitespaces)), port > 0 else {
            errorMessage = L10n.error(ScopeError.invalidEndpoint)
            return
        }
        await run { [weak self] in
            let scope = SCPIScope(stream: try connect(host, port))
            let identity = try await scope.open()
            await MainActor.run { self?.instrument = identity.summary }
            do {
                let waveform = try await scope.capture()
                await scope.close()
                return waveform
            } catch {
                await scope.close()
                throw error
            }
        }
    }

#if DEBUG
    func showExample() async {
        await run { ScopeDemo.waveform() }
    }
#endif

    func select(_ id: UUID) async {
        guard !isBusy, id != waveform?.id else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        await flushSave()
        do { show(try await store.load(id)) } catch { errorMessage = L10n.error(error) }
    }

    func delete(_ id: UUID) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        if waveform?.id == id {
            saveTask?.cancel()
            show(nil)
        }
        do { try await store.delete(id) } catch { errorMessage = L10n.error(error) }
        await reload()
    }

    func setNotes(_ notes: String) {
        guard waveform != nil, waveform?.notes != notes else { return }
        waveform?.notes = String(notes.prefix(20_000))
        scheduleSave()
    }

    func setTitle(_ title: String) {
        guard waveform != nil, waveform?.title != title else { return }
        waveform?.title = String(title.prefix(120))
        scheduleSave()
    }

    func toggleChannel(_ index: Int) {
        if hiddenChannels.contains(index) { hiddenChannels.remove(index) } else { hiddenChannels.insert(index) }
    }

    /// Waits for pending measurements and edits to land. Used before switching captures and by tests.
    func settle() async {
        await flushSave()
        await measureTask?.value
    }

    // MARK: Internals

    private func run(_ work: @escaping @Sendable () async throws -> Waveform) async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        await flushSave()
        do {
            let waveform = try await work()
            show(waveform)
            do { try await store.save(waveform) } catch {
                errorMessage = ScopeCopy.format("The capture could not be saved: %@", L10n.error(error))
            }
            await reload()
        } catch is CancellationError {
        } catch {
            errorMessage = L10n.error(error)
        }
    }

    private func show(_ next: Waveform?) {
        waveform = next
        hiddenChannels = []
        cursorA = nil
        cursorB = nil
        extents = (next?.channels ?? []).map { channel in
            let envelope = WaveformDecimator.envelope(channel.samples, buckets: 1)
            guard let low = envelope.minimum.first, let high = envelope.maximum.first else { return 0...1 }
            return Double(low)...Double(high)
        }
        measurements = Array(repeating: nil, count: next?.channels.count ?? 0)
        refreshMeasurements()
    }

    private func refreshMeasurements() {
        measureTask?.cancel()
        guard let waveform else { return }
        let range = cursorRange
        measureTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                waveform.channels.map { channel in
                    range.map { channel.measurements(from: $0.lowerBound, to: $0.upperBound) } ?? channel.measurements()
                }
            }.value
            guard !Task.isCancelled, self?.waveform?.id == waveform.id else { return }
            self?.measurements = result
        }
    }

    /// Notes are typed a character at a time; write once the typing pauses.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await self?.saveNow()
        }
    }

    private func flushSave() async {
        guard let saveTask else { return }
        saveTask.cancel()
        self.saveTask = nil
        await saveNow()
    }

    private func saveNow() async {
        guard let waveform else { return }
        do {
            try await store.save(waveform)
            await reload()
        } catch {
            errorMessage = ScopeCopy.format("The capture could not be saved: %@", L10n.error(error))
        }
    }
}

/// A made-up trace so the workspace can be explored without an oscilloscope. Always labelled as simulated.
#if DEBUG
enum ScopeDemo {
    /// Fixed, so showing the example again replaces it instead of piling up copies.
    static let identifier = ScopeController.legacyExampleID

    static func waveform(at date: Date = Date()) -> Waveform {
        let rate = 100_000.0, count = 20_000
        // 60-2 trigger wheel at 900 rpm: 900 teeth per second with a two-tooth gap each revolution.
        let crank = (0..<count).map { index -> Float in
            let teeth = Double(index) / rate * 900
            let tooth = Int(teeth) % 60
            return tooth >= 58 ? 0 : Float(4 * sin(2 * .pi * teeth))
        }
        // Low-side injector: battery voltage, pulled to ground for 3 ms, then the coil's flyback peak.
        let injector = (0..<count).map { index -> Float in
            let phase = (Double(index) / rate).truncatingRemainder(dividingBy: 0.1333) - 0.02
            if phase < 0 { return 13.8 }
            if phase < 0.003 { return 0.4 }
            return Float(13.8 + 52 * exp(-(phase - 0.003) / 0.0004))
        }
        return Waveform(
            id: identifier, title: ScopeCopy.text("Simulated example"),
            channels: [
                .init(name: ScopeCopy.text("Crank sensor"), unit: "V", sampleInterval: 1 / rate, samples: crank),
                .init(name: ScopeCopy.text("Injector"), unit: "V", sampleInterval: 1 / rate, samples: injector)
            ],
            source: ScopeCopy.text("Simulation"), capturedAt: date,
            notes: ScopeCopy.text("Simulated crank sensor and injector signal. Not measured on a vehicle."))
    }
}
#endif
