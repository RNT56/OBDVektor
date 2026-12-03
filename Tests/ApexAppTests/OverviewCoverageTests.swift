import ApexCore
import Foundation
import XCTest

@testable import ApexApp

final class OverviewCoverageTests: XCTestCase {
    func testUnreadMemoriesPreventAnEmptyStoredReplyFromBecomingClear() {
        XCTAssertEqual(result([response(.stored, .success)]), .partial)
        XCTAssertEqual(result([
            response(.stored, .success), response(.pending, .success),
            response(.permanent, .unsupported)
        ]), .clear)
    }

    func testEachRespondingControlModuleNeedsItsOwnMemoryCoverage() {
        let complete = [
            response(.stored, .success), response(.pending, .success),
            response(.permanent, .unsupported)
        ]
        XCTAssertEqual(result(complete + [response(.readiness, .success, ecu: "7E9")]), .partial)
        XCTAssertEqual(result(complete + [response(.stored, .success, ecu: "7E9")]), .partial)
    }

    func testUnsupportedServicesWithoutAnySuccessfulReplyRemainPartial() {
        XCTAssertEqual(result([
            response(.stored, .unsupported), response(.pending, .unsupported),
            response(.permanent, .unsupported)
        ]), .partial)
    }

    func testFindingsAndDisconnectedStatesKeepTheirMeaning() {
        XCTAssertEqual(OverviewScanResult(connected: false, coverage: [], hasFindings: true), .waiting)
        XCTAssertEqual(OverviewScanResult(connected: true, coverage: [], hasFindings: true), .reported)
        XCTAssertEqual(result([]), .waiting)
    }

    private func result(_ coverage: [ECUDiagnosticCoverage]) -> OverviewScanResult {
        OverviewScanResult(connected: true, coverage: coverage, hasFindings: false)
    }

    private func response(_ service: DiagnosticService, _ state: DiagnosticAvailabilityState,
                          ecu: String = "7E8") -> ECUDiagnosticCoverage {
        ECUDiagnosticCoverage(ecu: ecu, service: service, state: state, lastAttemptAt: Date())
    }
}
