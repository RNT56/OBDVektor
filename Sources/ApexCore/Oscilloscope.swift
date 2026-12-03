import Foundation

func scopeText(_ key: String) -> String { L10n.text(key, table: "Oscilloscope") }
func scopeFormat(_ key: String, _ arguments: CVarArg...) -> String {
  String(format: scopeText(key), locale: L10n.locale, arguments: arguments)
}

public enum ScopeError: LocalizedError, Equatable, Sendable {
  case unrecognizedFile
  case noSamples
  case noTimeAxis
  case tooLarge
  case timedOut
  case truncatedBlock(expected: Int, received: Int)
  case malformedResponse
  case unsupportedModel(String)
  case prohibitedCommand
  case noActiveChannel
  case invalidEndpoint
  case damagedCapture

  public var errorDescription: String? {
    switch self {
    case .unrecognizedFile: scopeText("This file is not a readable oscilloscope export. Export the trace as CSV and try again.")
    case .noSamples: scopeText("The file contains no samples.")
    case .noTimeAxis: scopeText("The time column of this file does not increase, so no time axis can be derived.")
    case .tooLarge: scopeText("The capture is too large to import. Export a shorter time range.")
    case .timedOut: scopeText("The oscilloscope did not answer in time. Check the address and that remote control (LXI/SCPI) is enabled.")
    case .truncatedBlock(let expected, let received):
      scopeFormat("The oscilloscope stopped sending mid-transfer (%d of %d bytes). Try the capture again.", received, expected)
    case .malformedResponse: scopeText("The oscilloscope sent an answer that could not be understood.")
    case .unsupportedModel(let model): scopeFormat("This instrument is not supported for live capture: %@. Import a CSV export instead.", model)
    case .prohibitedCommand: scopeText("This command is outside the oscilloscope query list.")
    case .noActiveChannel: scopeText("No channel is switched on at the oscilloscope.")
    case .invalidEndpoint: scopeText("Enter the oscilloscope's host name or IP address and a port between 1 and 65535.")
    case .damagedCapture: scopeText("The saved capture is damaged and cannot be opened.")
    }
  }
}

/// One analog trace. Samples are evenly spaced; `startTime` is the time of the first sample
/// relative to the trigger, in seconds.
public struct WaveformChannel: Codable, Sendable, Equatable {
  public var name: String
  public var unit: String
  public var sampleInterval: Double
  public var startTime: Double
  public var samples: [Float]
  /// Source samples per stored min/max pair. 1 means the samples are the original ones.
  /// Above 1 the samples alternate between each bucket's two extremes, so the envelope is exact
  /// but edge timing is not; time measurements are withheld for such channels.
  public var decimation: Int
  /// Samples the instrument marked as over-range. They are stored at the nearest measured extreme.
  public var overRangeCount: Int

  public init(name: String, unit: String, sampleInterval: Double, startTime: Double = 0, samples: [Float],
              decimation: Int = 1, overRangeCount: Int = 0) {
    self.name = name
    self.unit = unit
    self.sampleInterval = sampleInterval
    self.startTime = startTime
    self.samples = samples
    self.decimation = max(decimation, 1)
    self.overRangeCount = overRangeCount
  }

  public var duration: Double { sampleInterval * Double(max(samples.count - 1, 0)) }
  public var endTime: Double { startTime + duration }
  public func time(at index: Int) -> Double { startTime + Double(index) * sampleInterval }

  /// The sample range whose times fall inside the closed interval. Empty when they do not overlap.
  public func indexRange(from: Double, to: Double) -> Range<Int> {
    guard sampleInterval > 0, !samples.isEmpty, from <= to else { return 0..<0 }
    let low = ((from - startTime) / sampleInterval).rounded(.up)
    let high = ((to - startTime) / sampleInterval).rounded(.down)
    guard high >= 0, low <= Double(samples.count - 1), low <= high else { return 0..<0 }
    return Int(max(low, 0))..<(Int(min(high, Double(samples.count - 1))) + 1)
  }

  /// Keeps memory and drawing cost bounded for deep-memory captures without losing glitches:
  /// every bucket contributes its minimum and maximum in the order they occurred.
  public func bounded(to limit: Int = Waveform.maximumSamplesPerChannel) -> WaveformChannel {
    guard samples.count > max(limit, 2) else { return self }
    let pairs = max(limit / 2, 1)
    let factor = (samples.count + pairs - 1) / pairs
    var reduced: [Float] = []
    reduced.reserveCapacity(pairs * 2)
    samples.withUnsafeBufferPointer { buffer in
      var start = 0
      while start < buffer.count {
        let end = min(start + factor, buffer.count)
        var low = buffer[start], high = buffer[start], lowIndex = start, highIndex = start
        for index in start..<end {
          let value = buffer[index]
          if value < low { low = value; lowIndex = index }
          if value > high { high = value; highIndex = index }
        }
        if lowIndex <= highIndex { reduced.append(low); reduced.append(high) } else { reduced.append(high); reduced.append(low) }
        start = end
      }
    }
    var copy = self
    copy.samples = reduced
    copy.sampleInterval = sampleInterval * Double(factor) / 2
    copy.decimation = decimation * factor
    return copy
  }
}

