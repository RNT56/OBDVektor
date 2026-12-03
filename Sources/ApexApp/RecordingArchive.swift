import ApexCore
import CryptoKit
import Darwin
import Foundation

struct RecordedMeasurement: Codable, Sendable {
    var pid: UInt8
    var customSensorID: UUID?
    var name: String
    var value: Double
    var unit: String
    var ecu: String
    var timestamp: Date

    init(pid: UInt8, name: String, value: Double, unit: String, ecu: String, timestamp: Date, customSensorID: UUID? = nil) {
        self.pid = pid
        self.customSensorID = customSensorID
        self.name = name
        self.value = value
        self.unit = unit
        self.ecu = ecu
        self.timestamp = timestamp
    }

    init(_ reading: MetricReading) {
        pid = reading.definition.id
        customSensorID = nil
        name = reading.definition.name
        value = reading.value
        unit = reading.definition.unit
        ecu = reading.ecu
        timestamp = reading.timestamp
    }

    init(_ reading: CustomSensorReading) {
        pid = reading.definition.pid
        customSensorID = reading.definition.id
        name = reading.definition.name
        value = reading.value
        unit = reading.definition.unit
        ecu = reading.ecu
        timestamp = reading.timestamp
    }

    var channelID: RecordingSignalID { RecordingSignalID(customSensorID: customSensorID, pid: pid, unit: unit) }

    func displayName(in language: AppLanguage) -> String {
        channelID.standardMetric?.definition.name(in: language) ?? name
    }
}

struct RecordedFrame: Codable, Sendable {
    var timestamp: Date
    var values: [String: Double]
    var measurements: [RecordedMeasurement]?
}

struct LoadedRecording: Sendable {
    var session: DriveSession
    var frames: [RecordedFrame]
}

private struct LegacyRecording: Codable {
    var version: Int
    var session: DriveSession
    var frames: [RecordedFrame]
}

private struct JournalEntry: Codable {
    var version = 3
    var session: DriveSession
    var startIndex: Int
    var frames: [RecordedFrame]
}

private struct JournalRecord: Codable {
    var payload: Data
    var sha256: String
}

private struct JournalContents {
    var recording: LoadedRecording
    var validBytes: UInt64
}

private struct RecordingFileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ attributes: stat) {
        device = attributes.st_dev
        inode = attributes.st_ino
        size = attributes.st_size
        modifiedSeconds = attributes.st_mtimespec.tv_sec
        modifiedNanoseconds = attributes.st_mtimespec.tv_nsec
        changedSeconds = attributes.st_ctimespec.tv_sec
        changedNanoseconds = attributes.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL) -> Self? {
        var attributes = stat()
        guard lstat(url.path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else { return nil }
        return Self(attributes)
    }
}

private enum RecordingError: LocalizedError {
    case invalidFile, corruptFile, sizeLimit, concurrentChange
    var errorDescription: String? {
        switch self {
        case .invalidFile: L10n.text("The recording path is invalid.")
        case .corruptFile: L10n.text("The recording failed its integrity check.")
        case .sizeLimit: L10n.text("The recording exceeds the supported archive size.")
        case .concurrentChange: L10n.text("The recording changed while it was being saved.")
        }
    }
}

