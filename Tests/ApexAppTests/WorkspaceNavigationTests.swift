import ApexCore
import AppKit
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class WorkspaceNavigationTests: XCTestCase {
    func testQuickFindReturnRespectsTheCatalogRowSelectedForAnExactCode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Workbench(startInDemo: false, recordingArchive: .init(directory: directory.appendingPathComponent("Sessions")),
                              caseArchive: .init(directory: directory.appendingPathComponent("Cases")))
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        var destination: WorkbenchDestination?
        let view = NSHostingView(rootView: WorkbenchSearchSheet { destination = $0 }.environmentObject(store))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(window.firstResponder is NSTextView), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("P0420", replacementRange: editor.selectedRange())
        // Move off the exact reference to the catalog row and submit before the delayed results arrive.
        for (characters, code): (String, UInt16) in [("\u{f701}", 125), ("\r", 36)] {
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: false, keyCode: code))
                window.sendEvent(event)
            }
        }
        let submitted = ContinuousClock.now.advanced(by: .seconds(2))
        while destination == nil, ContinuousClock.now < submitted { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(destination, .catalog("P0420"))
    }

    func testQuickFindOpensSavedRecordingAndCaseWhileDisconnected() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Workbench(startInDemo: false,
                              recordingArchive: RecordingArchive(directory: directory.appendingPathComponent("recordings")),
                              caseArchive: DiagnosticCaseArchive(directory: directory.appendingPathComponent("cases")))
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        let example = try await store.loadExampleDriveRecording()
        store.reviewSession = nil
        let recording = try XCTUnwrap(WorkspaceSearch.matches(query: example.id.uuidString, in: store).first)
        XCTAssertEqual(recording.target, .recording(example.id))
        recording.target.open(in: store)
        XCTAssertEqual(store.selectedPage, .sessions)
        XCTAssertEqual(store.initialSessionID, example.id)

        await store.createDiagnosticCase(title: "Intermittent idle", symptom: "Rough on cold start")
        let id = try XCTUnwrap(store.selectedCaseID)
        store.selectedCaseID = nil
        let item = try XCTUnwrap(WorkspaceSearch.matches(query: "cold start", in: store).first)
        XCTAssertEqual(item.target, .diagnosticCase(id))
        item.target.open(in: store)
        XCTAssertEqual(store.selectedPage, .cases)
        XCTAssertEqual(store.selectedCaseID, id)
        XCTAssertEqual(store.status, .disconnected)
    }

    func testBackForwardAndBranchingPreserveNativeNavigationOrder() {
        let store = Workbench(startInDemo: false)
        defer { store.shutdown() }
        store.selectedPage = .signals
        store.selectedPage = .library
        store.selectedPage = .library
        store.traverseNavigation(backward: true)
        XCTAssertEqual(store.selectedPage, .signals)
        store.traverseNavigation(backward: false)
        XCTAssertEqual(store.selectedPage, .library)
        store.traverseNavigation(backward: true)
        store.selectedPage = .assistant
        XCTAssertTrue(store.forwardPages.isEmpty)
        store.traverseNavigation(backward: true)
        XCTAssertEqual(store.selectedPage, .signals)
    }

    func testSearchFindsWirePIDAndCanSelectTheExactMeasuredECU() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let store = Workbench(startInDemo: true, telemetryPreferences: defaults)
        defer { store.shutdown() }
        if !store.hiddenMetrics.contains(.rpm) { store.toggleHidden(.rpm) }
        let matches = WorkspaceSearch.matches(query: "010C", in: store)
        XCTAssertTrue(matches.contains { $0.target == .signal(.rpm, nil) })
        XCTAssertTrue(WorkspaceSearch.matches(query: "7e8", in: store).contains { $0.target == .module("7E8") })
        WorkbenchDestination.signal(.rpm, "7E8").open(in: store)
        XCTAssertFalse(store.hiddenMetrics.contains(.rpm))
        XCTAssertEqual(store.selectedPage, .signals)
        XCTAssertTrue(store.traceSelection.channels.contains { $0.metric == .rpm && $0.ecu == "7E8" })
        WorkbenchDestination.signal(.rpm, "7E8").open(in: store)
        XCTAssertEqual(store.traceSelection.channels.filter { $0.metric == .rpm && $0.ecu == "7E8" }.count, 1)
        WorkbenchDestination.module("7E8").open(in: store)
        XCTAssertEqual(store.overviewSection, .modules)
        XCTAssertEqual(store.selectedModule, "7E8")
        WorkbenchDestination.catalog("Phaeton").open(in: store)
        let first = store.libraryRouteID
        WorkbenchDestination.catalog("Octavia").open(in: store)
        XCTAssertNotEqual(store.libraryRouteID, first)
        XCTAssertEqual(store.librarySearchQuery, "Octavia")
    }

    func testOfflineModuleEvidenceNeverCombinesSourcesOrFabricatesAReading() throws {
        let t = Date(timeIntervalSince1970: 1_000)
        let definition = TelemetryMetric.rpm.definition
        let live = [MetricReading(definition: definition, value: 1200, timestamp: t, ecu: "7E8"),
                    MetricReading(definition: definition, value: 3200, timestamp: t, ecu: "7E9")]
        let past = TelemetrySample(timestamp: t.addingTimeInterval(-2), value: 1100)
        let module = ModuleSnapshot(ecu: "7E8", names: [], capabilities: ["7E8": [0x0C, 0xD5]],
                                    current: live, history: ["7E8:12": [past]])
        XCTAssertEqual(module.advertised, [0x0C, 0xD5])
        XCTAssertEqual(module.measurements.count, 1)
        XCTAssertEqual(module.measurements.first?.sample.value, 1200)
        let unseen = ModuleSnapshot(ecu: "7EA", names: [], capabilities: ["7EA": [0x0D]], current: live, history: [:])
        XCTAssertTrue(unseen.measurements.isEmpty)
        XCTAssertEqual(unseen.advertised, [0x0D])
    }

    func testBusActivityCountsPerSourceAndLeavesEmptyPeriodsEmpty() {
        let t = Date(timeIntervalSince1970: 100)
        func sample(_ offset: Double) -> TelemetrySample { .init(timestamp: t.addingTimeInterval(offset), value: 1) }
        let history = ["A:12": [sample(-11), sample(-10), sample(-0.2), sample(-0.2), sample(0.5)],
                       "B:12": [sample(-0.2)]]
        let bins = BusCadence.bins(history: history, at: t)
        XCTAssertEqual(bins.first, 1)
        XCTAssertEqual(bins.last, 2)
        XCTAssertEqual(bins.reduce(0, +), 3)
        XCTAssertEqual(BusCadence.bins(history: history, at: t.addingTimeInterval(15)).reduce(0, +), 0)
    }

    func testPartialScanNeverBecomesAnAllClear() {
        let t = Date()
        func response(_ service: DiagnosticService, _ state: DiagnosticAvailabilityState, ecu: String = "7E8") -> ECUDiagnosticCoverage {
            ECUDiagnosticCoverage(ecu: ecu, service: service, state: state, lastAttemptAt: t)
        }
        let full = [response(.stored, .success), response(.pending, .success), response(.permanent, .unsupported)]
        XCTAssertEqual(OverviewScanResult(connected: true, coverage: full, hasFindings: false), .clear)
        XCTAssertEqual(OverviewScanResult(connected: true, coverage: full + [response(.stored, .noResponse, ecu: "7E9")], hasFindings: false), .partial)
        XCTAssertEqual(OverviewScanResult(connected: true, coverage: [], hasFindings: false), .waiting)
        XCTAssertEqual(OverviewScanResult(connected: true, coverage: full, hasFindings: true), .reported)
    }
}
