import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class DemoVehicleDynamicsTests: XCTestCase {
    func testDefaultPhaetonHasCompressionIgnitionSignalsAndMonitors() throws {
        let profile = try XCTUnwrap(DemoVehicleDynamics.defaultProfile)
        XCTAssertEqual(profile.make, "Volkswagen")
        XCTAssertEqual(profile.model, "Phaeton")
        XCTAssertTrue(profile.fuel.localizedCaseInsensitiveContains("diesel"))
        let dynamics = DemoVehicleDynamics(profile: profile)
        let values = dynamics.values(at: 12.75)
        XCTAssertNil(values[.timing])
        XCTAssertNil(values[.shortTrim])
        XCTAssertNil(values[.longTrim])
        XCTAssertNil(values[.throttle])
        XCTAssertNotNil(values[try XCTUnwrap(TelemetryMetric(pid: 0x5D))])
        XCTAssertNotNil(values[try XCTUnwrap(TelemetryMetric(pid: 0x2C))])
        XCTAssertTrue(dynamics.readinessNames.contains("Particulate filter"))
        XCTAssertTrue(dynamics.readinessNames.contains("NOx / SCR"))
        XCTAssertFalse(dynamics.readinessNames.contains("Evaporative system"))
        XCTAssertFalse(dynamics.readinessNames.contains("Oxygen sensor heater"))
        XCTAssertEqual(DemoMonitorTests.discovery(for: dynamics).monitorIDs, [0x21])
        XCTAssertTrue(DemoMonitorTests.results(mid: 0x01, for: dynamics).isEmpty)
        try assertRawResponsesMatch(values)

        let suite = "VectorDieselDemoTests-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = Workbench(startInDemo: false, telemetryPreferences: preferences)
        defer {
            store.shutdown()
            preferences.removePersistentDomain(forName: suite)
        }
        store.startDemo()
        XCTAssertEqual(Set(store.readiness.map(\.name)), Set(dynamics.readinessNames))
        XCTAssertEqual(Set(store.supportedMetrics.map(\.pid)), Set(values.keys.map(\.pid)))
        XCTAssertNil(store.readings[.timing])
        XCTAssertNil(store.readings[.shortTrim])
        for reading in store.rawReadings {
            let response = try XCTUnwrap(DemoRawSignals.result(pid: reading.definition.id, value: reading.value).responses.first)
            XCTAssertEqual(try XCTUnwrap(response.decodedValue), reading.value, accuracy: 0.000000001)
        }
    }

    func testSparkIgnitionPresetKeepsItsOwnSignalsAndMonitorSet() throws {
        let profile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first {
            $0.make == "Porsche" && $0.model.contains("911") && !$0.fuel.localizedCaseInsensitiveContains("diesel")
        })
        let dynamics = DemoVehicleDynamics(profile: profile)
        let values = dynamics.values(at: 12.75)
        XCTAssertNotNil(values[.timing])
        XCTAssertNotNil(values[.shortTrim])
        XCTAssertNotNil(values[.longTrim])
        XCTAssertNil(values[try XCTUnwrap(TelemetryMetric(pid: 0x5D))])
        XCTAssertTrue(dynamics.readinessNames.contains("Evaporative system"))
        XCTAssertFalse(dynamics.readinessNames.contains("Particulate filter"))
        XCTAssertTrue(DemoMonitorTests.discovery(for: dynamics).monitorIDs.contains(0x01))
        try assertRawResponsesMatch(values)
    }

    func testGaseousSparkFuelHasNoGasolineEvaporativeMonitor() throws {
        let profile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first {
            $0.fuel == "CNG"
        })
        let dynamics = DemoVehicleDynamics(profile: profile)
        XCTAssertFalse(dynamics.electric)
        XCTAssertFalse(dynamics.diesel)
        XCTAssertFalse(dynamics.readinessNames.contains("Evaporative system"))
        XCTAssertTrue(dynamics.readinessNames.contains("Oxygen sensor"))
        try assertRawResponsesMatch(dynamics.values(at: 12.75))
    }

    func testEPAGasolineGradesAndBifuelRetainEvaporativeMonitors() throws {
        for fuel in ["Regular", "Premium", "Midgrade", "Gasoline or natural gas"] {
            let profile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first { $0.fuel == fuel })
            let dynamics = DemoVehicleDynamics(profile: profile)
            XCTAssertFalse(dynamics.electric, fuel)
            XCTAssertFalse(dynamics.diesel, fuel)
            XCTAssertTrue(dynamics.readinessNames.contains("Evaporative system"), fuel)
        }
    }

    func testElectricPresetHasNoCombustionReadoutsOrEmissionMonitors() throws {
        let profile = try XCTUnwrap(VehicleCatalog.shared.vehicles.first { $0.fuel == "Electricity" })
        let dynamics = DemoVehicleDynamics(profile: profile)
        let values = dynamics.values(at: 12.75)
        XCTAssertTrue(dynamics.electric)
        XCTAssertEqual(Set(values.keys), Set([TelemetryMetric.speed, .voltage, .ambient]))
        XCTAssertNil(values[.rpm])
        XCTAssertNil(values[.runtime])
        XCTAssertNil(values[.coolant])
        XCTAssertNil(values[.fuelLevel])
        XCTAssertTrue(dynamics.readinessNames.isEmpty)
        XCTAssertEqual(DemoMonitorTests.discovery(for: dynamics).state, .unsupported)
        XCTAssertTrue(DemoMonitorTests.results(mid: 0x21, for: dynamics).isEmpty)
        try assertRawResponsesMatch(values)

        let store = Workbench(startInDemo: false)
        defer { store.shutdown() }
        store.selectDemoVehicle(profile)
        XCTAssertTrue(store.readiness.isEmpty)
        XCTAssertNil(store.milOn)
        XCTAssertNil(store.reportedDTCCount)
        XCTAssertTrue(store.diagnosticServices.values.allSatisfy { !$0 })
        XCTAssertTrue(store.supportedMetrics.contains(store.selectedMetric))
        XCTAssertNil(store.readings[.rpm])
        store.openMonitorTests()
        XCTAssertEqual(store.monitorDiscovery?.state, .unsupported)
        store.readFreezeFrame()
        XCTAssertEqual(store.freezeFrame?.state, .unavailable)
    }

    private func assertRawResponsesMatch(_ values: [TelemetryMetric: Double], file: StaticString = #filePath, line: UInt = #line) throws {
        for (metric, value) in values {
            let response = try XCTUnwrap(DemoRawSignals.result(pid: metric.pid, value: value).responses.first, file: file, line: line)
            let decoded = try XCTUnwrap(response.decodedValue, file: file, line: line)
            XCTAssertEqual(decoded, value, accuracy: 0.000000001, "PID \(metric.pid)", file: file, line: line)
        }
    }
}
