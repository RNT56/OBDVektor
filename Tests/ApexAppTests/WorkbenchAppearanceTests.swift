import ApexCore
import AppKit
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class WorkbenchAppearanceTests: XCTestCase {
    func testDarkWorkspaceSurfacesUseNeutralGrays() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
        appearance.performAsCurrentDrawingAppearance {
            for color in [Palette.bg, Palette.sidebar, Palette.panel, Palette.inset, Palette.line,
                          Palette.muted, Palette.selectionWash, Palette.controlTint] {
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else {
                    XCTFail("Unable to resolve a dark workspace color.")
                    return
                }
                XCTAssertEqual(rgb.redComponent, rgb.greenComponent, accuracy: 1 / 255)
                XCTAssertEqual(rgb.greenComponent, rgb.blueComponent, accuracy: 1 / 255)
            }
        }
    }

    func testReadoutsAndActionLabelsStayLegibleInEachAppearance() throws {
        // AppKit's high-contrast names are match results, not constructible appearances.
        // Both base appearances inherit the Mac's Increase Contrast preference.
        let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                for background in [Palette.bg, Palette.panel] {
                    for ink in Palette.traces + [Palette.muted] {
                        XCTAssertGreaterThanOrEqual(contrast(ink, background), 4.5, name.rawValue)
                    }
                }
                XCTAssertGreaterThanOrEqual(contrast(Palette.onAccent, Palette.accent), 4.5, name.rawValue)
                if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                    XCTAssertGreaterThanOrEqual(contrast(Palette.line, Palette.panel), 3, name.rawValue)
                }
            }
        }
    }

    func testPausedChartWindowsKeepTheirTimeRangeWhileOtherChannelsAdvance() throws {
        let name = "OBDVektor.chart-display." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences, definitionsDirectory: nil)
        defer { store.shutdown() }

        store.toggleSignalPause(.rpm)
        let minutesLater = Date().addingTimeInterval(360)
        let signalEnd = store.chartEnd(at: minutesLater, for: .rpm)
        XCTAssertLessThan(signalEnd, minutesLater)
        XCTAssertEqual(store.chartEnd(at: minutesLater, for: .speed), minutesLater)

        store.togglePause()
        let sharedEnd = store.chartEnd(at: minutesLater)
        XCTAssertLessThan(sharedEnd, minutesLater)
        XCTAssertEqual(store.chartEnd(at: minutesLater.addingTimeInterval(60)), sharedEnd)
        XCTAssertEqual(store.chartEnd(at: minutesLater, for: .speed), sharedEnd)
        XCTAssertEqual(store.chartEnd(at: minutesLater, for: .rpm), signalEnd)

        store.togglePause()
        XCTAssertEqual(store.chartEnd(at: minutesLater), minutesLater)
        store.toggleSignalPause(.rpm)
        XCTAssertEqual(store.chartEnd(at: minutesLater, for: .rpm), minutesLater)
    }

    func testFocusPreferencePreservesWorkspaceAndAcquisition() throws {
        let suite = "OBDVektor.focus." + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let store = Workbench(startInDemo: true, telemetryPreferences: preferences, definitionsDirectory: nil)
        defer { store.shutdown() }

        store.selectedPage = .signals
        store.selectedMetric = .speed
        store.togglePause()
        store.traceSelection.toggle(.rpm)
        let channels = store.traceSelection.channels
        let navigation = store.backPages
        XCTAssertFalse(store.focusMode)
        store.focusMode = true
        XCTAssertEqual(store.selectedPage, .signals)
        XCTAssertEqual(store.selectedMetric, .speed)
        XCTAssertEqual(store.traceSelection.channels, channels)
        XCTAssertEqual(store.backPages, navigation)
        XCTAssertEqual(store.status, .demo)
        XCTAssertTrue(store.isPaused)

        let restored = Workbench(startInDemo: false, telemetryPreferences: preferences, definitionsDirectory: nil)
        defer { restored.shutdown() }
        XCTAssertTrue(restored.focusMode)
        store.disconnect()
        XCTAssertTrue(store.benchConnectionHeld)
        store.reconnectForBench(at: .now)
        XCTAssertEqual(store.status, .disconnected)
        store.focusMode = false
        XCTAssertFalse(store.benchConnectionHeld)
        XCTAssertFalse(preferences.bool(forKey: "vector.focusMode"))
    }

    func testFocusInstrumentsUseMeasuredSamplesWithinOneSegmentAndWindow() {
        let start = Date(timeIntervalSince1970: 100)
        func point(_ seconds: Double, _ value: Double) -> PlotSample {
            PlotSample(timestamp: start.addingTimeInterval(seconds), value: value)
        }
        let a = point(0, 20), b = point(1, 25), c = point(2, 22)
        let index = ChartSampleIndex(samples: [a, b, c])
        let series = index.series(start: start, end: c.timestamp, breaks: [c.timestamp])
        XCTAssertEqual(series.positionInObservedRange(b), 1)
        XCTAssertEqual(series.positionInObservedRange(c), 0.4)
        XCTAssertNil(series.changeSincePrevious(a))
        XCTAssertEqual(series.changeSincePrevious(b), ChartMeasuredDelta(first: a, second: b))
        XCTAssertNil(series.changeSincePrevious(c))
        XCTAssertNil(series.changeSincePrevious(nil))
        let flat = index.series(start: c.timestamp, end: c.timestamp)
        XCTAssertEqual(flat.positionInObservedRange(c), 0.5)
        let empty = index.series(start: start.addingTimeInterval(3), end: start.addingTimeInterval(30))
        XCTAssertNil(empty.positionInObservedRange(empty.latest))
        XCTAssertNil(empty.changeSincePrevious(empty.latest))
    }

    func testBenchBanksCoverEverySignalAndKeepPinnedInstrumentsFirst() {
        let ordered = BenchSignals.ordered(available: [.speed, .rpm, .voltage, .coolant, .engineLoad], pinned: [.rpm, .speed])
        XCTAssertEqual(BenchSignals.bank(0, in: ordered), [.rpm, .speed, .voltage, .coolant])
        XCTAssertEqual(BenchSignals.bank(1, in: ordered), [.engineLoad])
        XCTAssertEqual(BenchSignals.bank(9, in: ordered), [.engineLoad])
        XCTAssertTrue(BenchSignals.bank(0, in: [TelemetryMetric]()).isEmpty)
    }

    func testBenchAutoConnectNeedsOneRecognizableSerialAdapter() {
        let plain = SerialDevice(path: "/dev/cu.usbserial-A", name: "USB Serial")
        let known = SerialDevice(path: "/dev/cu.OBDLink-MX", name: "OBDLink MX")
        let second = SerialDevice(path: "/dev/cu.vLinker", name: "vLinker")
        XCTAssertNil(BenchAdapterDiscovery.unambiguousPort(in: [plain]))
        XCTAssertEqual(BenchAdapterDiscovery.unambiguousPort(in: [plain, known]), known)
        XCTAssertNil(BenchAdapterDiscovery.unambiguousPort(in: [known, second]))
    }

    private func contrast(_ first: Color, _ second: Color) -> CGFloat {
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        func luminance(_ color: Color) -> CGFloat {
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else {
                XCTFail("Unable to resolve a workbench color into sRGB.")
                return 0
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
