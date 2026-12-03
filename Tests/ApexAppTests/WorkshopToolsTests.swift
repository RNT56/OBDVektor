import ApexCore
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class WorkshopToolsTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testSnapshotCarriesWhatTheWorkbenchShows() throws {
        let store = Workbench(startInDemo: true, definitionsDirectory: nil)
        defer { store.shutdown() }
        store.startModuleScan()
        let snapshot = WorkshopToolsController.snapshot(of: store)
        XCTAssertTrue(snapshot.isConnected)
        XCTAssertEqual(snapshot.status, store.status.displayName)
        XCTAssertEqual(snapshot.vehicle, store.vehicle.localizedName)
        XCTAssertEqual(snapshot.liveValues.count, store.readings.count)
        XCTAssertEqual(snapshot.modules.count, store.moduleScan?.modules.count)
        XCTAssertEqual(snapshot.modules.map(\.faultCount).reduce(0, +), store.moduleScan?.codeCount)
        XCTAssertEqual(snapshot.faultCodes.map(\.code), store.faults.map(\.code))
        // Sorted by PID, so the page does not reorder between updates.
        XCTAssertEqual(snapshot.liveValues.map(\.id), snapshot.liveValues.map(\.id).sorted())
    }

    func testModulesAreNamedByTheDirectoryOfTheirBus() {
        let tools = WorkshopToolsController(directory: root)
        XCTAssertEqual(tools.name(of: .init(requestID: 0x17, responseID: "17", transport: .tp20)), VAGModuleDirectory.name(of: 0x17))
        XCTAssertEqual(
            tools.name(of: .init(requestID: 0x01, responseID: "01", transport: .kline)),
            VWKLineModule.standard.first { $0.address == 0x01 }?.name)
        let named = ScannedModule(
            requestID: 0x12, responseID: "12", identification: [.init(did: 0xF197, bytes: Array("DME".utf8))], transport: .bmwExtended)
        XCTAssertEqual(tools.name(of: named), "DME")
        XCTAssertTrue(tools.name(of: .init(requestID: 0x40, responseID: "40", transport: .can29)).contains("40"))
    }

    func testScanNeedsAnInterfaceAndTargetsMapToTransports() {
        let tools = WorkshopToolsController(directory: root)
        tools.canDeviceID = nil
        tools.target = .tp20
        XCTAssertFalse(tools.canStartScan)
        tools.target = .kline
        tools.serialPath = ""
        XCTAssertFalse(tools.canStartScan)
        tools.serialPath = "/dev/cu.usbserial-TEST"
        XCTAssertTrue(tools.canStartScan)
        XCTAssertEqual(WorkshopToolsController.Target.allCases.map(\.transport), [.tp20, .kline, .bmwExtended, .extendedAddress, .can29])
        // Every sweep target outside TP 2.0 and K-line has candidate addresses.
        for target in [WorkshopToolsController.Target.bmw, .toyota, .can29] {
            XCTAssertFalse(LinkModuleScan.candidates(target.transport).isEmpty)
        }
    }

    func testEveryToolRendersInBothLanguages() throws {
        let previous = L10n.language
        defer { L10n.language = previous }
        let store = Workbench(startInDemo: true, definitionsDirectory: nil)
        defer { store.shutdown() }
        let tools = WorkshopToolsController(directory: root)
        let output = ProcessInfo.processInfo.environment["VECTOR_RENDER"].map { URL(fileURLWithPath: $0) }
        for language in AppLanguage.allCases {
            L10n.language = language
            for tool in WorkshopToolsController.Tool.allCases {
                tools.tool = tool
                XCTAssertNotEqual(tool.title, "")
                let view = NSHostingView(
                    rootView: WorkshopToolsPage(tools: tools).environmentObject(store).frame(width: 980, height: 720)
                        .preferredColorScheme(.dark))
                view.frame = NSRect(x: 0, y: 0, width: 980, height: 720)
                let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 4000, "\(tool) rendered empty")
                if let output { try png.write(to: output.appendingPathComponent("tools-\(tool.rawValue)-\(language.rawValue).png")) }
            }
        }
    }
}
