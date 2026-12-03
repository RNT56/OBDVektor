import XCTest
@testable import ApexCore

final class BluetoothLETests: XCTestCase {
    func testVehicleWritesAreRejectedBeforeBluetoothIsStarted() async throws {
        let transport = BluetoothLETransport(adapterID: UUID())
        for command in ["04", "0800", "ATSH123", "2EF19000", "14FFFFFF", "010C\r04", "010C\n04"] {
            do {
                _ = try await transport.exchange(command, timeout: .seconds(1))
                XCTFail("Accepted prohibited command \(command.debugDescription)")
            } catch let error as TransportError {
                // Undefined requests are prohibited; tiered ones are denied without a grant.
                if let tier = AdapterCommandPolicy.tier(for: command) {
                    XCTAssertEqual(error, .accessDenied(tier), command)
                    XCTAssertGreaterThan(tier, .read)
                } else {
                    XCTAssertEqual(error, .prohibitedCommand, command)
                }
            }
        }
        await transport.close()
    }

    func testReadRequiresAnExplicitConnection() async throws {
        let transport = BluetoothLETransport(adapterID: UUID())
        do {
            _ = try await transport.exchange("010C", timeout: .seconds(1))
            XCTFail("Read succeeded before connecting")
        } catch let error as BluetoothLEError {
            guard case .disconnected = error else { return XCTFail("Unexpected error \(error)") }
        }
        // Closing an unused transport is safe and never constructs a central manager.
        await transport.close()
        await transport.close()
    }

    @MainActor
    func testDiscoveryIsIdleUntilTheUserScans() {
        let discovery = BluetoothLEDiscovery()
        XCTAssertFalse(discovery.isScanning)
        XCTAssertTrue(discovery.adapters.isEmpty)
        discovery.stop()
        XCTAssertFalse(discovery.isScanning)
    }
}
