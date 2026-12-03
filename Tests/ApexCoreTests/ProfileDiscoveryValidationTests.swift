import Foundation
import XCTest
@testable import ApexCore

final class ProfileDiscoveryValidationTests: XCTestCase {
  private let engine = ModuleAddress(request: 0x7E0, response: 0x7E8)

  func testBitfieldsLittleEndianEnumerationsAndTrustStaging() async throws {
    // 1. Bitfield extraction: byte 0 = 0b0000_1101 -> bit 0 = 1, bit 1 = 0, bit 2 = 1, bits 2..3 = 3
    let brakeBit = ParameterDefinition(
      id: "brake", name: LocalizedName(en: "Brake switch"), did: HexBytes([0x01, 0x04]),
      offset: 0, length: 1, bitOffset: 0, bitLength: 1,
      values: ["0": LocalizedName(en: "Released"), "1": LocalizedName(en: "Pressed")],
      trust: .validated
    )
    XCTAssertEqual(brakeBit.value(in: [0x0D]), 1)
    XCTAssertEqual(brakeBit.enumeration(in: [0x0D])?.en, "Pressed")
    XCTAssertEqual(brakeBit.enumeration(in: [0x0C])?.en, "Released")

    let multiBit = ParameterDefinition(
      id: "mode", name: LocalizedName(en: "Drive mode"), did: HexBytes([0x01, 0x04]),
      offset: 0, length: 1, bitOffset: 2, bitLength: 2, trust: .confirmed
    )
    XCTAssertEqual(multiBit.value(in: [0x0D]), 3)

    // 2. Signed bitfield & little-endian 16-bit signed integer
    let signedLE = ParameterDefinition(
      id: "steer", name: LocalizedName(en: "Steering angle"), did: HexBytes([0x01, 0x12]),
      offset: 0, length: 2, littleEndian: true, signed: true, scale: 0.1, unit: "°", trust: .validated
    )
    // -150 = 0xFF6A -> little-endian bytes [0x6A, 0xFF] -> -15.0 deg
    XCTAssertEqual(signedLE.value(in: [0x6A, 0xFF]) ?? 999, -15.0, accuracy: 0.001)

    // 3. Invalid bitfield bounds are rejected by BrandPack.decode
    let badBitfield = #"{"id":"bad","name":"Bad","version":1,"verified":false,"modules":[{"id":"e","name":{"en":"E"},"request":"07E0","response":"07E8","parameters":[{"id":"x","name":{"en":"X"},"did":"0104","offset":0,"length":1,"bitOffset":6,"bitLength":4}]}]}"#
    XCTAssertThrowsError(try BrandPack.decode(Data(badBitfield.utf8), trusted: false))

    // 4. Trust staging in ModuleOperations.read: unvalidated stays raw, validated/confirmed decodes!
    let link = SimulatedModuleLink(modules: [engine: .init(records: [0x0104: [0x01]])], authorization: nil)
    let rawHypothesis = ParameterDefinition(
      id: "hyp", name: LocalizedName(en: "Unvalidated"), did: HexBytes([0x01, 0x04]),
      offset: 0, length: 1, bitOffset: 0, bitLength: 1, trust: .hypothesis
    )
    let readings = try await ModuleOperations.read([
      .init(item: brakeBit, packID: "p", verified: false),
      .init(item: rawHypothesis, packID: "p", verified: false)
    ], client: UDSClient(link: link, address: engine))
    XCTAssertEqual(readings[0].value, 1)
    XCTAssertNotNil(readings[0].enumLabel)
    XCTAssertNil(readings[1].value, "Unvalidated parameters must stay raw")
    XCTAssertEqual(readings[1].raw, [0x01])
  }

  func testFingerprintScopeNeverLoadsOnDifferentSoftwareVersion() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vector-profiles-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = VehicleProfileStore(directory: dir)

