import XCTest
@testable import ApexApp

@MainActor
final class ChartStudioTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private func sample(_ second: Double, _ value: Double) -> TelemetrySample {
        TelemetrySample(timestamp: origin.addingTimeInterval(second), value: value)
    }

    func testFreshnessExpiresWithoutNewDataAndNeverPromotesMissingOrPausedReadings() {
        let timestamp = origin
        XCTAssertEqual(ChartFreshness(connected: true, paused: false, latest: timestamp, hasCurrentMeasurement: true,
                                      now: origin.addingTimeInterval(0.5), cadence: 0.5), .receiving)
        XCTAssertEqual(ChartFreshness(connected: true, paused: false, latest: timestamp, hasCurrentMeasurement: true,
                                      now: origin.addingTimeInterval(5), cadence: 0.5), .delayed)
        XCTAssertEqual(ChartFreshness(connected: true, paused: false, latest: timestamp, hasCurrentMeasurement: false,
                                      now: origin.addingTimeInterval(0.1), cadence: 0.5), .delayed)
        XCTAssertEqual(ChartFreshness(connected: true, paused: true, latest: timestamp, hasCurrentMeasurement: true,
                                      now: origin.addingTimeInterval(0.1), cadence: 0.5), .paused)
        XCTAssertEqual(ChartFreshness(connected: false, paused: false, latest: timestamp, hasCurrentMeasurement: true,
                                      now: origin, cadence: 0.5), .disconnected)
        XCTAssertEqual(ChartFreshness(connected: true, paused: false, latest: nil, hasCurrentMeasurement: true,
                                      now: origin, cadence: nil), .waiting)
        XCTAssertEqual(ChartFreshness(connected: true, paused: false, latest: origin.addingTimeInterval(1), hasCurrentMeasurement: true,
                                      now: origin, cadence: 1), .delayed)
    }

    func testActualDomainLeavesTrailingSilenceEmptyAndRetainsLastReceivedMetadata() {
        let source = [sample(0, 10), sample(0.5, 11), sample(1, 12)]
        let index = ChartSampleIndex(samples: source) { $0 }
        let series = index.series(start: origin.addingTimeInterval(-5), end: origin.addingTimeInterval(8))
        XCTAssertEqual(series.end, origin.addingTimeInterval(8))
        XCTAssertEqual(series.points.last?.timestamp, origin.addingTimeInterval(1))
        XCTAssertNil(series.sample(at: origin.addingTimeInterval(7)))
        let emptyViewport = index.series(start: origin.addingTimeInterval(2), end: origin.addingTimeInterval(8))
        XCTAssertTrue(emptyViewport.points.isEmpty)
        XCTAssertEqual(emptyViewport.latest?.value, 12)
        XCTAssertNil(emptyViewport.minimum)
        XCTAssertNil(emptyViewport.mean)
    }

    func testMissingAndInvalidMeasurementsBreakTracesAndCursorValues() throws {
        let samples = [sample(0, 10), sample(0.5, 11), sample(1, .nan), sample(1.5, 12), sample(9, 20), sample(9.5, 21)]
        let series = TraceSeries(samples: samples, start: origin, end: origin.addingTimeInterval(10)) { $0 }
        XCTAssertEqual(series.points.count, 5)
        XCTAssertEqual(Set(series.indexed.map(\.segment)).count, 3)
        XCTAssertNil(series.sample(at: origin.addingTimeInterval(1)))
        XCTAssertNil(series.sample(at: origin.addingTimeInterval(5)))
        XCTAssertEqual(series.sample(at: origin.addingTimeInterval(1.5))?.value, 12)
        XCTAssertEqual(series.sample(at: origin.addingTimeInterval(9.6))?.timestamp, origin.addingTimeInterval(9.5))
        XCTAssertNil(series.delta(from: origin.addingTimeInterval(0.5), to: origin.addingTimeInterval(5)))
    }

    func testExplicitBriefPauseBreaksRegularCadenceIncludingFrozenCacheAndSparklineIndex() {
        let samples = [sample(0, 0), sample(0.5, 5), sample(1, 10), sample(1.5, 15), sample(2, 20)]
        let end = origin.addingTimeInterval(3)
        let boundary = origin.addingTimeInterval(1.25)
        let cache = ChartSeriesCache()
        let before = cache.series(key: "7E8:05", samples: samples, start: origin, end: end, metricUnits: true) { $0 }
        XCTAssertEqual(Set(before.indexed.map(\.segment)).count, 1)
        let paused = cache.series(key: "7E8:05", samples: samples, start: origin, end: end, metricUnits: true, frozen: true, breaks: [boundary]) { $0 }
        XCTAssertEqual(Set(paused.indexed.map(\.segment)).count, 2)
        XCTAssertNil(paused.sample(at: boundary))
        XCTAssertEqual(paused.sample(at: origin.addingTimeInterval(1.5))?.value, 15)
        XCTAssertEqual(cache.indexBuildCount, 1)
        let futureBoundary = end.addingTimeInterval(10)
        let unchanged = cache.series(key: "7E8:05", samples: samples, start: origin, end: end, metricUnits: true,
                                     frozen: true, breaks: [boundary, futureBoundary]) { $0 }
        XCTAssertEqual(unchanged.indexed.map(\.segment), paused.indexed.map(\.segment))
        XCTAssertEqual(cache.windowBuildCount, 2)
        let sparkline = ChartSampleIndex(samples: samples.map { PlotSample(timestamp: $0.timestamp, value: $0.value) })
            .series(start: origin, end: end, breaks: [boundary])
        XCTAssertEqual(Set(sparkline.indexed.map(\.segment)).count, 2)
    }

    func testSourceNormalizationSortsAndKeepsLastObservationForDuplicateTime() {
        let series = TraceSeries(samples: [sample(2, 20), sample(0, 0), sample(1, 10), sample(1, 12), sample(3, .infinity)],
                                 start: origin, end: origin.addingTimeInterval(4)) { $0 }
        XCTAssertEqual(series.points.map(\.value), [0, 12, 20])
        XCTAssertEqual(series.points.map(\.timestamp), [origin, origin.addingTimeInterval(1), origin.addingTimeInterval(2)])
        XCTAssertTrue(series.bounds.lowerBound.isFinite)
        XCTAssertTrue(series.bounds.upperBound.isFinite)
    }

    func testSharedCursorUsesEachChannelsActualMeasuredTimeAndMeasuredDelta() throws {
        let first = TraceSeries(samples: [sample(0, 10), sample(1, 11), sample(2, 12)], start: origin, end: origin.addingTimeInterval(3)) { $0 * 1.8 + 32 }
        let second = TraceSeries(samples: [sample(0.2, 100), sample(1.2, 110), sample(2.2, 120)], start: origin, end: origin.addingTimeInterval(3)) { $0 }
        let shared = origin.addingTimeInterval(1.15)
        XCTAssertEqual(first.sample(at: shared)?.timestamp, origin.addingTimeInterval(1))
        XCTAssertEqual(second.sample(at: shared)?.timestamp, origin.addingTimeInterval(1.2))
        let delta = try XCTUnwrap(first.delta(from: origin, to: shared))
        XCTAssertEqual(delta.value, 1.8, accuracy: 0.000_001)
        XCTAssertEqual(delta.duration, 1, accuracy: 0.000_001)
        XCTAssertEqual(delta.first.timestamp, origin)
        XCTAssertEqual(delta.second.timestamp, origin.addingTimeInterval(1))
    }

    func testReferenceAndKeyboardInspectionFreezeSharedDomainAndReleaseExplicitly() {
        let times = [origin, origin.addingTimeInterval(1), origin.addingTimeInterval(2)]
        let end = origin.addingTimeInterval(3)
        var inspection = ChartInspection()
        inspection.inspect(times[1], end: end)
        XCTAssertEqual(inspection.frozenEnd, end)
        inspection.leave()
        XCTAssertNil(inspection.cursor)
        XCTAssertNil(inspection.frozenEnd)
        inspection.step(-1, timestamps: times, end: end)
        XCTAssertEqual(inspection.cursor, times[2])
        inspection.leave()
        XCTAssertEqual(inspection.cursor, times[2])
        inspection.setReference(at: times[1], end: end)
        inspection.step(1, timestamps: times, end: origin.addingTimeInterval(20))
        XCTAssertEqual(inspection.reference, times[1])
        XCTAssertEqual(inspection.cursor, times[2])
        XCTAssertEqual(inspection.frozenEnd, end)
        inspection.jump(to: times[0], end: origin.addingTimeInterval(30))
        XCTAssertEqual(inspection.cursor, times[0])
        XCTAssertEqual(inspection.frozenEnd, end)
        inspection.clear()
        XCTAssertNil(inspection.reference)
        XCTAssertNil(inspection.frozenEnd)
    }

    func testHoverReusesIndexesAndViewportAndUnitChangesRebuildOnce() {
        let cache = ChartSeriesCache()
        let samples = [sample(0, 10), sample(1, 11), sample(2, 12)]
        let end = origin.addingTimeInterval(3)
        for _ in 0..<20 {
            _ = cache.series(key: "7E8:05", samples: samples, start: origin, end: end, metricUnits: true) { $0 }
        }
        XCTAssertEqual(cache.indexBuildCount, 1)
        XCTAssertEqual(cache.windowBuildCount, 1)
        _ = cache.series(key: "7E8:05", samples: samples, start: origin, end: end.addingTimeInterval(1), metricUnits: true) { $0 }
        XCTAssertEqual(cache.indexBuildCount, 1)
        XCTAssertEqual(cache.windowBuildCount, 2)
        let converted = cache.series(key: "7E8:05", samples: samples, start: origin, end: end, metricUnits: false) { $0 * 1.8 + 32 }
        XCTAssertEqual(cache.indexBuildCount, 2)
        XCTAssertEqual(converted.points.first?.value, 50)
    }

    func testFrozenReferenceRetainsMeasurementsWhenLiveHistoryTrimsThem() {
        let cache = ChartSeriesCache()
        let initial = [sample(0, 10), sample(1, 11)]
        let end = origin.addingTimeInterval(2)
        _ = cache.series(key: "primary:05", samples: initial, start: origin, end: end, metricUnits: true) { $0 }
        let later = [sample(400, 40)]
        let retained = cache.series(key: "primary:05", samples: later, start: origin, end: end, metricUnits: true, frozen: true) { $0 }
        XCTAssertEqual(retained.points.map(\.value), [10, 11])
        XCTAssertEqual(cache.indexBuildCount, 1)
        let resumed = cache.series(key: "primary:05", samples: later, start: origin.addingTimeInterval(100), end: origin.addingTimeInterval(401), metricUnits: true) { $0 }
        XCTAssertEqual(resumed.points.map(\.value), [40])
        XCTAssertEqual(cache.indexBuildCount, 2)
    }

    func testRenderingIsBoundedPreservesExtremaAndUsesOriginalVertices() {
        var samples: [TelemetrySample] = []
        for index in 0..<4096 {
            let value: Double
            switch index {
            case 2051: value = 9000
            case 2052: value = -500
            default: value = Double(index % 7)
            }
            samples.append(sample(Double(index) / 20, value))
        }
        let series = TraceSeries(samples: samples, start: origin, end: origin.addingTimeInterval(205)) { $0 }
        let rendered = series.rendered(maximumPoints: 200)
        XCTAssertLessThanOrEqual(rendered.count, 200)
        XCTAssertEqual(rendered.map { $0.sample.value }.max(), 9000)
        XCTAssertEqual(rendered.map { $0.sample.value }.min(), -500)
        let times = Set(samples.map(\.timestamp))
        XCTAssertTrue(rendered.allSatisfy { times.contains($0.sample.timestamp) })
        XCTAssertLessThanOrEqual(series.plotPoints.count, 1200)
    }

    func testRenderingRetainsBriefSegmentsAndBothSidesOfEveryInterruption() {
        var samples = (0..<4096).map { sample(Double($0) / 20, Double($0 % 7)) }
        samples[2050] = sample(102.5, .nan)
        samples[2051] = sample(102.55, 3)
        samples[2052] = sample(102.6, .nan)
        let series = TraceSeries(samples: samples, start: origin, end: origin.addingTimeInterval(205)) { $0 }
        let rendered = series.rendered(maximumPoints: 200)
        XCTAssertLessThanOrEqual(rendered.count, 200)
        XCTAssertEqual(Set(rendered.map(\.segment)), Set(series.indexed.map(\.segment)))
        for index in 1..<series.indexed.count where series.indexed[index].segment != series.indexed[index - 1].segment {
            XCTAssertTrue(rendered.contains { $0.sample == series.indexed[index - 1].sample })
            XCTAssertTrue(rendered.contains { $0.sample == series.indexed[index].sample })
        }
    }

    func testHighlyFragmentedRenderingStaysBoundedAndRetainsOriginalSegmentIdentity() {
        let samples = (0..<1000).map { sample(Double($0), $0.isMultiple(of: 2) ? Double($0) : .nan) }
        let series = TraceSeries(samples: samples, start: origin, end: origin.addingTimeInterval(1000)) { $0 }
        let rendered = series.rendered(maximumPoints: 20)
        XCTAssertEqual(rendered.count, 20)
        XCTAssertEqual(rendered.first?.sample, series.points.first)
        XCTAssertEqual(rendered.last?.sample, series.points.last)
        XCTAssertEqual(Set(rendered.map(\.segment)).count, rendered.count)
    }

    func testEmptyKeyboardInspectionDoesNotFreezeTheLiveWindow() {
        var inspection = ChartInspection()
        inspection.jump(to: nil, end: origin)
        inspection.step(1, timestamps: [], end: origin)
        XCTAssertNil(inspection.cursor)
        XCTAssertNil(inspection.frozenEnd)
    }

    func testNarrowVariationAndConstantSignalsHaveFiniteLegibleScales() {
        let narrow = TraceSeries(samples: [sample(0, 14.2800), sample(1, 14.2802)], start: origin, end: origin.addingTimeInterval(2)) { $0 }
        XCTAssertLessThan(narrow.bounds.upperBound - narrow.bounds.lowerBound, 0.001)
        let constant = TraceSeries(samples: [sample(0, 0), sample(1, 0)], start: origin, end: origin.addingTimeInterval(2)) { $0 }
        XCTAssertGreaterThan(constant.bounds.upperBound, constant.bounds.lowerBound)
        XCTAssertTrue(constant.bounds.lowerBound.isFinite)
        XCTAssertEqual(constant.minimum, 0)
        XCTAssertEqual(constant.maximum, 0)
    }
}
