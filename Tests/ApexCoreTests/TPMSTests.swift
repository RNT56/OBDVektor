import XCTest
@testable import ApexCore

final class TPMSTests: XCTestCase {
  private let address = ModuleAddress(request: 0x716, response: 0x780)
  private var directory: URL!
  private var store: CodingBackupStore!

  override func setUp() {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-tpms-\(UUID().uuidString)")
    store = CodingBackupStore(directory: directory)
  }
  override func tearDown() { try? FileManager.default.removeItem(at: directory) }

  private func hex(_ text: String) -> HexBytes { HexBytes(text: text)! }
  private func id(_ text: String) -> TPMSSensorID { .init(bytes: hex(text).bytes) }

  /// An invented module: four sensors, one live record per wheel, a relearn routine.
  private func definition(
    writable: Bool? = true, security: Bool? = nil, type: TPMSRelearnType = .obdWrite, complete: String? = "02",
    separateWrite: Bool = false
  ) -> TPMSDefinition {
    let wheels = zip(WheelPosition.road, 1...4).map { position, index in
      TPMSWheelDefinition(
        position: position, did: hex("300\(index)"), length: 4, write: separateWrite ? hex("310\(index)") : nil,
        pressure: "p\(index)", temperature: "t\(index)")
    }
    return .init(
      type: type, wheels: wheels, writable: writable, security: security,
      relearn: .init(id: "relearn", name: .init(en: "Relearn"), rid: hex("0310"), results: true),
      relearnComplete: complete.map(hex), relearnFailed: complete == nil ? nil : hex("03"), relearnTimeout: complete == nil ? nil : 5)
  }
  private var parameters: [ModuleCapabilities.Sourced<ParameterDefinition>] {
    (1...4).flatMap { index -> [ParameterDefinition] in
      [.init(id: "p\(index)", name: .init(en: "Pressure"), did: hex("301\(index)"), length: 2, scale: 0.01, unit: "bar"),
       .init(id: "t\(index)", name: .init(en: "Temperature"), did: hex("301\(index)"), offset: 2, bias: -40, unit: "°C")]
    }.map { .init(item: $0, packID: "test", verified: true) }
  }
  private func sourced(_ item: TPMSDefinition, verified: Bool = true) -> ModuleCapabilities.Sourced<TPMSDefinition> {
    .init(item: item, packID: "test", verified: verified)
  }
  private func link(
    _ authorization: AccessAuthorization?, security: SecurityDefinition? = nil, writable: Set<UInt16> = [0x3001, 0x3002, 0x3003, 0x3004],
    results: [[UInt8]] = [[0x01], [0x01], [0x02]]
  ) -> SimulatedModuleLink {
    SimulatedModuleLink(modules: [
      address: .init(
        records: [
          0x3001: [0x5A, 0x10, 0x00, 0x01], 0x3002: [0x5A, 0x10, 0x00, 0x02], 0x3003: [0x5A, 0x10, 0x00, 0x03], 0x3004: [0x5A, 0x10, 0x00, 0x04],
          0x3011: [0x00, 0xF0, 0x3E], 0x3012: [0x00, 0xEE, 0x3F], 0x3013: [0x00, 0xE6, 0x3D],
          0xF187: Array("SIM-TPMS".utf8), 0xF189: Array("0007".utf8)
        ],
        writable: writable, routines: [0x0310: [0x01]], security: security, routineResults: [0x0310: results])
    ], authorization: authorization)
  }
  private func granted(_ tier: AccessTier) async throws -> AccessAuthorization {
    let authorization = AccessAuthorization()
    try await authorization.grant(tier, operation: "test", duration: 60)
    return authorization
  }
  private func requests(_ link: SimulatedModuleLink, service: UInt8) async -> [[UInt8]] {
    await link.log.map(\.request).filter { $0.first == service }
  }

  // MARK: Identifier entry

