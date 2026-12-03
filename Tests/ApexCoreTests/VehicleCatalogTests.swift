import XCTest

@testable import ApexCore

final class VehicleCatalogTests: XCTestCase {
  private var catalog: VehicleCatalog { .shared }

  func testBundledOfficialDatasetsHaveExpectedCoverage() {
    XCTAssertNil(catalog.loadError)
    XCTAssertEqual(catalog.statistics.vehicles, 56_089)
    XCTAssertEqual(catalog.statistics.makes, 160)
    XCTAssertGreaterThan(catalog.statistics.models, 5_000)
    XCTAssertEqual(catalog.statistics.worldManufacturerIdentifiers, 13_048)
    XCTAssertGreaterThan(catalog.statistics.identityPatterns, 690_000)
    XCTAssertEqual(catalog.statistics.firstYear, 1984)
    XCTAssertEqual(catalog.statistics.lastYear, 2027)
    XCTAssertTrue(catalog.provenance.contains("epaSHA256"))
    XCTAssertEqual(Set(catalog.vehicles.map(\.id)).count, catalog.vehicles.count)
  }

  func testSearchCrossReferencesRealYearEngineAndSource() throws {
    let accord = try XCTUnwrap(catalog.search(query: "Accord", make: "Honda", year: 2003).first)
    XCTAssertEqual(accord.model, "Accord")
    XCTAssertTrue(accord.engine.contains("L"))
    XCTAssertTrue(accord.source.hasPrefix("https://www.fueleconomy.gov/ws/rest/vehicle/"))
    XCTAssertEqual(catalog.vehicle(id: accord.id), accord)
    XCTAssertTrue(
      catalog.search(query: "Model 3", make: "Tesla", year: 2024).contains {
        $0.fuel == "Electricity"
      })
    XCTAssertFalse(catalog.search(query: "Corolla", make: "Toyota", year: 1993).isEmpty)
    XCTAssertFalse(catalog.search(query: "Golf", make: "Volkswagen", year: 2015).isEmpty)
    XCTAssertTrue(catalog.search(query: "definitely not a real vehicle 123456").isEmpty)
    XCTAssertTrue(catalog.search(limit: 0).isEmpty)
  }

  func testPhaetonSupplementSpansAllProductionYearsAndKeepsAmbiguity() {
    let phaetons = catalog.vehicles.filter { $0.id.hasPrefix("vw:phaeton:") }
    XCTAssertEqual(Set(phaetons.map(\.year)), Set(2002...2016))
    XCTAssertTrue(phaetons.contains { $0.engine.contains("V10 TDI") })
    XCTAssertTrue(
      phaetons.contains { $0.engine.contains("3.0 V6 TDI") && $0.engine.contains("180 kW") })
    XCTAssertTrue(phaetons.contains { $0.engine.contains("W12") && $0.engine.contains("309 kW") })
    XCTAssertTrue(phaetons.contains { $0.engine.contains("W12") && $0.engine.contains("331 kW") })
    XCTAssertTrue(phaetons.filter { $0.year == 2010 }.allSatisfy { $0.generation == "GP2 / GP3" })
    XCTAssertTrue(
      phaetons.allSatisfy { $0.qualifiers.contains(where: { $0.contains("3,001 mm") }) })
    XCTAssertTrue(
      phaetons.filter { $0.year > 2011 && $0.engine.contains("W12") }.allSatisfy {
        $0.qualifiers.contains(where: { $0.contains("discrepancy") })
      })
  }

  func testKnownHondaVINMatchesManufacturerModelYearAndEngine() {
    let result = catalog.identify(vin: "1HGCM82633A004352", referenceYear: 2026)
    XCTAssertTrue(result.isValid)
    XCTAssertEqual(result.possibleYears, [2003])
    XCTAssertEqual(result.modelHint, "Accord")
    XCTAssertEqual(result.confidence, .exactModel)
    XCTAssertTrue(
      result.matches.contains { $0.make == "Honda" && $0.engine?.contains("3") == true })
    XCTAssertTrue(
      result.candidates.allSatisfy {
        $0.year == 2003 && $0.make == "Honda" && $0.model.hasPrefix("Accord")
      })
    XCTAssertFalse(result.candidates.isEmpty)
  }

