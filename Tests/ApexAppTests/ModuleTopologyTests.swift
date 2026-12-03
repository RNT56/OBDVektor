import AppKit
import ApexCore
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class ModuleTopologyTests: XCTestCase {
    func testLayoutGivesEveryModuleItsOwnPlaceInsideTheDrawing() {
        XCTAssertTrue(ModuleTopologyLayout.positions(count: 0).isEmpty)
        for count in [1, 4, 14, 15, 40] {
            let points = ModuleTopologyLayout.positions(count: count)
            XCTAssertEqual(points.count, count)
            XCTAssertEqual(Set(points.map { "\(Int($0.x * 1000)):\(Int($0.y * 1000))" }).count, count, "\(count) modules overlap")
            XCTAssertTrue(points.allSatisfy { abs($0.x) <= 1.0001 && abs($0.y) <= 1.0001 })
        }
        // A large scan uses a second ring instead of crowding one.
        XCTAssertTrue(ModuleTopologyLayout.positions(count: 40).contains { hypot($0.x, $0.y) < 0.7 })
        XCTAssertFalse(ModuleTopologyLayout.positions(count: 14).contains { hypot($0.x, $0.y) < 0.9 })
    }

    func testGatewayBecomesTheHubAndReportsCompareAgainstTheKeptScan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-topology-\(UUID().uuidString)")
        let suite = "vector.tests.topology.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = Workbench(startInDemo: true, recordingArchive: RecordingArchive(directory: root), telemetryPreferences: defaults, definitionsDirectory: nil)
        defer { store.shutdown() }
        store.startModuleScan()
        let scan = try XCTUnwrap(store.moduleScan)
        let names = store.moduleNames(for: scan)
        XCTAssertEqual(ModuleTopologyLayout.hub(in: scan.modules, names: names), 0x710)

        XCTAssertNil(store.comparableBaseline)
        let single = try XCTUnwrap(store.scanReportHTML())
        XCTAssertFalse(single.contains("SIM-000-710") == false)
        store.keepScanAsBaseline()
        XCTAssertNil(store.comparableBaseline, "The same scan is not its own comparison")
        store.startModuleScan()
        XCTAssertNotNil(store.comparableBaseline)
        let report = try XCTUnwrap(store.scanReportHTML())
        XCTAssertTrue(report.contains("summary"))
        store.disconnect()
        XCTAssertNil(store.baselineModuleScan)
    }

    func testRenderMap() throws {
        guard ProcessInfo.processInfo.environment["VECTOR_RENDER"] != nil else { throw XCTSkip("Set VECTOR_RENDER to write a picture of the map.") }
        let store = Workbench(startInDemo: true, definitionsDirectory: nil)
        defer { store.shutdown() }
        store.startModuleScan()
        let view = NSHostingView(rootView: ModuleTopologyView(result: store.moduleScan!).environmentObject(store).padding(24).frame(width: 720).background(Palette.bg).preferredColorScheme(.dark))
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("obdvektor-module-map.png"))
    }
}
