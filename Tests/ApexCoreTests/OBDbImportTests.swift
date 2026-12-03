import XCTest
@testable import ApexCore

final class OBDbImportTests: XCTestCase {
  private let signalSet = #"""
  { "notice": "x", "ecu": [ { "hdr": "7E4", "type": "battery" }, { "hdr": "7A0", "type": "bodyControl" } ],
    "commands": [
      { "hdr": "7E4", "rax": "7EC", "cmd": {"22": "0101"}, "freq": 1, "signals": [
        {"id": "X_SOC", "path": "Battery", "fmt": {"bix": 32, "len": 8, "max": 100, "div": 2, "unit": "percent"}, "name": "State of charge"},
        {"id": "X_CURRENT", "fmt": {"bix": 80, "len": 16, "sign": true, "div": 10, "unit": "amps"}, "name": "Battery current"},
        {"id": "X_TEMP", "fmt": {"bix": 112, "len": 8, "add": -40, "unit": "celsius"}, "name": "Battery temperature"},
        {"id": "X_RELAY", "fmt": {"bix": 75, "len": 1, "max": 1, "unit": "offon"}, "name": "Relay"},
        {"id": "X_WHEEL", "fmt": {"bix": 32, "len": 16, "blsb": true, "div": 32, "unit": "kilometersPerHour"}, "name": "Wheel speed"},
        {"id": "X_MODE", "fmt": {"bix": 8, "len": 8, "map": {"1": {"description": "On", "value": "ON"}}, "unit": "scalar"}, "name": "Mode"} ] },
      { "hdr": "7A0", "cmd": {"22": "C00B"}, "signals": [ {"id": "X_TYRE", "fmt": {"bix": 32, "len": 8, "div": 5, "unit": "psi"}, "name": "Tyre pressure"} ] },
      { "hdr": "79B", "rax": "7BB", "cmd": {"21": "01"}, "signals": [ {"id": "X_OLD", "fmt": {"bix": 0, "len": 24, "mul": 2, "unit": "scalar"}, "name": "Old value"} ] },
      { "hdr": "7DF", "cmd": {"01": "0C"}, "signals": [ {"id": "X_RPM", "fmt": {"bix": 0, "len": 16, "div": 4, "unit": "rpm"}, "name": "RPM"} ] },
      { "hdr": "6F1", "eax": "07", "cmd": {"22": "DD68"}, "signals": [ {"id": "X_BMW", "fmt": {"bix": 0, "len": 8}, "name": "BMW"} ] },
      { "hdr": "18DA", "cmd": {"22": "1234"}, "signals": [ {"id": "X_29", "fmt": {"bix": 0, "len": 8}, "name": "29-bit"} ] } ] }
  """#

  func testReadsConvertWithBitFieldsEnumerationsAndByteOrder() throws {
    XCTAssertTrue(OBDbImport.looksLikeSignalSet(Data(signalSet.utf8)))
    XCTAssertFalse(OBDbImport.looksLikeSignalSet(Data(#"{"id":"a","modules":[]}"#.utf8)))
    let result = try OBDbImport.pack(from: Data(signalSet.utf8), fileName: "Hyundai-IONIQ-5")
    XCTAssertEqual(result.pack.id, "obdb-hyundai-ioniq-5")
    XCTAssertEqual(result.pack.name, "Hyundai IONIQ 5")
    XCTAssertEqual(result.converted, 8)
    // The standard OBD command, the extended-addressing command and the 29-bit command stay out.
    XCTAssertEqual(result.skipped, 3)
    XCTAssertFalse(result.pack.verified)
    XCTAssertEqual(result.pack.vehicleSpecific, true)
    XCTAssertTrue(result.pack.source?.contains("CC BY-SA 4.0") == true)
    XCTAssertEqual(result.pack.modules.map(\.name.en), ["Battery", "Body control", "Module 79B"])
    XCTAssertEqual(result.pack.modules[1].canAddress, .init(request: 0x7A0, response: 0x7A8))
    let battery = try XCTUnwrap(result.pack.modules[0].parameters)
    XCTAssertEqual(battery.map(\.id), ["x-soc", "x-current", "x-temp", "x-relay", "x-wheel", "x-mode"])
    var record = [UInt8](repeating: 0, count: 20)
    record[4] = 150; record[5] = 2; record[10] = 0xFF; record[11] = 0x9C; record[14] = 65
    XCTAssertEqual(battery[0].value(in: record), 75)
    XCTAssertEqual(try XCTUnwrap(battery[1].value(in: record)), -10, accuracy: 1e-9)
    XCTAssertEqual(battery[2].value(in: record), 25)
    XCTAssertEqual(battery[0].unit, "%")
    XCTAssertEqual(battery[0].expectedMax, 100)

    // Bit 75 is the fourth bit from the top of byte 9, numbered from the most significant bit.
    XCTAssertEqual(battery[3].offset, 9)
    XCTAssertEqual(battery[3].bitOffset, 4)
    XCTAssertEqual(battery[3].bitLength, 1)
    XCTAssertEqual(battery[3].enumeration(in: record)?.en, "Off")
    record[9] = 0b0001_0000
    XCTAssertEqual(battery[3].enumeration(in: record)?.en, "On")
    record[9] = 0b1110_1111
    XCTAssertEqual(battery[3].enumeration(in: record)?.en, "Off")

    // Byte-aligned little-endian: bytes 4 and 5 are 150 and 2, so 2 x 256 + 150 = 662, / 32.
    XCTAssertEqual(battery[4].littleEndian, true)
    XCTAssertEqual(try XCTUnwrap(battery[4].value(in: record)), 662.0 / 32, accuracy: 1e-9)

    record[1] = 1
    XCTAssertEqual(battery[5].enumeration(in: record)?.en, "On")
    record[1] = 7
    XCTAssertNil(battery[5].enumeration(in: record))

    XCTAssertEqual(result.pack.modules[2].parameters?.first?.did.bytes, [0x01])
    XCTAssertEqual(result.pack.modules[2].parameters?.first?.value(in: [0, 1, 0]), 512)
    for module in result.pack.modules {
      XCTAssertTrue((module.actuators ?? []).isEmpty && (module.routines ?? []).isEmpty && (module.codings ?? []).isEmpty)
    }
  }

  func testBitFieldsMatchTheOBDbReferenceDecoder() throws {
    // Values spanning byte boundaries, checked against python/can/signals.py semantics:
    // take `len` bits starting `bix` bits from the most significant bit of byte 0.
    let set = #"{"commands":[{"hdr":"7E0","cmd":{"22":"1000"},"signals":[{"id":"A","fmt":{"bix":4,"len":12},"name":"A"},{"id":"B","fmt":{"bix":13,"len":5,"sign":true},"name":"B"},{"id":"C","fmt":{"len":3},"name":"C"},{"id":"D","fmt":{"bix":6,"len":20,"div":2},"name":"D"},{"id":"E","fmt":{"bix":3,"len":40},"name":"E"},{"id":"F","fmt":{"bix":4,"len":16,"blsb":true},"name":"F"}]}]}"#
    let result = try OBDbImport.pack(from: Data(set.utf8), fileName: "x")
    let parameters = try XCTUnwrap(result.pack.modules.first?.parameters)
    XCTAssertEqual(parameters.map(\.id), ["a", "b", "c", "d"])
    XCTAssertEqual(result.skipped, 2)
    let record: [UInt8] = [0b1010_0110, 0b1100_1101, 0b0111_0001, 0b1111_0000]
    func reference(_ bit: Int, _ bits: Int, signed: Bool = false) -> Double {
      var value = 0
      for index in bit..<(bit + bits) where record[index / 8] & (1 << (7 - index % 8)) != 0 { value |= 1 << (bit + bits - index - 1) }
      if signed, value & (1 << (bits - 1)) != 0 { value -= 1 << bits }
      return Double(value)
    }
    XCTAssertEqual(parameters[0].value(in: record), reference(4, 12))
    XCTAssertEqual(parameters[1].value(in: record), reference(13, 5, signed: true))
    XCTAssertEqual(parameters[2].value(in: record), reference(0, 3))
    XCTAssertEqual(parameters[3].value(in: record), reference(6, 20) / 2)
    XCTAssertEqual(parameters[0].value(in: record), 0x6CD)
  }

  func testSignalSetsInTheDefinitionsFolderLoadSwitchedOffByDefault() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-obdb-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(signalSet.utf8).write(to: directory.appendingPathComponent("Hyundai-IONIQ-5.json"))
    try Data(#"{"commands":[]}"#.utf8).write(to: directory.appendingPathComponent("Empty.json"))
    let (library, problems) = BrandPackLibrary.load(userDirectory: directory)
    // The user's copy replaces the bundled pack for the same vehicle instead of being rejected.
    XCTAssertEqual(library.packs.filter { $0.id == "obdb-hyundai-ioniq-5" }.count, 1)
    let pack = try XCTUnwrap(library.packs.first { $0.id == "obdb-hyundai-ioniq-5" })
    XCTAssertEqual(pack.vehicleSpecific, true)
    XCTAssertEqual(pack.modules.count, 3)
    XCTAssertTrue(pack.source?.contains("Converted on load") == true)
    XCTAssertEqual(problems.count, 1)
  }
}

final class OBDbBundleTests: XCTestCase {
  func testBundledOBDbPacksStayOnDiskUntilSwitchedOn() throws {
    let catalog = BrandPackLibrary.onDemandCatalog
    XCTAssertGreaterThanOrEqual(catalog.count, 500)
    XCTAssertGreaterThan(catalog.reduce(0) { $0 + $1.values }, 190_000)
    XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)

    let started = Date()
    let eager = BrandPackLibrary.load(userDirectory: nil)
    print("PACK-LOAD \(eager.library.packs.count) packs in \(Date().timeIntervalSince(started)) s")
    XCTAssertTrue(eager.problems.isEmpty)
    XCTAssertFalse(eager.library.packs.contains { $0.id.hasPrefix("obdb-") })
    XCTAssertLessThan(eager.library.packs.count, 40)

    let chosen = BrandPackLibrary.load(userDirectory: nil, onDemand: ["obdb-hyundai-ioniq-5", "obdb-does-not-exist", "../etc/passwd"])
    XCTAssertEqual(chosen.library.packs.filter { $0.id.hasPrefix("obdb-") }.map(\.id), ["obdb-hyundai-ioniq-5"])
    let pack = try XCTUnwrap(chosen.library.packs.first { $0.id == "obdb-hyundai-ioniq-5" })
    XCTAssertEqual(pack.vehicleSpecific, true)
    XCTAssertFalse(pack.verified)
    XCTAssertTrue(pack.source?.hasPrefix(OBDbImport.credit) == true)
    XCTAssertEqual(catalog.first { $0.id == pack.id }?.modules, pack.modules.count)
    XCTAssertNil(BrandPackLibrary.onDemandPack("iso-standard"))

    // The same battery page as the OVMS-derived pack, from an independent source.
    let battery = chosen.library.capabilities(for: .init(request: 0x7E4, response: 0x7EC), packIDs: ["obdb-hyundai-ioniq-5"])
    let charge = try XCTUnwrap(battery.parameters.first { $0.item.id == "ioniq5-hvbat-soc" })
    XCTAssertEqual(charge.item.did.bytes, [0x01, 0x01])
    XCTAssertEqual(charge.item.offset, 4)
    XCTAssertEqual(charge.item.scale, 0.5)

    let notice = try String(contentsOf: try XCTUnwrap(Bundle.module.url(forResource: "OBDb-NOTICE", withExtension: "txt")), encoding: .utf8)
    XCTAssertTrue(notice.contains("https://github.com/OBDb"))
    XCTAssertTrue(notice.contains("CC BY-SA 4.0"))
    XCTAssertTrue(notice.contains("Changes made"))
  }

  func testEveryOnDemandPackLoadsAndOnlyReads() throws {
    var values = 0
    for entry in BrandPackLibrary.onDemandCatalog {
      let pack = try XCTUnwrap(BrandPackLibrary.onDemandPack(entry.id), entry.id)
      XCTAssertEqual(pack.id, entry.id)
      for module in pack.modules {
        XCTAssertTrue((module.actuators ?? []).isEmpty && (module.routines ?? []).isEmpty && (module.codings ?? []).isEmpty && module.security == nil, entry.id)
        for parameter in module.parameters ?? [] {
          values += 1
          XCTAssertTrue((1...2).contains(parameter.did.bytes.count), entry.id)
          if let shift = parameter.bitOffset, let width = parameter.bitLength {
            XCTAssertLessThanOrEqual(shift + width, (parameter.length ?? 1) * 8, "\(entry.id) \(parameter.id)")
          }
        }
      }
    }
    XCTAssertEqual(values, BrandPackLibrary.onDemandCatalog.reduce(0) { $0 + $1.values })
  }
}
