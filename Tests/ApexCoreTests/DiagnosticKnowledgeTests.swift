import XCTest
@testable import ApexCore

final class DiagnosticKnowledgeTests: XCTestCase {
  private let knowledge = DiagnosticKnowledge.shared

  func testResourcesLoadAndCarryTheirLicence() {
    XCTAssertGreaterThanOrEqual(knowledge.manufacturers.count, 12)
    XCTAssertGreaterThanOrEqual(knowledge.ovmsVehicles.count, 25)
    XCTAssertTrue(knowledge.ovmsNotice.contains("MIT License"))
    XCTAssertTrue(knowledge.ovmsNotice.contains("Open Vehicles"))
    XCTAssertTrue(knowledge.authoringGuide.contains("\"did\""))
    XCTAssertEqual(Set(knowledge.manufacturers.map(\.id)).count, knowledge.manufacturers.count)
  }

  func testEveryPackNamedByAManufacturerExists() {
    let packs = Set(BrandPackLibrary.load(userDirectory: nil).library.packs.map(\.id))
    for make in knowledge.manufacturers {
      for pack in make.packs ?? [] { XCTAssertTrue(packs.contains(pack), "\(make.id) names missing pack \(pack)") }
    }
  }

  func testLookupByVINAndBySharedRequestIdentifier() {
    XCTAssertEqual(knowledge.manufacturers(forVIN: "WVWZZZ3DZ88001234").map(\.id), ["vag"])
    XCTAssertEqual(knowledge.manufacturers(forVIN: "kmhk381gfku012345").map(\.id), ["hkmc"])
    XCTAssertTrue(knowledge.manufacturers(forVIN: "ZZ").isEmpty)
    XCTAssertTrue(knowledge.search("ioniq 5").vehicles.contains { $0.key == "hyundai_ioniq5" })
    XCTAssertTrue(knowledge.search("renault").manufacturers.contains { $0.id == "renault-nissan" })
    // Several makes put the battery module at 0x7E4, so its records from each are candidates.
    let shared = knowledge.ovmsRecords(request: 0x7E4)
    XCTAssertGreaterThan(Set(shared.map(\.vehicle)).count, 4)
    XCTAssertTrue(shared.contains { $0.record.identifier == "0101" && $0.record.decode?.contains("SetValue") == true })
  }

  func testUnreachableVehiclesSayWhy() throws {
    let i3 = try XCTUnwrap(knowledge.ovmsVehicles["bmwi3"])
    XCTAssertFalse(i3.reachable)
    XCTAssertTrue(i3.reason?.contains("0x6F1") == true)
    let zoe = try XCTUnwrap(knowledge.ovmsVehicles["renaultzoe_ph2"])
    XCTAssertTrue(zoe.reachable)
    XCTAssertGreaterThan(zoe.skipped?["29-bit or extended addressing"] ?? 0, 100)
  }

  func testBriefingIsValidBoundedJSONForTheMatchingVehicle() throws {
    let text = knowledge.briefing(vin: "KMHK381GFKU012345", query: "ioniq 5", limit: 90_000)
    XCTAssertLessThan(text.utf8.count, 90_000 + 40_000)
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    XCTAssertEqual((object["matchedManufacturers"] as? [[String: Any]])?.first?["id"] as? String, "hkmc")
    let vehicles = try XCTUnwrap(object["ovmsVehicles"] as? [String: Any])
    XCTAssertNotNil(vehicles["hyundai_ioniq5"])
    XCTAssertNotNil(object["authoringGuide"] as? String)
    XCTAssertNotNil((object["reference"] as? [String: Any])?["method"])
    // With no match the briefing still carries the general reference and the guide.
    let general = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(knowledge.briefing(vin: nil, query: nil).utf8)) as? [String: Any])
    XCTAssertEqual((general["ovmsVehicles"] as? [String: Any])?.count, 0)
  }
}
