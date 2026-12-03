import XCTest
@testable import ApexAgentCore
@testable import ApexCore

/// Regressions from the review of the write-side discovery code.
final class WriteSafetyRegressionTests: XCTestCase {
  func testOnlyTheOwnerOfAGrantCanEndIt() async throws {
    let authorization = AccessAuthorization()
    let running = try await authorization.grant(.actuate, operation: "actuator test")
    // A second action is refused and therefore holds no identifier to revoke with.
    do {
      try await authorization.grant(.code, operation: "probe")
      XCTFail("A second grant was opened")
    } catch { XCTAssertEqual(error as? AccessGrantError, .grantActive) }
    await authorization.revoke(UUID())
    var active = await authorization.activeGrant
    XCTAssertEqual(active?.id, running)
    XCTAssertEqual(active?.operation, "actuator test")
    // The running action can still send its cleanup requests.
    try await AdapterCommandPolicy.authorize("2F123400", with: authorization)
    await authorization.revoke(running)
    active = await authorization.activeGrant
    XCTAssertNil(active)
  }

  func testACitationMustBeAnAddressAPersonCanOpen() {
    func cited(_ text: String?) -> Bool { DefinitionEvidence(citedSource: text, aiDrafted: true).hasCitedSource }
    XCTAssertTrue(cited("https://example.org/uds-spec"))
    XCTAssertTrue(cited("  http://docs.example.com/a?b=1  "))
    for text in [nil, "", "   ", "service manual", "OEM documentation, page 12", "example.org/page", "ftp://example.org/x", "https://", "https://localhost", "javascript:alert(1)", "https://" + String(repeating: "a", count: 300) + ".org"] {
      XCTAssertFalse(cited(text), text ?? "nil")
    }
    XCTAssertEqual(DefinitionEvidence(citedSource: "https://example.org/a", aiDrafted: true).citationURL?.host, "example.org")
  }

  func testDraftToolRejectsCitationsThatAreNotAddresses() {
    var arguments: [String: Any] = ["module_request": "0714", "id": "needle", "name_en": "Needle sweep", "kind": "routine", "rid": "0210"]
    XCTAssertNil(AgentToolCatalog.validate(tool: "vector_submit_draft", arguments: arguments))
    arguments["cited_source"] = "https://example.org/cluster-routines"
    XCTAssertNil(AgentToolCatalog.validate(tool: "vector_submit_draft", arguments: arguments))
    for bad in ["workshop manual", "see ODIS", "example.org", "file:///etc/passwd"] as [Any] + [42] {
      arguments["cited_source"] = bad
      XCTAssertNotNil(AgentToolCatalog.validate(tool: "vector_submit_draft", arguments: arguments), "\(bad)")
    }
  }

  func testProbesAskForTheStandardSessionAgainOnEveryPath() async throws {
    let address = ModuleAddress(request: 0x714, response: 0x77E)
    // The seed request is lost after the extended session opened.
    let lostSeed = ScriptedLink(answers: [[0x10, 0x03]: [0x50, 0x03, 0, 0x32, 1, 0xF4], [0x10, 0x01]: [0x50, 0x01, 0, 0x32, 1, 0xF4]])
    do {
      _ = try await RecordDiscoveryEngine.probeWriteCapability(
        client: .init(link: lostSeed, address: address), kind: .securitySeedCheck, allowExperimentalWriteDiscovery: true)
      XCTFail("Expected the lost seed request to surface")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
    var sent = await lostSeed.sent
    XCTAssertEqual(sent, [[0x10, 0x03], [0x27, 0x01], [0x10, 0x01]])

    // The answer to the session request itself is lost: the module may still have switched.
    let lostSession = ScriptedLink(answers: [[0x10, 0x01]: [0x50, 0x01, 0, 0x32, 1, 0xF4]])
    do {
      _ = try await RecordDiscoveryEngine.probeWriteCapability(
        client: .init(link: lostSession, address: address), kind: .extendedSession, allowExperimentalWriteDiscovery: true)
      XCTFail("Expected the lost session answer to surface")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
    sent = await lostSession.sent
    XCTAssertEqual(sent, [[0x10, 0x03], [0x10, 0x01]])

    // A refusal is an answer, and a seed is never followed by a key.
    let refused = ScriptedLink(answers: [[0x10, 0x03]: [0x50, 0x03, 0, 0x32, 1, 0xF4], [0x27, 0x01]: [0x7F, 0x27, 0x33], [0x10, 0x01]: [0x50, 0x01, 0, 0x32, 1, 0xF4]])
    let result = try await RecordDiscoveryEngine.probeWriteCapability(
      client: .init(link: refused, address: address), kind: .securitySeedCheck, allowExperimentalWriteDiscovery: true)
    XCTAssertFalse(result.supported)
    XCTAssertEqual(result.negativeResponseCode, 0x33)
    sent = await refused.sent
    XCTAssertEqual(sent.last, [0x10, 0x01])
    XCTAssertFalse(sent.contains { $0.first == 0x27 && $0.count > 2 }, "A key was sent")
  }
}

private actor ScriptedLink: DiagnosticLink {
  private let answers: [[UInt8]: [UInt8]]
  var sent: [[UInt8]] = []
  init(answers: [[UInt8]: [UInt8]]) { self.answers = answers }
  func transact(_ request: [UInt8], to address: ModuleAddress, timeout: Duration) async throws -> [UInt8] {
    sent.append(request)
    guard let answer = answers[request] else { throw UDSError.noResponse }
    return answer
  }
}
