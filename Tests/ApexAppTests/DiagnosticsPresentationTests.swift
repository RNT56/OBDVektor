import ApexCore
import Foundation
import XCTest

@testable import ApexApp

@MainActor
final class DiagnosticsPresentationTests: XCTestCase {
  private let readTime = Date(timeIntervalSince1970: 1_800_000_000)

  func testDTCStatusRetainsItsActualDiagnosticService() {
    XCTAssertEqual(DiagnosticFindingStatus("Stored").service, .stored)
    XCTAssertEqual(DiagnosticFindingStatus("CONFIRMED").service, .stored)
    XCTAssertEqual(DiagnosticFindingStatus("Pending").service, .pending)
    XCTAssertEqual(DiagnosticFindingStatus("Permanent").service, .permanent)
    XCTAssertNil(DiagnosticFindingStatus("other").service)
  }

  func testDiagnosticsDeskKeysAreCompleteInGermanAndEnglish() throws {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/ApexApp")
    let expression = try NSRegularExpression(pattern: #"diagnostic(?:Text|Format)\(\"([^\"\\]+)\""#)
    var keys = Set<String>()
    for file in ["DiagnosticsPresentation.swift", "DiagnosticsPage.swift"] {
      let source = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
      for match in expression.matches(in: source, range: NSRange(source.startIndex..., in: source))
      {
        guard let range = Range(match.range(at: 1), in: source),
          let full = Range(match.range, in: source)
        else { continue }
        if source[full.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("+")
        {
          continue
        }
        keys.insert(String(source[range]))
      }
    }
    for status in DiagnosticFindingStatus.allCases {
      keys.insert("status." + status.rawValue)
      keys.insert("status." + status.rawValue + ".meaning")
    }
    for state in DiagnosticSnapshotState.allCases {
      keys.insert("snapshot." + state.rawValue)
      keys.insert("snapshot." + state.rawValue + ".detail")
      keys.insert(
        "memory."
          + (state == .reported
            ? "empty"
            : state == .partial ? "partialEmpty" : state == .notRead ? "notRead" : state.rawValue))
    }
    for state in DiagnosticFindingEvidence.allCases { keys.insert("finding." + state.rawValue) }
    for key in keys {
      for language in AppLanguage.allCases {
        XCTAssertNotEqual(
          L10n.text(key, table: "DiagnosticsDesk", language: language), key,
          "Missing \(language.rawValue): \(key)")
      }
    }
  }

  func testNoReadAndUnavailableRepliesNeverBecomeAnEmptySuccessfulScan() {
    let pending = snapshot(coverage: [], scannedAt: nil)
    XCTAssertEqual(pending.state, .notRead)
    let unavailable = snapshot(coverage: [response(.stored, state: .noResponse)])
    XCTAssertEqual(unavailable.state, .unavailable)
    let emptySuccess = snapshot(coverage: [
      response(.stored, state: .success), response(.pending, state: .success),
      response(.permanent, state: .unsupported),
    ])
    XCTAssertEqual(emptySuccess.state, .reported)
    XCTAssertEqual(emptySuccess.reportedFaults.count, 0)
  }

  func testCoverageSeparatesSuccessfulUnsupportedAndMissingResponses() {
    let evidence = snapshot(coverage: [
      response(.stored, state: .success), response(.pending, state: .noResponse),
      response(.permanent, state: .unsupported),
    ])
    XCTAssertEqual(evidence.state, .partial)
    XCTAssertEqual(evidence.respondedCount, 1)
    XCTAssertEqual(evidence.noResponseCount, 1)
    XCTAssertEqual(evidence.unsupportedCount, 1)
    let unrecorded = snapshot(coverage: [
      response(.stored, state: .success), response(.permanent, state: .unsupported),
    ])
    XCTAssertEqual(unrecorded.unrecordedMemoryCount, 1)
    XCTAssertEqual(unrecorded.state, .partial)
    XCTAssertEqual(
      snapshot(coverage: [
        response(.stored, state: .success), response(.pending, state: .unsupported),
        response(.permanent, state: .unsupported),
      ]).state, .reported)
  }

  func testOldFindingsStayHistoricalAfterMissingReplyOrDisconnect() {
    let finding = fault()
    let missing = snapshot(
      faults: [finding],
      coverage: [
        response(.stored, state: .noResponse, lastSuccess: readTime.addingTimeInterval(-60))
      ])
    XCTAssertEqual(missing.evidence(for: finding), .previous)
    XCTAssertTrue(missing.reportedFaults.isEmpty)
    XCTAssertEqual(missing.state, .unavailable)
    let disconnected = snapshot(
      faults: [finding], coverage: [response(.stored, state: .success)], connected: false)
    XCTAssertEqual(disconnected.state, .historic)
    XCTAssertEqual(disconnected.evidence(for: finding), .previous)
    XCTAssertTrue(disconnected.reportedFaults.isEmpty)
  }

  func testRefreshKeepsPreviousResultsDistinctUntilNewRepliesArrive() {
    let finding = fault()
    let refreshing = snapshot(
      faults: [finding], coverage: [response(.stored, state: .success)], reading: true)
    XCTAssertEqual(refreshing.state, .reading)
    XCTAssertEqual(refreshing.evidence(for: finding), .previous)
    XCTAssertTrue(refreshing.reportedFaults.isEmpty)
    let unverified = snapshot(faults: [finding], coverage: [], scannedAt: nil)
    XCTAssertEqual(unverified.evidence(for: finding), .unverified)
  }

  func testAResponseForAnotherECUOrMemoryCannotValidateAFinding() {
    let finding = fault(ecu: "7E9", status: "Pending")
    let evidence = snapshot(
      faults: [finding],
      coverage: [
        response(.pending, state: .success), response(.stored, state: .success, ecu: "7E9"),
      ])
    XCTAssertTrue(evidence.reportedFaults.isEmpty)
    let exact = snapshot(
      faults: [finding], coverage: [response(.pending, state: .success, ecu: "7E9")])
    XCTAssertEqual(exact.reportedFaults.map(\.id), [finding.id])
  }

  func testSelectionUsesFullRecordIdentityIncludingStatusAndECU() {
    let stored = fault()
    let pending = fault(status: "Pending")
    let otherECU = fault(ecu: "7E9", status: "Pending")
    let records = [stored, pending, otherECU]
    XCTAssertEqual(DiagnosticDeskSnapshot.finding(id: otherECU.id, in: records)?.id, otherECU.id)
    XCTAssertEqual(DiagnosticDeskSnapshot.finding(id: nil, in: records)?.id, stored.id)
    XCTAssertNil(DiagnosticDeskSnapshot.finding(id: "removed-record", in: records))
  }

  func testSelectionFollowsNewResultsWhenTheSelectedFindingIsRemoved() {
    let previous = fault().id
    let pending = fault(status: "Pending").id
    let anotherECU = fault(ecu: "7E9").id
    XCTAssertEqual(
      DiagnosticDeskSnapshot.reconciledSelection(previous, availableIDs: [previous, pending]), previous)
    XCTAssertEqual(
      DiagnosticDeskSnapshot.reconciledSelection(previous, availableIDs: [pending, anotherECU]), pending)
    XCTAssertEqual(
      DiagnosticDeskSnapshot.reconciledSelection(nil, availableIDs: [anotherECU]), anotherECU)
    XCTAssertNil(DiagnosticDeskSnapshot.reconciledSelection(previous, availableIDs: []))
  }

  func testReadinessCountsExcludeUnsupportedAndFailedECUData() {
    let complete = ReadinessMonitor(name: "Misfire", complete: true, ecu: "7E8")
    let incomplete = ReadinessMonitor(name: "Catalyst", complete: false, ecu: "7E8")
    let supported = ECUReadinessStatus(
      ecu: "7E8", state: .success, lastAttemptAt: readTime,
      lastSuccessAt: readTime, monitors: [complete, incomplete],
      unsupportedMonitors: ["Heated catalyst"])
    let stale = ECUReadinessStatus(
      ecu: "7E9", state: .noResponse, lastAttemptAt: readTime,
      lastSuccessAt: readTime.addingTimeInterval(-60), monitors: [complete])
    let evidence = snapshot(
      coverage: [response(.stored, state: .success)], readiness: [supported, stale])
    XCTAssertEqual(evidence.supportedReadiness.count, 2)
    XCTAssertEqual(evidence.completedMonitorCount, 1)
    XCTAssertTrue(
      snapshot(coverage: [], readiness: [supported], reading: true).supportedReadiness.isEmpty)
  }

  func testSavedContextRequiresBothTheTriggerCodeAndTheECU() {
    let finding = fault()
    let differentECU = frame(code: "P0171", ecu: "7E9")
    let differentCode = frame(code: "P0420", ecu: "7E8")
    let unrelated = FreezeFrameResult(
      state: .captured, frames: [differentECU, differentCode], timestamp: readTime)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: unrelated, isReading: false, error: nil),
      .otherFrames([differentECU, differentCode], retrievedAt: readTime))
    let matching = frame(code: "P0171", ecu: "7E8")
    let result = FreezeFrameResult(
      state: .captured, frames: [differentECU, matching], timestamp: readTime)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: result, isReading: false, error: nil),
      .matching(matching, retrievedAt: readTime))
  }

  func testSavedContextLoadingFailureAndEmptyReplyOverrideOlderFrames() {
    let finding = fault()
    let oldFrame = frame(code: finding.code, ecu: finding.ecu)
    let previous = FreezeFrameResult(state: .captured, frames: [oldFrame], timestamp: readTime)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: previous, isReading: true, error: nil), .reading)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: previous, isReading: false, error: "failure"), .failed("failure"))
    let empty = FreezeFrameResult(state: .empty, frames: [oldFrame], timestamp: readTime)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: empty, isReading: false, error: nil), .empty)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: nil, isReading: false, error: nil), .notRead)
    XCTAssertEqual(
      DiagnosticFreezeFrameEvidence.resolve(
        fault: finding, result: .init(state: .captured), isReading: false, error: nil), .unavailable
    )
  }

  private func fault(ecu: String = "7E8", status: String = "Stored") -> VehicleFault {
    VehicleFault(
      id: "\(ecu)-P0171-\(status)", code: "P0171", title: "", status: status, ecu: ecu, detail: "")
  }
  private func response(
    _ service: DiagnosticService, state: DiagnosticAvailabilityState, ecu: String = "7E8",
    lastSuccess: Date? = nil
  ) -> ECUDiagnosticCoverage {
    ECUDiagnosticCoverage(
      ecu: ecu, service: service, state: state, lastAttemptAt: readTime,
      lastSuccessAt: lastSuccess ?? (state == .success ? readTime : nil))
  }
  private func snapshot(
    faults: [VehicleFault] = [], coverage: [ECUDiagnosticCoverage],
    readiness: [ECUReadinessStatus] = [],
    scannedAt: Date? = Date(timeIntervalSince1970: 1_800_000_000), connected: Bool = true,
    reading: Bool = false
  ) -> DiagnosticDeskSnapshot {
    DiagnosticDeskSnapshot(
      faults: faults, coverage: coverage, readiness: readiness, scannedAt: scannedAt,
      isConnected: connected, isReading: reading, origin: .vehicle)
  }
  private func frame(code: String, ecu: String) -> FreezeFrameSnapshot {
    FreezeFrameSnapshot(ecu: ecu, triggerCode: code, readings: [], supportedPIDs: [])
  }
}
