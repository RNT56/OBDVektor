import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class PresentationPreferencesTests: XCTestCase {
    func testFreshPreferencesOpenConnectionAndHideVINByDefault() throws {
        let suite = "VectorPresentationPreferences-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = archiveDirectory()
        let store = Workbench(recordingArchive: RecordingArchive(directory: folder), telemetryPreferences: preferences)
        defer { cleanup([store], preferences: preferences, suite: suite, folder: folder) }

        XCTAssertTrue(store.hideVINByDefault)
        XCTAssertEqual(store.status, .disconnected)
        XCTAssertTrue(store.showConnection)
        XCTAssertTrue(store.readings.isEmpty)
        XCTAssertTrue(store.supportedPIDs.isEmpty)
        XCTAssertNil(store.moduleScan)
    }

    func testLegacyDemoPreferenceStillOpensConnectionSetup() throws {
        let suite = "VectorPresentationPreferences-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = archiveDirectory()
        let archive = RecordingArchive(directory: folder)
        let initial = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        preferences.set(true, forKey: "vector.launchDemoOnStartup")
        initial.hideVINByDefault = false
        let reloaded = Workbench(recordingArchive: archive, telemetryPreferences: preferences)
        defer { cleanup([initial, reloaded], preferences: preferences, suite: suite, folder: folder) }

        XCTAssertFalse(reloaded.hideVINByDefault)
        XCTAssertEqual(reloaded.status, .disconnected)
        XCTAssertTrue(reloaded.showConnection)
        XCTAssertFalse(reloaded.agentAccess.includeVIN)
    }

    func testExplicitStartupOverridesPreserveControlledInitialization() throws {
        let suite = "VectorPresentationPreferences-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = archiveDirectory()
        let archive = RecordingArchive(directory: folder)
        let initial = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        let forcedDemo = Workbench(startInDemo: true, recordingArchive: archive, telemetryPreferences: preferences)
        let forcedDisconnected = Workbench(startInDemo: false, recordingArchive: archive, telemetryPreferences: preferences)
        defer { cleanup([initial, forcedDemo, forcedDisconnected], preferences: preferences, suite: suite, folder: folder) }

        XCTAssertEqual(forcedDemo.status, .demo)
        XCTAssertFalse(forcedDemo.showConnection)
        XCTAssertEqual(forcedDisconnected.status, .disconnected)
        XCTAssertFalse(forcedDisconnected.showConnection)
    }

    func testVINRevealIsTemporaryAndMaskedAccessibilityExcludesFullIdentifier() {
        let vin = "WP0AB2A90MS000001"
        var presentation = VINDisplayState()
        XCTAssertFalse(presentation.isVisible(for: vin, hidingByDefault: true))
        let masked = presentation.value(for: vin, hidingByDefault: true)
        XCTAssertNotEqual(masked, vin)
        XCTAssertEqual(masked.count, vin.count)
        XCTAssertTrue(masked.hasSuffix("0001"))
        XCTAssertFalse(presentation.accessibilityValue(for: vin, hidingByDefault: true).contains(vin))

        presentation.toggle(for: vin, hidingByDefault: true)
        XCTAssertEqual(presentation.value(for: vin, hidingByDefault: true), vin)
        let differentVIN = "WVWZZZ3DZDE000002"
        XCTAssertNotEqual(presentation.value(for: differentVIN, hidingByDefault: true), differentVIN)
        XCTAssertFalse(presentation.accessibilityValue(for: differentVIN, hidingByDefault: true).contains(differentVIN))
        presentation.reset()
        XCTAssertNotEqual(presentation.value(for: vin, hidingByDefault: true), vin)
        XCTAssertEqual(presentation.value(for: vin, hidingByDefault: false), vin)
        presentation.toggle(for: vin, hidingByDefault: false)
        XCTAssertNotEqual(presentation.value(for: vin, hidingByDefault: false), vin)
        presentation.reset()
        XCTAssertEqual(presentation.value(for: "1234", hidingByDefault: true), "••••")
        XCTAssertFalse(presentation.accessibilityValue(for: "1234", hidingByDefault: true).contains("1234"))
    }

    private func archiveDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("VectorPresentationPreferences-\(UUID().uuidString)/Sessions", isDirectory: true)
    }

    private func cleanup(_ stores: [Workbench], preferences: UserDefaults, suite: String, folder: URL) {
        stores.forEach { $0.shutdown() }
        preferences.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }
}