    let fpV1 = VehicleFingerprint(vinPrefix: "WVWZZZ3DZ88001234", modules: [
      ModuleFingerprint(request: HexBytes([0x07, 0xE0]), response: HexBytes([0x07, 0xE8]), partNumber: "06K906016", softwareVersion: "0142")
    ])
    let fpV2 = VehicleFingerprint(vinPrefix: "WVWZZZ3DZ88001234", modules: [
      ModuleFingerprint(request: HexBytes([0x07, 0xE0]), response: HexBytes([0x07, 0xE8]), partNumber: "06K906016", softwareVersion: "0150")
    ])
    let fpOtherMake = VehicleFingerprint(vinPrefix: "WBA12345678901234", modules: [
      ModuleFingerprint(request: HexBytes([0x07, 0xE0]), response: HexBytes([0x07, 0xE8]), partNumber: "06K906016", softwareVersion: "0142")
    ])

    let param = ParameterDefinition(id: "boost", name: LocalizedName(en: "Boost"), did: HexBytes([0x01, 0x02]), length: 2, scale: 0.1, unit: "kPa", trust: .validated)
    let candidate = ProfileCandidate(moduleAddress: engine, kind: .parameter(param), trust: .confirmed, confidence: 0.94, decision: .accepted)
    let pack = VehicleProfileStore.buildPack(id: "vw-test", name: "VW Test", fingerprint: fpV1, candidates: [candidate])
    _ = try await store.save(pack)

    let library = BrandPackLibrary(packs: [pack])
    XCTAssertEqual(library.capabilities(for: engine, fingerprint: fpV1).parameters.count, 1)
    XCTAssertEqual(library.capabilities(for: engine, fingerprint: fpV2).parameters.count, 0, "Different SW version must never load")
    XCTAssertEqual(library.capabilities(for: engine, fingerprint: fpOtherMake).parameters.count, 0)

    let exactMatch = await store.match(fingerprint: fpV1, library: library)
    if case .matched(let loaded) = exactMatch { XCTAssertEqual(loaded.id, pack.id) } else { XCTFail("Expected exact match") }

