@testable import ApexCore
import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class ScopeControllerTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("scope-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A Siglent-family instrument with one channel on, answering whole replies at once.
    private actor Instrument: ByteStream {
        private var pending: [UInt8] = []
        private(set) var closed = false
        func open() async throws {}
        func close() async { closed = true }
        func write(_ bytes: [UInt8]) async throws {
            let replies: [String: String] = [
                "*IDN?": "Siglent Technologies,SDS1202X-E,SDS000,8.2\n", "C1:TRA?": "ON\n", "C2:TRA?": "OFF\n",
                "C1:VDIV?": "1.00E+00\n", "C1:OFST?": "0.00E+00\n", "TDIV?": "1.00E-03\n", "SARA?": "1.00E+05\n"
            ]
            let command = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
            if command == "C1:WF? DAT2" {
                // A 1 kHz square wave at 100 kS/s.
                let codes = (0..<1000).map { UInt8(bitPattern: Int8(($0 / 50) % 2 == 0 ? 50 : -50)) }
                pending += Array("DAT2,#9000001000".utf8) + codes + [10, 10]
            } else {
                pending += Array((replies[command] ?? "").utf8)
            }
        }
        func read(timeout: Duration) async throws -> [UInt8] {
            if pending.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            defer { pending = [] }
            return pending
        }
    }

    func testImportMeasureAnnotateAndDelete() async throws {
        let controller = ScopeController(directory: root.appendingPathComponent("captures"))
        let file = root.appendingPathComponent("lambda.csv")
        let rows = (0..<2000).map { "\(Double($0) / 1000);\(sin(2 * Double.pi * 5 * Double($0) / 1000))" }
        try Data(("Zeit (s);Lambda (V)\n" + rows.joined(separator: "\n").replacingOccurrences(of: ".", with: ",")).utf8).write(to: file)

        await controller.importFile(at: file)
        XCTAssertNil(controller.errorMessage)
        XCTAssertFalse(controller.isBusy)
        let waveform = try XCTUnwrap(controller.waveform)
        XCTAssertEqual(waveform.title, "lambda")
        XCTAssertEqual(waveform.channels.first?.name, "Lambda")
        XCTAssertEqual(controller.captures.map(\.id), [waveform.id])
        XCTAssertEqual(controller.extents.first?.upperBound ?? 0, 1, accuracy: 0.001)
        await controller.settle()
        XCTAssertEqual(try XCTUnwrap(controller.measurements.first??.frequency), 5, accuracy: 0.01)
        XCTAssertEqual(controller.measurements.first??.sampleCount, 2000)

        // Two cursors narrow the measurement to what lies between them.
        controller.cursorB = 1.0005
        controller.cursorA = 0.4995
        XCTAssertEqual(controller.cursorRange, 0.4995...1.0005)
        await controller.settle()
        XCTAssertEqual(controller.measurements.first??.sampleCount, 501)

        controller.setNotes("Sonde vor Kat, Leerlauf warm")
        controller.setTitle("Lambda Bank 1")
        await controller.settle()
        let reopened = ScopeController(directory: root.appendingPathComponent("captures"))
        await reopened.reload()
        XCTAssertEqual(reopened.captures.first?.title, "Lambda Bank 1")
        await reopened.select(waveform.id)
        XCTAssertEqual(reopened.waveform?.notes, "Sonde vor Kat, Leerlauf warm")
        XCTAssertEqual(reopened.waveform?.channels, waveform.channels)

        await reopened.delete(waveform.id)
        XCTAssertNil(reopened.waveform)
        XCTAssertEqual(reopened.captures, [])
    }

    func testGarbageFileReportsALocalizedErrorAndStoresNothing() async throws {
        let controller = ScopeController(directory: root.appendingPathComponent("captures"))
        let file = root.appendingPathComponent("notes.csv")
        try Data("Nur Text, keine Messwerte\n".utf8).write(to: file)
        await controller.importFile(at: file)
        XCTAssertEqual(controller.errorMessage, ScopeError.unrecognizedFile.errorDescription)
        XCTAssertNil(controller.waveform)
        XCTAssertEqual(controller.captures, [])
    }

    func testLiveCaptureIsStoredAndTheConnectionClosed() async throws {
        let instrument = Instrument()
        let controller = ScopeController(directory: root.appendingPathComponent("captures")) { host, port in
            guard host == "scope.test", port == 5025 else { throw ScopeError.invalidEndpoint }
            return instrument
        }
        controller.host = "scope.test"
        controller.port = "abc"
        await controller.capture()
        XCTAssertEqual(controller.errorMessage, ScopeError.invalidEndpoint.errorDescription)
        XCTAssertNil(controller.waveform)

        controller.port = "5025"
        await controller.capture()
        XCTAssertNil(controller.errorMessage)
        XCTAssertEqual(controller.instrument, "Siglent Technologies SDS1202X-E")
        let waveform = try XCTUnwrap(controller.waveform)
        XCTAssertEqual(waveform.channels.map(\.name), ["C1"])
        XCTAssertEqual(controller.captures.count, 1)
        await controller.settle()
        XCTAssertEqual(try XCTUnwrap(controller.measurements.first??.frequency), 1000, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(controller.measurements.first??.dutyCycle), 0.5, accuracy: 0.01)
        let closed = await instrument.closed
        XCTAssertTrue(closed)
    }

    func testExampleIsLabelledSimulatedAndNotDuplicated() async throws {
        let directory = root.appendingPathComponent("captures")
        let controller = ScopeController(directory: directory)
        await controller.showExample()
        let first = try XCTUnwrap(controller.waveform)
        await controller.showExample()
        XCTAssertEqual(controller.captures.map(\.id), [ScopeDemo.identifier])
        XCTAssertEqual(controller.waveform?.source, ScopeCopy.text("Simulation"))
        XCTAssertEqual(controller.waveform?.channels.count, 2)
        XCTAssertEqual(controller.waveform?.channels, first.channels)
        XCTAssertEqual(first.channels.map(\.unit), ["V", "V"])

        // The example takes the same persistence and measurement path as an imported capture.
        let reopened = ScopeController(directory: directory)
        await reopened.select(ScopeDemo.identifier)
        await reopened.settle()
        XCTAssertEqual(reopened.waveform?.channels, first.channels)
        XCTAssertEqual(reopened.measurements.count, 2)
        XCTAssertEqual(reopened.measurements[0]?.sampleCount, 20_000)
        XCTAssertGreaterThan(try XCTUnwrap(reopened.measurements[1]?.maximum), 60)
    }

    func testPlotRangeHandlesChannelsOutsideTheVisibleTimeWindow() {
        let short = WaveformChannel(name: "A", unit: "V", sampleInterval: 0.01,
                                    startTime: -0.5, samples: [0, 1, 0, -1, 0])
        // A second channel can extend the overall capture far beyond this one.
        // Panning to that area used to construct an inverted integer range and trap.
        XCTAssertEqual(ScopeTracePlot.sampleRange(for: short, in: 1...2), 0..<0)
        XCTAssertEqual(ScopeTracePlot.sampleRange(for: short, in: -2 ... -1), 0..<0)
        XCTAssertEqual(ScopeTracePlot.sampleRange(for: short, in: -0.6 ... -0.4), 0..<5)
        XCTAssertTrue(ScopeTracePlot.sampleRange(for: short, in: -0.49 ... -0.48).contains(2))
        XCTAssertEqual(ScopeTracePlot.sampleRange(for: short, in: 1e100...2e100), 0..<0)
        let empty = WaveformChannel(name: "B", unit: "A", sampleInterval: 0.001, samples: [])
        XCTAssertEqual(ScopeTracePlot.sampleRange(for: empty, in: 0...1), 0..<0)
    }

    func testZoomKeepsTheAnchorAndStaysInsideTheCapture() {
        let full = 0.0...10.0
        let zoomedIn = ScopeTracePlot.zoomed(full, by: 0.5, around: 2, within: full)
        XCTAssertEqual(zoomedIn.lowerBound, 1, accuracy: 1e-9)
        XCTAssertEqual(zoomedIn.upperBound, 6, accuracy: 1e-9)
        XCTAssertEqual(ScopeTracePlot.zoomed(zoomedIn, by: 100, around: 3, within: full), full)
        let edge = ScopeTracePlot.zoomed(8.0...10.0, by: 2, around: 10, within: full)
        XCTAssertEqual(edge.upperBound, 10, accuracy: 1e-9)
        XCTAssertEqual(edge.lowerBound, 6, accuracy: 1e-9)
    }
}
