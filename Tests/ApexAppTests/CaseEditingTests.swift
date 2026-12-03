import ApexCore
import XCTest
@testable import ApexApp

final class CaseEditingTests: XCTestCase {
    func testOutcomeSaveKeepsEditsTypedBeforeTheSaveCompletes() {
        var draft = CaseOutcomeDraft()
        draft.receiveSavedText("Initial observation")
        draft.text = "First update"
        let submittedText = draft.text
        draft.text = "First update and another observation"

        draft.receiveSavedText(submittedText)

        XCTAssertEqual(draft.text, "First update and another observation")
        XCTAssertEqual(draft.savedText, "First update")
        XCTAssertTrue(draft.hasChanges)
        draft.receiveSavedText(draft.text)
        XCTAssertFalse(draft.hasChanges)
    }

    func testOutcomeSaveNormalizesWhitespaceWithoutLeavingASavePending() {
        var draft = CaseOutcomeDraft()
        draft.receiveSavedText("Previous outcome")
        draft.text = "  New outcome\n"
        draft.receiveSavedText("New outcome")
        XCTAssertEqual(draft.text, "New outcome")
        XCTAssertFalse(draft.hasChanges)
        draft.text = "\nNew outcome "
        XCTAssertFalse(draft.hasChanges)
    }

    func testCleanOutcomeFollowsArchiveUpdatesAndDirtyOutcomeSurvivesThem() {
        var draft = CaseOutcomeDraft()
        draft.receiveSavedText("Saved elsewhere")
        XCTAssertEqual(draft.text, "Saved elsewhere")
        draft.receiveSavedText("Latest archive value")
        XCTAssertEqual(draft.text, "Latest archive value")
        draft.text = "My unsaved edit"
        draft.receiveSavedText("A concurrent archive change")
        XCTAssertEqual(draft.text, "My unsaved edit")
        XCTAssertTrue(draft.hasChanges)
    }

    func testCaseSearchFindsSavedNotesOutcomesVisitsAndCodes() {
        var item = DiagnosticCase(title: "München workshop", symptom: "Rough idle")
        item.notes = [.init(text: "Inspected the intake hose")]
        item.outcome = "Idle improved"
        let identity = VehicleIdentity(vin: nil, protocolName: "CAN", adapterName: "Demo", ecuAddresses: ["7E8"])
        let snapshot = VehicleSnapshot(identity: identity, codes: [.init(code: "P0171", status: .stored, ecu: "7E8")])
        item.visits = [.init(label: "Warm engine", origin: .simulation, vehicleName: "Golf", identityOrigin: "manual", snapshot: snapshot)]

        for query in ["munchen", "ROUGH", "intake hose", "improved", "warm engine", "golf", " p0171 ", "  "] {
            XCTAssertTrue(item.matchesSearch(query), "Expected case search to match \(query)")
        }
        XCTAssertFalse(item.matchesSearch("P0420"))
    }
}