    let mismatch = await store.match(fingerprint: fpV2, library: library)
    if case .softwareMismatch(_, let diffs) = mismatch {
      XCTAssertEqual(diffs.first?.expectedSoftwareVersion, "0142")
      XCTAssertEqual(diffs.first?.observedSoftwareVersion, "0150")
    } else {
      XCTFail("Expected software mismatch")
    }
  }

  func testRecordDiscoveryTracksVolatilityAndRespectsBoundedCap() async throws {
    let link = SimulatedModuleLink(modules: [
      engine: .init(records: [0x0100: [0x0C, 0x80], 0x0101: [0x5A], 0x0021: [0x12, 0x34]])
    ], authorization: nil)
    let client = UDSClient(link: link, address: engine)

    // Oversized range rejected before touching bus
    do {
      _ = try await RecordDiscoveryEngine.boundedSweep(client: client, start: 0x0000, end: 0x0200, interRequestDelay: .zero)
      XCTFail("Expected rangeTooLarge")
    } catch let error as RecordDiscoveryError {
      XCTAssertEqual(error, .rangeTooLarge(513))
    }

    // Bounded UDS 0x22 sweep
    let records = try await RecordDiscoveryEngine.boundedSweep(client: client, start: 0x0100, end: 0x0105, samplesPerHit: 2, interRequestDelay: .zero)
    XCTAssertEqual(records.count, 2)
    XCTAssertFalse(records[0].isDynamic)

    // Mutate record and sample -> volatility detected on exact changing byte
    var rec = records[0]
    await link.updateRecord(0x0100, on: engine, to: [0x0C, 0xB4])
    let followUp = try await client.readData(0x0100)
    rec.append(RecordSample(timestamp: Date().addingTimeInterval(1), bytes: followUp))
    XCTAssertTrue(rec.isDynamic)
    XCTAssertEqual(rec.changingByteIndices, [1])
    XCTAssertEqual(rec.byteMin, [0x0C, 0x80])
    XCTAssertEqual(rec.byteMax, [0x0C, 0xB4])

    // KWP2000 0x21 sweep
    let kwpRecords = try await RecordDiscoveryEngine.boundedSweep(client: client, service: .kwp21, start: 0x20, end: 0x22, samplesPerHit: 1, interRequestDelay: .zero)
    XCTAssertEqual(kwpRecords.count, 1)
    XCTAssertEqual(kwpRecords[0].identifier, HexBytes([0x21]))
  }

  func testValidatorPromotesByCorrelationAndStimulusAndBlocksImplausible() {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let rpmParam = ParameterDefinition(
      id: "rpm", name: LocalizedName(en: "Engine speed"), did: HexBytes([0x01, 0x00]),
      offset: 0, length: 2, scale: 0.25, bias: 0, unit: "rpm", decimals: 0
    )
    let rpmValues: [Double] = [800, 1100, 1650, 2400, 2600, 1900, 950]
    let samples: [RecordSample] = rpmValues.enumerated().map { idx, rpm in
      let raw = UInt16(rpm * 4)
      return RecordSample(timestamp: base.addingTimeInterval(Double(idx)), bytes: [UInt8(raw >> 8), UInt8(raw & 0xFF)])
    }
    let refPoints: [ValidationPoint] = rpmValues.enumerated().map { idx, rpm in
      ValidationPoint(timestamp: base.addingTimeInterval(Double(idx)), value: rpm + 3)
    }

    let corrReport = DefinitionValidator.validate(parameter: rpmParam, samples: samples, reference: refPoints, referenceLabel: "OBD 0C", referenceUnit: "rpm")
    XCTAssertEqual(corrReport.recommendedTrust, .validated)
    XCTAssertGreaterThan(corrReport.confidence, 0.85)
    XCTAssertGreaterThan(corrReport.correlation ?? 0, 0.99)
    XCTAssertEqual(corrReport.overlay.candidatePoints.count, rpmValues.count)

    // Stimulus toggle test on a bitfield switch (0 -> 1 during stimulus window -> 0)
    let brakeParam = ParameterDefinition(
      id: "brake", name: LocalizedName(en: "Brake"), did: HexBytes([0x01, 0x04]),
      offset: 0, length: 1, bitOffset: 0, bitLength: 1,
      values: ["0": LocalizedName(en: "Off"), "1": LocalizedName(en: "On")]
    )
    let stimSamples: [RecordSample] = [
      RecordSample(timestamp: base.addingTimeInterval(0), bytes: [0x00]),
      RecordSample(timestamp: base.addingTimeInterval(1), bytes: [0x00]),
      RecordSample(timestamp: base.addingTimeInterval(3), bytes: [0x01]),
      RecordSample(timestamp: base.addingTimeInterval(4), bytes: [0x01]),
      RecordSample(timestamp: base.addingTimeInterval(7), bytes: [0x00]),
    ]
    let window = StimulusWindow(
      prompt: "Press brake", moduleAddress: engine, dids: [HexBytes([0x01, 0x04])],
      expectedDirection: .toggle, status: .completed,
      baselineStartedAt: base, stimulusStartedAt: base.addingTimeInterval(2),
      stimulusEndedAt: base.addingTimeInterval(5), postEndedAt: base.addingTimeInterval(8)
    )
    let stimReport = DefinitionValidator.validate(parameter: brakeParam, samples: stimSamples, stimulus: window)
    XCTAssertEqual(stimReport.stimulusMatched, true)
    XCTAssertEqual(stimReport.recommendedTrust, .validated)
    XCTAssertGreaterThan(stimReport.confidence, 0.72)

    // Implausible scaling (rpm = 50,000 rpm) must NOT promote to validated even if correlated
    let absurdParam = ParameterDefinition(
      id: "bad-rpm", name: LocalizedName(en: "Absurd RPM"), did: HexBytes([0x01, 0x00]),
      offset: 0, length: 2, scale: 10.0, bias: 0, unit: "rpm"
    )
    let absurdReport = DefinitionValidator.validate(parameter: absurdParam, samples: samples, reference: refPoints)
    XCTAssertFalse(absurdReport.plausible)
    XCTAssertNotEqual(absurdReport.recommendedTrust, .validated)
  }

  func testAIWriteDraftsAndExperimentalProbesEnforceOptInGates() async throws {
    let auth = AccessAuthorization()
    let link = SimulatedModuleLink(modules: [
      engine: .init(records: [0x0600: [0x01, 0x02]], writable: [0x0600], outputs: [0x1234], security: SecurityDefinition(level: 1, algorithm: .xor, constant: HexBytes([0xAA])))
    ], authorization: auth)
    let client = UDSClient(link: link, address: engine)
    try await auth.grant(.code, operation: "test")

    let citedAI = ActuatorDefinition(
      id: "fan", name: LocalizedName(en: "Fan"), did: HexBytes([0x12, 0x34]), state: HexBytes([0x01]), seconds: 1,
      evidence: DefinitionEvidence(citedSource: "https://example.org/uds-spec", aiDrafted: true)
    )
    let uncitedAI = ActuatorDefinition(
      id: "fan2", name: LocalizedName(en: "Fan 2"), did: HexBytes([0x12, 0x34]), state: HexBytes([0x01]), seconds: 1,
      evidence: DefinitionEvidence(aiDrafted: true)
    )

    // Default: AI write drafts refused
    do {
      _ = try await ModuleOperations.runActuator(.init(item: citedAI, packID: "p", verified: false), client: client, allowUnverified: true, allowAIDrafts: false, sleeper: { _ in })
      XCTFail("Expected aiWriteDraftDisallowed")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .aiWriteDraftDisallowed) }

    // Cited AI draft runs when allowAIDrafts = true
    let ok = try await ModuleOperations.runActuator(.init(item: citedAI, packID: "p", verified: false), client: client, allowUnverified: true, allowAIDrafts: true, sleeper: { _ in })
    XCTAssertTrue(ok.controlReturned)

    // Uncited AI draft requires allowUnsourcedAIDrafts = true
    do {
      _ = try await ModuleOperations.runActuator(.init(item: uncitedAI, packID: "p", verified: false), client: client, allowUnverified: true, allowAIDrafts: true, allowUnsourcedAIDrafts: false, sleeper: { _ in })
      XCTFail("Expected aiWriteDraftUncited")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .aiWriteDraftUncited) }

    // Experimental capability probe requires opt-in flag
    do {
      _ = try await RecordDiscoveryEngine.probeWriteCapability(client: client, kind: .extendedSession, allowExperimentalWriteDiscovery: false)
      XCTFail("Expected opt-in error")
    } catch { XCTAssertEqual(error as? RecordDiscoveryError, .experimentalWriteDiscoveryDisabled) }

    let probeRes = try await RecordDiscoveryEngine.probeWriteCapability(client: client, kind: .securitySeedCheck, securityLevel: 1, allowExperimentalWriteDiscovery: true)
    XCTAssertTrue(probeRes.supported)
    XCTAssertEqual(probeRes.responseHex, "12 34 56 78")
  }

  func testAIClientToolCallingAcrossAllFourProviderEndpoints() async throws {
    let key = "fixture-key"
    let tool = AIToolDefinition(
      name: "vector_profile_fingerprint",
      description: "Read fingerprint",
      schemaJSON: #"{"type":"object","properties":{},"additionalProperties":false}"#
    )

    // 1. OpenAI Responses API
    let responsesTransport = ToolFixtureTransport([
      try jsonReply(["data": [["id": "fixture-chat"]]]),
      try jsonReply(["status": "completed", "output": [["type": "function_call", "call_id": "call_1", "name": "vector_profile_fingerprint", "arguments": "{}"]]]),
      try jsonReply(["status": "completed", "output": [["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "Found 5 modules."]]]]])
    ])
    let rClient = AIClient(transport: responsesTransport)
    let rModels = try await rClient.listModels(provider: .openAI, credential: key)
    let rModel = try XCTUnwrap(rModels.first)
    let rOut = try await rClient.sendWithTools(messages: [.init(role: .user, text: "Check")], tools: [tool], model: rModel, credential: key) { name, _ in
      XCTAssertEqual(name, "vector_profile_fingerprint")
      return ("{\"modules\":5}", false)
    }
    XCTAssertEqual(rOut.text, "Found 5 modules.")
    XCTAssertEqual(rOut.toolCalls.count, 1)

    // 2. OpenAI Chat Completions
    let chatTransport = ToolFixtureTransport([
      try jsonReply(["data": [["id": "fixture-chat", "supported_endpoints": ["chat.completions"]]]]),
      try jsonReply(["choices": [["finish_reason": "tool_calls", "message": ["role": "assistant", "tool_calls": [["id": "tc1", "type": "function", "function": ["name": "vector_profile_fingerprint", "arguments": "{}"]]]]]]]),
      try jsonReply(["choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": "Chat complete."]]]])
    ])
    let cClient = AIClient(transport: chatTransport)
    let cModels = try await cClient.listModels(provider: .openAI, credential: key)
    let cModel = try XCTUnwrap(cModels.first)
    let cOut = try await cClient.sendWithTools(messages: [.init(role: .user, text: "Check")], tools: [tool], model: cModel, credential: key) { _, _ in ("{}", false) }
    XCTAssertEqual(cOut.text, "Chat complete.")
    XCTAssertEqual(cOut.toolCalls.count, 1)

    // 3. Anthropic Messages API
    let anthTransport = ToolFixtureTransport([
      try jsonReply(["data": [["id": "fixture-chat"]]]),
      try jsonReply(["stop_reason": "tool_use", "content": [["type": "tool_use", "id": "tu_1", "name": "vector_profile_fingerprint", "input": [:]]]]),
      try jsonReply(["stop_reason": "end_turn", "content": [["type": "text", "text": "Anthropic complete."]]])
    ])
    let aClient = AIClient(transport: anthTransport)
    let aModels = try await aClient.listModels(provider: .anthropic, credential: key)
    let aModel = try XCTUnwrap(aModels.first)
    let aOut = try await aClient.sendWithTools(messages: [.init(role: .user, text: "Check")], tools: [tool], model: aModel, credential: key) { _, _ in ("{}", false) }
    XCTAssertEqual(aOut.text, "Anthropic complete.")
    XCTAssertEqual(aOut.toolCalls.count, 1)

    // 4. Google Gemini generateContent
    let gemTransport = ToolFixtureTransport([
      try jsonReply(["models": [["name": "models/fixture-chat", "supportedGenerationMethods": ["generateContent"]]]]),
      try jsonReply(["candidates": [["finishReason": "STOP", "content": ["role": "model", "parts": [["functionCall": ["name": "vector_profile_fingerprint", "args": [:]]]]]]]]),
      try jsonReply(["candidates": [["finishReason": "STOP", "content": ["role": "model", "parts": [["text": "Gemini complete."]]]]]])
    ])
    let gClient = AIClient(transport: gemTransport)
    let gModels = try await gClient.listModels(provider: .gemini, credential: key)
    let gModel = try XCTUnwrap(gModels.first)
    let gOut = try await gClient.sendWithTools(messages: [.init(role: .user, text: "Check")], tools: [tool], model: gModel, credential: key) { _, _ in ("{\"ok\":true}", false) }
    XCTAssertEqual(gOut.text, "Gemini complete.")
    XCTAssertEqual(gOut.toolCalls.count, 1)
    let gemReqs = await gemTransport.requests
    let gemBody = String(decoding: gemReqs[1].httpBody ?? Data(), as: UTF8.self)
    XCTAssertFalse(gemBody.contains("additionalProperties"), "Gemini schema must strip additionalProperties")
  }

  private func jsonReply(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }
}

private actor ToolFixtureTransport: AIHTTPTransport, AIModelGuideProviding {
  func currentModelIDs(for provider: AIProvider) -> [String] { [provider == .gemini ? "models/fixture-chat" : "fixture-chat"] }
  var replies: [Data]
  var requests: [URLRequest] = []
  init(_ replies: [Data]) { self.replies = replies }
  func execute(_ request: URLRequest, maximumBytes: Int) async throws -> AIHTTPResponse {
    requests.append(request)
    guard !replies.isEmpty else { throw AIError.invalidResponse }
    return AIHTTPResponse(statusCode: 200, data: replies.removeFirst(), url: request.url!)
  }
}
