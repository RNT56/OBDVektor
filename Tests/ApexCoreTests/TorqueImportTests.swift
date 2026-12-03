import XCTest
@testable import ApexCore

final class TorqueImportTests: XCTestCase {
  private func field(_ equation: String) throws -> TorqueImport.Field { try TorqueImport.Equation.field(equation) }

  func testEquationsThatAreOneScaledNumberConvert() throws {
    XCTAssertEqual(try field("A-40"), .init(offset: 0, length: 1, signed: false, scale: 1, bias: -40))
    XCTAssertEqual(try field("((A*256)+B)/4"), .init(offset: 0, length: 2, signed: false, scale: 0.25, bias: 0))
    XCTAssertEqual(try field("((e<8)+f)/10"), .init(offset: 4, length: 2, signed: false, scale: 0.1, bias: 0))
    XCTAssertEqual(try field("(Signed(K)*256+L)/10"), .init(offset: 10, length: 2, signed: true, scale: 0.1, bias: 0))
    XCTAssertEqual(try field("(A<16)+(B<8)+C"), .init(offset: 0, length: 3, signed: false, scale: 1, bias: 0))
    XCTAssertEqual(try field("AF/2"), .init(offset: 31, length: 1, signed: false, scale: 0.5, bias: 0))
    XCTAssertEqual(try field("INT16(C:D)*0.5-20"), .init(offset: 2, length: 2, signed: true, scale: 0.5, bias: -20))
    XCTAssertEqual(try field("(((A*256)+B)-32768)*0.25"), .init(offset: 0, length: 2, signed: false, scale: 0.25, bias: -8192))
    XCTAssertEqual(try field("-(Z)"), .init(offset: 25, length: 1, signed: false, scale: -1, bias: 0))
    XCTAssertEqual(try field("{j:3}"), .init(offset: 9, length: 1, signed: false, scale: 1, bias: 0, bit: 3))
  }

  func testEverythingElseIsRefusedNotGuessed() {
    for equation in ["", "{A:8}", "{A:0}*2", "{A}", "A&15", "A*B", "A*256+C", "B*256+A", "A/B", "LOOKUP(A::0=Off:1=On)", "val{Speed}*2", "42", "(A*256+B", "Signed(A*2)", "A*256*256*256*256+B*256*256*256+C*256*256+D*256+E", "A*256+Signed(B)"] {
      XCTAssertThrowsError(try field(equation), equation)
    }
  }

  func testCSVBecomesAnUnverifiedReadOnlyPack() throws {
    let csv = """
    Name,ShortName,ModeAndPID,Equation,Min Value,Max Value,Units,Header
    "000_State of Charge BMS",SOC BMS,0x220101,e/2,0,100,%,7E4
    "Battery ""DC"" Voltage",Batt V,220101,((m<8)+n)/10,0,1000,V,7E4
    Battery Current,Batt A,220101,((Signed(K)*256)+L)/10,-230,230,A,7E4
    Cell 01,Cell 01,220102,g/50,2.5,4.3,V,7E4
    Old BMS value,Old,2101,A-40,0,0,C,79B
    Engine thing,Eng,221234,A,0,0,,
    Relay state,Relay,220101,{j:0},0,1,,7E4
    Standard RPM,RPM,010C,((A*256)+B)/4,0,8000,rpm,
    Body value,Body,22B001,A,0,0,,18DA40F1
    Low header,Low,22B001,A,0,0,,6B4
    """
    let result = try TorqueImport.pack(from: Data(csv.utf8), fileName: "Kona EV 2020")
    XCTAssertEqual(result.pack.id, "torque-kona-ev-2020")
    XCTAssertFalse(result.pack.verified)
    XCTAssertEqual(result.pack.modules.map(\.id), ["7E4", "79B", "7E0"])
    XCTAssertEqual(result.pack.modules[0].canAddress, .init(request: 0x7E4, response: 0x7EC))
    let battery = try XCTUnwrap(result.pack.modules[0].parameters)
    XCTAssertEqual(battery.map(\.name.en), ["000_State of Charge BMS", "Battery \"DC\" Voltage", "Battery Current", "Cell 01", "Relay state"])
    var relay = [UInt8](repeating: 0, count: 12)
    XCTAssertEqual(battery[4].enumeration(in: relay)?.en, "Off")
    relay[9] = 0b0000_0001
    XCTAssertEqual(battery[4].enumeration(in: relay)?.en, "On")
    XCTAssertEqual(battery[0].value(in: [0, 0, 0, 0, 150]), 75)
    XCTAssertEqual(battery[1].offset, 12)
    XCTAssertEqual(battery[2].signed, true)
    XCTAssertEqual(battery[2].unit, "A")
    XCTAssertEqual(result.pack.modules[1].parameters?.first?.did.bytes, [0x01])
    XCTAssertEqual(result.skipped.count, 3)
    XCTAssertTrue(result.skipped.contains { $0.hasPrefix("Standard RPM") })
    for module in result.pack.modules {
      XCTAssertTrue((module.actuators ?? []).isEmpty && (module.routines ?? []).isEmpty && (module.codings ?? []).isEmpty)
    }
  }

  func testWritingRowsAndForeignFilesAreRejected() {
    let writes = "Name,ShortName,ModeAndPID,Equation,Min Value,Max Value,Units,Header\nClear,Clear,14FFFFFF,A,0,0,,7E0\nWrite,W,2E060001,A,0,0,,7E0\nIO,IO,2F123403,A,0,0,,7E0\n"
    XCTAssertThrowsError(try TorqueImport.pack(from: Data(writes.utf8), fileName: "x")) { XCTAssertEqual($0 as? TorqueImport.Failure, .nothingConvertible(3)) }
    XCTAssertThrowsError(try TorqueImport.pack(from: Data("a,b,c\n1,2,3\n".utf8), fileName: "x")) { XCTAssertEqual($0 as? TorqueImport.Failure, .notAList) }
  }

  func testCSVFilesInTheDefinitionsFolderLoadAsPacks() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vector-torque-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("Name,ShortName,ModeAndPID,Equation,Min Value,Max Value,Units,Header\nCoolant,ECT,221234,A-40,0,0,C,7E0\n".utf8)
      .write(to: directory.appendingPathComponent("My list.csv"))
    try Data("not a list".utf8).write(to: directory.appendingPathComponent("broken.csv"))
    let (library, problems) = BrandPackLibrary.load(userDirectory: directory)
    XCTAssertTrue(library.packs.contains { $0.id == "torque-my-list" && !$0.verified })
    XCTAssertEqual(problems.count, 1)
  }
}
