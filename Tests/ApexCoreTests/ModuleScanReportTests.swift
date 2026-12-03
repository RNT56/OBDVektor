import XCTest
@testable import ApexCore

final class ModuleScanReportTests: XCTestCase {
  private func scan(_ modules: [ScannedModule], at seconds: TimeInterval) -> ModuleScanResult {
    .init(modules: modules, startedAt: Date(timeIntervalSince1970: seconds - 40), completedAt: Date(timeIntervalSince1970: seconds),
          probedAddresses: 247, totalAddresses: 247, isComplete: true, flowControlConfigured: true)
  }
  private func module(_ request: UInt16, _ codes: [UInt32], memory: ModuleFaultMemoryState = .read, name: String? = nil) -> ScannedModule {
    var identification = [ModuleIdentificationRecord(did: 0xF187, bytes: Array("5Q0-<937>".utf8)), .init(did: 0xF190, bytes: Array("WVWZZZ3DZ88001234".utf8)),
                          .init(did: 0xF18C, bytes: Array("SERIAL-0042".utf8))]
    if let name { identification.append(.init(did: 0xF197, bytes: Array(name.utf8))) }
    return .init(requestID: request, responseID: String(format: "%03X", request + 0x6A), identification: identification,
                 faultMemory: memory, codes: codes.map { .init(raw: $0, status: 0x09) })
  }

  func testComparisonSeparatesClearedRemainingAndNewFaults() {
    let before = scan([module(0x710, [0xC10087, 0x017100]), module(0x713, [0x500100]), module(0x715, [0x900100]), module(0x720, [0x111100])], at: 1_800_000_000)
    let after = scan([module(0x710, [0x017100, 0x030000]), module(0x713, []), module(0x715, [], memory: .noResponse), module(0x746, [0x222200])], at: 1_800_003_600)
    let comparison = ModuleScanComparison(before: before, after: after)
    let gateway = comparison.modules[0]
    XCTAssertEqual(gateway.cleared.map(\.raw), [0xC10087])
    XCTAssertEqual(gateway.remaining.map(\.raw), [0x017100])
    XCTAssertEqual(gateway.new.map(\.raw), [0x030000])
    XCTAssertEqual(comparison.modules[1].cleared.count, 1)
    // A module whose memory could not be read again is not counted as cleared.
    XCTAssertFalse(comparison.modules[2].comparable)
    XCTAssertEqual(comparison.clearedCount, 2)
    XCTAssertEqual(comparison.remainingCount, 1)
    XCTAssertEqual(comparison.newCount, 1)
    XCTAssertEqual(comparison.missing, [0x720])
    XCTAssertEqual(comparison.added, [0x746])
  }

  func testReportEscapesModuleTextAndLeavesOutIdentifiers() {
    let previous = L10n.language
    defer { L10n.language = previous }
    let before = scan([module(0x710, [0xC10087], name: "Gate<way> & \"Co\"")], at: 1_800_000_000)
    let after = scan([module(0x710, [], name: "Gate<way> & \"Co\"")], at: 1_800_003_600)
    L10n.language = .english
    let html = ModuleScanReport.html(before: before, after: after, vehicle: "Test <car>", vin: nil)
    XCTAssertTrue(html.contains("Pre-scan and post-scan report"))
    XCTAssertTrue(html.contains("Gate&lt;way&gt; &amp; &quot;Co&quot;"))
    XCTAssertTrue(html.contains("Test &lt;car&gt;"))
    XCTAssertTrue(html.contains("5Q0-&lt;937&gt;"))
    XCTAssertFalse(html.contains("<way>"))
    XCTAssertFalse(html.contains("WVWZZZ3DZ88001234"), "The VIN stays out unless the caller passes it")
    XCTAssertFalse(html.contains("SERIAL-0042"), "Serial numbers never appear")
    XCTAssertTrue(html.contains("1 cleared"))
    XCTAssertTrue(html.contains("U0100-87"))
    XCTAssertFalse(html.contains("<script"))

    L10n.language = .german
    let single = ModuleScanReport.html(before: nil, after: before, vehicle: nil, vin: "WVWZZZ3DZ88001234", names: [0x710: "Gateway"])
    XCTAssertTrue(single.contains("Fahrzeug-Scanbericht"))
    XCTAssertTrue(single.contains("WVWZZZ3DZ88001234"))
    XCTAssertTrue(single.contains("lang=\"de\""))
    XCTAssertFalse(single.contains("gelöscht</span>"), "A single scan has no comparison summary")
  }

  func testReportTablesHaveTheSameKeysInBothLanguages() throws {
    func keys(_ language: String) throws -> Set<String> {
      let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"))
      return Set(try XCTUnwrap(NSDictionary(contentsOfFile: path + "/ScanReport.strings") as? [String: String]).keys)
    }
    XCTAssertEqual(try keys("en"), try keys("de"))
    XCTAssertGreaterThan(try keys("en").count, 30)
  }
}