public struct Waveform: Codable, Sendable, Equatable, Identifiable {
  public static let maximumSamplesPerChannel = 2_000_000
  public static let maximumChannels = 16

  public var id: UUID
  public var title: String
  public var channels: [WaveformChannel]
  /// Where the trace came from: a file name and dialect, or the instrument's identification.
  public var source: String
  public var capturedAt: Date
  public var notes: String

  public init(id: UUID = UUID(), title: String, channels: [WaveformChannel], source: String,
              capturedAt: Date = Date(), notes: String = "") {
    self.id = id
    self.title = title
    self.channels = channels
    self.source = source
    self.capturedAt = capturedAt
    self.notes = notes
  }

  public var startTime: Double { channels.map(\.startTime).min() ?? 0 }
  public var endTime: Double { channels.map(\.endTime).max() ?? 0 }
}

/// Min/max reduction for drawing: one bucket per pixel column keeps every spike visible at any zoom.
public struct WaveformEnvelope: Sendable, Equatable {
  public var minimum: [Float]
  public var maximum: [Float]
  /// Index of the first sample covered, and how many samples each bucket spans.
  public var firstIndex: Int
  public var samplesPerBucket: Double

  public var count: Int { minimum.count }
}

public enum WaveformDecimator {
  public static func envelope(_ samples: [Float], range: Range<Int>? = nil, buckets: Int) -> WaveformEnvelope {
    let range = (range ?? 0..<samples.count).clamped(to: 0..<samples.count)
    guard !range.isEmpty, buckets > 0 else { return .init(minimum: [], maximum: [], firstIndex: range.lowerBound, samplesPerBucket: 1) }
    if range.count <= buckets {
      let slice = Array(samples[range])
      return .init(minimum: slice, maximum: slice, firstIndex: range.lowerBound, samplesPerBucket: 1)
    }
    var minimum = [Float](repeating: 0, count: buckets)
    var maximum = [Float](repeating: 0, count: buckets)
    let count = range.count
    samples.withUnsafeBufferPointer { buffer in
      for bucket in 0..<buckets {
        // Integer bucket edges: every sample lands in exactly one bucket.
        let start = range.lowerBound + bucket * count / buckets
        let end = range.lowerBound + (bucket + 1) * count / buckets
        var low = buffer[start], high = low
        var index = start + 1
        while index < end {
          let value = buffer[index]
          if value < low { low = value }
          if value > high { high = value }
          index += 1
        }
        minimum[bucket] = low
        maximum[bucket] = high
      }
    }
    return .init(minimum: minimum, maximum: maximum, firstIndex: range.lowerBound, samplesPerBucket: Double(count) / Double(buckets))
  }
}

public struct WaveformMeasurements: Sendable, Equatable {
  public var sampleCount: Int
  public var minimum: Double
  public var maximum: Double
  public var peakToPeak: Double { maximum - minimum }
  public var mean: Double
  public var rms: Double
  /// Time measurements need at least one full cycle (frequency, period, duty cycle), one complete
  /// high pulse (pulse width) or one rising edge (rise time); nil when the range holds less.
  public var frequency: Double?
  public var period: Double?
  /// High time over period, 0...1.
  public var dutyCycle: Double?
  public var pulseWidth: Double?
  /// 10 % to 90 % of the amplitude.
  public var riseTime: Double?
}

extension WaveformChannel {
  /// Measurements between two times (the cursors), in either order.
  public func measurements(from: Double, to: Double) -> WaveformMeasurements? {
    measurements(in: indexRange(from: min(from, to), to: max(from, to)))
  }

