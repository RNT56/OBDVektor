import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ApexCore
import Darwin

private func captureLabel(_ key: String) -> String { L10n.text(key, table: "CaptureReplay") }

struct CaptureReplayPanel: View {
    @EnvironmentObject private var store: Workbench
    @State private var summary: AdapterJournalSummary?
    @State private var includeCaptureIdentifiers = false
    @State private var includeExportIdentifiers = false
    @State private var format = AdapterCaptureFormat.vector
    @State private var imported: AdapterCaptureDocument?
    @State private var importedName = ""
    @State private var transcript: RecordedTranscript?
    @State private var importID = UUID()
    @State private var replayMode = AdapterReplayMode.looping
    @State private var isBusy = false
    @State private var messageKey: String?
    @State private var error: (any Error)?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Label(captureLabel("Adapter capture & replay"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                if summary?.isRecording == true {
                    Label(captureLabel("Capturing"), systemImage: "record.circle.fill")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.accent)
                }
            }
            Text(captureLabel("Capture adapter replies, failures and timing for offline diagnostics. OBDium requests.json files are supported."))
                .font(.system(size: 12)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 24) {
                captureControls
                Rectangle().fill(Palette.line).frame(width: 1)
                replayControls
            }
            if let transcript {
                RecordedTranscriptView(transcript: transcript)
                    .id(importID)
            }
            if let error {
                Label(L10n.error(error), systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Palette.amber)
                    .textSelection(.enabled)
            } else if let messageKey {
                Text(captureLabel(messageKey)).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
        .foregroundStyle(Palette.text)
        .padding(22)
        .instrumentPanel()
        .task {
            while !Task.isCancelled {
                summary = await store.adapterJournal.summary()
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }

    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentCaption(captureLabel("Raw response capture"))
            Toggle(captureLabel("Include VIN and vehicle identifiers"), isOn: $includeCaptureIdentifiers)
                .font(.system(size: 12)).toggleStyle(.checkbox)
                .disabled(summary?.isRecording == true)
            Text(captureLabel("Choose Record to file to save each exchange as it arrives."))
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    guard !isBusy else { return }
                    isBusy = true
                    Task {
                        defer { isBusy = false }
                        if summary?.isRecording == true { await store.adapterJournal.stop() }
                        else { await store.adapterJournal.start(includeIdentifiers: includeCaptureIdentifiers) }
                        summary = await store.adapterJournal.summary()
                        messageKey = nil
                        error = nil
                    }
                } label: {
                    Label(captureLabel(summary?.isRecording == true ? "Stop capture" : "Start new capture"),
                          systemImage: summary?.isRecording == true ? "stop.fill" : "record.circle")
                }
                .buttonStyle(ControlSurface())
                .disabled(isBusy)
                if summary?.isRecording != true {
                    Button(captureLabel("Record to file…")) {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "workshop-capture.jsonl"
                        NativeMenuLocalization.localizePanel(panel)
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        Task {
                            do { try await store.adapterJournal.startFile(at: url, includeIdentifiers: includeCaptureIdentifiers) }
                            catch { self.error = error }
                            summary = await store.adapterJournal.summary()
                        }
                    }.buttonStyle(ControlSurface()).disabled(isBusy)
                }
                Text(L10n.format("%d exchanges · %@ KB", table: "CaptureReplay", summary?.count ?? 0,
                                 L10n.number(Double(summary?.bytes ?? 0) / 1024, decimals: 1)))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            if summary?.isRecording == true && (store.status == .demo || store.status == .disconnected || store.status == .failed || store.isReplay) {
                Text(captureLabel("Waiting for a physical adapter connection"))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            if let fileError = summary?.fileError { Text(fileError).foregroundStyle(Palette.amber) }
            if summary?.limitReached == true {
                Label(captureLabel("Capture stopped at the storage limit. Export to keep these exchanges."), systemImage: "externaldrive")
                    .font(.system(size: 11)).foregroundStyle(Palette.amber)
            }
            HStack {
                VectorSelect(captureLabel("Export format"), selection: $format, options: [
                    VectorOption(AdapterCaptureFormat.vector, "OBDVektor JSON"),
                    VectorOption(AdapterCaptureFormat.obdium, "OBDium requests.json")
                ])
                    .layoutPriority(1)
                Button(captureLabel("Export…")) { Task { await exportCapture() } }
                    .buttonStyle(ControlSurface())
                    .disabled(isBusy || summary?.count ?? 0 == 0)
            }
            if format == .obdium {
                Text(captureLabel("OBDium export includes successful replies. OBDVektor JSON also preserves failures and timing."))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            if summary?.includesIdentifiers == true {
                Toggle(captureLabel("Include identifiers in export"), isOn: $includeExportIdentifiers)
                    .font(.system(size: 12)).toggleStyle(.checkbox)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var replayControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentCaption(captureLabel("Offline replay"))
            Button { Task { await importCapture() } } label: {
                Label(captureLabel("Choose capture…"), systemImage: "doc.badge.plus")
            }.buttonStyle(ControlSurface()).disabled(isBusy)
            if let imported {
                Text(importedName).font(.system(size: 12, weight: .medium)).lineLimit(2)
                Text(L10n.format("%d exchanges · %d requests", table: "CaptureReplay", imported.entries.count, transcript?.requests.count ?? 0))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.muted)
                if imported.includesIdentifiers {
                    Label(captureLabel("Contains vehicle or adapter identifiers"), systemImage: "person.text.rectangle")
                        .font(.system(size: 11)).foregroundStyle(Palette.amber)
                }
                VectorSelect(captureLabel("Replay behavior"), selection: $replayMode, options: [
                    VectorOption(AdapterReplayMode.ordered, captureLabel("Recorded session with timing"), icon: "clock"),
                    VectorOption(AdapterReplayMode.looping, captureLabel("Loop values per request"), icon: "repeat")
                ], expands: true)
                Text(captureLabel(replayMode == .ordered
                    ? "Recorded sessions preserve command order, timing and failures, then finish. The requested command sequence must match the capture."
                    : "Offline replay uses captured responses. Each request loops through its recorded values."))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                Button(captureLabel("Open offline replay")) {
                    do {
                        let replay = try ReplayELMTransport(document: imported, mode: replayMode)
                        store.connect(using: replay, replay: true)
                        messageKey = replayMode == .ordered
                            ? "Offline replay preserves the recorded session timing and failures."
                            : "Offline replay uses captured responses. Each request loops through its recorded values."
                        error = nil
                    } catch { self.error = error }
                }.buttonStyle(ControlSurface(appearance: .solid))
                    .disabled(store.status == .connecting || isBusy)
            } else {
                Text(captureLabel("Choose a OBDVektor capture or OBDium requests.json. Requests are replayed locally in their recorded order per signal."))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor private func importCapture() async {
        error = nil
        messageKey = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .init(filenameExtension: "jsonl") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = captureLabel("Choose a OBDVektor capture or an OBDium requests.json file.")
        NativeMenuLocalization.localizePanel(panel)
        guard await panel.begin() == .OK, let url = panel.url else { return }
        isBusy = true
        defer { isBusy = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let document = try await Task.detached(priority: .userInitiated) {
                try AdapterCaptureDocument.importData(CaptureReplayFileIO.read(url))
            }.value
            transcript = RecordedTranscript(document)
            importID = UUID()
            imported = document
            replayMode = document.version >= 2 ? .ordered : .looping
            importedName = url.lastPathComponent
        } catch { self.error = error }
    }

    @MainActor private func exportCapture() async {
        error = nil
        messageKey = nil
        isBusy = true
        defer { isBusy = false }
        do {
            let data = try await store.adapterJournal.exportData(format: format, includeIdentifiers: includeExportIdentifiers)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = format == .obdium ? "requests.json" : "vector-capture.json"
            panel.message = captureLabel("Choose where to save the adapter responses.")
            NativeMenuLocalization.localizePanel(panel)
            guard await panel.begin() == .OK, let url = panel.url else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try await Task.detached(priority: .userInitiated) { try CaptureReplayFileIO.write(data, to: url) }.value
            messageKey = "Capture exported"
        } catch { self.error = error }
    }
}

enum CaptureReplayFileIO {
    static func read(_ url: URL) throws -> Data {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true else { throw AdapterCaptureError.malformed }
        guard properties.fileSize ?? 0 <= AdapterCaptureDocument.maximumFileBytes else { throw AdapterCaptureError.oversized }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var result = Data()
        while let chunk = try file.read(upToCount: min(65_536, AdapterCaptureDocument.maximumFileBytes + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= AdapterCaptureDocument.maximumFileBytes else { throw AdapterCaptureError.oversized }
        }
        return result
    }

    /// Writes a private sibling file and renames it atomically, preserving a
    /// complete previous export if writing fails partway through.
    static func write(_ data: Data, to url: URL) throws {
        guard data.count <= AdapterCaptureDocument.maximumFileBytes else { throw AdapterCaptureError.oversized }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".vector-capture-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer {
            Darwin.close(descriptor)
            try? FileManager.default.removeItem(at: temporary)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += count
            }
        }
        guard fsync(descriptor) == 0, Darwin.rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

private struct RecordedTranscriptView: View {
    let transcript: RecordedTranscript
    @State private var query = ""
    @State private var index = 0

    var body: some View {
        let matches = transcript.occurrences(of: query)
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Label(captureLabel("Recorded exchange lookup"), systemImage: "doc.text.magnifyingglass")
                .font(.headline)
            Text(captureLabel("Search the imported file by request. Each occurrence shows the response as recorded."))
                .font(.caption).foregroundStyle(Palette.muted)
            HStack {
                TextField(captureLabel("Request or prefix"), text: $query)
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: query) { _, _ in index = 0 }
                VectorActionMenu(captureLabel("Matching requests"), items: transcript.matching(query, limit: 50).map { command in
                    VectorMenuAction(command) { query = command; index = 0 }
                }).fixedSize()
            }
            if matches.indices.contains(index) {
                let entry = matches[index]
                HStack {
                    Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel(captureLabel("Previous occurrence")).disabled(index == 0)
                    Text(L10n.format("Occurrence %d of %d", table: "CaptureReplay", index + 1, matches.count))
                    Button { index += 1 } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel(captureLabel("Next occurrence")).disabled(index + 1 >= matches.count)
                    Spacer()
                    Text(verbatim: entry.requestType)
                    if let date = entry.timestamp { Text(date.formatted(date: .abbreviated, time: .standard)) }
                    if let duration = entry.duration { Text(verbatim: L10n.number(duration * 1000, decimals: 0) + " ms") }
                }.font(.caption).foregroundStyle(Palette.muted)
                if let failure = entry.failure {
                    Label(captureLabel("Recorded failure") + " · " + L10n.error(failure.transportError), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.amber)
                } else if entry.response.isEmpty {
                    Text(captureLabel("Empty response")).foregroundStyle(Palette.muted)
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        Text(verbatim: entry.response)
                            .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 140)
                }
            } else if !query.isEmpty {
                Text(captureLabel("No exact request in this file.")).font(.caption).foregroundStyle(Palette.muted)
            }
        }
    }
}
