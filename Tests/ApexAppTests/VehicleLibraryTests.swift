import ApexCore
import XCTest
@testable import ApexApp

@MainActor
final class VehicleLibraryTests: XCTestCase {
    func testPhaetonArtworkTracksMajorExteriorEra() throws {
        let catalog = VehicleCatalog.shared
        let early = try XCTUnwrap(catalog.search(query: "Phaeton", year: 2004, limit: 1).first)
        let facelift = try XCTUnwrap(catalog.search(query: "Phaeton", year: 2014, limit: 1).first)
        XCTAssertEqual(VehicleArtworkDescriptor.resolve(early).resource, "vehicle-phaeton-early")
        XCTAssertEqual(VehicleArtworkDescriptor.resolve(facelift).resource, "vehicle-phaeton-facelift")
        XCTAssertEqual(VehicleArtworkDescriptor.resolve(facelift).labelKey, "art.model")
    }

    func testSizeClassRetainsGenericPassengerArtworkLabel() throws {
        let record = try XCTUnwrap(VehicleCatalog.shared.vehicles.first {
            $0.bodyStyle == "Compact Cars" && !$0.model.lowercased().contains("coupe") && !$0.model.lowercased().contains("convertible") && !$0.model.lowercased().contains("cabriolet") && !$0.model.lowercased().contains("roadster") && $0.make != "Volkswagen" && $0.make != "Porsche"
        })
        let descriptor = VehicleArtworkDescriptor.resolve(record)
        XCTAssertEqual(descriptor.resource, "vehicle-body-passenger")
        XCTAssertEqual(descriptor.labelKey, "art.body.passenger")
        XCTAssertNil(descriptor.representedModel)
    }

    func testVINFamilyArtworkDoesNotRequireAnExactEngineVariant() throws {
        let result = VehicleCatalog.shared.identify(vin: "WVWZZZ3DZDD000001")
        XCTAssertEqual(result.confidence, .exactModel)
        let identity = try XCTUnwrap(result.matches.first)
        XCTAssertNil(identity.engine)
        XCTAssertGreaterThan(result.candidates.count, 1)
        let artwork = VehicleArtworkDescriptor.resolve(nil, identity: identity)
        XCTAssertEqual(artwork.resource, "vehicle-phaeton-facelift")
        XCTAssertTrue(artwork.representedModel?.contains("Phaeton") == true)
    }

    func testLibraryFiltersRealVariantsAcrossModelYearEngineAndBody() async throws {
        let index = VehicleLibraryIndex()
        await index.load()
        XCTAssertGreaterThan(index.variantCount, 50_000)
        XCTAssertEqual(index.matchingVariantCount, index.variantCount)
        XCTAssertEqual(index.visible.first?.make, "Volkswagen")
        XCTAssertTrue(index.visible.first?.model.localizedCaseInsensitiveContains("Phaeton") == true)
        await index.filter(query: "Phaeton 3.0", make: "Volkswagen", year: 2014, body: "sedan")
        let family = try XCTUnwrap(index.visible.first)
        XCTAssertEqual(family.make, "Volkswagen")
        XCTAssertTrue(family.records.allSatisfy { $0.year == 2014 && $0.engine.contains("3.0") })
        XCTAssertEqual(index.matchingVariantCount, index.visible.reduce(0) { $0 + $1.records.count })
        XCTAssertLessThan(index.matchingVariantCount, index.variantCount)
        await index.filter(query: "vector-no-such-vehicle", make: "", year: nil, body: "")
        XCTAssertTrue(index.visible.isEmpty)
        XCTAssertEqual(index.matchingVariantCount, 0)
    }

