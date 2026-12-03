import Foundation
import XCTest
@testable import ApexApp

@MainActor
final class AssistantComposerSizingTests: XCTestCase {
    func testEmptyAndShortDraftKeepTheCompactEditorHeight() {
        XCTAssertEqual(AssistantComposerSizing.editorHeight(text: "", composerWidth: 600, maximum: 150), 70)
        XCTAssertEqual(AssistantComposerSizing.editorHeight(text: "Kurze Frage", composerWidth: 600, maximum: 150), 70)
    }

    func testGermanParagraphGrowsWithNaturalWrappingAndRespectsCompactDetailsCap() {
        let text = "Wie verändert sich die Kühlmitteltemperatur im gesamten aufgezeichneten Verlauf? Bitte berücksichtige die gemeldete Motordrehzahl, die Last und die tatsächlichen Messzeitpunkte der beteiligten Steuergeräte."
        let narrow = AssistantComposerSizing.editorHeight(text: text, composerWidth: 300, maximum: 150)
        let wide = AssistantComposerSizing.editorHeight(text: text, composerWidth: 850, maximum: 150)
        XCTAssertGreaterThan(narrow, 70)
        XCTAssertGreaterThan(narrow, wide)
        XCTAssertLessThanOrEqual(narrow, 150)
        XCTAssertEqual(AssistantComposerSizing.editorHeight(text: text, composerWidth: 300, maximum: 90), 90)
    }

    func testLongUnbrokenDraftAndExplicitNewlinesRemainScrollableWithinTheCap() {
        let long = String(repeating: "A", count: 800)
        XCTAssertEqual(AssistantComposerSizing.editorHeight(text: long, composerWidth: 300, maximum: 150), 150)
        let lines = Array(repeating: "Messwert", count: 30).joined(separator: "\n")
        XCTAssertEqual(AssistantComposerSizing.editorHeight(text: lines, composerWidth: 850, maximum: 90), 90)
    }
}
