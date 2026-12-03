import XCTest
@testable import ApexCore

final class ModuleOperationsTests: XCTestCase {
  private let engine = ModuleAddress(request: 0x7E0, response: 0x7E8)
  private let body = ModuleAddress(request: 0x70E, response: 0x778)

  private func sourced<T>(_ item: T, verified: Bool = true) -> ModuleCapabilities.Sourced<T> {
    .init(item: item, packID: "test", verified: verified)
  }
  private func name(_ text: String) -> LocalizedName { .init(en: text) }
  private func hex(_ text: String) -> HexBytes { HexBytes(text: text)! }

  private func link(_ authorization: AccessAuthorization?, security: SecurityDefinition? = nil) -> SimulatedModuleLink {
    SimulatedModuleLink(modules: [
      engine: .init(records: [0xF40C: [0x1A, 0xF8], 0xF405: [0x5A], 0xF187: Array("06K906016".utf8), 0xF189: Array("0004".utf8)]),
      body: .init(
        records: [0x0600: [0x01, 0x02, 0x03, 0x04], 0xF187: Array("5Q0937084".utf8), 0xF189: Array("0155".utf8)],
        writable: [0x0600], outputs: [0x1234], routines: [0x0203: [0x01]], security: security),
    ], authorization: authorization)
  }

  func testBundledPacksLoadAndDecodeStandardRecords() throws {
    let (library, problems) = BrandPackLibrary.load(userDirectory: nil)
    XCTAssertTrue(problems.isEmpty)
    XCTAssertTrue(Set(library.packs.map(\.id)).isSuperset(of: ["iso-standard", "vw-eup", "hkmc-ev", "gm-bolt-ev"]))
    // Nothing bundled can drive an output or run a routine.
    for pack in library.packs {
      XCTAssertFalse(pack.verified)
      for module in pack.modules {
        XCTAssertTrue((module.actuators ?? []).isEmpty)
        XCTAssertTrue((module.routines ?? []).isEmpty)
      }
    }
    let capabilities = library.capabilities(for: engine, packIDs: ["iso-standard"])
    XCTAssertNil(capabilities.name)
    let rpm = try XCTUnwrap(capabilities.parameters.first { $0.item.id == "rpm" })
    XCTAssertEqual(rpm.item.value(in: [0x1A, 0xF8]), 1726)
    let coolant = try XCTUnwrap(capabilities.parameters.first { $0.item.id == "coolant" })
    XCTAssertEqual(coolant.item.value(in: [0x5A]), 50)
    XCTAssertNil(rpm.item.value(in: [0x1A]))
    XCTAssertEqual(library.capabilities(for: .init(request: 0x7A0, response: 0x7A8)).codings.count, 0)
    XCTAssertTrue(library.addresses(in: "iso-standard", doip: false).isEmpty)

    // Researched scalings, checked against worked values from their sources.
    func value(_ pack: String, _ address: ModuleAddress, _ id: String, _ record: [UInt8]) throws -> Double {
      let parameter = try XCTUnwrap(library.capabilities(for: address, packIDs: [pack]).parameters.first { $0.item.id == id })
      return try XCTUnwrap(parameter.item.value(in: record))
    }
    let eupBattery = ModuleAddress(request: 0x7E5, response: 0x7ED)
    XCTAssertEqual(try value("vw-eup", eupBattery, "voltage", [0x05, 0x78]), 350)
    XCTAssertEqual(try value("vw-eup", eupBattery, "current", [0x07, 0xFC]), 0)
    XCTAssertEqual(try value("vw-eup", eupBattery, "current", [0x08, 0x24]), -10)
    XCTAssertEqual(try value("vw-eup", eupBattery, "soc-abs", [0xC8]), 80, accuracy: 0.0001)
    XCTAssertEqual(try value("vw-eup", eupBattery, "cell-max", [0x40, 0x00]), 4)
    XCTAssertEqual(try value("vw-eup", eupBattery, "temperature", [0xFF, 0xC0]), -1)
    XCTAssertEqual(try value("vw-eup", eupBattery, "odometer", [0x00, 0x00, 0x30, 0x39]), 12345)
    XCTAssertEqual(try value("vw-eup", engine, "inverter-temp", [0x0B, 0xA7]), 25.2, accuracy: 0.0001)
    var page = [UInt8](repeating: 0, count: 40)
    page[4] = 150; page[10] = 0xFF; page[11] = 0x9C; page[12] = 0x0F; page[13] = 0x3C; page[23] = 205; page[25] = 0x03; page[26] = 0xE8; page[31] = 160
    let kia = ModuleAddress(request: 0x7E4, response: 0x7EC)
    XCTAssertEqual(try value("hkmc-ev", kia, "soc-bms", page), 75)
    XCTAssertEqual(try value("hkmc-ev", kia, "current", page), -10, accuracy: 0.0001)
    XCTAssertEqual(try value("hkmc-ev", kia, "voltage", page), 390, accuracy: 0.0001)
    XCTAssertEqual(try value("hkmc-ev", kia, "cell-max", page), 4.1, accuracy: 0.0001)
    XCTAssertEqual(try value("hkmc-ev", kia, "soh", page), 100, accuracy: 0.0001)
    XCTAssertEqual(try value("hkmc-ev", kia, "soc-display", page), 80)
    XCTAssertEqual(try value("gm-bolt-ev", kia, "voltage", [0x02, 0xBC]), 364, accuracy: 0.0001)
    XCTAssertEqual(try value("gm-bolt-ev", kia, "dc-current", [0x90, 0x00]), 32)
    XCTAssertEqual(try value("gm-bolt-ev", kia, "temperature", [65]), 25)
  }