    func testFamilyGroupingPreservesEveryPolestarConfigurationAndVariantSelection() async throws {
        let index = VehicleLibraryIndex()
        await index.load()
        XCTAssertEqual(index.families.flatMap(\.records).count, VehicleCatalog.shared.vehicles.count)
        await index.filter(query: "", make: "Polestar", year: nil, body: "")
        XCTAssertEqual(index.visible.map(\.model), ["1", "2", "3", "4"])
        let records = VehicleCatalog.shared.vehicles.filter { $0.make == "Polestar" }
        XCTAssertEqual(Set(index.visible.flatMap(\.records).map(\.id)), Set(records.map(\.id)))
        let family = try XCTUnwrap(index.visible.first { $0.model == "2" })
        let browser = VehicleConfigurationBrowser(family: family)
        XCTAssertTrue(browser.showsVariantChoices)
        XCTAssertFalse(browser.variants.contains("2 Dual Motor Perf Pack"))
        browser.variant = "2 Dual Motor Performance Pack"
        XCTAssertEqual(Set(browser.filtered.map(\.model)), ["2 Dual Motor Perf Pack", "2 Dual Motor Performance Pack"])
        let dual = try XCTUnwrap(browser.variants.first { $0.contains("Dual Motor") })
        browser.variant = dual
        XCTAssertFalse(browser.showsVariantChoices)
        XCTAssertEqual(Set(browser.filtered.map(\.id)), Set(family.records.filter { $0.model == dual }.map(\.id)))
        let selected = try XCTUnwrap(browser.filtered.first)
        browser.select(selected)
        browser.year = selected.year
        XCTAssertTrue(browser.explicitlySelected)
        XCTAssertEqual(browser.selected?.id, selected.id)
        browser.variant = try XCTUnwrap(browser.variants.first { $0.contains("Single Motor") })
        XCTAssertFalse(browser.explicitlySelected)
        XCTAssertTrue(browser.filtered.allSatisfy { $0.model == browser.variant })
        browser.clearFilters()
        XCTAssertTrue(browser.showsVariantChoices)
        await index.filter(query: "Dual Motor", make: "Polestar", year: nil, body: "")
        XCTAssertTrue(index.visible.contains { $0.model == "2" })
        XCTAssertTrue(index.visible.flatMap(\.records).allSatisfy { $0.model.contains("Dual Motor") })
    }

    func testGalleryUsesEachFamilyPhotographOnce() async {
        let index = VehicleLibraryIndex()
        await index.load()
        var owners: [String: String] = [:]
        for family in index.families {
            guard let photo = VehicleFamilyPhotoLibrary.shared.photograph(make: family.make, model: family.model) else { continue }
            let previous = owners.updateValue(family.id, forKey: photo.id)
            XCTAssertNil(previous, "Shared cover for \(previous ?? "") and \(family.id)")
        }
        XCTAssertGreaterThan(owners.count, 300)
    }

    func testSearchIntersectsTranslatedSpecificationsOnTheSameConfiguration() async {
        let index = VehicleLibraryIndex()
        await index.load()
        let expected = VehicleCatalog.shared.vehicles.filter {
            $0.make == "Polestar" && $0.year == 2024 && $0.model.contains("Dual Motor") &&
                $0.fuel == "Electricity" && $0.drive == "All-Wheel Drive"
        }
        XCTAssertFalse(expected.isEmpty)
        await index.filter(query: "Polestar dual 2024 elektrizitat allradantrieb", make: "", year: nil, body: "")
        XCTAssertEqual(Set(index.visible.flatMap(\.records).map(\.id)), Set(expected.map(\.id)))
        await index.filter(query: "Polestar single 2024 allradantrieb", make: "", year: nil, body: "")
        XCTAssertEqual(index.matchingVariantCount, 0)
    }

