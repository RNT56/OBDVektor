import XCTest
@testable import ApexCore

final class CatalogSourceTextTests: XCTestCase {
    func testBundledADEMEConfigurationsKeepReadableAccentsAndOriginalUnits() {
        let current = VehicleCatalog.shared.vehicles.filter { $0.id.hasPrefix("ademe:2026-11-15:") }
        XCTAssertTrue(current.contains {
            $0.make == "Nissan" && $0.model == "Ariya" && $0.engine.contains("63kWh ENGAGE")
        })
        XCTAssertTrue(current.contains {
            $0.make == "Kia" && $0.model == "Ceed"
                && $0.engine.contains("Système hybride rechargeable")
                && $0.engine.contains("1580 cm³") && $0.engine.contains("77.2 kW")
        })
        XCTAssertFalse(current.contains {
            $0.engine.contains("SystÃ¨me") || $0.engine.contains("CoupÃ©")
                || $0.engine.contains("Â\u{00A0}")
        })
        XCTAssertEqual(current.count, 668)
    }
}