  func testEuropeanPhaetonVINUsesFactoryCodeWithoutInventingEngine() {
    let result = catalog.identify(vin: "wvwzzz3dzdd000001", referenceYear: 2026)
    XCTAssertTrue(result.isValid)
    XCTAssertEqual(result.vin, "WVWZZZ3DZDD000001")
    XCTAssertEqual(result.modelHint, "Phaeton")
    XCTAssertEqual(result.possibleYears, [2013])
    XCTAssertEqual(result.confidence, .exactModel)
    XCTAssertTrue(result.matches.allSatisfy { $0.engine == nil })
    XCTAssertGreaterThan(result.candidates.count, 1)
    XCTAssertTrue(result.candidates.allSatisfy { $0.model == "Phaeton" && $0.year == 2013 })
  }

  func testThirtyYearCycleAndInvalidVINStayExplicit() {
    let unknown = catalog.identify(vin: "ZZZAAAAA0GA000001", referenceYear: 2026)
    XCTAssertTrue(unknown.isValid)
    XCTAssertEqual(unknown.possibleYears, [1986, 2016])
    XCTAssertEqual(unknown.confidence, .unknown)
    XCTAssertNil(unknown.modelHint)
    XCTAssertFalse(catalog.identify(vin: "1HGCM82643A004352").isValid)
    XCTAssertFalse(catalog.identify(vin: "1HGCM82633A00435I").isValid)
    XCTAssertFalse(catalog.identify(vin: "WVWZZZ3D").isValid)
    XCTAssertTrue(catalog.identify(vin: "WVWZZZ3DZDD000001' OR 1=1 --").matches.isEmpty)
  }
}

extension VehicleCatalogTests {
  func testOpenEndedVINSchemaWorksInBothApplicationLanguages() {
    let original = L10n.language
    defer { L10n.language = original }
    for language in AppLanguage.allCases {
      L10n.language = language
      let result = catalog.identify(vin: "1HGCM82633A004352", referenceYear: 2026)
      XCTAssertEqual(result.possibleYears, [2003], language.rawValue)
      XCTAssertEqual(result.modelHint, "Accord", language.rawValue)
      XCTAssertEqual(result.confidence, .exactModel, language.rawValue)
      XCTAssertTrue(result.matches.contains { $0.engine == "J30A4" }, language.rawValue)
    }
  }
}

extension VehicleCatalogTests {
  func testEuropeanDailyDriversHaveRealDatedMarketConfigurations() throws {
    for (make, model) in [
      ("Škoda", "Octavia"), ("SEAT", "Leon"), ("Renault", "Clio"), ("Peugeot", "208"),
    ] {
      let records = catalog.search(make: make, model: model, year: 2015, limit: 500)
        .filter { $0.id.hasPrefix("ademe:") }
      XCTAssertFalse(records.isEmpty, "\(make) \(model)")
      XCTAssertTrue(
        records.allSatisfy { $0.yearBasis == .marketListing && $0.referenceDate == "2015-03" })
      XCTAssertTrue(records.contains { $0.fuel == "Diesel" })
      XCTAssertTrue(
        records.allSatisfy {
          !$0.engine.isEmpty && !$0.transmission.isEmpty && $0.region == "France"
        })
      XCTAssertTrue(
        records.allSatisfy { $0.sourceName.contains("ADEME") && $0.source.contains("data.gouv.fr") }
      )
    }
    let dieselGolf = catalog.search(
      query: "TDI", make: "Volkswagen", model: "Golf", year: 2015, limit: 500
    )
    .filter { $0.id.hasPrefix("ademe:") && $0.fuel == "Diesel" }
    XCTAssertFalse(dieselGolf.isEmpty)
  }

