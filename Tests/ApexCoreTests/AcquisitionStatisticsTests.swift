import Foundation
import XCTest
@testable import ApexCore

final class AcquisitionStatisticsTests: XCTestCase {
    func testRollingRateCountsEveryECUAndUsesObservedMonotonicIntervals() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(stats.observe(batch(at: date), at: start), 4)
        XCTAssertEqual(stats.rate(at: start), 0)
        XCTAssertEqual(stats.observe(batch(at: date.addingTimeInterval(0.5)), at: start.advanced(by: .milliseconds(500))), 4)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .milliseconds(500))), 8, accuracy: 0.000001)
        stats.observe(batch(at: date.addingTimeInterval(1)), at: start.advanced(by: .seconds(1)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(1))), 8, accuracy: 0.000001)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(2))), 4, accuracy: 0.000001)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(4))), 0)
    }

    func testCachedScansAndCustomDecodesOfSameResponseAreCountedOnce() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        let first = batch(at: date)
        stats.observe(first, at: start)
        let newer = batch(at: date.addingTimeInterval(1))
        XCTAssertEqual(stats.observe(newer + newer, at: start.advanced(by: .seconds(1))), 4)
        XCTAssertEqual(stats.observe(first + newer, at: start.advanced(by: .milliseconds(1500))), 0)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .milliseconds(1500))), 4 / 1.5, accuracy: 0.000001)
        XCTAssertEqual(stats.lastMeasurementAt, date.addingTimeInterval(1))
    }

    func testEmptyPollsCannotInventLastMeasurementOrArtificialRate() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        stats.observe([], at: start)
        XCTAssertNil(stats.lastMeasurementAt)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(1))), 0)
        let date = Date(timeIntervalSince1970: 1000)
        stats.observe(batch(at: date), at: start.advanced(by: .seconds(2)))
        stats.observe([], at: start.advanced(by: .seconds(3)))
        XCTAssertEqual(stats.lastMeasurementAt, date)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(3))), 0)
    }

    func testPauseGapAndConnectionResetDoNotReuseCachedValues() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        stats.observe(batch(at: date), at: start)
        stats.observe(batch(at: date.addingTimeInterval(1)), at: start.advanced(by: .seconds(1)))
        stats.resetWindow()
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(2))), 0)
        XCTAssertEqual(stats.observe(batch(at: date.addingTimeInterval(1)), at: start.advanced(by: .seconds(2))), 0)
        stats.observe(batch(at: date.addingTimeInterval(2)), at: start.advanced(by: .seconds(3)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(3))), 0)
        stats.observe(batch(at: date.addingTimeInterval(3)), at: start.advanced(by: .seconds(4)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(4))), 4, accuracy: 0.000001)
        stats.observe(batch(at: date.addingTimeInterval(4)), at: start.advanced(by: .seconds(9)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(9))), 0)
        stats.reset()
        XCTAssertNil(stats.lastMeasurementAt)
        XCTAssertEqual(stats.observe(batch(at: date), at: start.advanced(by: .seconds(10))), 4)
    }

    func testHistoricalSeedAndInvalidValuesCannotInflateStartupRate() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        stats.observe(batch(at: date), at: start, contributesToRate: false)
        stats.observe(batch(at: date.addingTimeInterval(1)), at: start.advanced(by: .milliseconds(1)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .milliseconds(1))), 0)
        let invalid = AcquisitionStatistics.Measurement(ecu: "7E8", pid: 0x05, timestamp: date, value: .nan)
        XCTAssertEqual(stats.observe([invalid], at: start.advanced(by: .seconds(1))), 0)
        stats.observe(batch(at: date.addingTimeInterval(2)), at: start.advanced(by: .milliseconds(501)))
        XCTAssertEqual(stats.rate(at: start.advanced(by: .milliseconds(501))), 8, accuracy: 0.000001)
    }

    func testRollingWindowDropsOldBatchesWithoutWallClockRateSpikes() {
        let stats = AcquisitionStatistics()
        let start = ContinuousClock.now
        let date = Date(timeIntervalSince1970: 1000)
        for second in 0...5 {
            // Source dates can advance much faster than receipt time without changing the rate.
            stats.observe(batch(at: date.addingTimeInterval(Double(second) * 3600)), at: start.advanced(by: .seconds(second)))
        }
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(5))), 4, accuracy: 0.000001)
        XCTAssertEqual(stats.rate(at: start.advanced(by: .seconds(6))), 8 / 3, accuracy: 0.000001)
    }

    private func batch(at timestamp: Date) -> [AcquisitionStatistics.Measurement] {
        ["7E8", "7E9"].flatMap { ecu in
            [UInt8(0x0C), 0x0D].map { .init(ecu: ecu, pid: $0, timestamp: timestamp, value: 42) }
        }
    }
}
