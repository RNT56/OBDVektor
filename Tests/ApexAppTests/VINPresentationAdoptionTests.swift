import Foundation
import XCTest

final class VINPresentationAdoptionTests: XCTestCase {
    func testLookupAndDiagnosticIdentitySurfacesUseMaskedVINControls() throws {
        // State tests verify masking itself. These checks cover the presentation paths
        // that previously bypassed it through plain Text and TextField controls.
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ApexApp", isDirectory: true)
        let lookup = try String(contentsOf: directory.appendingPathComponent("VehicleLibraryVIN.swift"), encoding: .utf8)
        XCTAssertTrue(lookup.contains("VehicleVINInput(vin: inputBinding"))
        XCTAssertTrue(lookup.contains("VehicleVINDisplay(vin: result.vin"))
        XCTAssertFalse(lookup.contains("Text(result.vin)"))

        for filename in ["ModuleScanView.swift", "WorkshopTools.swift"] {
            let source = try String(contentsOf: directory.appendingPathComponent(filename), encoding: .utf8)
            let protectedRecord = try NSRegularExpression(
                pattern: #"if record\.did == 0xF190\s*\{\s*VehicleVINDisplay\(vin: record\.text \?\? record\.hex"#)
            XCTAssertNotNil(protectedRecord.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)), filename)
        }
        let j1939 = try String(contentsOf: directory.appendingPathComponent("J1939View.swift"), encoding: .utf8)
        XCTAssertTrue(j1939.contains("VehicleVINDisplay(vin: vin"))
        XCTAssertFalse(j1939.contains(#"field(j1939Copy("VIN"), vin)"#))
    }
}
