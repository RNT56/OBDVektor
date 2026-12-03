import XCTest
@testable import ApexCore

final class OscilloscopeTests: XCTestCase {
  // MARK: File import

  func testPicoScopeExportWithOverRangeMarkers() throws {
    let csv = "Time,Channel A,Channel B\n(ms),(V),(mV)\n\n-1.00000000,0.5,100\n-0.50000000,1.5,∞\n0.00000000,2.5,-∞\n0.50000000,1.0,-50\n"
    let data = Data(csv.utf8)
    XCTAssertEqual(WaveformImporter.detect(data), .picoScope)
    let waveform = try WaveformImporter.parse(data, name: "crank.csv")
    XCTAssertEqual(waveform.title, "crank")
    XCTAssertEqual(waveform.channels.map(\.name), ["Channel A", "Channel B"])
    XCTAssertEqual(waveform.channels.map(\.unit), ["V", "mV"])
    XCTAssertEqual(waveform.channels[0].samples, [0.5, 1.5, 2.5, 1.0])
    XCTAssertEqual(waveform.channels[0].sampleInterval, 0.5e-3, accuracy: 1e-12)
    XCTAssertEqual(waveform.channels[0].startTime, -1e-3, accuracy: 1e-12)
    // Over-range samples sit at the measured extremes and are counted.
    XCTAssertEqual(waveform.channels[1].samples, [100, 100, -50, -50])
    XCTAssertEqual(waveform.channels[1].overRangeCount, 2)
    XCTAssertEqual(waveform.channels[0].overRangeCount, 0)
  }

  func testGermanPicoScopeExportWithDecimalComma() throws {
    let csv = "\u{FEFF}Zeit;Kanal A\r\n(µs);(V)\r\n\r\n0,00000000;-0,25000000\r\n2,50000000;1,75000000\r\n5,00000000;12,5\r\n"
    let data = Data(csv.utf8)
    XCTAssertEqual(WaveformImporter.detect(data), .picoScope)
    let channel = try XCTUnwrap(WaveformImporter.parse(data, name: "injektor.csv").channels.first)
    XCTAssertEqual(channel.name, "Kanal A")
    XCTAssertEqual(channel.samples, [-0.25, 1.75, 12.5])
    XCTAssertEqual(channel.sampleInterval, 2.5e-6, accuracy: 1e-15)
    // The same file saved in an 8-bit code page loses the "µ" but not the time base.
    var latin = Data("Zeit;Kanal A\r\n(".utf8)
    latin.append(0xB5)
    latin.append(Data("s);(V)\r\n\r\n0,0;1,0\r\n2,5;2,0\r\n".utf8))
    XCTAssertEqual(try WaveformImporter.parse(latin, name: "a.csv").channels[0].sampleInterval, 2.5e-6, accuracy: 1e-15)
  }

  func testGenericTables() throws {
    let headed = Data("Time (ms),Lambda [V],CAN-H\n0,0.1,2.5\n1,0.8,3.5\n2,0.2,2.5\n".utf8)
    XCTAssertEqual(WaveformImporter.detect(headed), .generic)
    let first = try WaveformImporter.parse(headed, name: "lambda.csv")
    XCTAssertEqual(first.channels.map(\.name), ["Lambda", "CAN-H"])
    XCTAssertEqual(first.channels.map(\.unit), ["V", ""])
    XCTAssertEqual(first.channels[0].sampleInterval, 1e-3, accuracy: 1e-12)
    XCTAssertEqual(first.channels[1].samples, [2.5, 3.5, 2.5])

    // Tab separated, no header, decimal comma, exponent, a gap and a stray footer line.
    let bare = Data("0,0\t1,5\t-2e-1\n0,5\t\t3\n1,0\t2,5\t4\nEnd of file\n".utf8)
    XCTAssertEqual(WaveformImporter.detect(bare), .generic)
    let second = try WaveformImporter.parse(bare, name: "x.tsv")
    XCTAssertEqual(second.channels.count, 2)
    XCTAssertEqual(second.channels[0].samples, [1.5, 1.5, 2.5])  // the gap repeats the previous sample
    XCTAssertEqual(second.channels[1].samples, [-0.2, 3, 4])
    XCTAssertEqual(second.channels[0].sampleInterval, 0.5, accuracy: 1e-12)
    XCTAssertFalse(second.channels[0].name.isEmpty)

    let spaced = Data("0.0   1.0\n0.1   2.0\n0.2   3.0\n".utf8)
    XCTAssertEqual(try WaveformImporter.parse(spaced, name: "s.txt").channels[0].samples, [1, 2, 3])
  }

