import Foundation
import Darwin
import XCTest
@testable import ApexCore

final class LocalizationTests: XCTestCase {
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

    private var resourceDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/ApexCore/Resources")
    }

    func testGermanAndEnglishTablesHaveIdenticalKeysAndFormatArguments() throws {
        let germanDirectory = resourceDirectory.appendingPathComponent("de.lproj")
        let tables = try FileManager.default.contentsOfDirectory(at: germanDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "strings" }
        XCTAssertFalse(tables.isEmpty)
        for germanURL in tables {
            let german = try strings(at: germanURL)
            let english = try strings(at: resourceDirectory.appendingPathComponent("en.lproj").appendingPathComponent(germanURL.lastPathComponent))
            XCTAssertEqual(Set(german.keys), Set(english.keys), germanURL.lastPathComponent)
            for key in german.keys {
                let de = try XCTUnwrap(german[key])
                let en = try XCTUnwrap(english[key])
                XCTAssertFalse(de.isEmpty, "Empty German translation: \(key)")
                XCTAssertFalse(en.isEmpty, "Empty English translation: \(key)")
                XCTAssertEqual(formatArguments(de), formatArguments(en), "Format mismatch: \(key)")
            }
        }
        let englishTables = try FileManager.default.contentsOfDirectory(at: resourceDirectory.appendingPathComponent("en.lproj"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "strings" }.map(\.lastPathComponent)
        XCTAssertEqual(Set(tables.map(\.lastPathComponent)), Set(englishTables))
    }

    func testGermanIsTheDefaultAndSelectionPersists() {
        let previous = UserDefaults.standard.object(forKey: "vector.app.language")
        defer {
            if let previous { UserDefaults.standard.set(previous, forKey: "vector.app.language") }
            else { UserDefaults.standard.removeObject(forKey: "vector.app.language") }
        }
        UserDefaults.standard.removeObject(forKey: "vector.app.language")
        XCTAssertEqual(L10n.language, .german)
        XCTAssertEqual(L10n.text("Vehicle overview"), "Fahrzeugübersicht")
        L10n.language = .english
        XCTAssertEqual(UserDefaults.standard.string(forKey: "vector.app.language"), "en")
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "AppleLanguages"), ["en"])
        XCTAssertEqual(L10n.text("Vehicle overview"), "Vehicle overview")
    }

    func testEveryLiteralLocalizationKeyExistsInBothLanguages() throws {
        let sources = resourceDirectory.deletingLastPathComponent().deletingLastPathComponent()
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        let regex = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\(\"([^\"\\]+)\"\s*(?:,\s*table:\s*\"([^\"\\]+)\")?"#)
        var cached: [String: [String: String]] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let keyRange = Range(match.range(at: 1), in: source),
                      let wholeRange = Range(match.range, in: source) else { continue }
                if source[wholeRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("+") { continue }
                let key = String(source[keyRange])
                let table = Range(match.range(at: 2), in: source).map { String(source[$0]) } ?? "Localizable"
                for language in ["de", "en"] {
                    let cacheKey = language + "/" + table
                    if cached[cacheKey] == nil {
                        cached[cacheKey] = try strings(at: resourceDirectory.appendingPathComponent(language + ".lproj/" + table + ".strings"))
                    }
                    XCTAssertNotNil(cached[cacheKey]?[key], "Missing \(cacheKey): \(key) in \(file.lastPathComponent)")
                }
            }
        }
    }

    func testExistingMessagesErrorsAndNumbersUpdateWithTheLanguage() {
        let previous = L10n.language
        defer { L10n.language = previous }
        let message = LocalizedMessage.failure(TransportError.system("Adapter connection failed", ECONNREFUSED))
        let wrapped = LocalizedMessage.wrappedError("Export failed · %@", CocoaError(.fileWriteNoPermission))
        L10n.language = .german
        XCTAssertTrue(message.text.contains("Verbindung abgelehnt"))
        XCTAssertTrue(wrapped.text.contains("Zugriff"))
        XCTAssertEqual(L10n.number(14.25, decimals: 2), "14,25")
        L10n.language = .english
        XCTAssertTrue(message.text.contains("Connection refused"))
        XCTAssertTrue(wrapped.text.contains("denied"))
        XCTAssertEqual(L10n.number(14.25, decimals: 2), "14.25")
    }

    func testNativePermissionDescriptionsShipInBothLanguages() throws {
        let packaging = resourceDirectory.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("packaging")
        let german = try strings(at: packaging.appendingPathComponent("de.lproj/InfoPlist.strings"))
        let english = try strings(at: packaging.appendingPathComponent("en.lproj/InfoPlist.strings"))
        XCTAssertEqual(Set(german.keys), Set(english.keys))
        for key in ["NSBluetoothAlwaysUsageDescription", "NSLocalNetworkUsageDescription"] {
            XCTAssertNotNil(german[key])
            XCTAssertNotEqual(german[key], english[key])
        }
        let info = try Data(contentsOf: packaging.appendingPathComponent("Info.plist"))
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        XCTAssertEqual(dictionary["CFBundleDevelopmentRegion"] as? String, "de")
    }

    func testValidationEvidenceAndEditableNumbersFollowTheSelectedLanguage() throws {
        let parameter = ParameterDefinition(id: "volts", name: .init(en: "Voltage"), did: HexBytes([0, 1]),
                                            length: 1, scale: 0.1, unit: "V", decimals: 1)
        L10n.language = .english
        let captured = DefinitionValidator.validate(parameter: parameter, samples: [.init(timestamp: Date(), bytes: [123])])
        let report = try JSONDecoder().decode(ValidationReport.self, from: JSONEncoder().encode(captured))
        XCTAssertEqual(report.latestFormattedValue, "12.3 V")
        XCTAssertTrue(report.reasons.joined().contains("Module answered"))
        L10n.language = .german
        XCTAssertEqual(report.latestFormattedValue, "12,3 V")
        XCTAssertTrue(report.reasons.joined().contains("Steuergerät"))
        XCTAssertEqual(L10n.editableDecimal(-0.005), "-0,005")
        XCTAssertEqual(L10n.decimalInput("-0,005"), -0.005)
        XCTAssertEqual(L10n.decimalInput("1.5e-2"), 0.015)
        XCTAssertNil(L10n.decimalInput("1,2.3"))
    }

    func testBundledDefinitionsTranslateKnownNamesAndPreserveUserLabels() throws {
        let pack = try XCTUnwrap(BrandPackLibrary.onDemandPack("obdb-audi-tt"))
        let module = try XCTUnwrap(pack.modules.first { $0.id == "70B" })
        let tire = try XCTUnwrap(module.parameters?.first { $0.id == "tt-tp-1" })
        L10n.language = .german
        XCTAssertEqual(module.name.text, "Steuergerät 70B")
        XCTAssertEqual(tire.name.text, "Druck an Reifen 1")
        let custom = try JSONDecoder().decode(LocalizedName.self, from: Data(#"{"en":"Tire #1 pressure"}"#.utf8))
        XCTAssertEqual(custom.text, "Tire #1 pressure")
        L10n.language = .english
        XCTAssertEqual(tire.name.text, "Tire #1 pressure")
    }

    private func strings(at url: URL) throws -> [String: String] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String], url.path)
    }

    private func formatArguments(_ value: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"%(?:\d+\$)?[-+#0 ]*\d*(?:\.\d+)?(?:hh|h|ll|l|z|t|j)?([@diuoxXfFeEgGcCsSp%])"#)
        return regex.matches(in: value, range: NSRange(value.startIndex..., in: value)).compactMap { match in
            guard let range = Range(match.range(at: 1), in: value) else { return nil }
            return String(value[range])
        }
    }
}
