import XCTest
@testable import ApexCore

final class OVMSPackTests: XCTestCase {
  private let library = BrandPackLibrary.load(userDirectory: nil).library

  func testEveryBundledPackLoadsIsReadOnlyAndUnverified() throws {
    let bundled = (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
      .filter { $0.lastPathComponent.hasPrefix("pack-") && !$0.lastPathComponent.hasPrefix("pack-obdb-") }
    XCTAssertEqual(library.packs.count, bundled.count, "A bundled pack failed validation")
    XCTAssertGreaterThanOrEqual(library.packs.count, 24)
    XCTAssertEqual(Set(library.packs.map(\.id)).count, library.packs.count)
    for pack in library.packs {
      XCTAssertFalse(pack.verified, pack.id)
      XCTAssertFalse((pack.source ?? "").isEmpty, pack.id)
      for module in pack.modules {
        XCTAssertTrue((module.actuators ?? []).isEmpty, pack.id)
        XCTAssertTrue((module.routines ?? []).isEmpty, pack.id)
        XCTAssertNil(module.security, pack.id)
        XCTAssertTrue((module.codings ?? []).isEmpty, pack.id)
        XCTAssertEqual(Set((module.parameters ?? []).map(\.id)).count, (module.parameters ?? []).count, "\(pack.id) \(module.id)")
        for parameter in module.parameters ?? [] {
          let request = [parameter.did.bytes.count == 1 ? UInt8(0x21) : 0x22] + parameter.did.bytes
          XCTAssertEqual(AdapterCommandPolicy.tier(for: AdapterCommandPolicy.hex(request)), .read, "\(pack.id) \(parameter.id)")
        }
      }
    }
  }

  func testVehiclePacksStartSwitchedOffAndGeneralOnesOn() {
    for pack in library.packs {
      let general = pack.id == "iso-standard"
      XCTAssertEqual(pack.vehicleSpecific ?? false, !general, pack.id)
    }
  }

  func testExpectedVehiclesArePresentWithTheirModules() throws {
    let expected: [String: [UInt16: UInt16]] = [
      "ovms-nissanleaf": [0x79B: 0x7BB, 0x797: 0x79A],
      "ovms-mitsubishi": [0x761: 0x762, 0x765: 0x766],
      "ovms-renaultzoe": [0x7E4: 0x7EC, 0x792: 0x793, 0x79B: 0x7BB],
      "ovms-hyundai-ioniq5": [0x7E4: 0x7EC, 0x7A0: 0x7A8, 0x7C6: 0x7CE],
      "ovms-mgev": [0x781: 0x789, 0x7E3: 0x7EB],
      "ovms-jaguaripace": [0x7E4: 0x7EC, 0x751: 0x759],
      "ovms-toyota-etnga": [0x745: 0x74D, 0x7D2: 0x7DA],
      "ovms-voltampera": [0x7E4: 0x7EC, 0x7E7: 0x7EF],
      "ovms-smarteq": [0x79B: 0x7BB, 0x743: 0x763],
      "ovms-maxus-edeliver3": [0x748: 0x7C8],
    ]
    for (id, modules) in expected {
      let addresses = Dictionary(uniqueKeysWithValues: library.addresses(in: id, doip: false).map { ($0.address.request, $0.address.response) })
      XCTAssertFalse(addresses.isEmpty, id)
      for (request, response) in modules { XCTAssertEqual(addresses[request], response, "\(id) \(String(request, radix: 16))") }
    }
    // Service 0x21 vehicles keep one-byte identifiers.
    let leaf = library.capabilities(for: .init(request: 0x79B, response: 0x7BB), packIDs: ["ovms-nissanleaf"])
    XCTAssertTrue(leaf.parameters.contains { $0.item.did.bytes.count == 1 })
  }

  func testTranscribedScalingsMatchWorkedValues() throws {
    func value(_ pack: String, _ request: UInt16, _ response: UInt16, _ id: String, _ record: [UInt8]) throws -> Double {
      let parameters = library.capabilities(for: .init(request: request, response: response), packIDs: [pack]).parameters
      return try XCTUnwrap(try XCTUnwrap(parameters.first { $0.item.id == id }, "\(pack) \(id)").item.value(in: record))
    }
    var page = [UInt8](repeating: 0, count: 40)
    page[4] = 150; page[10] = 0xFF; page[11] = 0x9C; page[12] = 0x1B; page[13] = 0x58; page[25] = 0x03; page[26] = 0xDE; page[31] = 161
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7E4, 0x7EC, "soc-bms", page), 75)
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7E4, 0x7EC, "current", page), -10, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7E4, 0x7EC, "voltage", page), 700, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7E4, 0x7EC, "soh", page), 99, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7E4, 0x7EC, "soc-display", page), 80.5)
    XCTAssertEqual(try value("ovms-hyundai-ioniq5", 0x7C6, 0x7CE, "odometer", [0, 0, 0, 0, 0, 0, 0x00, 0x30, 0x39]), 12345)
    XCTAssertEqual(try value("ovms-renaultzoe", 0x7E4, 0x7EC, "voltage", [0x02, 0xD0]), 360)
    XCTAssertEqual(try value("ovms-renaultzoe", 0x7E4, 0x7EC, "current", [0x80, 0x28]), 10)
    XCTAssertEqual(try value("ovms-renaultzoe", 0x7E4, 0x7EC, "current", [0x7F, 0xD8]), -10)
    XCTAssertEqual(try value("ovms-jaguaripace", 0x7E4, 0x7EC, "soc", [0x1F, 0x40]), 80, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-jaguaripace", 0x751, 0x759, "tyre-temp-fl", [70]), 20)
    XCTAssertEqual(try value("ovms-mgev", 0x781, 0x789, "pack-voltage", [0x06, 0x40]), 400)
    XCTAssertEqual(try value("ovms-mgev", 0x781, 0x789, "temperature", [130]), 25)
    XCTAssertEqual(try value("ovms-mgev", 0x7E3, 0x7EB, "speed", [0x61, 0xA8]), 50, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-voltampera", 0x7E7, 0x7EF, "current", [0xFF, 0x38]), 10, accuracy: 1e-9)
    XCTAssertEqual(try value("ovms-voltampera", 0x7E4, 0x7EC, "soc-raw", [0xFF, 0xFF]), 100, accuracy: 1e-6)
    XCTAssertEqual(try value("ovms-voltampera", 0x7E4, 0x7EC, "range", [0x0C, 0x80]), 50)
    XCTAssertEqual(try value("ovms-maxus-edeliver3", 0x748, 0x7C8, "odometer", [0x01, 0xE2, 0x40]), 12345.6, accuracy: 1e-6)
  }

  func testLocalIdentifierRecordsAreReadWithService21() async throws {
    let battery = ModuleAddress(request: 0x79B, response: 0x7BB)
    let link = SimulatedModuleLink(modules: [battery: .init(records: [0x0001: [0x10, 0x20], 0x1234: [0x05]])], authorization: nil)
    let parameters: [ModuleCapabilities.Sourced<ParameterDefinition>] = try [
      #"{"id":"a","name":{"en":"A"},"did":"01","length":2}"#, #"{"id":"b","name":{"en":"B"},"did":"02"}"#, #"{"id":"c","name":{"en":"C"},"did":"1234"}"#,
    ].map { .init(item: try JSONDecoder().decode(ParameterDefinition.self, from: Data($0.utf8)), packID: "t", verified: false) }
    let readings = try await ModuleOperations.read(parameters, client: .init(link: link, address: battery))
    XCTAssertEqual(readings.map(\.value), [0x1020, nil, 5])
    XCTAssertEqual(readings[1].declined, 0x31)
    let log = await link.log.map(\.request)
    XCTAssertEqual(log, [[0x21, 0x01], [0x21, 0x02], [0x22, 0x12, 0x34]])
    for command in ["2101", "21FF", "1A90"] { XCTAssertEqual(AdapterCommandPolicy.tier(for: command), .read, command) }
    for command in ["21", "210101", "1A", "1A9000"] { XCTAssertNil(AdapterCommandPolicy.tier(for: command), command) }
  }
}
