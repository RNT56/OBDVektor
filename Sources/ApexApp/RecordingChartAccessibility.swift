import AppKit
import SwiftUI

/// A native leaf avoids merging Swift Charts' generated accessibility preferences with cursor actions.
/// The visual chart owns pointer interaction, while this element exposes captured-sample navigation.
@MainActor
struct RecordingChartAccessibility: NSViewRepresentable {
    let label: String
    let valueDescription: String
    let position: TimeInterval
    let duration: TimeInterval
    let previous: Date?
    let next: Date?
    let seek: (Date) -> Void

    func makeNSView(context: Context) -> RecordingChartAccessibilityView {
        RecordingChartAccessibilityView(frame: .zero)
    }

    func updateNSView(_ view: RecordingChartAccessibilityView, context: Context) {
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(NSNumber(value: position))
        view.setAccessibilityValueDescription(valueDescription)
        view.setAccessibilityMinValue(NSNumber(value: 0))
        view.setAccessibilityMaxValue(NSNumber(value: duration))
        view.setAccessibilityEnabled(previous != nil || next != nil)
        view.increment = next.map { date in { seek(date) } }
        view.decrement = previous.map { date in { seek(date) } }
    }
}

@MainActor
final class RecordingChartAccessibilityView: NSView {
    var increment: (() -> Void)?
    var decrement: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { nil }

    // Let mouse and trackpad gestures reach the visual chart underneath this transparent view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func accessibilityPerformIncrement() -> Bool {
        guard let increment else { return false }
        increment()
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard let decrement else { return false }
        decrement()
        return true
    }
}
