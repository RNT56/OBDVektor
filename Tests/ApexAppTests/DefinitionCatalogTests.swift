import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class DefinitionCatalogTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-catalog-\(UUID().uuidString)")
        suiteName = "vector.tests.catalog.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
    private func makeStore() -> Workbench {
        Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")),
                  telemetryPreferences: defaults, auditLog: WriteAuditLog(directory: root.appendingPathComponent("Audit")),
                  codingStore: CodingBackupStore(directory: root.appendingPathComponent("Coding")), definitionsDirectory: nil)
    }
    private func wait(_ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testPackNamesAreMatchedToMakeAndModel() {
        func score(_ pack: String, _ make: String, _ model: String) -> Int { DefinitionMatcher.score(packName: pack, make: make, model: model) }
        XCTAssertEqual(score("Hyundai IONIQ 5", "Hyundai", "Ioniq 5 AWD Long Range"), 2)
        XCTAssertEqual(score("Hyundai Ioniq 5 / Kia EV6 (E-GMP)", "Kia", "EV6"), 2)
        XCTAssertEqual(score("Hyundai", "Hyundai", "Kona Electric"), 1)
        XCTAssertEqual(score("Hyundai IONIQ 6", "Hyundai", "Ioniq 5"), 0)
        XCTAssertEqual(score("Toyota RAV4", "Hyundai", "Ioniq 5"), 0)
        XCTAssertEqual(score("Volkswagen Golf", "VW", "Golf GTI"), 2)
        XCTAssertEqual(score("Mercedes Benz C Class", "Mercedes-Benz", "C-Class C 300"), 2)
        XCTAssertEqual(score("Renault Zoe (Ph1) / Kangoo Z.E.", "Renault", "Zoe"), 2)
        // A pack for a longer model name does not match a shorter one.
        XCTAssertEqual(score("Ford F 150 Lightning", "Ford", "F-150"), 0)
        XCTAssertEqual(score("Ford F 150", "Ford", "F-150 Lightning"), 2)
        XCTAssertEqual(score("Golf", "", "Golf"), 0)
    }

    func testSuggestionsPreferModelPacksAndSearchFindsAnyPack() {
        let store = makeStore()
        defer { store.shutdown() }
        let listings = store.definitionListings
        XCTAssertGreaterThan(listings.count, 500)
        let ioniq = DefinitionMatcher.suggestions(for: [("Hyundai", "Ioniq 5")], among: listings)
        XCTAssertTrue(ioniq.contains { $0.id == "obdb-hyundai-ioniq-5" })
        XCTAssertTrue(ioniq.contains { $0.id == "ovms-hyundai-ioniq5" })
        XCTAssertFalse(ioniq.contains { $0.id == "obdb-hyundai" }, "The make-level pack is offered only without a model match")
        XCTAssertTrue(DefinitionMatcher.suggestions(for: [("Hyundai", "Some Unknown Model")], among: listings).allSatisfy { $0.name.lowercased() == "hyundai" })
        XCTAssertTrue(DefinitionMatcher.suggestions(for: [("Nonexistent", "Car")], among: listings).isEmpty)

        let idle = DefinitionMatcher.search(listings, query: "", enabled: store.isPackEnabled)
        XCTAssertEqual(Set(idle.shown.map(\.id)), ["iso-standard"])
        let found = DefinitionMatcher.search(listings, query: "ioniq 5", enabled: store.isPackEnabled)
        XCTAssertTrue(found.shown.contains { $0.id == "obdb-hyundai-ioniq-5" })
        let broad = DefinitionMatcher.search(listings, query: "a", enabled: store.isPackEnabled)
        XCTAssertEqual(broad.shown.count, 30)
        XCTAssertGreaterThan(broad.matches, 30)
    }

    func testSwitchingOnAnOnDemandPackLoadsItAndSurvivesRestart() {
        let store = makeStore()
        XCTAssertFalse(store.isPackEnabled("obdb-hyundai-ioniq-5"))
        XCTAssertFalse(store.packLibrary.packs.contains { $0.id.hasPrefix("obdb-") })
        store.setPack("obdb-hyundai-ioniq-5", enabled: true)
        XCTAssertTrue(store.isPackEnabled("obdb-hyundai-ioniq-5"))
        XCTAssertTrue(store.packLibrary.packs.contains { $0.id == "obdb-hyundai-ioniq-5" })
        let battery = store.activeLibrary.capabilities(for: .init(request: 0x7E4, response: 0x7EC))
        XCTAssertTrue(battery.parameters.contains { $0.packID == "obdb-hyundai-ioniq-5" })
        store.shutdown()

        let reopened = makeStore()
        XCTAssertTrue(reopened.packLibrary.packs.contains { $0.id == "obdb-hyundai-ioniq-5" })
        reopened.setPack("obdb-hyundai-ioniq-5", enabled: false)
        XCTAssertFalse(reopened.isPackEnabled("obdb-hyundai-ioniq-5"))
        XCTAssertFalse(reopened.activeLibrary.packs.contains { $0.id == "obdb-hyundai-ioniq-5" })
        reopened.shutdown()
    }

    func testAssistantContextCarriesModuleDataWithoutIdentifiers() async throws {
        let store = makeStore()
        defer { store.shutdown() }
        store.startDemo()
        store.startModuleScan()
        store.openModule(try XCTUnwrap(store.moduleScan?.modules.first { $0.requestID == 0x7E0 }))
        try await wait { !store.moduleBusy && store.moduleWorkspace?.readings.isEmpty == false }

        let context = try AssistantContextBuilder.capture(store, includeVIN: false)
        XCTAssertLessThan(context.json.utf8.count, AssistantController.contextByteLimit)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(context.json.utf8)) as? [String: Any])
        let modules = try XCTUnwrap(object["module_diagnostics"] as? [String: Any])
        let scan = try XCTUnwrap(modules["scan"] as? [String: Any])
        let list = try XCTUnwrap(scan["modules"] as? [[String: Any]])
        XCTAssertEqual(list.count, 6)
        let engine = try XCTUnwrap(list.first { $0["request_id"] as? String == "7E0" })
        XCTAssertEqual((engine["faults"] as? [[String: Any]])?.first?["code"] as? String, "P0171-00")
        for module in list {
            let identification = module["identification"] as? [String: Any] ?? [:]
            XCTAssertNil(identification["F18C"], "Serial numbers are never shared")
            XCTAssertNil(identification["F190"], "The VIN needs consent")
        }
        let open = try XCTUnwrap(modules["open_module"] as? [String: Any])
        let values = try XCTUnwrap(open["values"] as? [[String: Any]])
        XCTAssertTrue(values.contains { $0["name"] as? String == "Engine speed" && $0["value"] as? Double == 800 })
        XCTAssertNotNil((object["definition_reference"] as? [String: Any])?["definition_format"])
        XCTAssertNil(object["definition_briefing"], "The full briefing is for local agents only")

        let agent = ModuleDiagnosticsContext.agentJSON(from: context.json, store: store)
        let agentObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(agent.utf8)) as? [String: Any])
        let briefing = try XCTUnwrap(agentObject["definition_briefing"] as? [String: Any])
        XCTAssertNotNil(briefing["authoringGuide"] as? String)
        XCTAssertNotNil(agentObject["module_diagnostics"])
        XCTAssertLessThan(agent.utf8.count, 2_000_000)
        XCTAssertEqual(ModuleDiagnosticsContext.agentJSON(from: "not json", store: store), "not json")
    }
}
