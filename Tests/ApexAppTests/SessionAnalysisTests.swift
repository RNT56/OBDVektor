import Foundation
import XCTest
@testable import ApexApp

final class SessionAnalysisTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    func testCursorKeepsActualSampleTimeAndDoesNotInterpolateAcrossGaps() throws {
        let source = makeSource([(0, 100), (1, 200), (2, 300), (20, 500)])
        let between = source.reading(at: time(0.5))
        XCTAssertEqual(between.state, .betweenSamples)
        XCTAssertEqual(between.sample?.value, 100)
        XCTAssertEqual(between.sample?.timestamp, time(0))
        XCTAssertEqual(between.age, 0.5)
        let missing = source.reading(at: time(10))
        XCTAssertEqual(missing.state, .gap)
        XCTAssertEqual(missing.sample?.value, 300)
        XCTAssertEqual(missing.sample?.timestamp, time(2))
        XCTAssertEqual(missing.next?.timestamp, time(20))
        XCTAssertEqual(source.reading(at: time(-1)).state, .beforeFirst)
        XCTAssertNil(source.reading(at: time(-1)).sample)
        XCTAssertEqual(source.reading(at: time(21)).state, .afterLast)
        XCTAssertEqual(source.reading(at: time(2)).state, .measured)
    }

    func testStatisticsUseOnlyCapturedSamplesInsideTheVisibleWindow() {
        let source = makeSource([(-0.5, 100), (0, 200), (1, 300), (20, 500)])
        let window = source.statistics(in: time(0)...time(1))
        XCTAssertEqual(window.count, 2)
        XCTAssertEqual(window.minimum, 200)
        XCTAssertEqual(window.maximum, 300)
        XCTAssertEqual(window.mean, 250)
        XCTAssertEqual(window.first?.timestamp, time(0))
        XCTAssertEqual(window.last?.timestamp, time(1))
        let empty = source.statistics(in: time(2)...time(19))
        XCTAssertEqual(empty.count, 0)
        XCTAssertNil(empty.mean)
        XCTAssertNil(empty.minimum)
        XCTAssertTrue(source.chartPoints(in: time(2)...time(19)).isEmpty)
    }

    func testTimelineIncludesActualMeasurementsOutsideCaptureFrameBounds() {
        let source = makeSource([(-0.5, 100), (0, 200), (20, 500)])
        let analysis = makeAnalysis([source], started: 0, ended: 10)
        XCTAssertEqual(analysis.start, time(-0.5))
        XCTAssertEqual(analysis.end, time(20))
        XCTAssertEqual(analysis.duration, 20.5)
        XCTAssertTrue(analysis.includesEarlierMeasurements)
    }

    func testWindowsCenterOnCursorAndStayWithinMeasuredTimeline() {
        let analysis = makeAnalysis([makeSource([(0, 1), (100, 2)])], started: 0, ended: 100)
        XCTAssertEqual(analysis.window(at: 0, span: 30), time(0)...time(30))
        XCTAssertEqual(analysis.window(at: 50, span: 30), time(35)...time(65))
        XCTAssertEqual(analysis.window(at: 100, span: 30), time(70)...time(100))
        XCTAssertEqual(analysis.window(at: -100, span: 30), time(0)...time(30))
        XCTAssertEqual(analysis.window(at: .nan, span: nil), time(0)...time(100))
        let instant = makeAnalysis([makeSource([(0, 1)])], started: 0, ended: 0)
        XCTAssertEqual(instant.duration, 0)
        XCTAssertEqual(instant.window(at: 0, span: nil), time(-0.5)...time(0.5))
    }

    func testSteppingAlignsToEachECUsActualObservationTimes() throws {
        let first = RecordingSignalStream(ecu: "7E8", measurements: [measurement(0, 100), measurement(1, 200), measurement(2, 300)])
        let second = RecordingSignalStream(ecu: "7E9", measurements: [measurement(0.2, 400, ecu: "7E9"), measurement(1.2, 500, ecu: "7E9")])
        let signal = RecordingSignal(pid: 0x0C, name: "Engine speed", unit: "rpm", streams: [first, second])
        let channel = SessionChannelAnalysis(signal)
        XCTAssertEqual(channel.sampleTime(relativeTo: time(0), forward: true, ecu: nil), time(0.2))
        XCTAssertEqual(channel.sampleTime(relativeTo: time(0), forward: true, ecu: "7E8"), time(1))
        XCTAssertEqual(channel.sampleTime(relativeTo: time(1.2), forward: false, ecu: nil), time(1))
        XCTAssertNil(channel.sampleTime(relativeTo: time(0.2), forward: false, ecu: "7E9"))
        XCTAssertEqual(channel.sources[1].reading(at: time(1)).sample?.value, 400)
    }

    func testPlaybackUsesElapsedTimeAndStopsWithoutChangingCapturedData() {
        var playback = SessionPlaybackState(duration: 10)
        playback.play()
        playback.advance(elapsed: 0.2)
        XCTAssertEqual(playback.position, 0.2, accuracy: 0.000001)
        playback.speed = 5
        playback.advance(elapsed: 0.2)
        XCTAssertEqual(playback.position, 1.2, accuracy: 0.000001)
        playback.pause()
        playback.advance(elapsed: 100)
        XCTAssertEqual(playback.position, 1.2, accuracy: 0.000001)
        playback.seek(to: -10)
        XCTAssertEqual(playback.position, 0)
        playback.seek(to: 20)
        XCTAssertEqual(playback.position, 10)
        playback.play()
        XCTAssertEqual(playback.position, 0)
        playback.advance(elapsed: 3)
        XCTAssertEqual(playback.position, 10)
        XCTAssertFalse(playback.isPlaying)
        playback.seek(to: .nan)
        XCTAssertEqual(playback.position, 10)
        var single = SessionPlaybackState(duration: 0)
        single.play()
        XCTAssertFalse(single.isPlaying)
    }

    func testChartVerticesRemainRealSamplesAndNeverBridgeADataGap() throws {
        let samples: [RecordedMeasurement] = (0..<5000).map { index in
            var value = Double(index % 100)
            if index == 3000 { value = 9999 }
            if index == 3001 { value = -50 }
            let delay: Double = index >= 2500 ? 30 : 0
            return measurement(Double(index) / 10 + delay, value)
        }
        let source = SessionSourceAnalysis(RecordingSignalStream(ecu: "7E8", measurements: samples))
        let points = source.chartPoints(in: time(0)...time(600))
        XCTAssertLessThanOrEqual(points.count, 900)
        XCTAssertTrue(points.contains { $0.value == 9999 })
        XCTAssertTrue(points.contains { $0.value == -50 })
        XCTAssertEqual(source.gaps.count, 1)
        for point in points {
            XCTAssertEqual(point.value, samples[point.index].value)
            XCTAssertEqual(point.timestamp, samples[point.index].timestamp)
        }
        let gap = try XCTUnwrap(source.gaps.first)
        for (left, right) in zip(points, points.dropFirst()) where left.segment == right.segment {
            XCTAssertFalse(left.timestamp <= gap.start && right.timestamp >= gap.end)
        }
    }

    func testLegacyAndCustomChannelUnitsRetainTheirRecordedIdentity() {
        let legacy = makeSource([(0, 100)], ecu: "Primary")
        XCTAssertTrue(legacy.isLegacy)
        let customID = UUID()
        let standard = RecordingSignal(pid: 0x0C, name: "Engine speed", unit: "rpm", streams: [])
        let custom = RecordingSignal(pid: 0x0C, customSensorID: customID, name: "Custom voltage", unit: "V", streams: [])
        XCTAssertNotEqual(standard.id, custom.id)
        XCTAssertNil(custom.standardMetric)
        XCTAssertEqual(SessionChannelAnalysis(custom).signal.unit, "V")
    }

    func testSampleMeanRemainsFiniteForLargeOpposingMeasurements() throws {
        let source = makeSource([(0, Double.greatestFiniteMagnitude), (1, -Double.greatestFiniteMagnitude)])
        XCTAssertEqual(try XCTUnwrap(source.fullStatistics.mean), 0)
    }

    private func time(_ seconds: TimeInterval) -> Date { epoch.addingTimeInterval(seconds) }
    private func measurement(_ seconds: TimeInterval, _ value: Double, ecu: String = "7E8") -> RecordedMeasurement {
        .init(pid: 0x0C, name: "Engine speed", value: value, unit: "rpm", ecu: ecu, timestamp: time(seconds))
    }
    private func makeSource(_ values: [(TimeInterval, Double)], ecu: String = "7E8") -> SessionSourceAnalysis {
        SessionSourceAnalysis(RecordingSignalStream(ecu: ecu, measurements: values.map { measurement($0.0, $0.1, ecu: ecu) }))
    }
    private func makeAnalysis(_ sources: [SessionSourceAnalysis], started: TimeInterval, ended: TimeInterval) -> SessionRecordingAnalysis {
        let streams = sources.map { RecordingSignalStream(ecu: $0.ecu, measurements: $0.samples) }
        let signal = RecordingSignal(pid: 0x0C, name: "Engine speed", unit: "rpm", streams: streams)
        let session = DriveSession(id: UUID(), startedAt: time(started), endedAt: time(ended), vehicleName: "Test", isDemo: false,
                                   sampleCount: sources.reduce(0) { $0 + $1.samples.count }, peakRPM: 0, peakSpeed: 0)
        let recording = LoadedRecording(session: session, frames: [])
        return SessionRecordingAnalysis(.init(recording: recording, signals: [signal], sampleCount: session.sampleCount))
    }
}