  func testRigolExports() throws {
    let sequence = Data("X,CH1,CH2,Start,Increment,\nSequence,Volt,Ampere,-6.000000e-03,1.000000e-05\n0,1.60e-01,2.00e+00,\n1,2.40e-01,2.10e+00,\n2,3.20e-01,2.20e+00,\n".utf8)
    XCTAssertEqual(WaveformImporter.detect(sequence), .rigol)
    let first = try WaveformImporter.parse(sequence, name: "NewFile1.csv")
    XCTAssertEqual(first.channels.map(\.name), ["CH1", "CH2"])
    XCTAssertEqual(first.channels.map(\.unit), ["V", "A"])
    XCTAssertEqual(first.channels[0].samples, [0.16, 0.24, 0.32])
    XCTAssertEqual(first.channels[0].startTime, -6e-3, accuracy: 1e-12)
    XCTAssertEqual(first.channels[0].sampleInterval, 1e-5, accuracy: 1e-15)
    XCTAssertTrue(first.source.contains("Rigol"))

    let timed = Data("Time(s),CH1(V),t0 = -2.000000e-03s, tInc = 4.000000e-06,\n-2.000000e-03,1.0,,\n-1.996000e-03,2.0,,\n-1.992000e-03,3.0,,\n".utf8)
    XCTAssertEqual(WaveformImporter.detect(timed), .rigol)
    let second = try WaveformImporter.parse(timed, name: "NewFile2.csv")
    XCTAssertEqual(second.channels.map(\.name), ["CH1"])
    XCTAssertEqual(second.channels[0].unit, "V")
    XCTAssertEqual(second.channels[0].samples, [1, 2, 3])
    XCTAssertEqual(second.channels[0].startTime, -2e-3, accuracy: 1e-12)
    XCTAssertEqual(second.channels[0].sampleInterval, 4e-6, accuracy: 1e-15)
  }

  func testSiglentExport() throws {
    let csv = """
      Record Length,Analog:4,
      Sample Interval,Analog:2.000000E-08,
      Vertical Units,CH1:V,CH2:A,
      Vertical Scale,CH1:1.00,CH2:0.50,
      Vertical Offset,CH1:0.00000,CH2:0.00000,
      Horizontal Units,s,
      Horizontal Scale,1.00E-03,
      Model Number,SDS1202X-E,
      Serial Number,SDS0000000000,
      Software Version,8.2.6,
      Source,CH1,CH2,
      Second,Volt,Ampere,
      -0.00000004,0.04000,1.5,
      -0.00000002,0.08000,1.6,
      0.00000000,0.12000,1.7,
      0.00000002,0.16000,1.8,

      """
    let data = Data(csv.utf8)
    XCTAssertEqual(WaveformImporter.detect(data), .siglent)
    let waveform = try WaveformImporter.parse(data, name: "SDS00001.csv")
    XCTAssertEqual(waveform.channels.map(\.name), ["CH1", "CH2"])
    XCTAssertEqual(waveform.channels.map(\.unit), ["V", "A"])
    XCTAssertEqual(waveform.channels[1].samples, [1.5, 1.6, 1.7, 1.8])
    XCTAssertEqual(waveform.channels[0].sampleInterval, 2e-8, accuracy: 1e-18)
    XCTAssertEqual(waveform.channels[0].startTime, -4e-8, accuracy: 1e-18)
    XCTAssertTrue(waveform.source.contains("SDS1202X-E"))
  }

