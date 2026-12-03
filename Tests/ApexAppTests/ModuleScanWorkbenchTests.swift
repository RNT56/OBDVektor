import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class ModuleScanWorkbenchTests: XCTestCase {
    private func makeStore() -> (Workbench, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vector-module-scan-\(UUID().uuidString)")
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: root.appendingPathComponent("Sessions")))
        return (store, root)
    }

    func testScanRequiresConnectionAndDemoResultIsLabelledSimulation() {
        let (store, root) = makeStore()
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        store.openModuleScan()
        XCTAssertTrue(store.showModuleScan)
        store.startModuleScan()
        XCTAssertNil(store.moduleScan)
        XCTAssertNotNil(store.moduleScanError)
        XCTAssertFalse(store.moduleScanLoading)

        store.startDemo()
        store.startModuleScan()
        XCTAssertNil(store.moduleScanError)
        XCTAssertTrue(store.vehicle.isDemo)
        let result = try? XCTUnwrap(store.moduleScan)
        XCTAssertEqual(result?.modules.count, 6)
        XCTAssertEqual(result?.codeCount, 2)

        store.disconnect()
        XCTAssertNil(store.moduleScan)
    }

    func testLiveScanPublishesResultAndReturnsToPolling() async throws {
        let (store, root) = makeStore()
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        let adapter = LiveScanAdapter()
        store.connect(using: adapter)
        try await wait { store.status == .live }
        store.startModuleScan()
        XCTAssertTrue(store.moduleScanLoading)
        try await wait { store.moduleScan != nil }
        XCTAssertFalse(store.moduleScanLoading)
        XCTAssertNil(store.moduleScanProgress)
        XCTAssertNil(store.moduleScanError)
        let result = try XCTUnwrap(store.moduleScan)
        XCTAssertEqual(result.modules.map(\.requestAddress), ["714", "7E0"])
        XCTAssertEqual(result.modules[0].displayName, "KOMBI")
        XCTAssertEqual(result.modules[0].codes.map(\.display), ["U0100-87"])
        XCTAssertTrue(result.isComplete)

        // Functional addressing is back before the next standard request leaves the adapter.
        let before = await adapter.commands.count
        try await wait { await adapter.commands.count > before }
        let header = await adapter.header
        XCTAssertEqual(header, 0x7DF)
        XCTAssertEqual(store.status, .live)
        let commands = await adapter.commands
        XCTAssertTrue(commands.allSatisfy(AdapterCommandPolicy.allows))
    }

    func testScanTableHasTheSameKeysInBothLanguages() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ApexCore/Resources")
        func keys(_ language: String) throws -> Set<String> {
            let url = resources.appendingPathComponent("\(language).lproj/ModuleScan.strings")
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            return Set(table.keys)
        }
        let english = try keys("en")
        XCTAssertEqual(english, try keys("de"))
        for did in ModuleScanPlan.identificationDIDs where did != 0xF197 {
            XCTAssertTrue(english.contains(String(format: "did.%04X", did)))
        }
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ApexApp/ModuleScanView.swift"), encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"module(?:Text|Format|Count)\(\"([a-zA-Z.]+)\""#)
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            let key = String(source[try XCTUnwrap(Range(match.range(at: 1), in: source))])
            XCTAssertTrue(english.contains(key), "Missing ModuleScan key \(key)")
        }
    }

    private func wait(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for the workbench") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// A CAN vehicle with an emissions ECU and one body module that only answers physical requests.
private actor LiveScanAdapter: ELMTransport {
    var commands: [String] = []
    var header: UInt16 = 0x7DF
    private let physical: [UInt16: [String: String]] = [
        0x7E0: ["22F186": "7E8 04 62 F1 86 01", "19020D": "7E8 03 59 02 FF"],
        0x714: [
            "22F186": "77E 04 62 F1 86 01",
            "22F197": "77E 10 08 62 F1 97 4B 4F 4D\r77E 21 42 49 AA AA AA AA AA",
            "19020D": "77E 07 59 02 FF C1 00 87 09"
        ]
    ]

    func open() async throws {}
    func close() async {}
    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        commands.append(command)
        if command == "ATZ" { return "ELM327 v1.5" }
        if command == "ATDPN" { return "A6" }
        if command == "ATDP" { return "AUTO, ISO 15765-4 (CAN 11/500)" }
        if command.hasPrefix("ATSH"), let value = UInt16(command.dropFirst(4), radix: 16) { header = value }
        if command.hasPrefix("AT") { return "OK" }
        if header == 0x7DF {
            return command == "0100" ? "7E8 06 41 00 00 10 00 00" : "NO DATA"
        }
        return physical[header]?[command] ?? "NO DATA"
    }
}
