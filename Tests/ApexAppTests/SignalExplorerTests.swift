import ApexCore
import XCTest
@testable import ApexApp

final class SignalExplorerTests: XCTestCase {
    func testCatalogKeepsDecodedSignalsAndAdvertisedRawParametersWithoutCapabilityBitmaps() {
        let entries = SignalCatalogFilter.catalog(advertised: [0x00, 0x01, 0x20, 0x40, 0xA1])
        XCTAssertGreaterThanOrEqual(TelemetryMetric.allCases.count, 83)
        XCTAssertEqual(entries.count, Set(entries.map(\.pid)).count)
        XCTAssertNotNil(entries.first { $0.pid == 0x0C }?.metric)
        XCTAssertNil(entries.first { $0.pid == 0xA1 }?.metric)
        XCTAssertTrue(entries.contains { $0.pid == 0xA1 })
        XCTAssertTrue(entries.contains { $0.pid == 0x01 })
        XCTAssertFalse(entries.contains { [0x00, 0x20, 0x40].contains($0.pid) })
    }

    func testSearchAcceptsHexadecimalPIDEnglishDefinitionAndActualECUSource() {
        let entries = SignalCatalogFilter.catalog(advertised: [0x0C, 0x05, 0x42])
        let sources: [String: Set<UInt8>] = ["7E8": [0x0C, 0x05], "7E9": [0x42]]
        for query in ["0x0C", "PID 0C", "engine speed", "ECU 7E8 speed"] {
            let filter = SignalCatalogFilter(query: query, scope: .all)
            XCTAssertEqual(filter.apply(to: entries, advertised: [0x0C, 0x05, 0x42],
                                        pinned: [], sources: sources).map(\.pid), [0x0C], query)
        }
        let rpm = SignalCatalogFilter(query: "rpm", scope: .all).apply(to: entries, advertised: [], pinned: [], sources: sources)
        XCTAssertTrue(Set([UInt8(0x0C), 0x74]).isSubset(of: Set(rpm.map(\.pid))))
        let absentSource = SignalCatalogFilter(query: "7EA", scope: .all)
        XCTAssertTrue(absentSource.apply(to: entries, advertised: [0x0C], pinned: [], sources: sources).isEmpty)
    }

    func testSystemAndECUFiltersUseReportedSupportAndKeepUnmeasuredParametersAvailable() {
        let entries = SignalCatalogFilter.catalog(advertised: [0x05, 0x42, 0xA1])
        let sources: [String: Set<UInt8>] = ["7E8": [0x05], "7E9": [0x42, 0xA1]]
        let module = SignalCatalogFilter(ecu: "7E9")
        XCTAssertEqual(Set(module.apply(to: entries, advertised: [0x05, 0x42, 0xA1],
                                       pinned: [], sources: sources).map(\.pid)), [0x42, 0xA1])
        let temperatures = SignalCatalogFilter(scope: .all, system: .thermal)
        let filtered = temperatures.apply(to: entries, advertised: [], pinned: [], sources: [:])
        XCTAssertFalse(filtered.isEmpty)
        XCTAssertTrue(filtered.allSatisfy { $0.system == .thermal })
    }

    func testPinnedScopeRetainsUnavailableSavedPinsForRemoval() {
        let entries = SignalCatalogFilter.catalog(advertised: [0x05])
        let filter = SignalCatalogFilter(scope: .pinned)
        XCTAssertEqual(filter.apply(to: entries, advertised: [0x05], pinned: [0x42],
                                    sources: [:]).map(\.pid), [0x42])
    }

    func testAvailabilitySeparatesDiscoverySupportWaitingPauseVisibilityAndRawData() {
        XCTAssertEqual(SignalAvailability.resolve(connected: false, advertised: false, hasReading: false,
                                                 paused: false, hidden: false, decoded: true), .undiscovered)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: false, hasReading: false,
                                                 paused: false, hidden: false, decoded: true), .unsupported)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: true, hasReading: false,
                                                 paused: false, hidden: false, decoded: true), .waiting)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: true, hasReading: true,
                                                 paused: true, hidden: false, decoded: true), .paused)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: true, hasReading: true,
                                                 paused: false, hidden: true, decoded: true), .hidden)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: true, hasReading: true,
                                                 paused: false, hidden: false, decoded: true), .measured)
        XCTAssertEqual(SignalAvailability.resolve(connected: true, advertised: true, hasReading: false,
                                                 paused: false, hidden: false, decoded: false), .raw)
    }
}