  func testSensorIDsParseAsPrintedInHexAndDecimal() throws {
    XCTAssertEqual(try TPMSSensorID.parse("5A100001", length: 4, format: .hex), id("5A100001"))
    XCTAssertEqual(try TPMSSensorID.parse(" 5a-10:00 01 ", length: 4, format: .hex), id("5A100001"))
    XCTAssertEqual(try TPMSSensorID.parse("0x5A10001", length: 4, format: .hex), id("05A10001"), "A seven-digit ID is padded on the left")
    XCTAssertEqual(try TPMSSensorID.parse("1510998017", length: 4, format: .decimal), id("5A100001"))
    XCTAssertEqual(id("5A100001").decimal, "1510998017")
    XCTAssertEqual(id("5A100001").text(.hex), "5A100001")
    XCTAssertEqual(try TPMSSensorID.parse("4294967295", length: 5, format: .decimal), id("00FFFFFFFF"))

    func failure(_ text: String, _ format: TPMSIDFormat, length: Int = 4) -> TPMSError? {
      do { _ = try TPMSSensorID.parse(text, length: length, format: format) } catch { return error as? TPMSError }
      return nil
    }
    XCTAssertEqual(failure("  ", .hex), .idEmpty)
    XCTAssertEqual(failure("5A10G001", .hex), .idInvalid)
    XCTAssertEqual(failure("5A100001", .decimal), .idInvalid, "Letters are not a decimal ID")
    XCTAssertEqual(failure("5A10000102", .hex), .idTooLong(bytes: 4))
    XCTAssertEqual(failure("4294967296", .decimal), .idTooLong(bytes: 4))
    XCTAssertEqual(failure("99999999999999999999999", .decimal), .idTooLong(bytes: 4))
    XCTAssertEqual(failure("00000000", .hex), .idPlaceholder)
    XCTAssertEqual(failure("FFFFFFFF", .hex), .idPlaceholder)
    XCTAssertEqual(failure("4294967295", .decimal), .idPlaceholder)
    XCTAssertEqual(failure("12", .hex, length: 9), .idInvalid)
  }

  // MARK: Rotation

  func testRotationsMoveEveryWheelAndLeaveTheSpare() {
    let ids: [WheelPosition: String] = [.frontLeft: "a", .frontRight: "b", .rearLeft: "c", .rearRight: "d", .spare: "s"]
    XCTAssertEqual(TPMS.rotate(ids, .frontToRear), [.frontLeft: "c", .frontRight: "d", .rearLeft: "a", .rearRight: "b", .spare: "s"])
    XCTAssertEqual(TPMS.rotate(ids, .sideToSide), [.frontLeft: "b", .frontRight: "a", .rearLeft: "d", .rearRight: "c", .spare: "s"])
    XCTAssertEqual(TPMS.rotate(ids, .cross), [.frontLeft: "d", .frontRight: "c", .rearLeft: "b", .rearRight: "a", .spare: "s"])
    XCTAssertEqual(TPMS.rotate(ids, .forwardCross), [.frontLeft: "d", .frontRight: "c", .rearLeft: "a", .rearRight: "b", .spare: "s"])
    XCTAssertEqual(TPMS.rotate(ids, .rearwardCross), [.frontLeft: "c", .frontRight: "d", .rearLeft: "b", .rearRight: "a", .spare: "s"])
    for rotation in TPMSRotation.allCases {
      XCTAssertEqual(Set(WheelPosition.road.map(rotation.destination)), Set(WheelPosition.road), "\(rotation) is a permutation")
      XCTAssertEqual(rotation.destination(of: .spare), .spare)
    }
    // The swaps undo themselves; the two cross patterns undo each other.
    for rotation in [TPMSRotation.frontToRear, .sideToSide, .cross] { XCTAssertEqual(TPMS.rotate(TPMS.rotate(ids, rotation), rotation), ids) }
    XCTAssertEqual(TPMS.rotate(TPMS.rotate(ids, .forwardCross), .rearwardCross), ids)
    // With a wheel unknown nothing moves, or one value would end up at two wheels.
    let partial: [WheelPosition: String] = [.frontLeft: "a", .frontRight: "b", .rearLeft: "c"]
    XCTAssertEqual(TPMS.rotate(partial, .cross), partial)

    let moves = TPMS.moves(from: ids, to: TPMS.rotate(ids, .sideToSide).merging([.rearLeft: "c", .rearRight: "d"]) { _, new in new })
    XCTAssertEqual(moves, [.init(position: .frontLeft, from: "a", to: "b"), .init(position: .frontRight, from: "b", to: "a")])
  }

