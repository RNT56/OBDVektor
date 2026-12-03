import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AssistantPrivacyTests: XCTestCase {
    func testOrdinaryGermanAndEnglishProseRemainsReadable() {
        for text in ["Stabiler Temperaturverlauf", "TEMPERATURVERLAUF", "temperature trends", "characterizations", "representativeness", "FIN will remain hidden", "VIN: will remain hidden", "FIN bleibt weiterhin verborgen", "VIN: bleibt weiterhin verborgen"] {
            XCTAssertEqual(AssistantPrivacy.redact(text), text)
            XCTAssertFalse(AssistantPrivacy.containsVINBytes(Array(text.utf8)))
        }
    }

    func testUnknownIdentifiersRemainProtectedWithoutChecksumOrCaseAssumptions() {
        for token in ["wvwzzz3dz6d000123", "ABCDEFGHJKLMNPR1T", "12345678901234567"] {
            XCTAssertEqual(AssistantPrivacy.redact("Value: \(token)."), "Value: [VIN omitted].")
            XCTAssertTrue(AssistantPrivacy.containsVINBytes([0xFF] + Array(token.utf8) + [0]))
        }
        for token in ["VIN: ABCDEFGHJKLMNPRST", "fin = ABCDEFGHJKLMNPRST"] {
            XCTAssertTrue(AssistantPrivacy.redact(token).contains("[VIN omitted]"))
            XCTAssertTrue(AssistantPrivacy.containsVINBytes(Array(token.utf8)))
        }
    }

    func testObservedAndSuppliedIdentifiersAreAlwaysRedactedEvenWithoutDigits() {
        let registered = "ZZABCDEFGHJKLMNPR"
        AssistantPrivacy.registerVIN(registered)
        XCTAssertEqual(AssistantPrivacy.redact("prefix\(registered.lowercased())suffix"), "prefix[VIN omitted]suffix")
        let formatted = registered.map(String.init).joined(separator: "-")
        XCTAssertEqual(AssistantPrivacy.redact(formatted), "[VIN omitted]")
        XCTAssertTrue(AssistantPrivacy.containsVINBytes(Array(formatted.utf8)))
        XCTAssertEqual(AssistantPrivacy.redact("ABCDEFGHJKLMNPRST", knownVINs: ["ABCDEFGHJKLMNPRST"]), "[VIN omitted]")
    }

    func testJSONOmitsExplicitIdentifierFieldsAndRawPayloadWithoutMaskingMeasurements() throws {
        let bytes = Array("wvwzzz3dz6d000123".utf8).map { String(format: "%02X", $0) }.joined(separator: " ")
        let source: [String: Any] = ["FIN": "ABCDEFGHJKLMNPRST", "vin": "private", "note": "Stabiler Temperaturverlauf", "hex": bytes, "measurement": 12345678901234567]
        let data = try JSONSerialization.data(withJSONObject: source)
        let redacted = try AssistantPrivacy.redactJSON(String(decoding: data, as: UTF8.self), knownVINs: [])
        let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(redacted.utf8)) as? [String: Any])
        XCTAssertNil(result["FIN"])
        XCTAssertNil(result["vin"])
        XCTAssertEqual(result["note"] as? String, "Stabiler Temperaturverlauf")
        XCTAssertEqual(result["identifier_redacted"] as? Bool, true)
        XCTAssertEqual(result["measurement"] as? Int, 12345678901234567)
    }
}