    func testDriveVariantsKeepDistinctBaseModels() {
        for model in ["Encore AWD", "Encore FWD"] {
            XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "Buick", model: model), "Encore")
        }
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "Buick", model: "Encore GX FWD"), "Encore GX")
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "BMW", model: "Serie 3"), "3 Series")
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "Mercedes-Benz", model: "Classe E"), "E-Class")
    }

    func testLibraryCopyHasBothGermanAndEnglishEntries() {
        XCTAssertEqual(L10n.text("library.title", table: "VehicleLibrary", language: .german), "Fahrzeugbibliothek")
        XCTAssertEqual(L10n.text("library.title", table: "VehicleLibrary", language: .english), "Vehicle library")
        XCTAssertNotEqual(L10n.text("art.model.description", table: "VehicleLibrary", language: .german), "art.model.description")
    }

    func testEuropeanModelAliasesPreserveSeparateFamilies() async throws {
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "BMW", model: "320i"), "3 Series")
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "BMW", model: "i3"), "i3")
        XCTAssertEqual(VehicleLibrarySearch.familyModel(make: "Mercedes-Benz", model: "C 300"), "C-Class")
        XCTAssertFalse(VehicleLibrarySearch.matches(["c", "klasse"], in: "mercedes glc klasse"))
        let index = VehicleLibraryIndex()
        await index.load()
        await index.filter(query: "BMW 3er", make: "", year: nil, body: "")
        XCTAssertTrue(index.visible.contains { $0.model == "3 Series" })
        XCTAssertTrue(index.visible.allSatisfy { $0.make == "BMW" })
        await index.filter(query: "VW Phaeton", make: "", year: 2014, body: "")
        XCTAssertTrue(index.visible.contains { $0.model == "Phaeton" })
    }

    func testConfigurationFocusRequiresChoiceAndComparisonSurvivesFilters() throws {
        let records = VehicleCatalog.shared.vehicles.filter { $0.make == "Volkswagen" && $0.model == "Phaeton" }
        let family = VehicleLibraryFamily(records: records)
        let browser = VehicleConfigurationBrowser(family: family)
        XCTAssertNotNil(browser.selected)
        XCTAssertFalse(browser.explicitlySelected)
        browser.clearFilters()
        let first = try XCTUnwrap(browser.filtered.first)
        browser.select(first)
        XCTAssertTrue(browser.explicitlySelected)
        for record in family.records.prefix(3) { browser.toggleComparison(record) }
        XCTAssertEqual(browser.comparison.count, 2)
        browser.query = "no-such-configuration"
        XCTAssertNil(browser.selected)
        XCTAssertFalse(browser.explicitlySelected)
        XCTAssertEqual(browser.comparison.count, 2)
        browser.clearFilters()
        XCTAssertFalse(browser.filtered.isEmpty)
        XCTAssertFalse(browser.explicitlySelected)
        let focused = VehicleConfigurationBrowser(family: family, selectedID: first.id)
        XCTAssertTrue(focused.explicitlySelected)
        XCTAssertEqual(focused.selected?.id, first.id)
    }

    func testComparisonKeepsSourceYearBasisAndMissingFactoryValues() throws {
        let catalog = VehicleCatalog.shared.vehicles
        let official = try XCTUnwrap(catalog.first { $0.technicalReference != nil })
        let epa = try XCTUnwrap(catalog.first { $0.make == "Volkswagen" && $0.model.contains("Phaeton") && $0.id.hasPrefix("epa:") })
        let rows = VehicleCatalogComparison.rows(left: official, right: epa)
        XCTAssertEqual(rows.first { $0.id == "detail.yearBasis" }?.left, official.yearLabel)
        XCTAssertEqual(rows.first { $0.id == "detail.source" }?.right, epa.sourceName)
        XCTAssertEqual(rows.first { $0.id == "factory.torque" }?.right, "—")
        XCTAssertEqual(rows.first { $0.id == "configuration.sourceID" }?.left, official.id)
        XCTAssertTrue(rows.first { $0.id == "configuration.sourceID" }?.differs == true)
        let listing = try XCTUnwrap(catalog.first { $0.yearBasis == .marketListing })
        let marketRows = VehicleCatalogComparison.rows(left: listing, right: epa)
        XCTAssertEqual(marketRows.first { $0.id == "detail.referenceDate" }?.left, listing.referenceDate)
    }

}