  // MARK: Schema

  func testPackWithTPMSDecodesAndOldPacksAreUnchanged() throws {
    let old = #"{"id":"old","name":"Old","version":1,"verified":true,"modules":[{"id":"m","name":{"en":"M"},"request":"0716","response":"0780","codings":[{"id":"c","name":{"en":"C"},"did":"0600"}]}]}"#
    let oldPack = try BrandPack.decode(Data(old.utf8), trusted: true)
    XCTAssertNil(oldPack.modules[0].tpms)
    XCTAssertNil(BrandPackLibrary(packs: [oldPack]).capabilities(for: address).tpms)
    XCTAssertFalse(String(decoding: try oldPack.encode(), as: UTF8.self).contains("tpms"))

    let text = #"""
    {"id":"mine","name":"Mine","version":1,"verified":true,"modules":[{"id":"tpms","name":{"en":"TPMS"},"request":"0716","response":"0780",
      "parameters":[{"id":"p1","name":{"en":"Pressure"},"did":"3011","length":2,"scale":0.01,"unit":"bar"}],
      "tpms":{"type":"stationary","writable":true,"security":true,
        "wheels":[{"position":"FL","did":"3001","length":4,"pressure":"p1"},{"position":"SP","did":"3005","length":4,"write":"3105"}],
        "relearn":{"id":"learn","name":{"en":"Learn"},"rid":"0310","results":true},"relearnComplete":"02","relearnTimeout":90,
        "steps":[{"en":"One","de":"Eins"}]}}]}
    """#
    let pack = try BrandPack.decode(Data(text.utf8), trusted: false)
    let tpms = try XCTUnwrap(pack.modules[0].tpms)
    XCTAssertEqual(tpms.type, .stationary)
    XCTAssertEqual(tpms.wheels.map(\.position), [.frontLeft, .spare])
    XCTAssertEqual(tpms.wheel(.spare)?.writeDID, hex("3105"))
    XCTAssertEqual(tpms.wheel(.frontLeft)?.writeDID, hex("3001"))
    XCTAssertEqual(tpms.timeoutSeconds, 90)
    XCTAssertEqual(try BrandPack.decode(try pack.encode(), trusted: false), pack)
    let capabilities = BrandPackLibrary(packs: [pack]).capabilities(for: address)
    XCTAssertEqual(capabilities.tpms?.packID, "mine")
    XCTAssertEqual(capabilities.tpms?.verified, false, "A user file is never verified")
    XCTAssertFalse(capabilities.isEmpty)
    XCTAssertNil(BrandPackLibrary(packs: [pack]).capabilities(for: .init(request: 0x710, response: 0x77A)).tpms)
  }

  func testInvalidTPMSDefinitionsAreRejected() {
    func problems(_ change: (inout TPMSDefinition) -> Void, addressed: Bool = true) -> [String] {
      var tpms = definition()
      change(&tpms)
      let module = ModuleDefinition(
        id: "tpms", name: .init(en: "TPMS"), request: addressed ? hex("0716") : nil, response: addressed ? hex("0780") : nil,
        parameters: parameters.map(\.item), tpms: tpms)
      let found = DefinitionValidator.problems(in: tpms, module: module)
      let pack = BrandPack(id: "p", name: "P", version: 1, verified: false, modules: [module])
      XCTAssertEqual(found.isEmpty, (try? pack.encode()) != nil, "Pack validation agrees with the validator")
      return found
    }
    func rebuilt(_ tpms: TPMSDefinition, wheels: [TPMSWheelDefinition]) -> TPMSDefinition {
      .init(type: tpms.type, wheels: wheels, writable: tpms.writable, relearn: tpms.relearn, relearnComplete: tpms.relearnComplete)
    }
    XCTAssertTrue(problems { _ in }.isEmpty)
    XCTAssertFalse(problems({ _ in }, addressed: false).isEmpty, "TPMS needs one addressed module")
    XCTAssertFalse(problems { $0 = rebuilt($0, wheels: []) }.isEmpty)
    XCTAssertFalse(problems { $0 = rebuilt($0, wheels: $0.wheels + [$0.wheels[0]]) }.isEmpty, "Duplicate position")
    XCTAssertFalse(problems { $0 = rebuilt($0, wheels: [.init(position: .frontLeft, did: self.hex("30"), length: 4)]) }.isEmpty, "One-byte record")
    XCTAssertFalse(problems { $0 = rebuilt($0, wheels: [.init(position: .frontLeft, did: self.hex("3001"), length: 9)]) }.isEmpty, "Length")
    XCTAssertFalse(problems {
      $0 = rebuilt($0, wheels: [.init(position: .frontLeft, did: self.hex("3001"), length: 4), .init(position: .frontRight, did: self.hex("3001"), length: 4)])
    }.isEmpty, "Two wheels on one record")
    XCTAssertFalse(problems { $0 = rebuilt($0, wheels: [.init(position: .frontLeft, did: self.hex("3001"), length: 4, pressure: "nope")]) }.isEmpty, "Unknown parameter")
    XCTAssertFalse(problems { $0.writable = nil }.isEmpty, "obdWrite without writable IDs")
    XCTAssertFalse(problems { $0.relearnTimeout = 0 }.isEmpty)
    XCTAssertFalse(problems { $0.relearnFailed = $0.relearnComplete }.isEmpty)
    XCTAssertFalse(problems { $0.relearn = nil }.isEmpty, "Result settings without a routine")
    XCTAssertFalse(problems { $0.relearn = .init(id: "r", name: .init(en: "R"), rid: self.hex("03")) }.isEmpty)
  }

  // MARK: Reading

  func testReadReturnsIDsAndLiveValuesAndKeepsDeclinedWheels() async throws {
    let link = link(AccessAuthorization())
    let client = UDSClient(link: link, address: address)
    let snapshot = try await TPMS.read(sourced(definition()), parameters: parameters, client: client)
    XCTAssertEqual(snapshot.wheels.map(\.position), WheelPosition.road)
    XCTAssertEqual(snapshot.ids[.frontLeft], id("5A100001"))
    XCTAssertEqual(snapshot.ids[.rearRight], id("5A100004"))
    XCTAssertEqual(try XCTUnwrap(snapshot.wheel(.frontLeft)?.pressure?.value), 2.4, accuracy: 0.0001)
    XCTAssertEqual(snapshot.wheel(.frontLeft)?.temperature?.value, 22)
    XCTAssertEqual(snapshot.wheel(.rearLeft)?.temperature?.value, 21)
    // The fourth wheel's live record does not exist in this module: the ID still reads.
    XCTAssertNil(snapshot.wheel(.rearRight)?.pressure)
    let writes = await requests(link, service: 0x2E)
    XCTAssertTrue(writes.isEmpty)
    let sessions = await requests(link, service: 0x10)
    XCTAssertTrue(sessions.isEmpty, "Reading needs no session change")

    // A missing or truncated identifier record is reported for that wheel only.
    let broken = SimulatedModuleLink(modules: [address: .init(records: [0x3001: [0x5A, 0x10], 0x3003: [0, 0, 0, 0], 0x3004: [1, 2, 3, 4]])], authorization: nil)
    let partial = try await TPMS.read(sourced(definition()), parameters: [], client: UDSClient(link: broken, address: address))
    XCTAssertNil(partial.wheel(.frontLeft)?.sensorID)
    XCTAssertEqual(partial.wheel(.frontLeft)?.raw, [0x5A, 0x10])
    XCTAssertEqual(partial.wheel(.frontRight)?.declined, 0x31)
    XCTAssertEqual(partial.wheel(.rearLeft)?.sensorID?.isPlaceholder, true)
    XCTAssertEqual(partial.ids[.rearRight], id("01020304"))

    // A module that does not answer at all is a failed read, not four empty wheels.
    let silent = SimulatedModuleLink(modules: [:], authorization: nil)
    do {
      _ = try await TPMS.read(sourced(definition()), parameters: [], client: UDSClient(link: silent, address: address))
      XCTFail("Expected no response")
    } catch { XCTAssertEqual(error as? UDSError, .noResponse) }
  }

  // MARK: Writing

  func testWriteBacksUpWritesReadsBackAndRestores() async throws {
    let link = link(try await granted(.code))
    let client = UDSClient(link: link, address: address)
    let tpms = sourced(definition())
    let new = id("7B200099")
    // The rear-left ID is passed unchanged and must not be written.
    let changes = try await TPMS.writeIDs(
      [.frontLeft: new, .rearLeft: id("5A100003")], tpms: tpms, client: client, security: nil, store: store, vin: "VIN", allowUnverified: false)
    XCTAssertEqual(changes.map(\.position), [.frontLeft])
    XCTAssertEqual(changes[0].before, id("5A100001"))
    XCTAssertEqual(changes[0].after, new)
    let record = await link.module(address)?.records[0x3001]
    XCTAssertEqual(record, new.bytes)
    let writes = await requests(link, service: 0x2E)
    XCTAssertEqual(writes, [[0x2E, 0x30, 0x01, 0x7B, 0x20, 0x00, 0x99]])
    let extended = await link.isExtended(address)
    XCTAssertFalse(extended, "The module is back in its default session")
    // The read-back follows the write on the wire.
    let log = await link.log.map(\.request)
    let written = try XCTUnwrap(log.firstIndex(of: writes[0]))
    XCTAssertEqual(log[written + 1], [0x22, 0x30, 0x01])

    let backups = await store.backups(for: address, did: 0x3001)
    XCTAssertEqual(backups.map(\.bytes), [[0x5A, 0x10, 0x00, 0x01]])
    XCTAssertEqual(backups[0].partNumber, "SIM-TPMS")
    let restored = try await TPMS.restore(
      backups[0], position: .frontLeft, tpms: tpms, client: client, security: nil, store: store, vin: "VIN", allowUnverified: false)
    XCTAssertEqual(restored.after, id("5A100001"))
    let after = await link.module(address)?.records[0x3001]
    XCTAssertEqual(after, [0x5A, 0x10, 0x00, 0x01])

    // A backup of another wheel's record is not accepted for this wheel.
    do {
      _ = try await TPMS.restore(backups[0], position: .frontRight, tpms: tpms, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Expected a mismatch")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .backupMismatch) }
  }

  func testRotationIsWrittenWheelByWheel() async throws {
    let link = link(try await granted(.code))
    let client = UDSClient(link: link, address: address)
    let tpms = sourced(definition())
    let current = try await TPMS.read(tpms, parameters: [], client: client).ids
    let changes = try await TPMS.writeIDs(
      TPMS.rotate(current, .frontToRear), tpms: tpms, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
    XCTAssertEqual(changes.map(\.position), WheelPosition.road)
    let after = try await TPMS.read(tpms, parameters: [], client: client).ids
    XCTAssertEqual(after, [.frontLeft: id("5A100003"), .frontRight: id("5A100004"), .rearLeft: id("5A100001"), .rearRight: id("5A100002")])
    for did in [UInt16(0x3001), 0x3002, 0x3003, 0x3004] {
      let count = await store.backups(for: address, did: did).count
      XCTAssertEqual(count, 1)
    }
  }

  func testWritesAreRefusedBeforeAnythingLeavesForTheModule() async throws {
    let link = link(try await granted(.code))
    let client = UDSClient(link: link, address: address)
    func attempt(
      _ ids: [WheelPosition: TPMSSensorID], _ tpms: ModuleCapabilities.Sourced<TPMSDefinition>, allowUnverified: Bool = false
    ) async -> (any Error)? {
      do {
        _ = try await TPMS.writeIDs(ids, tpms: tpms, client: client, security: nil, store: store, vin: nil, allowUnverified: allowUnverified)
        return nil
      } catch { return error }
    }
    let new = id("7B200099")
    var error = await attempt([.frontLeft: new], sourced(definition(writable: nil, type: .stationary)))
    XCTAssertEqual(error as? TPMSError, .notWritable)
    error = await attempt([.frontLeft: new], sourced(definition(), verified: false))
    XCTAssertEqual(error as? ModuleOperationError, .unverifiedDefinition)
    error = await attempt([.spare: new], sourced(definition()))
    XCTAssertEqual(error as? TPMSError, .unknownWheel(.spare))
    error = await attempt([.frontLeft: .init(bytes: [1, 2, 3])], sourced(definition()))
    XCTAssertEqual(error as? TPMSError, .idLength(.frontLeft, expected: 4, actual: 3))
    error = await attempt([.frontLeft: id("00000000")], sourced(definition()))
    XCTAssertEqual(error as? TPMSError, .idPlaceholder)
    // The front-right sensor's ID at the front-left wheel would be stored twice.
    error = await attempt([.frontLeft: id("5A100002")], sourced(definition()))
    XCTAssertEqual(error as? TPMSError, .duplicateID("5A100002"))
    var drafted = definition()
    drafted.evidence = .init(aiDrafted: true)
    error = await attempt([.frontLeft: new], sourced(drafted))
    XCTAssertEqual(error as? ModuleOperationError, .aiWriteDraftDisallowed)

    let writes = await requests(link, service: 0x2E)
    XCTAssertTrue(writes.isEmpty)
    let sessions = await requests(link, service: 0x10)
    XCTAssertTrue(sessions.isEmpty)
    let backups = await store.backups(for: address, did: 0x3001)
    XCTAssertTrue(backups.isEmpty)
  }

  func testWritesNeedTheCodingAccessLevel() async throws {
    for tier in [AccessTier.read, .clear, .actuate] {
      let authorization = AccessAuthorization()
      if tier > .read { try await authorization.grant(tier, operation: "test", duration: 60) }
      let link = link(authorization)
      do {
        _ = try await TPMS.writeIDs(
          [.frontLeft: id("7B200099")], tpms: sourced(definition()), client: UDSClient(link: link, address: address),
          security: nil, store: store, vin: nil, allowUnverified: false)
        XCTFail("Expected a refusal at \(tier)")
      } catch {
        guard case .accessDenied = error as? TransportError else { return XCTFail("\(tier): \(error)") }
      }
      let record = await link.module(address)?.records[0x3001]
      XCTAssertEqual(record, [0x5A, 0x10, 0x00, 0x01])
      let writes = await requests(link, service: 0x2E)
      XCTAssertTrue(writes.isEmpty, "The refused write never reached the module")
    }
    // A link without any authorization object refuses just the same.
    let link = link(nil)
    do {
      _ = try await TPMS.writeIDs(
        [.frontLeft: id("7B200099")], tpms: sourced(definition()), client: UDSClient(link: link, address: address),
        security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Expected a refusal without a grant")
    } catch {
      guard case .accessDenied = error as? TransportError else { return XCTFail("\(error)") }
    }
  }

  func testAFailedWheelPutsTheEarlierWheelsBack() async throws {
    // The rear-left record is read-only in this module, so the third write of a rotation is declined.
    let link = link(try await granted(.code), writable: [0x3001, 0x3002, 0x3004])
    let client = UDSClient(link: link, address: address)
    let tpms = sourced(definition())
    let current = try await TPMS.read(tpms, parameters: [], client: client).ids
    do {
      _ = try await TPMS.writeIDs(TPMS.rotate(current, .frontToRear), tpms: tpms, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Expected the third wheel to fail")
    } catch {
      guard case .writeFailed(let position, _, let restored) = error as? TPMSError else { return XCTFail("\(error)") }
      XCTAssertEqual(position, .rearLeft)
      XCTAssertTrue(restored)
      XCTAssertNotNil(error.localizedDescription)
    }
    let after = try await TPMS.read(tpms, parameters: [], client: client).ids
    XCTAssertEqual(after, current, "No half-applied rotation is left behind")
    let extended = await link.isExtended(address)
    XCTAssertFalse(extended)
  }

  func testProtectedWriteUnlocksFirstAndFailsWithoutAKeyDefinition() async throws {
    let security = SecurityDefinition(level: 3, algorithm: .add, constant: hex("4E87"))
    let link = link(try await granted(.code), security: security)
    let client = UDSClient(link: link, address: address)
    let tpms = sourced(definition(security: true))
    do {
      _ = try await TPMS.writeIDs([.frontLeft: id("7B200099")], tpms: tpms, client: client, security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Expected missing security")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .securityUndefined) }
    var record = await link.module(address)?.records[0x3001]
    XCTAssertEqual(record, [0x5A, 0x10, 0x00, 0x01])
    _ = try await TPMS.writeIDs([.frontLeft: id("7B200099")], tpms: tpms, client: client, security: security, store: store, vin: nil, allowUnverified: false)
    record = await link.module(address)?.records[0x3001]
    XCTAssertEqual(record, [0x7B, 0x20, 0x00, 0x99])
    let unlocks = await requests(link, service: 0x27)
    XCTAssertEqual(unlocks.last?.prefix(2), [0x27, 0x04])
  }

  func testSeparateWriteRecordMustBeFollowedByTheReadRecord() async throws {
    // The module accepts the write record, but the record the ID is read from never changes.
    let stale = SimulatedModuleLink(modules: [address: .init(
      records: [0x3001: [1, 1, 1, 1], 0x3002: [2, 2, 2, 2], 0x3003: [3, 3, 3, 3], 0x3004: [4, 4, 4, 4],
                0x3101: [1, 1, 1, 1], 0x3102: [2, 2, 2, 2], 0x3103: [3, 3, 3, 3], 0x3104: [4, 4, 4, 4]],
      writable: [0x3101, 0x3102, 0x3103, 0x3104])], authorization: try await granted(.code))
    do {
      _ = try await TPMS.writeIDs(
        [.frontLeft: id("7B200099")], tpms: sourced(definition(separateWrite: true)), client: UDSClient(link: stale, address: address),
        security: nil, store: store, vin: nil, allowUnverified: false)
      XCTFail("Expected a verification failure")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .verificationFailed) }
    let backups = await store.backups(for: address, did: 0x3101)
    XCTAssertEqual(backups.map(\.bytes), [[1, 1, 1, 1]], "The backup is keyed by the record that was written")
  }

  // MARK: Relearn

  func testRelearnStartsTheRoutineAndPollsUntilFinished() async throws {
    let link = link(try await granted(.actuate))
    let client = UDSClient(link: link, address: address)
    let polls = Counter()
    let outcome = try await TPMS.relearn(
      sourced(definition()), client: client, security: nil, allowUnverified: false,
      sleeper: { _ in }, onPoll: { second, record in
        await polls.add(second, record)
        return true
      })
    XCTAssertEqual(outcome, .completed([0x02]))
    let routine = await requests(link, service: 0x31)
    XCTAssertEqual(routine, [[0x31, 0x01, 0x03, 0x10], [0x31, 0x03, 0x03, 0x10], [0x31, 0x03, 0x03, 0x10], [0x31, 0x03, 0x03, 0x10]])
    let seen = await polls.values
    XCTAssertEqual(seen.map(\.0), [1, 2])
    XCTAssertEqual(seen.map(\.1), [[0x01], [0x01]])
    let sessions = await requests(link, service: 0x10)
    XCTAssertEqual(sessions, [[0x10, 0x03], [0x10, 0x01]])
  }

  func testRelearnReportsFailureTimeoutAndUndefinedResults() async throws {
    let tpms = sourced(definition())
    // The module reports the "failed" pattern.
    var link = link(try await granted(.actuate), results: [[0x01], [0x03, 0x07]])
    do {
      _ = try await TPMS.relearn(tpms, client: UDSClient(link: link, address: address), security: nil, allowUnverified: false, sleeper: { _ in })
      XCTFail("Expected a failed relearn")
    } catch { XCTAssertEqual(error as? TPMSError, .relearnFailed([0x03, 0x07])) }
    var extended = await link.isExtended(address)
    XCTAssertFalse(extended, "The default session is restored after a failure")

    // The module never finishes: five seconds of waiting, six questions, then a clear timeout.
    link = self.link(try await granted(.actuate), results: [[0x01]])
    let slept = Counter()
    do {
      _ = try await TPMS.relearn(
        tpms, client: UDSClient(link: link, address: address), security: nil, allowUnverified: false,
        sleeper: { _ in await slept.add(0, []) })
      XCTFail("Expected a timeout")
    } catch { XCTAssertEqual(error as? TPMSError, .relearnTimedOut(seconds: 5, last: [0x01])) }
    let naps = await slept.values.count
    XCTAssertEqual(naps, 5)
    let asked = await requests(link, service: 0x31).filter { $0[1] == 0x03 }.count
    XCTAssertEqual(asked, 6)
    extended = await link.isExtended(address)
    XCTAssertFalse(extended)

    // The user stops waiting.
    link = self.link(try await granted(.actuate), results: [[0x01]])
    do {
      _ = try await TPMS.relearn(
        tpms, client: UDSClient(link: link, address: address), security: nil, allowUnverified: false,
        sleeper: { _ in }, onPoll: { _, _ in false })
      XCTFail("Expected a cancellation")
    } catch { XCTAssertTrue(error is CancellationError) }

    // Without a "finished" pattern the result is asked for once and handed back as it is.
    link = self.link(try await granted(.actuate), results: [[0x01]])
    let reported = try await TPMS.relearn(
      sourced(definition(complete: nil)), client: UDSClient(link: link, address: address), security: nil, allowUnverified: false, sleeper: { _ in })
    XCTAssertEqual(reported, .reported([0x01]))

    // No routine in the definition.
    var none = definition(complete: nil)
    none.relearn = nil
    do {
      _ = try await TPMS.relearn(sourced(none), client: UDSClient(link: link, address: address), security: nil, allowUnverified: false)
      XCTFail("Expected a missing routine")
    } catch { XCTAssertEqual(error as? TPMSError, .noRelearnRoutine) }
  }

  func testRelearnNeedsItsAccessLevelAndAVerifiedDefinition() async throws {
    let read = link(AccessAuthorization())
    do {
      _ = try await TPMS.relearn(sourced(definition()), client: UDSClient(link: read, address: address), security: nil, allowUnverified: false)
      XCTFail("Expected a refusal")
    } catch { XCTAssertTrue(error is TransportError, "\(error)") }
    var routine = await requests(read, service: 0x31)
    XCTAssertTrue(routine.isEmpty)

    let link = link(try await granted(.actuate))
    do {
      _ = try await TPMS.relearn(sourced(definition(), verified: false), client: UDSClient(link: link, address: address), security: nil, allowUnverified: false)
      XCTFail("Expected an unverified refusal")
    } catch { XCTAssertEqual(error as? ModuleOperationError, .unverifiedDefinition) }
    let all = await link.log
    XCTAssertTrue(all.isEmpty, "Nothing was sent for an unverified definition")
    routine = await requests(link, service: 0x31)
    XCTAssertTrue(routine.isEmpty)
  }

  func testSimulatedRoutineResultsNeedAStart() async throws {
    let link = link(try await granted(.actuate))
    let client = UDSClient(link: link, address: address)
    try await client.start(.extended)
    do {
      _ = try await client.routine(0x03, 0x0310)
      XCTFail("Expected a sequence error")
    } catch { XCTAssertEqual(error as? UDSError, .negative(service: 0x31, code: 0x24)) }
  }
}

private actor Counter {
  var values: [(Int, [UInt8])] = []
  func add(_ second: Int, _ record: [UInt8]) { values.append((second, record)) }
}
