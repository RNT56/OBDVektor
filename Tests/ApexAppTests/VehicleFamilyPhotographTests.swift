import ApexCore
import XCTest
@testable import ApexApp

@MainActor
final class VehicleFamilyPhotographTests: XCTestCase {
    func testRealFamilyLookupUsesExplicitAliasesAndKeepsMakeBoundary() throws {
        let library = VehicleFamilyPhotoLibrary.shared
        let phaeton = try XCTUnwrap(library.photograph(make: "Volkswagen", model: "Phaeton"))
        XCTAssertEqual(library.photograph(make: "VW", model: "PHAETON")?.id, phaeton.id)
        XCTAssertNil(library.photograph(make: "Audi", model: "Phaeton"))
        XCTAssertNil(library.photograph(make: "Volkswagen", model: "Phaeton 2009"))
        XCTAssertNil(library.photograph(make: "Volkswagen", model: "Golf Plus Unknown"))
        XCTAssertNotNil(library.image(for: phaeton))
    }

    func testBundledPhotographsKeepCompleteAttributionAndValidatedSourceLinks() {
        let library = VehicleFamilyPhotoLibrary.shared
        XCTAssertFalse(library.photographs.isEmpty)
        XCTAssertEqual(Set(library.photographs.map(\.id)).count, library.photographs.count)
        for photograph in library.photographs {
            for language in AppLanguage.allCases {
                XCTAssertFalse(photograph.familyName(in: language).isEmpty, "Missing family name for \(photograph.entityID)")
            }
            XCTAssertNotNil(library.image(for: photograph), "Missing or invalid bundled photograph \(photograph.resource)")
            XCTAssertFalse(photograph.artist.isEmpty)
            XCTAssertFalse(photograph.license.isEmpty)
            XCTAssertFalse(photograph.modifications.isEmpty)
            XCTAssertTrue(photograph.resource.hasPrefix("vehicle-family-q"))
            XCTAssertEqual(URL(string: photograph.sourceURL)?.host, "commons.wikimedia.org")
            XCTAssertEqual(URL(string: photograph.licenseURL)?.host, "creativecommons.org")
            XCTAssertEqual(URL(string: photograph.entityURL)?.host, "www.wikidata.org")
        }
    }
}
