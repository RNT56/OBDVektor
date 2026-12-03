import XCTest
import AppKit
import SwiftUI
@testable import ApexApp

@MainActor
final class VectorDropdownTests: XCTestCase {
    private func entry<ID: Hashable>(_ id: ID, _ title: String, enabled: Bool = true, detail: String? = nil) -> VectorDropdownEntry<ID> {
        VectorDropdownEntry(id: id, title: title, icon: nil, detail: detail, enabled: enabled, selected: false)
    }

    func testOptionalNilRemainsARealSelectedOptionAndFocusedRow() throws {
        let options: [VectorOption<Int?>] = [VectorOption(nil, "Automatic"), VectorOption(1, "ECU 1"), VectorOption(nil, "Duplicate auto")]
        let entries = VectorDropdownEntries.options(options, selected: nil)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].title, "Automatic")
        XCTAssertNil(entries[0].id)
        XCTAssertTrue(entries[0].selected)
        XCTAssertFalse(entries[1].selected)
        var navigation = VectorDropdownNavigation<Int?>()
        navigation.reconcile(entries, preferred: VectorDropdownFocus(value: nil))
        XCTAssertNil(try XCTUnwrap(navigation.focus).value)
        navigation.move(1, entries: entries)
        XCTAssertEqual(try XCTUnwrap(navigation.focus).value, 1)
        navigation.move(1, entries: entries)
        XCTAssertNil(try XCTUnwrap(navigation.focus).value)
        XCTAssertNotEqual(entries[0].identity, entries[1].identity)
    }

    func testSharedControlAPIAcceptsOptionalBindingsAndPreservesOptionMetadata() {
        let id = UUID()
        let option = VectorOption<UUID?>(id, "Observed ECU", icon: "cpu", detail: "7E8")
        XCTAssertEqual(option.value, id)
        XCTAssertEqual(option.id, id)
        XCTAssertEqual(option.title, "Observed ECU")
        XCTAssertEqual(option.icon, "cpu")
        XCTAssertEqual(option.detail, "7E8")
        _ = VectorSelect("Source", selection: Binding<UUID?>.constant(nil), options: [VectorOption(nil, "Automatic"), option],
                         showsLabel: true, icon: "cpu", expands: true, placeholder: "Choose source")
        _ = VectorActionMenu("Actions", icon: "ellipsis", iconOnly: true, items: [VectorMenuAction("Export", icon: "square.and.arrow.up", enabled: false) {}])
    }

    func testOptionIdentityIsValueBasedAndDuplicateValuesUseFirstEntry() {
        let entries = VectorDropdownEntries.options([
            VectorOption(7, "Seven"), VectorOption(2, "Two"), VectorOption(7, "Duplicate seven")
        ], selected: 2)
        XCTAssertEqual(entries.map(\.id), [7, 2])
        XCTAssertEqual(entries.map(\.selected), [false, true])
        let revised = VectorDropdownEntries.options([VectorOption(2, "Zwei"), VectorOption(7, "Sieben")], selected: 2)
        XCTAssertEqual(Set(entries.map(\.identity)), Set(revised.map(\.identity)))
    }

    func testActionIdentitySurvivesRecreationAndDistinctInsertionAndDisambiguatesDuplicates() {
        let actions = [VectorMenuAction("Open", icon: "folder") {}, VectorMenuAction("Close") {}, VectorMenuAction("Open", icon: "folder") {}]
        let first = VectorIdentifiedAction.identify(actions)
        let revised = VectorIdentifiedAction.identify([
            VectorMenuAction("Open", icon: "folder", enabled: false) {}, VectorMenuAction("Close") {}, VectorMenuAction("Open", icon: "folder") {}
        ])
        XCTAssertEqual(first.map(\.id), revised.map(\.id))
        XCTAssertNotEqual(first[0].id, first[2].id)
        let inserted = VectorIdentifiedAction.identify([VectorMenuAction("Save") {}] + actions)
        XCTAssertEqual(first.map(\.id), inserted.dropFirst().map(\.id))
    }

    func testKeyboardNavigationSkipsDisabledRowsAndWraps() throws {
        let entries = [entry(0, "Unavailable", enabled: false), entry(1, "First"), entry(2, "Disabled", enabled: false), entry(3, "Last")]
        var navigation = VectorDropdownNavigation<Int>()
        navigation.reconcile(entries, preferred: VectorDropdownFocus(value: 2))
        XCTAssertEqual(navigation.focus?.value, 1)
        navigation.move(-1, entries: entries)
        XCTAssertEqual(navigation.focus?.value, 3)
        navigation.move(1, entries: entries)
        XCTAssertEqual(navigation.focus?.value, 1)
        navigation.boundary(last: true, entries: entries)
        XCTAssertEqual(navigation.focus?.value, 3)
        navigation.boundary(last: false, entries: entries)
        XCTAssertEqual(navigation.focus?.value, 1)
        let prior = navigation.focus
        navigation.move(0, entries: entries)
        XCTAssertEqual(navigation.focus, prior)
    }

    func testPointerHighlightNeverScrollsAndKeyboardRequestsOnlyReveal() {
        let entries = (0..<100).map { entry($0, "Option \($0)") }
        var navigation = VectorDropdownNavigation<Int>()
        navigation.reconcile(entries, preferred: VectorDropdownFocus(value: 75))
        navigation.revealFocus()
        let openingRequest = navigation.scrollRequest
        for row in entries[70..<80] { navigation.focus(row) }
        XCTAssertEqual(navigation.scrollRequest, openingRequest)
        XCTAssertEqual(navigation.focus?.value, 79)
        navigation.move(1, entries: entries)
        XCTAssertEqual(navigation.scrollRequest, openingRequest + 1)
        XCTAssertEqual(navigation.focus?.value, 80)
    }

    func testFilteringMatchesLocalizedTitleAndDetailTokensAndReconcilesFocus() {
        let entries = [entry(1, "Öltemperatur", detail: "Bank 2 · °C"), entry(2, "Kühlmittel", detail: "Bank 1 · °C"), entry(3, "Oil pressure", enabled: false)]
        let locale = Locale(identifier: "de_DE")
        XCTAssertEqual(VectorDropdownNavigation.filter(entries, query: "OLtemp BANK 2", locale: locale).map(\.id), [1])
        XCTAssertEqual(VectorDropdownNavigation.filter(entries, query: "  ", locale: locale).map(\.id), [1, 2, 3])
        XCTAssertTrue(VectorDropdownNavigation.filter(entries, query: "unavailable query", locale: locale).isEmpty)
        var navigation = VectorDropdownNavigation<Int>()
        navigation.reconcile(entries, preferred: VectorDropdownFocus(value: 2))
        let filtered = VectorDropdownNavigation.filter(entries, query: "Oltemp", locale: locale)
        navigation.reconcile(filtered, preferred: VectorDropdownFocus(value: 2))
        XCTAssertEqual(navigation.focus?.value, 1)
        navigation.reconcile([], preferred: VectorDropdownFocus(value: 2))
        XCTAssertNil(navigation.focus)
    }

    func testTypeaheadBuildsPrefixesCyclesRepeatedLettersAndExpires() {
        let entries = [entry(0, "Alpha"), entry(1, "Alpine"), entry(2, "Beta"), entry(3, "Öltemperatur"), entry(4, "Disabled", enabled: false)]
        let locale = Locale(identifier: "de_DE")
        var navigation = VectorDropdownNavigation<Int>()
        navigation.reconcile(entries)
        navigation.type("b", entries: entries, now: 1, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 2)
        navigation.type("e", entries: entries, now: 1.1, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 2)
        navigation.type("a", entries: entries, now: 3, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 0)
        navigation.type("a", entries: entries, now: 3.1, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 1)
        navigation.type("a", entries: entries, now: 3.2, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 0)
        navigation.type("o", entries: entries, now: 5, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 3)
        navigation.type("d", entries: entries, now: 7, locale: locale)
        XCTAssertEqual(navigation.focus?.value, 3, "Disabled prefix matches cannot receive keyboard focus")
    }

    func testEmptyAndEntirelyDisabledListsHaveNoActionableKeyboardFocus() {
        var navigation = VectorDropdownNavigation<Int>()
        navigation.reconcile([])
        navigation.move(1, entries: [])
        XCTAssertNil(navigation.focus)
        let disabled = [entry(1, "Unavailable", enabled: false)]
        navigation.reconcile(disabled, preferred: VectorDropdownFocus(value: 1))
        navigation.boundary(last: true, entries: disabled)
        navigation.type("u", entries: disabled, now: 1, locale: Locale(identifier: "en_US"))
        XCTAssertNil(navigation.focus)
    }

    func testLargeSearchResultsAreCachedAcrossPointerHighlightsAndInvalidateOnDataOrLocaleChange() {
        let entries = (0..<10_000).map { entry($0, "Option \($0)") }
        let cache = VectorDropdownSearchCache<Int>()
        let locale = Locale(identifier: "en_US")
        let first = cache.filter(entries, query: "Option 990", locale: locale)
        for _ in 0..<20 { _ = cache.filter(entries, query: "Option 990", locale: locale) }
        XCTAssertEqual(cache.searchCount, 1)
        XCTAssertTrue(first.contains { $0.id == 990 })
        _ = cache.filter(entries, query: "Option 991", locale: locale)
        XCTAssertEqual(cache.searchCount, 2)
        _ = cache.filter(entries, query: "Option 991", locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(cache.searchCount, 3)
        _ = cache.filter(entries + [entry(10_001, "Option 991 extra")], query: "Option 991", locale: Locale(identifier: "de_DE"))
        XCTAssertEqual(cache.searchCount, 4)
    }

    func testOptionTextMeasurementExpandsOnceAndAllocatesWrappingHeight() {
        let entries = [entry(0, "Beta · coolant temperature", detail: "Measured source"),
                       entry(1, String(repeating: "A precise diagnostic channel name ", count: 6), detail: String(repeating: "Detailed source metadata ", count: 5))]
        let cache = VectorDropdownMeasurements<Int>()
        let screen = CGSize(width: 1440, height: 900)
        let first = cache.presentation(entries, triggerWidth: 130, screen: screen)
        XCTAssertGreaterThan(first.layout.width, 240)
        XCTAssertLessThanOrEqual(first.layout.width, 460)
        XCTAssertGreaterThan(cache.rowHeight(entries[1]), 46)
        for _ in 0..<20 { _ = cache.presentation(entries, triggerWidth: 130, screen: screen) }
        XCTAssertEqual(cache.measurementCount, 1)
        _ = cache.presentation(entries, triggerWidth: 130, screen: CGSize(width: 320, height: 240))
        XCTAssertEqual(cache.measurementCount, 2)
    }

    func testThousandsOfChoicesMeasureOnlyRequestedRowsAndReuseTheirHeights() {
        let entries = (0..<10_000).map { entry($0, "Option \($0)", detail: "Measured source") }
        let cache = VectorDropdownMeasurements<Int>()
        _ = cache.presentation(entries, triggerWidth: 250, screen: CGSize(width: 1440, height: 900))
        XCTAssertEqual(cache.rowMeasurementCount, 0)
        _ = cache.rowHeight(entries[0])
        _ = cache.rowHeight(entries[9999])
        XCTAssertEqual(cache.rowMeasurementCount, 2)
        for _ in 0..<20 {
            _ = cache.presentation(entries, triggerWidth: 250, screen: CGSize(width: 1440, height: 900))
            _ = cache.rowHeight(entries[9999])
        }
        XCTAssertEqual(cache.measurementCount, 1)
        XCTAssertEqual(cache.rowMeasurementCount, 2)
    }

    func testNativeFieldEditorCommandsRouteArrowsReturnAndEscapeButPreserveEditingSpace() {
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 125, characters: "\u{F701}", modifiers: [], editing: true, composing: false), .next)
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 126, characters: "\u{F700}", modifiers: [], editing: true, composing: false), .previous)
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 36, characters: "\r", modifiers: [], editing: true, composing: false), .choose)
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 76, characters: "\r", modifiers: [], editing: true, composing: false), .choose)
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 53, characters: "\u{1B}", modifiers: [], editing: true, composing: false), .cancel)
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 49, characters: " ", modifiers: [], editing: true, composing: false))
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 49, characters: " ", modifiers: [], editing: false, composing: false), .choose)
    }

    func testNativeRouterLeavesCompositionAndModifiedCommandsToTheFieldEditor() {
        for modifiers: NSEvent.ModifierFlags in [.shift, .command, .control, .option] {
            XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 125, characters: "\u{F701}", modifiers: modifiers, editing: true, composing: false))
        }
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 36, characters: "\r", modifiers: [], editing: true, composing: true))
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 53, characters: "\u{1B}", modifiers: [], editing: true, composing: true))
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 115, characters: "", modifiers: [], editing: true, composing: false))
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 119, characters: "", modifiers: [], editing: true, composing: false))
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 0, characters: "z", modifiers: [], editing: true, composing: false))
    }

    func testNativeShortlistTypeaheadAndBoundariesAvoidControlAndFunctionCharacters() {
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 0, characters: "Z", modifiers: .shift, editing: false, composing: false), .type("Z"))
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 115, characters: "", modifiers: [], editing: false, composing: false), .first)
        XCTAssertEqual(VectorDropdownKeyCommand.route(keyCode: 119, characters: "", modifiers: [], editing: false, composing: false), .last)
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 48, characters: "\t", modifiers: [], editing: false, composing: false))
        XCTAssertNil(VectorDropdownKeyCommand.route(keyCode: 122, characters: "\u{F704}", modifiers: .function, editing: false, composing: false))
    }

    func testKeyboardScrollCannotTurnStationaryPointerIntoAChoice() {
        var gate = VectorDropdownPointerGate(blockedAt: CGPoint(x: 120, y: 80))
        XCTAssertFalse(gate.allows(CGPoint(x: 120, y: 80)))
        XCTAssertFalse(gate.allows(CGPoint(x: 120.2, y: 80.1)))
        XCTAssertTrue(gate.allows(CGPoint(x: 121, y: 80)))
        XCTAssertTrue(gate.allows(CGPoint(x: 121, y: 80)))
        gate.suppress(at: CGPoint(x: 121, y: 80))
        XCTAssertFalse(gate.allows(CGPoint(x: 121, y: 80)))
        XCTAssertTrue(gate.allows(CGPoint(x: 121, y: 81)))
    }

    func testPopoverDimensionsStayInsideSmallScreensAndBoundWideTriggers() {
        let small = VectorDropdownLayout(triggerWidth: 1000, screen: CGSize(width: 320, height: 240))
        XCTAssertLessThanOrEqual(small.width, 288)
        XCTAssertLessThanOrEqual(small.maximumHeight, 156)
        let normal = VectorDropdownLayout(triggerWidth: 100, screen: CGSize(width: 1440, height: 900))
        XCTAssertEqual(normal.width, 240)
        XCTAssertEqual(normal.maximumHeight, 390)
        let wide = VectorDropdownLayout(triggerWidth: 1000, screen: CGSize(width: 1440, height: 900))
        XCTAssertEqual(wide.width, 460)
        let unavailable = VectorDropdownLayout(triggerWidth: 0, screen: .zero)
        XCTAssertGreaterThan(unavailable.width, 0)
        XCTAssertGreaterThan(unavailable.maximumHeight, 0)
    }
}