  func testGarbageIsRejectedWithLocalizedErrors() {
    func error(_ data: Data) -> ScopeError? {
      do { _ = try WaveformImporter.parse(data, name: "x.csv"); return nil } catch { return error as? ScopeError }
    }
    XCTAssertEqual(error(Data()), .unrecognizedFile)
    XCTAssertEqual(error(Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })), .unrecognizedFile)
    XCTAssertEqual(error(Data("Dear customer,\nyour invoice is attached.\nKind regards\n".utf8)), .unrecognizedFile)
    XCTAssertEqual(error(Data("1\n2\n3\n".utf8)), .unrecognizedFile)  // a single column has no time axis
    XCTAssertEqual(error(Data("Time,V\n0,1\n".utf8)), .noSamples)
    XCTAssertEqual(error(Data("0,1\n0,2\n0,3\n".utf8)), .noTimeAxis)
    let prose = "0,1\n" + String(repeating: "this is, not a number\n", count: 40)
    XCTAssertEqual(error(Data(prose.utf8)), .unrecognizedFile)
    XCTAssertNil(WaveformImporter.detect(Data([0, 1, 2, 3])))

    // Every error has natural text in both languages.
    let all: [ScopeError] = [.unrecognizedFile, .noSamples, .noTimeAxis, .tooLarge, .timedOut, .malformedResponse,
                             .prohibitedCommand, .noActiveChannel, .invalidEndpoint, .damagedCapture,
                             .truncatedBlock(expected: 2, received: 1), .unsupportedModel("X")]
    for error in all { XCTAssertFalse((error.errorDescription ?? "").isEmpty) }
    let key = "The file contains no samples."
    XCTAssertEqual(L10n.text(key, table: "Oscilloscope", language: .english), key)
    XCTAssertEqual(L10n.text(key, table: "Oscilloscope", language: .german), "Die Datei enthält keine Messwerte.")
  }

  func testDeepCapturesAreReducedToAnEnvelope() {
    var samples = (0..<100_000).map { Float(sin(Double($0) / 500)) }
    samples[40_321] = 9
    samples[77_007] = -7
    let channel = WaveformChannel(name: "A", unit: "V", sampleInterval: 1e-6, samples: samples)
    let reduced = channel.bounded(to: 1000)
    XCTAssertLessThanOrEqual(reduced.samples.count, 1000)
    XCTAssertGreaterThan(reduced.decimation, 1)
    XCTAssertEqual(reduced.samples.max(), 9)
    XCTAssertEqual(reduced.samples.min(), -7)
    XCTAssertEqual(reduced.duration, channel.duration, accuracy: channel.duration * 0.01)
    // Each stored pair is the exact envelope of its bucket.
    let factor = reduced.decimation
    for pair in stride(from: 0, to: reduced.samples.count, by: 2) {
      let bucket = samples[(pair / 2 * factor)..<min((pair / 2 + 1) * factor, samples.count)]
      XCTAssertEqual(min(reduced.samples[pair], reduced.samples[pair + 1]), bucket.min())
      XCTAssertEqual(max(reduced.samples[pair], reduced.samples[pair + 1]), bucket.max())
    }
    XCTAssertEqual(channel.bounded(to: 200_000), channel)
    // Edge timing is gone, so time measurements are withheld rather than invented.
    XCTAssertNil(reduced.measurements()?.frequency)
    XCTAssertEqual(reduced.measurements()?.maximum, 9)
  }

  // MARK: Measurements

  private func channel(rate: Double, seconds: Double, _ value: (Double) -> Double) -> WaveformChannel {
    let count = Int((rate * seconds).rounded())
    return WaveformChannel(name: "A", unit: "V", sampleInterval: 1 / rate, startTime: 0,
                           samples: (0..<count).map { Float(value(Double($0) / rate)) })
  }

  func testSineMeasurements() throws {
    let sine = channel(rate: 1_000_000, seconds: 0.01) { 0.5 + 2 * sin(2 * .pi * 1000 * $0 + 0.3) }
    let result = try XCTUnwrap(sine.measurements())
    XCTAssertEqual(result.sampleCount, 10_000)
    XCTAssertEqual(result.minimum, -1.5, accuracy: 0.001)
    XCTAssertEqual(result.maximum, 2.5, accuracy: 0.001)
    XCTAssertEqual(result.peakToPeak, 4, accuracy: 0.002)
    XCTAssertEqual(result.mean, 0.5, accuracy: 0.001)
    XCTAssertEqual(result.rms, (0.25 + 2.0).squareRoot(), accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(result.frequency), 1000, accuracy: 0.5)
    XCTAssertEqual(try XCTUnwrap(result.period), 1e-3, accuracy: 1e-6)
    XCTAssertEqual(try XCTUnwrap(result.dutyCycle), 0.5, accuracy: 0.002)
    XCTAssertEqual(try XCTUnwrap(result.pulseWidth), 0.5e-3, accuracy: 2e-6)
    // 10 % to 90 % of a sine spans 2·asin(0.8) of its phase.
    XCTAssertEqual(try XCTUnwrap(result.riseTime), 2 * asin(0.8) / (2 * .pi) * 1e-3, accuracy: 3e-6)
  }

  func testSquareAndPWMMeasurements() throws {
    let square = channel(rate: 100_000, seconds: 0.2) { ($0 * 50).truncatingRemainder(dividingBy: 1) < 0.5 ? 5 : 0 }
    let first = try XCTUnwrap(square.measurements())
    XCTAssertEqual(first.minimum, 0)
    XCTAssertEqual(first.maximum, 5)
    XCTAssertEqual(first.mean, 2.5, accuracy: 0.01)
    XCTAssertEqual(first.rms, 5 / 2.0.squareRoot(), accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(first.frequency), 50, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(first.dutyCycle), 0.5, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(first.pulseWidth), 0.01, accuracy: 2e-5)
    XCTAssertLessThanOrEqual(try XCTUnwrap(first.riseTime), 1e-5)  // an ideal edge is under one sample

    // 200 Hz, 25 % duty, 12 V.
    let pwm = channel(rate: 1_000_000, seconds: 0.05) { ($0 * 200).truncatingRemainder(dividingBy: 1) < 0.25 ? 12 : 0 }
    let second = try XCTUnwrap(pwm.measurements())
    XCTAssertEqual(try XCTUnwrap(second.frequency), 200, accuracy: 0.01)
    XCTAssertEqual(try XCTUnwrap(second.period), 5e-3, accuracy: 1e-6)
    XCTAssertEqual(try XCTUnwrap(second.dutyCycle), 0.25, accuracy: 0.0005)
    XCTAssertEqual(try XCTUnwrap(second.pulseWidth), 1.25e-3, accuracy: 2e-6)
    XCTAssertEqual(second.mean, 3, accuracy: 0.01)

    // A trapezoid with a 1 ms ramp: 10 % to 90 % takes 0.8 ms.
    let ramp = channel(rate: 1_000_000, seconds: 0.04) { time in
      let phase = (time * 100).truncatingRemainder(dividingBy: 1) * 10e-3
      return phase < 2e-3 ? 0 : phase < 3e-3 ? (phase - 2e-3) / 1e-3 : phase < 7e-3 ? 1 : 0
    }
    XCTAssertEqual(try XCTUnwrap(ramp.measurements()?.riseTime), 0.8e-3, accuracy: 5e-6)
  }

  func testHysteresisIgnoresNoiseAndCursorRangeLimitsTheMeasurement() throws {
    // A slow 10 Hz sine with a fast ripple of 6 % of the amplitude: a plain zero-crossing
    // counter would see many edges per cycle.
    let noisy = channel(rate: 100_000, seconds: 0.5) { sin(2 * .pi * 10 * $0) + 0.06 * sin(2 * .pi * 4_700 * $0) }
    XCTAssertEqual(try XCTUnwrap(noisy.measurements()?.frequency), 10, accuracy: 0.05)

    // First half 100 Hz, second half 400 Hz at a different level.
    let mixed = channel(rate: 100_000, seconds: 0.2) { time in
      time < 0.1 ? sin(2 * .pi * 100 * time) : 3 + 0.5 * sin(2 * .pi * 400 * time)
    }
    let left = try XCTUnwrap(mixed.measurements(from: 0, to: 0.099905))
    let right = try XCTUnwrap(mixed.measurements(from: 0.1999, to: 0.1001))  // cursors in either order
    XCTAssertEqual(try XCTUnwrap(left.frequency), 100, accuracy: 0.1)
    XCTAssertEqual(try XCTUnwrap(right.frequency), 400, accuracy: 0.5)
    XCTAssertEqual(left.maximum, 1, accuracy: 0.001)
    XCTAssertEqual(right.mean, 3, accuracy: 0.01)
    XCTAssertEqual(right.peakToPeak, 1, accuracy: 0.002)
    XCTAssertEqual(left.sampleCount, 9_991)
    XCTAssertNil(mixed.measurements(from: 5, to: 6))

    let flat = channel(rate: 1000, seconds: 1) { _ in 4.2 }
    let result = try XCTUnwrap(flat.measurements())
    XCTAssertEqual(result.mean, 4.2, accuracy: 1e-5)
    XCTAssertNil(result.frequency)
    XCTAssertNil(result.dutyCycle)
    XCTAssertNil(result.riseTime)
    // Less than one full cycle gives no frequency.
    let partial = channel(rate: 10_000, seconds: 0.006) { sin(2 * .pi * 100 * $0) }
    XCTAssertNil(partial.measurements()?.frequency)
  }

  func testDecimatorEnvelopeMatchesBruteForce() {
    var state: UInt64 = 0x9E3779B97F4A7C15
    let samples = (0..<10_007).map { _ -> Float in
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return Float(Int32(truncatingIfNeeded: state >> 33)) / 1e6
    }
    let range = 123..<9_871
    let envelope = WaveformDecimator.envelope(samples, range: range, buckets: 317)
    XCTAssertEqual(envelope.count, 317)
    XCTAssertEqual(envelope.firstIndex, 123)
    var covered = 0
    for bucket in 0..<317 {
      let start = range.lowerBound + bucket * range.count / 317, end = range.lowerBound + (bucket + 1) * range.count / 317
      XCTAssertEqual(envelope.minimum[bucket], samples[start..<end].min())
      XCTAssertEqual(envelope.maximum[bucket], samples[start..<end].max())
      covered += end - start
    }
    XCTAssertEqual(covered, range.count)
    XCTAssertEqual(envelope.minimum.min(), samples[range].min())
    XCTAssertEqual(envelope.maximum.max(), samples[range].max())

    // Zoomed in past one sample per bucket the samples come back unchanged.
    let close = WaveformDecimator.envelope(samples, range: 10..<20, buckets: 500)
    XCTAssertEqual(close.minimum, Array(samples[10..<20]))
    XCTAssertEqual(close.maximum, close.minimum)
    XCTAssertEqual(close.samplesPerBucket, 1)
    XCTAssertEqual(WaveformDecimator.envelope(samples, range: 50..<50, buckets: 10).count, 0)
    XCTAssertEqual(WaveformDecimator.envelope(samples, range: -5..<99_999, buckets: 1).minimum, samples.min().map { [$0] })
  }

  // MARK: SCPI

  /// Answers each command line the way an instrument would, in small chunks like a real socket.
  private actor Instrument: ByteStream {
    private var replies: [String: [UInt8]]
    private var pending: [UInt8] = []
    private(set) var sent: [String] = []
    private(set) var isOpen = false
    private let chunk: Int

    init(_ replies: [String: [UInt8]], chunk: Int = 7) {
      self.replies = replies
      self.chunk = chunk
    }

    func open() async throws { isOpen = true }
    func close() async { isOpen = false }
    func write(_ bytes: [UInt8]) async throws {
      for line in String(decoding: bytes, as: UTF8.self).split(separator: "\n") {
        sent.append(String(line))
        pending += replies[String(line)] ?? []
      }
    }
    func read(timeout: Duration) async throws -> [UInt8] {
      guard !pending.isEmpty else {
        try await Task.sleep(for: min(timeout, .milliseconds(5)))
        return []
      }
      let part = Array(pending.prefix(chunk))
      pending.removeFirst(part.count)
      return part
    }
  }

  private func line(_ text: String) -> [UInt8] { Array((text + "\n").utf8) }
  private func block(_ payload: [UInt8], prefix: String = "", suffix: String = "\n", claimed: Int? = nil) -> [UInt8] {
    Array(prefix.utf8) + Array(String(format: "#9%09d", claimed ?? payload.count).utf8) + payload + Array(suffix.utf8)
  }

  func testRigolCapture() async throws {
    let codes = (0..<1200).map { UInt8(102 + Int((50 * sin(Double($0) / 30)).rounded())) }
    let instrument = Instrument([
      "*IDN?": line("RIGOL TECHNOLOGIES,DS1054Z,DS1ZA000000000,00.04.04.SP3"),
      ":CHAN1:DISP?": line("1"), ":CHAN2:DISP?": line("0"), ":CHAN3:DISP?": line("0"), ":CHAN4:DISP?": line("0"),
      ":WAV:PRE?": line("0,0,1200,1,1.000000e-05,-6.000000e-03,0,4.000000e-02,-25,127"),
      ":CHAN1:UNIT?": line("VOLT"),
      ":WAV:DATA?": block(codes)
    ])
    let scope = SCPIScope(stream: instrument, timeout: .seconds(2))
    let identity = try await scope.open()
    XCTAssertEqual(identity.family, .rigol)
    XCTAssertEqual(identity.model, "DS1054Z")
    XCTAssertEqual(identity.channelCount, 4)
    let waveform = try await scope.capture()
    XCTAssertEqual(waveform.channels.count, 1)
    let channel = waveform.channels[0]
    XCTAssertEqual(channel.name, "CH1")
    XCTAssertEqual(channel.unit, "V")
    XCTAssertEqual(channel.samples.count, 1200)
    XCTAssertEqual(channel.sampleInterval, 1e-5, accuracy: 1e-15)
    XCTAssertEqual(channel.startTime, -6e-3, accuracy: 1e-12)
    for index in [0, 1, 47, 600, 1199] {
      XCTAssertEqual(channel.samples[index], Float((Double(codes[index]) - 102) * 0.04), accuracy: 1e-5)
    }
    XCTAssertTrue(waveform.source.contains("DS1054Z"))
    let sent = await instrument.sent
    XCTAssertEqual(Array(sent.prefix(7)), ["*IDN?", ":CHAN1:DISP?", ":WAV:SOUR CHAN1", ":WAV:MODE NORM", ":WAV:FORM BYTE", ":WAV:PRE?", ":CHAN1:UNIT?"])
    XCTAssertTrue(sent.allSatisfy(SCPICommandPolicy.allows))
    await scope.close()
    let open = await instrument.isOpen
    XCTAssertFalse(open)
  }

  func testSiglentCaptureOfTwoChannels() async throws {
    let first = (0..<1000).map { UInt8(bitPattern: Int8(($0 % 201) - 100)) }
    let second = (0..<1000).map { UInt8(bitPattern: Int8(clamping: 10 - $0 % 50)) }
    let instrument = Instrument([
      "*IDN?": line("Siglent Technologies,SDS1202X-E,SDS1EBAX0000000,8.2.6.1.37R9"),
      "C1:TRA?": line("ON"), "C2:TRA?": line("C2:TRA ON"),
      "C1:VDIV?": line("2.00E+00"), "C1:OFST?": line("-1.00E+00"),
      "C2:VDIV?": line("C2:VDIV 5.00E-01V"), "C2:OFST?": line("C2:OFST 2.50E-01V"),
      "TDIV?": line("1.00E-03"), "SARA?": line("SARA 1.00MSa/s"),
      "C1:WF? DAT2": block(first, prefix: "DAT2,", suffix: "\n\n"),
      "C2:WF? DAT2": block(second, prefix: "C2:WF DAT2,", suffix: "\n\n")
    ], chunk: 64)
    let scope = SCPIScope(stream: instrument, timeout: .seconds(2))
    let identity = try await scope.open()
    XCTAssertEqual(identity.family, .siglent)
    XCTAssertEqual(identity.channelCount, 2)
    let waveform = try await scope.capture()
    XCTAssertEqual(waveform.channels.map(\.name), ["C1", "C2"])
    XCTAssertEqual(waveform.channels[0].samples.count, 1000)
    XCTAssertEqual(waveform.channels[0].sampleInterval, 1e-6, accuracy: 1e-15)
    XCTAssertEqual(waveform.channels[0].startTime, -500e-6, accuracy: 1e-12)
    // code · VDIV / 25 − OFST
    XCTAssertEqual(waveform.channels[0].samples[0], Float(-100.0 * 2 / 25 + 1), accuracy: 1e-5)
    XCTAssertEqual(waveform.channels[0].samples[200], Float(100.0 * 2 / 25 + 1), accuracy: 1e-5)
    XCTAssertEqual(waveform.channels[1].samples[0], Float(10.0 * 0.5 / 25 - 0.25), accuracy: 1e-6)
    XCTAssertEqual(waveform.channels[1].samples[49], Float(-39.0 * 0.5 / 25 - 0.25), accuracy: 1e-6)
    let sent = await instrument.sent
    XCTAssertTrue(sent.contains("CHDR OFF"))
    XCTAssertTrue(sent.allSatisfy(SCPICommandPolicy.allows))

    // An explicit channel list skips the "is it on" question.
    let only = try await scope.capture(channels: [2])
    XCTAssertEqual(only.channels.map(\.name), ["C2"])
  }

  func testInstrumentErrorPaths() async throws {
    func failure(_ replies: [String: [UInt8]], open: Bool = false) async -> ScopeError? {
      let scope = SCPIScope(stream: Instrument(replies), timeout: .milliseconds(150))
      do {
        try await scope.open()
        if !open { _ = try await scope.capture() }
        return nil
      } catch { return error as? ScopeError }
    }
    // Nothing listens for SCPI on that port.
    let silent = await failure([:], open: true)
    XCTAssertEqual(silent, .timedOut)
    let foreign = await failure(["*IDN?": line("KEYSIGHT TECHNOLOGIES,DSOX1204G,CN00000000,02.12")], open: true)
    XCTAssertEqual(foreign, .unsupportedModel("KEYSIGHT TECHNOLOGIES,DSOX1204G,CN00000000,02.12"))
    let meter = await failure(["*IDN?": line("Siglent Technologies,SDM3055,SDM00000,1.01")], open: true)
    XCTAssertEqual(meter, .unsupportedModel("Siglent Technologies,SDM3055,SDM00000,1.01"))
    let noise = await failure(["*IDN?": line("hello")], open: true)
    XCTAssertEqual(noise, .malformedResponse)

    var rigol: [String: [UInt8]] = [
      "*IDN?": line("RIGOL TECHNOLOGIES,DS1102E,DS1ET000000000,00.02.06"),
      ":CHAN1:DISP?": line("1"), ":CHAN2:DISP?": line("0"),
      ":WAV:PRE?": line("0,0,1200,1,1.000000e-05,-6.000000e-03,0,4.000000e-02,-25,127"),
      ":CHAN1:UNIT?": line("VOLT"),
      ":WAV:DATA?": block([UInt8](repeating: 100, count: 600), claimed: 1200)
    ]
    let truncated = await failure(rigol)
    XCTAssertEqual(truncated, .truncatedBlock(expected: 1200, received: 601))  // 600 samples and the terminator

    rigol[":WAV:DATA?"] = Array("#0".utf8) + [1, 2, 3, 10]
    let indefinite = await failure(rigol)
    XCTAssertEqual(indefinite, .malformedResponse)
    rigol[":WAV:DATA?"] = line(String(repeating: "x", count: 200))
    let headerless = await failure(rigol)
    XCTAssertEqual(headerless, .malformedResponse)
    rigol[":WAV:DATA?"] = nil
    let mute = await failure(rigol)
    XCTAssertEqual(mute, .timedOut)
    rigol[":WAV:PRE?"] = line("0,0,1200")
    let preamble = await failure(rigol)
    XCTAssertEqual(preamble, .malformedResponse)
    rigol[":CHAN1:DISP?"] = line("0")
    let dark = await failure(rigol)
    XCTAssertEqual(dark, .noActiveChannel)
  }

  func testCommandWhitelist() {
    for allowed in ["*IDN?", ":WAV:SOUR CHAN1", ":WAV:SOUR CHAN4", ":WAV:DATA?", ":CHAN2:DISP?", "C3:WF? DAT2", "C1:VDIV?", "SARA?", "CHDR OFF"] {
      XCTAssertTrue(SCPICommandPolicy.allows(allowed), allowed)
    }
    for refused in ["*RST", ":RUN", ":STOP", ":CHAN1:SCAL 5", ":WAV:SOUR CHAN9", ":WAV:SOUR CHAN1;*RST", "C1:VDIV 5", "C1:VDIV?\n*RST",
                    ":WAV:MODE RAW", "", "*IDN?;:SYST:REBOOT", ":CAL:STAR", "C12:TRA?"] {
      XCTAssertFalse(SCPICommandPolicy.allows(refused), refused)
    }
    XCTAssertEqual(ScopeFamily.rigol.defaultPort, 5555)
    XCTAssertEqual(ScopeFamily.siglent.defaultPort, 5025)
    XCTAssertThrowsError(try SCPIScope.tcpStream(host: "", port: 5025))
    XCTAssertThrowsError(try SCPIScope.tcpStream(host: "scope; rm", port: 5025))
    XCTAssertThrowsError(try SCPIScope.tcpStream(host: "192.168.1.20", port: 0))
    XCTAssertNoThrow(try SCPIScope.tcpStream(host: " 192.168.1.20 ", port: 5555))
  }

  // MARK: Persistence

  func testStoreRoundTrip() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scope-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WaveformStore(directory: directory)
    let empty = await store.list()
    XCTAssertEqual(empty, [])

    let older = Waveform(
      title: "Kurbelwelle", channels: [
        WaveformChannel(name: "A", unit: "V", sampleInterval: 1e-6, startTime: -0.002, samples: (0..<5000).map { Float(sin(Double($0) / 9)) }),
        WaveformChannel(name: "B", unit: "A", sampleInterval: 2e-6, samples: [1, -2, .pi], decimation: 8, overRangeCount: 3)
      ], source: "PicoScope CSV · crank.csv", capturedAt: Date(timeIntervalSince1970: 1_700_000_000), notes: "Zahnlücke bei 58")
    var newer = Waveform(title: "Injektor", channels: [WaveformChannel(name: "CH1", unit: "V", sampleInterval: 1e-5, samples: [])],
                         source: "RIGOL", capturedAt: Date(timeIntervalSince1970: 1_700_000_500))
    try await store.save(older)
    try await store.save(newer)

    let listed = await store.list()
    XCTAssertEqual(listed.map(\.id), [newer.id, older.id])
    XCTAssertEqual(listed[1].channels.map(\.sampleCount), [5000, 3])
    XCTAssertEqual(listed[1].notes, "Zahnlücke bei 58")
    let loaded = try await store.load(older.id)
    XCTAssertEqual(loaded, older)
    let loadedEmpty = try await store.load(newer.id)
    XCTAssertEqual(loadedEmpty, newer)

    newer.notes = "nach Tausch"
    try await store.save(newer)
    let renoted = try await store.load(newer.id)
    XCTAssertEqual(renoted.notes, "nach Tausch")
    let count = await store.list().count
    XCTAssertEqual(count, 2)

    // 20 kB of samples, not a JSON number per sample.
    let file = directory.appendingPathComponent(older.id.uuidString + ".vscope")
    let size = try XCTUnwrap(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    XCTAssertLessThan(size, 5003 * 4 + 2000)

    // A cut-off file is reported, and a foreign file does not break the list.
    try Data(try Data(contentsOf: file).dropLast(10)).write(to: file)
    do { _ = try await store.load(older.id); XCTFail("Loaded a truncated capture") } catch { XCTAssertEqual(error as? ScopeError, .damagedCapture) }
    try Data("not a capture".utf8).write(to: directory.appendingPathComponent(UUID().uuidString + ".vscope"))
    let afterDamage = await store.list()
    XCTAssertEqual(afterDamage.map(\.id), [newer.id, older.id])

    try await store.delete(newer.id)
    try await store.delete(older.id)
    let remaining = await store.list()
    XCTAssertEqual(remaining, [])
    do { try await store.delete(older.id); XCTFail("Deleted twice") } catch {}
  }

  func testEngineeringFormat() {
    let saved = L10n.language
    defer { L10n.language = saved }
    L10n.language = .english
    XCTAssertEqual(WaveformFormat.engineering(0.00125, unit: "s"), "1.25 ms")
    XCTAssertEqual(WaveformFormat.engineering(12_500, unit: "Hz"), "12.5 kHz")
    XCTAssertEqual(WaveformFormat.engineering(-3.3, unit: "V"), "-3.30 V")
    XCTAssertEqual(WaveformFormat.engineering(4.7e-7, unit: "s"), "470 ns")
    L10n.language = .german
    XCTAssertEqual(WaveformFormat.engineering(0.00125, unit: "s"), "1,25 ms")
  }
}