  func testCurrentEuropeanSnapshotRetainsPublishersDateAndLicense() throws {
    let current = catalog.vehicles.filter { $0.id.hasPrefix("ademe:2026-11-15:") }
    XCTAssertEqual(current.count, 668)
    XCTAssertTrue(
      current.allSatisfy {
        $0.year == 2026 && $0.yearBasis == .marketListing && $0.referenceDate == "2026-11-15"
      })
    XCTAssertTrue(current.contains { $0.make == "Škoda" && $0.model == "Octavia" })
    XCTAssertTrue(current.contains { $0.make == "Renault" && $0.model == "Clio" })
    XCTAssertTrue(current.contains { $0.make == "Peugeot" && $0.model == "208" })
    let data = try XCTUnwrap(catalog.provenance.data(using: .utf8))
    let provenance = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let supplement = try XCTUnwrap(provenance["europeanMarketSupplement"] as? [String: Any])
    XCTAssertEqual(supplement["records"] as? Int, 5_280)
    XCTAssertEqual(supplement["sourceRows"] as? Int, 24_484)
    XCTAssertTrue((supplement["licence"] as? String)?.contains("Open Licence") == true)
  }

  func testMarketListingYearNeverBecomesAVINModelYearCandidate() {
    let phaeton2015 = catalog.identify(vin: "WVWZZZ3DZFD000001", referenceYear: 2026)
    XCTAssertEqual(phaeton2015.possibleYears, [2015])
    XCTAssertEqual(phaeton2015.modelHint, "Phaeton")
    XCTAssertFalse(phaeton2015.candidates.isEmpty)
    XCTAssertTrue(phaeton2015.candidates.allSatisfy { $0.yearBasis != .marketListing })
  }

  func testMarketDateLabelsStayExplicitInBothLanguages() throws {
    let record = try XCTUnwrap(catalog.vehicles.first { $0.id.hasPrefix("ademe:2026-11-15:") })
    let original = L10n.language
    defer { L10n.language = original }
    L10n.language = .german
    XCTAssertEqual(record.yearLabel, "2026 · Marktangebot")
    L10n.language = .english
    XCTAssertEqual(record.yearLabel, "2026 · market listing")
  }
}

extension VehicleCatalogTests {
  func testPhaetonFactoryReferenceCoversOnlyTheTenExplicitEngineVariants() throws {
    let records = catalog.vehicles.filter { $0.id.hasPrefix("vw:phaeton:") }
    let references = records.compactMap(\.technicalReference)
    XCTAssertEqual(references.count, records.count)
    XCTAssertEqual(Set(references.map(\.peakPowerKW)).count, 10)
    let tdi = try XCTUnwrap(catalog.vehicle(id: "vw:phaeton:7:2010")?.technicalReference)
    XCTAssertEqual(tdi.displacementCC, 2967)
    XCTAssertEqual(tdi.peakPowerKW, 176)
    XCTAssertEqual(tdi.peakPowerPS, 240)
    XCTAssertEqual(tdi.peakPowerRPM, 4000)
    XCTAssertEqual(tdi.peakTorqueNM, 500)
    XCTAssertEqual(tdi.peakTorqueRPM, 1500...3000)
    let earlyW12 = try XCTUnwrap(catalog.vehicle(id: "vw:phaeton:3:2005")?.technicalReference)
    let laterW12 = try XCTUnwrap(catalog.vehicle(id: "vw:phaeton:4:2005")?.technicalReference)
    XCTAssertEqual(earlyW12.peakTorqueNM, 550)
    XCTAssertEqual(laterW12.peakTorqueNM, 560)
    XCTAssertNotEqual(earlyW12.peakPowerKW, laterW12.peakPowerKW)
    XCTAssertTrue(
      catalog.vehicles.filter {
        $0.make == "Volkswagen" && $0.model == "Phaeton" && !$0.id.hasPrefix("vw:phaeton:")
      }.allSatisfy { $0.technicalReference == nil })
    let body = try XCTUnwrap(catalog.vehicle(id: "vw:phaeton:7:2010")?.familyDimensions)
    XCTAssertEqual(body.standardWheelbaseMM, 2881)
    XCTAssertEqual(body.longWheelbaseMM, 3001)
    XCTAssertTrue(body.sourceURL.hasPrefix("https://www.volkswagen-newsroom.com/"))
    XCTAssertNil(catalog.search(make: "Honda", model: "Accord", year: 2003).first?.familyDimensions)
  }
}
