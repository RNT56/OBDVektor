import Foundation

/// Everything about a stored capture except the samples; enough to list captures without loading them.
public struct WaveformSummary: Codable, Sendable, Equatable, Identifiable {
  public struct Channel: Codable, Sendable, Equatable {
    public var name: String
    public var unit: String
    public var sampleInterval: Double
    public var startTime: Double
    public var sampleCount: Int
    public var decimation: Int
    public var overRangeCount: Int
  }

  public var id: UUID
  public var title: String
  public var source: String
  public var capturedAt: Date
  public var notes: String
  public var channels: [Channel]

  public init(_ waveform: Waveform) {
    id = waveform.id
    title = waveform.title
    source = waveform.source
    capturedAt = waveform.capturedAt
    notes = waveform.notes
    channels = waveform.channels.map {
      .init(name: $0.name, unit: $0.unit, sampleInterval: $0.sampleInterval, startTime: $0.startTime,
            sampleCount: $0.samples.count, decimation: $0.decimation, overRangeCount: $0.overRangeCount)
    }
  }
}

/// One file per capture: "VSCP", a version byte, the JSON header length (UInt32 LE), the header,
/// then each channel's samples as little-endian Float32. A million samples cost 4 MB instead of
/// the tens of megabytes JSON numbers would.
public actor WaveformStore {
  private static let magic: [UInt8] = [0x56, 0x53, 0x43, 0x50, 1]
  private static let maximumHeader = 1024 * 1024
  private static let fileExtension = "vscope"

  public let directory: URL

  public init(directory: URL) { self.directory = directory }

  public func save(_ waveform: Waveform) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let header = try encoder.encode(WaveformSummary(waveform))
    guard header.count <= Self.maximumHeader else { throw ScopeError.tooLarge }
    var data = Data(Self.magic)
    withUnsafeBytes(of: UInt32(header.count).littleEndian) { data.append(contentsOf: $0) }
    data.append(header)
    for channel in waveform.channels {
      // Every Mac this app runs on is little-endian, so the in-memory layout is the file layout.
      channel.samples.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    try data.write(to: url(waveform.id), options: .atomic)
  }

  /// Stored captures, newest first. Files that cannot be read are left out rather than failing the list.
  public func list() -> [WaveformSummary] {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == Self.fileExtension }
      .compactMap { try? summary(at: $0).0 }
      .sorted { $0.capturedAt > $1.capturedAt }
  }

  public func load(_ id: UUID) throws -> Waveform {
    let (summary, offset) = try summary(at: url(id))
    let data = try Data(contentsOf: url(id), options: .mappedIfSafe)
    let total = summary.channels.reduce(0) { $0 + $1.sampleCount }
    guard summary.channels.count <= Waveform.maximumChannels,
          summary.channels.allSatisfy({ $0.sampleCount >= 0 && $0.sampleCount <= 2 * Waveform.maximumSamplesPerChannel }),
          data.count == offset + total * MemoryLayout<Float>.size
    else { throw ScopeError.damagedCapture }
    var position = offset
    let channels = summary.channels.map { channel in
      var samples = [Float](repeating: 0, count: channel.sampleCount)
      let bytes = channel.sampleCount * MemoryLayout<Float>.size
      samples.withUnsafeMutableBytes { target in
        data.withUnsafeBytes { target.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[position..<(position + bytes)])) }
      }
      position += bytes
      return WaveformChannel(name: channel.name, unit: channel.unit, sampleInterval: channel.sampleInterval,
                             startTime: channel.startTime, samples: samples, decimation: channel.decimation,
                             overRangeCount: channel.overRangeCount)
    }
    return Waveform(id: summary.id, title: summary.title, channels: channels, source: summary.source,
                    capturedAt: summary.capturedAt, notes: summary.notes)
  }

  public func delete(_ id: UUID) throws {
    try FileManager.default.removeItem(at: url(id))
  }

  private func url(_ id: UUID) -> URL {
    directory.appendingPathComponent(id.uuidString).appendingPathExtension(Self.fileExtension)
  }

  /// The header and the offset of the first sample byte.
  private func summary(at url: URL) throws -> (WaveformSummary, Int) {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let prefix = Self.magic.count + 4
    guard let start = try handle.read(upToCount: prefix), start.count == prefix, Array(start.prefix(Self.magic.count)) == Self.magic
    else { throw ScopeError.damagedCapture }
    let length = start.suffix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    guard length > 0, length <= Self.maximumHeader, let header = try handle.read(upToCount: length), header.count == length
    else { throw ScopeError.damagedCapture }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let summary = try? decoder.decode(WaveformSummary.self, from: header),
          // The file name is the identity; a header that disagrees was not written by this store.
          url.deletingPathExtension().lastPathComponent == summary.id.uuidString
    else { throw ScopeError.damagedCapture }
    return (summary, prefix + length)
  }
}