  public func measurements(in requested: Range<Int>? = nil) -> WaveformMeasurements? {
    let range = (requested ?? 0..<samples.count).clamped(to: 0..<samples.count)
    guard !range.isEmpty else { return nil }
    var low = Double(samples[range.lowerBound]), high = low, sum = 0.0, squares = 0.0
    samples.withUnsafeBufferPointer { buffer in
      for index in range {
        let value = Double(buffer[index])
        if value < low { low = value }
        if value > high { high = value }
        sum += value
        squares += value * value
      }
    }
    let count = Double(range.count)
    var result = WaveformMeasurements(sampleCount: range.count, minimum: low, maximum: high,
                                      mean: sum / count, rms: (squares / count).squareRoot())
    let span = high - low
    guard decimation == 1, sampleInterval > 0, range.count >= 3, span > 0, span.isFinite else { return result }

    // Hysteresis of 10 % of the amplitude around the middle level: noise on a slow edge
    // must travel the whole band before it counts as another edge.
    let middle = (low + high) / 2, upper = middle + span * 0.1, lower = middle - span * 0.1
    var rising: [Double] = [], falling: [Double] = [], risingIndices: [Int] = []
    samples.withUnsafeBufferPointer { buffer in
      var state = 0  // -1 below the band, +1 above it, 0 until the signal first leaves it
      var candidate: Double?
      var candidateIndex = range.lowerBound
      var previous = Double(buffer[range.lowerBound])
      if previous >= upper { state = 1 } else if previous <= lower { state = -1 }
      for index in (range.lowerBound + 1)..<range.upperBound {
        let value = Double(buffer[index])
        if (previous < middle) != (value < middle) {
          candidate = Double(index - 1) + (middle - previous) / (value - previous)
          candidateIndex = index
        }
        if value >= upper, state <= 0 {
          if state < 0, let candidate { rising.append(candidate); risingIndices.append(candidateIndex) }
          state = 1
          candidate = nil
        } else if value <= lower, state >= 0 {
          if state > 0, let candidate { falling.append(candidate) }
          state = -1
          candidate = nil
        }
        previous = value
      }
    }

    if rising.count >= 2, let first = rising.first, let last = rising.last, last > first {
      let period = (last - first) / Double(rising.count - 1) * sampleInterval
      result.period = period
      result.frequency = 1 / period
    }
    // Pair each rising edge with the falling edge that follows it.
    var highTime = 0.0, pulses = 0, cycleTime = 0.0, cycleHigh = 0.0, next = 0
    for (index, rise) in rising.enumerated() {
      while next < falling.count, falling[next] <= rise { next += 1 }
      guard next < falling.count else { break }
      let width = falling[next] - rise
      if index + 1 < rising.count {
        guard falling[next] < rising[index + 1] else { continue }
        cycleTime += rising[index + 1] - rise
        cycleHigh += width
      }
      highTime += width
      pulses += 1
    }
    if pulses > 0 { result.pulseWidth = highTime / Double(pulses) * sampleInterval }
    if cycleTime > 0 { result.dutyCycle = cycleHigh / cycleTime }

    let tenth = low + span * 0.1, ninetieth = low + span * 0.9
    var riseSum = 0.0, rises = 0
    samples.withUnsafeBufferPointer { buffer in
      // A bounded number of edges is plenty for an average and keeps long captures fast.
      for crossing in risingIndices.prefix(256) {
        var start = crossing
        while start > range.lowerBound, Double(buffer[start]) > tenth { start -= 1 }
        var end = crossing
        while end < range.upperBound - 1, Double(buffer[end]) < ninetieth { end += 1 }
        guard Double(buffer[start]) <= tenth, Double(buffer[end]) >= ninetieth, end > start else { continue }
        func interpolate(_ index: Int, _ level: Double) -> Double {
          let a = Double(buffer[index]), b = Double(buffer[index + 1])
          return b == a ? Double(index) : Double(index) + (level - a) / (b - a)
        }
        let duration = interpolate(end - 1, ninetieth) - interpolate(start, tenth)
        if duration > 0 { riseSum += duration; rises += 1 }
      }
    }
    if rises > 0 { result.riseTime = riseSum / Double(rises) * sampleInterval }
    return result
  }
}

public enum WaveformFormat {
  /// Engineering notation with an SI prefix, e.g. 0.00125 s as "1,25 ms".
  public static func engineering(_ value: Double, unit: String, digits: Int = 3) -> String {
    guard value.isFinite else { return "–" }
    let prefixes: [(Double, String)] = [(1e9, "G"), (1e6, "M"), (1e3, "k"), (1, ""), (1e-3, "m"), (1e-6, "µ"), (1e-9, "n"), (1e-12, "p")]
    let magnitude = abs(value)
    let (scale, prefix) = magnitude == 0 ? (1, "") : (prefixes.first { magnitude >= $0.0 * 0.9995 } ?? (1e-12, "p"))
    let number = (value / scale).formatted(.number.precision(.significantDigits(digits)).locale(L10n.locale))
    return unit.isEmpty && prefix.isEmpty ? number : "\(number) \(prefix)\(unit)"
  }

  public static func percent(_ fraction: Double) -> String {
    "\(L10n.number(fraction * 100, decimals: 1)) %"
  }
}