  func testUserPacksAreValidatedAndNeverTrusted() throws {
    let valid = #"{"id":"mine","name":"Mine","version":1,"verified":true,"modules":[{"id":"a","name":{"en":"A"},"request":"0714","response":"077E","actuators":[{"id":"x","name":{"en":"X"},"did":"1234","state":"01","seconds":5}]}]}"#
    let pack = try BrandPack.decode(Data(valid.utf8), trusted: false)
    XCTAssertFalse(pack.verified)
    for broken in [
      valid.replacingOccurrences(of: "\"seconds\":5", with: "\"seconds\":31"),
      valid.replacingOccurrences(of: "\"0714\"", with: "\"0123\""),
      valid.replacingOccurrences(of: "\"0714\"", with: "\"07DF\""),
      valid.replacingOccurrences(of: "\"did\":\"1234\"", with: "\"did\":\"12\""),
      valid.replacingOccurrences(of: "\"did\":\"1234\"", with: "\"did\":\"12ZZ\""),
      valid.replacingOccurrences(of: "\"id\":\"mine\"", with: "\"id\":\"../x\""),
      "{",
    ] {
      XCTAssertThrowsError(try BrandPack.decode(Data(broken.utf8), trusted: false), broken)
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-packs-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(valid.utf8).write(to: directory.appendingPathComponent("mine.json"))
    try Data("{".utf8).write(to: directory.appendingPathComponent("broken.json"))
    try Data(valid.replacingOccurrences(of: "\"id\":\"mine\"", with: "\"id\":\"iso-standard\"").utf8).write(to: directory.appendingPathComponent("shadow.json"))
    let (library, problems) = BrandPackLibrary.load(userDirectory: directory)
    XCTAssertEqual(problems.count, 2)
    XCTAssertTrue(library.packs.contains { $0.id == "mine" })
    XCTAssertEqual(library.packs.filter { $0.id == "iso-standard" }.count, 1)
    XCTAssertEqual(library.capabilities(for: .init(request: 0x714, response: 0x77E)).actuators.first?.verified, false)
  }

  func testSecurityKeyAlgorithms() {
    let add = SecurityDefinition(level: 3, algorithm: .add, constant: hex("4E87"))
    XCTAssertEqual(add.key(for: [0x12, 0x34, 0xFF, 0xFF]), [0x12, 0x35, 0x4E, 0x86])
    XCTAssertEqual(add.key(for: [0xFF, 0xFF]), [0x4E, 0x86])
    let xor = SecurityDefinition(level: 1, algorithm: .xor, constant: hex("FF00"))
    XCTAssertEqual(xor.key(for: [0x12, 0x34, 0x56]), [0xED, 0x34, 0xA9])
  }

  func testReadsShareRecordsAndKeepDeclinedOnesVisible() async throws {
    let link = link(nil)
    let parameters = [
      sourced(ParameterDefinition(id: "rpm", name: name("RPM"), did: hex("F40C"), length: 2, scale: 0.25)),
      sourced(ParameterDefinition(id: "raw", name: name("Raw"), did: hex("F40C"), offset: 1, length: 1)),
      sourced(ParameterDefinition(id: "missing", name: name("Missing"), did: hex("F4FF"))),
      sourced(ParameterDefinition(id: "part", name: name("Part"), did: hex("F187"), text: true)),
    ]
    let readings = try await ModuleOperations.read(parameters, client: .init(link: link, address: engine))
    XCTAssertEqual(readings.map(\.definition.id), ["rpm", "raw", "missing", "part"])
    XCTAssertEqual(readings[0].value, 1726)
    XCTAssertEqual(readings[1].value, 0xF8)
    XCTAssertEqual(readings[2].declined, 0x31)
    XCTAssertEqual(readings[3].text, "06K906016")
    let log = await link.log
    XCTAssertEqual(log.map(\.request), [[0x22, 0xF4, 0x0C], [0x22, 0xF4, 0xFF], [0x22, 0xF1, 0x87]])
  }

  func testEveryWritingOperationIsRefusedWithoutItsGrant() async throws {
    let authorization = AccessAuthorization()
    let link = link(authorization)
    let client = UDSClient(link: link, address: body)
    let actuator = sourced(ActuatorDefinition(id: "a", name: name("A"), did: hex("1234"), state: hex("01"), seconds: 2))
    let routine = sourced(RoutineDefinition(id: "r", name: name("R"), rid: hex("0203")))
    let coding = sourced(CodingDefinition(id: "c", name: name("C"), did: hex("0600")))
    let store = CodingBackupStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("vector-coding-\(UUID().uuidString)"))
    func denied(_ tier: AccessTier, _ body: () async throws -> Void) async {
      do {
        try await body()
        XCTFail("Ran without a \(tier) grant")
      } catch { XCTAssertEqual(error as? TransportError, .accessDenied(tier)) }
    }
    await denied(.actuate) { _ = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in }) }
    await denied(.actuate) { _ = try await ModuleOperations.runRoutine(routine, client: client, security: nil, allowUnverified: false) }
    // A clear grant does not reach actuation, and an actuate grant does not reach coding.
    try await authorization.grant(.clear, operation: "clear")
    await denied(.actuate) { _ = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in }) }
    await authorization.revoke()
    try await authorization.grant(.actuate, operation: "actuate")
    await denied(.code) { try await client.writeData(0x0600, [9, 9, 9, 9]) }
    await authorization.revoke()
    let module = await link.module(body)
    XCTAssertEqual(module?.records[0x0600], [1, 2, 3, 4])
    let driven = await link.drivenOutputs(body)
    XCTAssertTrue(driven.isEmpty)
    _ = coding
    _ = store
  }

  func testActuatorRunsForItsTimeKeepsSessionAliveAndReturnsControl() async throws {
    let authorization = AccessAuthorization()
    let link = link(authorization)
    let client = UDSClient(link: link, address: body)
    let actuator = sourced(ActuatorDefinition(id: "a", name: name("A"), did: hex("1234"), state: hex("05"), seconds: 5))
    try await authorization.grant(.actuate, operation: "actuator.a")
    let outcome = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in })
    XCTAssertEqual(outcome, .init(seconds: 5, controlReturned: true))
    let log = await link.log.map(\.request)
    XCTAssertEqual(log, [
      [0x10, 0x03], [0x2F, 0x12, 0x34, 0x03, 0x05], [0x3E, 0x00], [0x3E, 0x00], [0x2F, 0x12, 0x34, 0x00], [0x10, 0x01],
    ])
    let driven = await link.drivenOutputs(body)
    XCTAssertTrue(driven.isEmpty)
    let extended = await link.isExtended(body)
    XCTAssertFalse(extended)
  }

  func testStoppedOrFailedActuatorStillReturnsControl() async throws {
    let authorization = AccessAuthorization()
    let link = link(authorization)
    let client = UDSClient(link: link, address: body)
    let actuator = sourced(ActuatorDefinition(id: "a", name: name("A"), did: hex("1234"), state: hex("01"), seconds: 30))
    try await authorization.grant(.actuate, operation: "actuator.a")
    let stopped = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in }) { $0 < 3 }
    XCTAssertEqual(stopped.seconds, 3)
    struct Boom: Error {}
    do {
      _ = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in throw Boom() })
      XCTFail("Expected the sleeper failure")
    } catch { XCTAssertTrue(error is Boom) }
    let driven = await link.drivenOutputs(body)
    XCTAssertTrue(driven.isEmpty)
    let last = await link.log.suffix(2).map(\.request)
    XCTAssertEqual(last, [[0x2F, 0x12, 0x34, 0x00], [0x10, 0x01]])

    // An undefined output is declined by the module and the session is still closed.
    let unknown = sourced(ActuatorDefinition(id: "b", name: name("B"), did: hex("9999"), state: hex("01"), seconds: 2))
    do {
      _ = try await ModuleOperations.runActuator(unknown, client: client, allowUnverified: false, sleeper: { _ in })
      XCTFail("Expected a refusal")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x2F, code: 0x31)) }
    let extended = await link.isExtended(body)
    XCTAssertFalse(extended)
  }

  func testUnverifiedDefinitionsNeedTheAcknowledgement() async throws {
    let authorization = AccessAuthorization()
    let link = link(authorization)
    let client = UDSClient(link: link, address: body)
    try await authorization.grant(.code, operation: "all")
    let actuator = sourced(ActuatorDefinition(id: "a", name: name("A"), did: hex("1234"), state: hex("01"), seconds: 1), verified: false)
    let routine = sourced(RoutineDefinition(id: "r", name: name("R"), rid: hex("0203")), verified: false)
    do {
      _ = try await ModuleOperations.runActuator(actuator, client: client, allowUnverified: false, sleeper: { _ in })
      XCTFail("Ran an unverified actuator")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .unverifiedDefinition) }
    do {
      _ = try await ModuleOperations.runRoutine(routine, client: client, security: nil, allowUnverified: false)
      XCTFail("Ran an unverified routine")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .unverifiedDefinition) }
    let log = await link.log
    XCTAssertTrue(log.isEmpty)
    let result = try await ModuleOperations.runRoutine(routine, client: client, security: nil, allowUnverified: true)
    XCTAssertEqual(result, [0x01])
  }

  func testRoutineUnlocksSecurityWhenDefinedAndFailsCleanlyWhenNot() async throws {
    let security = SecurityDefinition(level: 3, algorithm: .add, constant: hex("4E87"))
    let authorization = AccessAuthorization()
    let link = link(authorization, security: security)
    let client = UDSClient(link: link, address: body)
    try await authorization.grant(.code, operation: "routine")
    let open = sourced(RoutineDefinition(id: "r", name: name("R"), rid: hex("0203")))
    do {
      _ = try await ModuleOperations.runRoutine(open, client: client, security: security, allowUnverified: false)
      XCTFail("Ran a protected routine without unlocking")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x31, code: 0x33)) }
    let secured = sourced(RoutineDefinition(id: "r", name: name("R"), rid: hex("0203"), results: true, security: true))
    do {
      _ = try await ModuleOperations.runRoutine(secured, client: client, security: nil, allowUnverified: false)
      XCTFail("Unlocked without a definition")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .securityUndefined) }
    let result = try await ModuleOperations.runRoutine(secured, client: client, security: security, allowUnverified: false)
    XCTAssertEqual(result, [0x01])
    let wrong = SecurityDefinition(level: 3, algorithm: .add, constant: hex("0001"))
    do {
      _ = try await ModuleOperations.runRoutine(secured, client: client, security: wrong, allowUnverified: false)
      XCTFail("Accepted a wrong key")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x27, code: 0x35)) }
    let extended = await link.isExtended(body)
    XCTAssertFalse(extended)
  }

  func testCodingWriteBacksUpFirstVerifiesAndRestoresOnlyTheSameModule() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-coding-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CodingBackupStore(directory: directory)
    let authorization = AccessAuthorization()
    let link = link(authorization)
    let client = UDSClient(link: link, address: body)
    let coding = sourced(CodingDefinition(id: "c", name: name("C"), did: hex("0600")))
    try await authorization.grant(.code, operation: "coding")

    // A changed length is refused before any backup or write.
    do {
      _ = try await ModuleOperations.writeCoding(coding, to: [1, 2, 3], client: client, security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Wrote a coding of another length")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .codingLengthChanged(expected: 4, actual: 3)) }
    var saved = await store.backups(for: body, did: 0x0600)
    XCTAssertTrue(saved.isEmpty)

    let change = try await ModuleOperations.writeCoding(coding, to: [1, 2, 3, 0xFF], client: client, security: nil, store: store, vin: "WVWZZZ3DZ88001234", allowUnverified: false)
    XCTAssertEqual(change.backup.bytes, [1, 2, 3, 4])
    XCTAssertEqual(change.backup.partNumber, "5Q0937084")
    saved = await store.backups(for: body, did: 0x0600)
    XCTAssertEqual(saved, [change.backup])
    var module = await link.module(body)
    XCTAssertEqual(module?.records[0x0600], [1, 2, 3, 0xFF])
    let requests = await link.log.map(\.request)
    let backupRead = try XCTUnwrap(requests.firstIndex(of: [0x22, 0x06, 0x00]))
    let write = try XCTUnwrap(requests.firstIndex(of: [0x2E, 0x06, 0x00, 1, 2, 3, 0xFF]))
    XCTAssertLessThan(backupRead, write)
    XCTAssertEqual(requests.last, [0x10, 0x01])

    // Restoring writes the saved bytes back and saves the replaced value as a new backup.
    _ = try await ModuleOperations.writeCoding(coding, to: change.backup.bytes, restoring: change.backup, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
    module = await link.module(body)
    XCTAssertEqual(module?.records[0x0600], [1, 2, 3, 4])
    saved = await store.backups(for: body, did: 0x0600)
    XCTAssertEqual(saved.count, 2)

    // A backup from a module with another software version is refused.
    let foreign = CodingBackup(id: UUID(), createdAt: Date(), address: body, did: 0x0600, bytes: [9, 9, 9, 9], partNumber: "5Q0937084", softwareVersion: "0200", vin: nil)
    do {
      _ = try await ModuleOperations.writeCoding(coding, to: foreign.bytes, restoring: foreign, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Restored a foreign backup")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .backupMismatch) }
    module = await link.module(body)
    XCTAssertEqual(module?.records[0x0600], [1, 2, 3, 4])
  }

  func testELMLinkAddressesModulesAndRestoresFunctionalAddressing() async throws {
    let adapter = LinkAdapter(physical: [
      0x7E0: ["22F40C": "7E8 05 62 F4 0C 1A F8", "22F190": "7E8 10 14 62 F1 90 57 56 57\r7E8 21 5A 5A 5A 33 44 5A 38\r7E8 22 38 30 30 31 32 33 34"],
      0x714: ["22F40C": "77E 03 7F 22 31", "1003": "77E 03 7F 10 78", "2E0600010203040506": "?"],
    ])
    let session = ELM327Session(transport: adapter)
    let engine = self.engine
    let values = try await session.withModuleLink { link -> [[UInt8]] in
      let first = UDSClient(link: link, address: engine)
      let cluster = UDSClient(link: link, address: .init(request: 0x714, response: 0x77E))
      var results = [try await first.readData(0xF40C), try await first.readData(0xF190)]
      do { results.append(try await cluster.readData(0xF40C)) } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x22, code: 0x31)) }
      do { _ = try await cluster.readData(0xF187) } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
      do { try await cluster.start(.extended) } catch { XCTAssertEqual(error as? UDSError, .responsePending) }
      do { try await cluster.writeData(0x0600, [1, 2, 3, 4, 5, 6]) } catch { XCTAssertEqual(error as? UDSError, .requestTooLong(9)) }
      return results
    }
    XCTAssertEqual(values[0], [0x1A, 0xF8])
    XCTAssertEqual(String(decoding: values[1], as: UTF8.self), "WVWZZZ3DZ88001234")
    let commands = await adapter.commands
    XCTAssertEqual(Array(commands.prefix(4)), ["ATDPN", "ATCF700", "ATCM700", "ATST64"])
    XCTAssertEqual(Array(commands.suffix(4)), ["ATFCSM0", "ATAR", "ATSH7DF", "ATST32"])
    XCTAssertEqual(commands.filter { $0.hasPrefix("ATSH") }, ["ATSH7E0", "ATSH714", "ATSH7DF"])
    // The link closes with the scope: a later request cannot reach a module.
    do {
      _ = try await session.moduleTransact([0x22, 0xF4, 0x0C], to: engine, timeout: .seconds(1))
      XCTFail("The link stayed open")
    } catch { XCTAssertTrue(error is DiagnosticError) }
  }
}

private actor LinkAdapter: ELMTransport {
  private let physical: [UInt16: [String: String]]
  private var header: UInt16 = 0x7DF
  var commands: [String] = []
  init(physical: [UInt16: [String: String]]) { self.physical = physical }
  func open() async throws {}
  func close() async {}
  func exchange(_ command: String, timeout: Duration) async throws -> String {
    commands.append(command)
    if command == "ATDPN" { return "A6" }
    if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
    if command.hasPrefix("AT") { return "OK" }
    return physical[header]?[command] ?? "NO DATA"
  }
}
