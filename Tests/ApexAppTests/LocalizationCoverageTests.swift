import ApexCore
import Foundation
import Observation
import XCTest
@testable import ApexApp

final class LocalizationCoverageTests: XCTestCase {
    private var originalDefaults: [String: Any] = [:]
    private let preferenceKeys = ["vector.app.language", "AppleLanguages"]

    override func setUp() {
        super.setUp()
        for key in preferenceKeys { originalDefaults[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() {
        for key in preferenceKeys {
            if let value = originalDefaults[key] { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        originalDefaults = [:]
        super.tearDown()
    }

    func testVisibleLabelsUseLocalizationResources() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appendingPathComponent("Sources/ApexApp")
        let pattern = #"\b(?:Text|Button|Label|Toggle|Picker|ProgressView|InstrumentCaption|ContentUnavailableView)\(\s*\"([^\"\\]*)\""#
        let regex = try NSRegularExpression(pattern: pattern)
        let allowed = Set(["OBDVEKTOR", "OBDVektor", "30 s", "1 min", "5 min", "⌘F", "r = "])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "swift" {
            let name = file.lastPathComponent
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let literal = String(source[range])
                if literal.range(of: "[A-Za-z]", options: .regularExpression) != nil {
                    XCTAssertTrue(allowed.contains(literal), "Unlocalized visible label in \(name): \(literal)")
                }
            }
        }
    }

    @MainActor
    func testSettingsSelectionInvalidatesLocalizedViewsAndPersistsAcrossLaunches() {
        L10n.language = .english
        let store = Workbench(startInDemo: false, definitionsDirectory: nil)
        defer { store.shutdown() }

        for (language, done) in [(AppLanguage.german, "Fertig"), (.english, "Done")] {
            let change = expectation(description: "View reading a translated label is invalidated")
            withObservationTracking {
                _ = L10n.text("Done")
            } onChange: {
                change.fulfill()
            }
            store.localeLanguage = language
            wait(for: [change], timeout: 1)
            XCTAssertEqual(L10n.text("Done"), done)
            let restored = Workbench(startInDemo: false, definitionsDirectory: nil)
            XCTAssertEqual(restored.localeLanguage, language)
            restored.shutdown()
        }
    }

    @MainActor
    func testStoredVehiclePresentationSwitchesImmediately() {
        let previous = L10n.language
        defer { L10n.language = previous }
        let vehicle = VehicleProfile()
        let monitor = ReadinessItem(id: "test", name: "Oxygen sensor", complete: true, ecu: "7E8")
        L10n.language = .german
        XCTAssertEqual(vehicle.localizedName, "Ihr Fahrzeug")
        XCTAssertEqual(monitor.localizedName, "Lambdasonde")
        L10n.language = .english
        XCTAssertEqual(vehicle.localizedName, "Your vehicle")
        XCTAssertEqual(monitor.localizedName, "Oxygen sensor")
    }
}
