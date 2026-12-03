import XCTest
@testable import ApexApp

@MainActor
final class SignalComparisonTests: XCTestCase {
    func testChannelSelectionReconcilesAndResetsBetweenVehicles() throws {
        let selection = TraceSelection()
        let available: [TelemetryMetric] = [.rpm, .speed, .coolant, .voltage, .engineLoad]
        selection.reconcile(available: available, preferred: [.speed, .rpm])
        XCTAssertEqual(selection.channels.map(\.metric), [.speed, .rpm])
        let first = try XCTUnwrap(selection.channels.first?.id)
        selection.setSource("7E9", for: first)
        selection.toggle(.coolant)
        selection.toggle(.voltage)
        selection.toggle(.engineLoad)
        XCTAssertEqual(selection.channels.map(\.metric), [.speed, .rpm, .coolant, .engineLoad])
        selection.replace(first, metric: .voltage)
        XCTAssertNil(selection.channels.first?.ecu)
        selection.reconcile(available: [.engineLoad], preferred: [])
        XCTAssertEqual(selection.channels.map(\.metric), [.engineLoad])
        selection.toggle(.engineLoad)
        selection.reconcile(available: [.engineLoad], preferred: [.engineLoad])
        XCTAssertTrue(selection.channels.isEmpty)
        selection.reconcile(available: [], preferred: [])
        selection.reconcile(available: [.speed], preferred: [])
        XCTAssertEqual(selection.channels.map(\.metric), [.speed])
    }

    func testCursorIgnoresMissingMeasurementsAndShowsConvertedValues() {
        let origin = Date(timeIntervalSince1970: 100)
        let samples = [-1, 0, 1, 2, 20, 21, 22, 23].map { second in
            TelemetrySample(timestamp: origin.addingTimeInterval(Double(second)), value: Double(second))
        } + [TelemetrySample(timestamp: origin.addingTimeInterval(24), value: .nan)]
        let series = TraceSeries(samples: samples, start: origin, end: origin.addingTimeInterval(24)) { $0 * 2 }
        XCTAssertEqual(series.minimum, 0)
        XCTAssertEqual(series.maximum, 46)
        XCTAssertNil(series.sample(at: origin.addingTimeInterval(10)))
        XCTAssertEqual(series.sample(at: origin.addingTimeInterval(21.3))?.value, 42)
    }
}