/// One writer owns the archive. Checkpoints append only new measurements, outside the UI actor.
actor RecordingArchive {
    static let shared = RecordingArchive()
    nonisolated let directory: URL
    private let maximumFileBytes = 512 * 1_024 * 1_024
    private let maximumLineBytes = 16 * 1_024 * 1_024
    private var checkpoints: [UUID: (count: Int, stamp: RecordingFileStamp)] = [:]
    private var summaries: [String: (stamp: RecordingFileStamp, session: DriveSession)] = [:]

    init(directory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? base.appendingPathComponent("Vector/Sessions", isDirectory: true)
    }

    func list() throws -> [DriveSession] {
        try inventory().sessions
    }

    func inventory() throws -> (sessions: [DriveSession], unreadableCount: Int) {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            summaries.removeAll()
            return ([], 0)
        }
        try prepareDirectory()
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { ["json", "vectorlog"].contains($0.pathExtension) && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
        var current: [String: (stamp: RecordingFileStamp, session: DriveSession)] = [:]
        var sessions: [DriveSession] = []
        for url in urls {
            let filename = url.lastPathComponent
            guard let stamp = RecordingFileStamp.read(url) else { continue }
            if let cached = summaries[filename], cached.stamp == stamp {
                current[filename] = cached
                sessions.append(cached.session)
            } else if let loaded = try? load(filename: filename, retainingFrames: false) {
                sessions.append(loaded.session)
                if RecordingFileStamp.read(url) == stamp { current[filename] = (stamp, loaded.session) }
            }
        }
        summaries = current
        return (sessions.sorted { $0.startedAt > $1.startedAt }, urls.count - sessions.count)
    }

    func save(session: DriveSession, frames: [RecordedFrame]) throws -> DriveSession {
        try prepareDirectory()
        var saved = session
        let filename = "\(session.id.uuidString).vectorlog"
        saved.filename = filename
        let url = try checkedURL(filename)
        let descriptor = Darwin.open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try requireRegularFile(descriptor)
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(descriptor, LOCK_UN) }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(.EIO) }
        if attributes.st_mode & 0o7777 != 0o600 {
            guard fchmod(descriptor, mode_t(0o600)) == 0, fstat(descriptor, &attributes) == 0 else { throw POSIXError(.EIO) }
        }
        var originalSize = try handle.seekToEnd()
        guard originalSize < maximumFileBytes else { throw RecordingError.sizeLimit }
        var savedCount = 0
        if let checkpoint = checkpoints[session.id], checkpoint.stamp == RecordingFileStamp(attributes) {
            savedCount = checkpoint.count
        } else if originalSize > 0 {
            let contents = try readJournal(url, retainingFrames: false)
            guard contents.recording.session.id == session.id else { throw RecordingError.corruptFile }
            savedCount = contents.recording.session.sampleCount
            // A process terminated between writes can leave an incomplete final record.
            if contents.validBytes < originalSize {
                try handle.truncate(atOffset: contents.validBytes)
                originalSize = contents.validBytes
            }
        }
        guard savedCount <= frames.count else { throw RecordingError.concurrentChange }
        guard frames.count > savedCount || originalSize == 0 else { return saved }
        guard frames.count <= 36_000 else { throw RecordingError.sizeLimit }
        try validate(Array(frames.dropFirst(savedCount)))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        var finalSize = originalSize
        do {
            try handle.seek(toOffset: originalSize)
            var index = savedCount
            repeat {
                let batch = Array(frames[index..<min(index + 100, frames.count)])
                let payload = try encoder.encode(JournalEntry(session: saved, startIndex: index, frames: batch))
                let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                var data = try encoder.encode(JournalRecord(payload: payload, sha256: digest))
                data.append(0x0A)
                guard data.count <= maximumLineBytes, finalSize + UInt64(data.count) <= maximumFileBytes else { throw RecordingError.sizeLimit }
                try handle.write(contentsOf: data)
                finalSize += UInt64(data.count)
                index += batch.count
            } while index < frames.count
            try handle.synchronize()
        } catch {
            // A failed checkpoint leaves the preceding checkpoint intact and retryable.
            try? handle.truncate(atOffset: originalSize)
            try? handle.synchronize()
            throw error
        }
        if fstat(descriptor, &attributes) == 0 { checkpoints[session.id] = (frames.count, RecordingFileStamp(attributes)) }
        summaries[filename] = nil
        return saved
    }

    func load(filename: String) throws -> LoadedRecording {
        try load(filename: filename, retainingFrames: true)
    }

    private func load(filename: String, retainingFrames: Bool) throws -> LoadedRecording {
        let url = try checkedURL(filename)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw RecordingError.invalidFile }
        guard let size = attributes[.size] as? NSNumber, size.intValue <= maximumFileBytes else { throw RecordingError.sizeLimit }
        var recording: LoadedRecording
        if url.pathExtension == "vectorlog" {
            recording = try readJournal(url, retainingFrames: retainingFrames).recording
        } else {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let archive = try decoder.decode(LegacyRecording.self, from: readLegacyData(url))
            guard archive.version == 1, archive.frames.count <= 36_000 else { throw RecordingError.corruptFile }
            try validate(archive.frames)
            recording = LoadedRecording(session: archive.session, frames: retainingFrames ? archive.frames : [])
        }
        guard UUID(uuidString: url.deletingPathExtension().lastPathComponent) == recording.session.id else { throw RecordingError.corruptFile }
        recording.session.filename = filename
        return recording
    }

    func delete(_ session: DriveSession) throws {
        guard let filename = session.filename else { return }
        try FileManager.default.removeItem(at: checkedURL(filename))
        checkpoints[session.id] = nil
        summaries[filename] = nil
    }

    func exportCSV(_ session: DriveSession, to destination: URL) throws {
        guard let filename = session.filename else { throw RecordingError.invalidFile }
        let recording = try load(filename: filename)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".OBDVektor-export-\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
        }
        try handle.write(contentsOf: Data("measured_at,frame_at,ecu,pid,custom_sensor_id,signal,value,unit,source\n".utf8))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for frame in recording.frames {
            let frameTime = formatter.string(from: frame.timestamp)
            var rows = ""
            if let measurements = frame.measurements {
                for measurement in measurements {
                    let fields = [formatter.string(from: measurement.timestamp), frameTime, measurement.ecu,
                                  String(format: "%02X", measurement.pid), measurement.customSensorID?.uuidString ?? "", measurement.name,
                                  String(measurement.value), measurement.unit, recording.session.exportSource]
                    rows += fields.map(csvField).joined(separator: ",") + "\n"
                }
            } else {
                // Older recordings retained the primary presentation values only.
                for (key, value) in frame.values.sorted(by: { $0.key < $1.key }) {
                    let metric = TelemetryMetric(rawValue: key)
                    let fields = [frameTime, frameTime, "", metric.map { String(format: "%02X", $0.pid) } ?? "",
                                  "", metric?.name ?? key, String(value), metric?.unit ?? "", recording.session.exportSource]
                    rows += fields.map(csvField).joined(separator: ",") + "\n"
                }
            }
            if !rows.isEmpty { try handle.write(contentsOf: Data(rows.utf8)) }
        }
        try handle.synchronize()
        try handle.close()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    private func readLegacyData(_ url: URL) throws -> Data {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try requireRegularFile(descriptor)
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_size <= 50_000_000 else { throw RecordingError.sizeLimit }
        return try handle.readToEnd() ?? Data()
    }

    private func readJournal(_ url: URL, retainingFrames: Bool) throws -> JournalContents {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try requireRegularFile(descriptor)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        var buffer = Data()
        var frames: [RecordedFrame] = []
        var frameCount = 0
        var peakRPM: Double?
        var peakSpeed: Double?
        var lastSample: Date?
        var session: DriveSession?
        var validBytes: UInt64 = 0
        var totalBytes = 0
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            totalBytes += chunk.count
            guard totalBytes <= maximumFileBytes else { throw RecordingError.sizeLimit }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<newline])
                let consumed = buffer.distance(from: buffer.startIndex, to: newline) + 1
                guard line.count <= maximumLineBytes else { throw RecordingError.sizeLimit }
                let record = try decoder.decode(JournalRecord.self, from: line)
                let digest = SHA256.hash(data: record.payload).map { String(format: "%02x", $0) }.joined()
                guard digest == record.sha256 else { throw RecordingError.corruptFile }
                let entry = try decoder.decode(JournalEntry.self, from: record.payload)
                guard (2...3).contains(entry.version), entry.startIndex == frameCount,
                      session == nil || session?.id == entry.session.id else { throw RecordingError.corruptFile }
                try validate(entry.frames)
                frameCount += entry.frames.count
                guard frameCount <= 36_000 else { throw RecordingError.sizeLimit }
                if retainingFrames { frames.append(contentsOf: entry.frames) }
                for frame in entry.frames {
                    if let rpm = frame.values["rpm"] { peakRPM = max(peakRPM ?? rpm, rpm) }
                    if let speed = frame.values["speed"] { peakSpeed = max(peakSpeed ?? speed, speed) }
                }
                if let last = entry.frames.last { lastSample = last.timestamp }
                session = entry.session
                validBytes += UInt64(consumed)
                buffer.removeFirst(consumed)
            }
            guard buffer.count <= maximumLineBytes else { throw RecordingError.sizeLimit }
        }
        guard var session else { throw RecordingError.corruptFile }
        session.sampleCount = frameCount
        session.peakRPM = peakRPM ?? 0
        session.peakSpeed = peakSpeed ?? 0
        if let lastSample { session.endedAt = lastSample }
        return JournalContents(recording: LoadedRecording(session: session, frames: frames), validBytes: validBytes)
    }

    private func validate(_ frames: [RecordedFrame]) throws {
        for frame in frames {
            guard frame.timestamp.timeIntervalSince1970.isFinite,
                  frame.values.values.allSatisfy(\.isFinite),
                  (frame.measurements ?? []).allSatisfy({ $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }) else { throw RecordingError.corruptFile }
        }
    }

    private func prepareDirectory() throws {
        let manager = FileManager.default
        let parent = directory.deletingLastPathComponent()
        if manager.fileExists(atPath: parent.path) {
            guard try manager.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType == .typeDirectory else { throw RecordingError.invalidFile }
        } else {
            try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if manager.fileExists(atPath: directory.path) {
            guard try manager.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw RecordingError.invalidFile }
        } else {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private func requireRegularFile(_ descriptor: Int32) throws {
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG else { throw RecordingError.invalidFile }
    }

    private func checkedURL(_ filename: String) throws -> URL {
        guard filename == URL(fileURLWithPath: filename).lastPathComponent,
              ["json", "vectorlog"].contains(URL(fileURLWithPath: filename).pathExtension),
              UUID(uuidString: URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent) != nil else { throw RecordingError.invalidFile }
        if FileManager.default.fileExists(atPath: directory.path) {
            guard try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw RecordingError.invalidFile }
        }
        return directory.appendingPathComponent(filename)
    }

    private func csvField(_ value: String) -> String {
        // Quoting handles delimiters. Prefix formula-leading text for spreadsheet applications.
        let text = ["=", "+", "-", "@", "\t", "\r"].contains(where: value.hasPrefix) && Double(value) == nil ? "'" + value : value
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}


struct RecordingPlotSample: Sendable {
    var timestamp: Date
    var value: Double
    var segment: Int
}

struct RecordingSignalStream: Sendable, Identifiable {
    var id: String { ecu }
    let ecu: String
    let samples: [RecordedMeasurement]
    let plotSamples: [RecordingPlotSample]
    let overviewSamples: [RecordingPlotSample]

    init(ecu: String, measurements: [RecordedMeasurement]) {
        self.ecu = ecu
        samples = measurements.sorted { $0.timestamp < $1.timestamp }
        let intervals = zip(samples, samples.dropFirst()).map { $1.timestamp.timeIntervalSince($0.timestamp) }.filter { $0 > 0 }.sorted()
        let typical = intervals.isEmpty ? 1 : intervals[intervals.count / 2]
        let gapLimit = max(typical * 4, 5)
        var segment = 0
        var previous: Date?
        var points: [RecordingPlotSample] = []
        points.reserveCapacity(samples.count)
        for sample in samples {
            if let previous, sample.timestamp.timeIntervalSince(previous) > gapLimit { segment += 1 }
            points.append(RecordingPlotSample(timestamp: sample.timestamp, value: sample.value, segment: segment))
            previous = sample.timestamp
        }
        plotSamples = points
        overviewSamples = Self.downsample(points[...], maximumPoints: 900)
    }

    func latest(at date: Date) -> RecordedMeasurement? {
        let index = upperBound(date)
        return index > 0 ? samples[index - 1] : nil
    }

    func points(in domain: ClosedRange<Date>, fullSession: Bool) -> [RecordingPlotSample] {
        if fullSession { return overviewSamples }
        let lower = max(0, upperBound(domain.lowerBound) - 1)
        let upper = min(samples.count, upperBound(domain.upperBound) + 1)
        guard lower < upper else { return [] }
        return Self.downsample(plotSamples[lower..<upper], maximumPoints: 900)
    }

    private func upperBound(_ date: Date) -> Int {
        var low = 0
        var high = samples.count
        while low < high {
            let middle = low + (high - low) / 2
            if samples[middle].timestamp <= date { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Every chart vertex is an original measurement. Buckets retain extrema in time order.
    private static func downsample(_ points: ArraySlice<RecordingPlotSample>, maximumPoints: Int) -> [RecordingPlotSample] {
        guard points.count > maximumPoints else { return Array(points) }
        let bucketCount = (maximumPoints - 2) / 2
        let bucketWidth = Double(points.count - 2) / Double(bucketCount)
        var result: [RecordingPlotSample] = [points.first!]
        result.reserveCapacity(maximumPoints)
        for bucket in 0..<bucketCount {
            let lower = points.startIndex + 1 + Int(Double(bucket) * bucketWidth)
            let upper = min(points.endIndex - 1, points.startIndex + 1 + Int(Double(bucket + 1) * bucketWidth))
            guard lower < upper else { continue }
            var minimum = lower
            var maximum = lower
            for index in lower..<upper {
                if points[index].value < points[minimum].value { minimum = index }
                if points[index].value > points[maximum].value { maximum = index }
            }
            result.append(points[min(minimum, maximum)])
            if minimum != maximum { result.append(points[max(minimum, maximum)]) }
        }
        result.append(points.last!)
        return result
    }
}

/// Unit revisions remain separate channels even when a custom definition keeps its stable UUID.
struct RecordingSignalID: Hashable, Sendable {
    var customSensorID: UUID?
    var pid: UInt8
    var unit: String
    var standardMetric: TelemetryMetric? { customSensorID == nil ? TelemetryMetric(pid: pid) : nil }
    func displayUnit(in language: AppLanguage) -> String {
        guard let definition = standardMetric?.definition, definition.unit == unit else { return unit }
        return definition.unit(in: language)
    }
    var rawValue: String { "\(customSensorID?.uuidString ?? "standard"):\(String(format: "%02X", pid)):\(unit)" }
}

struct RecordingSignal: Sendable, Identifiable {
    var id: RecordingSignalID { RecordingSignalID(customSensorID: customSensorID, pid: pid, unit: unit) }
    var pid: UInt8
    var customSensorID: UUID?
    var name: String
    var unit: String
    var streams: [RecordingSignalStream]
    var sampleCount: Int { streams.reduce(0) { $0 + $1.samples.count } }
    var standardMetric: TelemetryMetric? { id.standardMetric }
    var displayName: String { standardMetric?.name ?? name }
    var pickerTitle: String {
        guard let customSensorID else { return displayName }
        return [name, unit, String(customSensorID.uuidString.prefix(8))].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct RecordingReviewData: Sendable {
    var recording: LoadedRecording
    var signals: [RecordingSignal]
    var sampleCount: Int
}

extension RecordingArchive {
    func review(filename: String) throws -> RecordingReviewData {
        let recording = try load(filename: filename)
        var sources: [RecordingSignalID: [String: [RecordedMeasurement]]] = [:]
        var count = 0
        for frame in recording.frames {
            if let measurements = frame.measurements {
                for measurement in measurements {
                    sources[measurement.channelID, default: [:]][measurement.ecu, default: []].append(measurement)
                    count += 1
                }
            } else {
                for (key, value) in frame.values {
                    guard let metric = TelemetryMetric(rawValue: key) else { continue }
                    let measurement = RecordedMeasurement(pid: metric.pid, name: metric.name, value: value,
                                                          unit: metric.definition.unit, ecu: "Primary", timestamp: frame.timestamp)
                    sources[measurement.channelID, default: [:]]["Primary", default: []].append(measurement)
                    count += 1
                }
            }
        }
        let signals = sources.compactMap { channel, source -> RecordingSignal? in
            guard let first = source.values.first?.first else { return nil }
            let streams = source.keys.sorted().compactMap { ecu -> RecordingSignalStream? in
                guard let measurements = source[ecu] else { return nil }
                return RecordingSignalStream(ecu: ecu, measurements: measurements)
            }
            return RecordingSignal(pid: channel.pid, customSensorID: channel.customSensorID,
                                   name: first.name, unit: channel.unit, streams: streams)
        }.sorted { left, right in
            if (left.customSensorID == nil) != (right.customSensorID == nil) { return left.customSensorID == nil }
            if left.pid != right.pid { return left.pid < right.pid }
            return left.id.rawValue < right.id.rawValue
        }
        return RecordingReviewData(recording: recording, signals: signals, sampleCount: count)
    }
}
