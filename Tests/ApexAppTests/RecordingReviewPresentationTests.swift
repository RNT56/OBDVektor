import AppKit
import SwiftUI
import XCTest
@testable import ApexApp

@MainActor
final class RecordingReviewPresentationTests: XCTestCase {
    func testExampleReviewExposesAnAdjustableCursorAndRendersAtMinimumSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Workbench(startInDemo: false, recordingArchive: RecordingArchive(directory: directory))
        defer { store.shutdown(); try? FileManager.default.removeItem(at: directory) }
        let session = try await store.loadExampleDriveRecording()
        let view = NSHostingView(rootView: RecordingReviewSheet(store: store, session: session)
            .frame(width: 820, height: 620).preferredColorScheme(.dark))
        let rect = NSRect(x: 0, y: 0, width: 820, height: 620)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.frame = rect
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while cursor(in: view) == nil, ContinuousClock.now < deadline {
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let slider = try XCTUnwrap(cursor(in: view))
        XCTAssertEqual(slider.accessibilityRole(), .slider)
        XCTAssertFalse(slider.accessibilityPerformDecrement())
        XCTAssertTrue(slider.accessibilityPerformIncrement())
        let updateDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while (slider.accessibilityValue() as? NSNumber)?.doubleValue == 0, ContinuousClock.now < updateDeadline {
            try await Task.sleep(for: .milliseconds(20))
            view.layoutSubtreeIfNeeded()
        }
        XCTAssertGreaterThan((slider.accessibilityValue() as? NSNumber)?.doubleValue ?? 0, 0)
        XCTAssertTrue(slider.accessibilityPerformDecrement())
        XCTAssertTrue(slider.isAccessibilityElement())
        XCTAssertTrue(slider.accessibilityChildren()?.isEmpty ?? true)
        XCTAssertTrue(slider.accessibilityValueDescription()?.contains("SIMULATOR") == true)
        if let output = ProcessInfo.processInfo.environment["VECTOR_REVIEW_PREVIEW"] {
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output))
        }
    }

    private func cursor(in view: NSView) -> RecordingChartAccessibilityView? {
        if let cursor = view as? RecordingChartAccessibilityView { return cursor }
        return view.subviews.lazy.compactMap { self.cursor(in: $0) }.first
    }
}
