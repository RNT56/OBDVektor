import ApexCore
import XCTest
@testable import ApexApp

/// A bus with one simulated engine control unit that acknowledges a DM11 request.
private actor J1939TestBus: CANBus {
    private var inbound: [CANFrame] = []
    private(set) var sent: [CANFrame] = []

    func open() async throws {}
    func close() async {}
    func inject(_ frame: CANFrame) { inbound.append(frame) }

    func receive(timeout: Duration) async throws -> CANFrame? {
        if inbound.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        return inbound.isEmpty ? nil : inbound.removeFirst()
    }

    func send(_ frame: CANFrame) async throws {
        sent.append(frame)
        // Request for DM11 addressed to the engine: positive acknowledgement to the tester.
        if frame.id == 0x18EA_00F9, frame.data == [0xD3, 0xFE, 0x00] {
            inbound.append(CANFrame(id: 0x18E8_FF00, data: [0, 0xFF, 0xFF, 0xFF, 0xF9, 0xD3, 0xFE, 0x00], extended: true))
        }
    }
}

@MainActor
final class J1939ControllerTests: XCTestCase {
    private func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out", line: line)
    }

    func testClearNeedsTheAccessLevelAndAConfirmation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("j1939-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = WriteAuditLog(directory: directory)
        let authorization = AccessAuthorization()
        let bus = J1939TestBus()
        let controller = J1939Controller(auditLog: log, pollInterval: .milliseconds(10))
        controller.start(bus: bus, authorization: authorization)
        // DM1 from the engine: amber warning lamp, SPN 110 FMI 0.
        await bus.inject(CANFrame(id: 0x18FE_CA00, data: [0x04, 0xFF, 0x6E, 0x00, 0x00, 0x05, 0xFF, 0xFF], extended: true))
        try await wait { controller.selectedSource?.active != nil }
        XCTAssertEqual(controller.selectedAddress, 0)
        XCTAssertEqual(controller.selectedSource?.active?.codes.first?.spn, 110)

        // The read level never raises the confirmation.
        XCTAssertFalse(controller.canClear)
        controller.requestClear(.active)
        XCTAssertNil(controller.pendingClear)

        controller.accessCeiling = .clear
        controller.requestClear(.active)
        XCTAssertEqual(controller.pendingClear?.address, 0)
        controller.cancelClear()
        XCTAssertNil(controller.pendingClear)
        var sent = await bus.sent
        XCTAssertTrue(sent.isEmpty, "Asking and cancelling sends nothing")

        controller.requestClear(.active)
        controller.confirmClear()
        XCTAssertTrue(controller.clearInProgress)
        try await wait { !controller.clearInProgress }
        sent = await bus.sent
        XCTAssertEqual(sent.map(\.id), [0x18EE_FFF9, 0x18EA_00F9])
        XCTAssertFalse(controller.noticeIsWarning)
        XCTAssertNotNil(controller.notice)
        let grant = await authorization.activeGrant
        XCTAssertNil(grant, "The grant ends with the action")
        let records = await log.recent()
        XCTAssertEqual(records.map(\.operation), ["j1939.clearActiveFaults"])
        XCTAssertEqual(records.first?.outcome, .completed)
        XCTAssertEqual(records.first?.target, "J1939 SA 0x00")

        controller.stop()
        XCTAssertFalse(controller.canClear)
    }

    func testAuditRecordOutcomes() {
        let request = J1939ClearRequest(scope: .previouslyActive, address: 3, name: "Transmission")
        XCTAssertEqual(request.operation, "j1939.clearPreviousFaults")
        XCTAssertEqual(J1939Controller.auditRecord(request, outcome: .declined(1), failure: nil, vin: nil).outcome, .declined)
        XCTAssertEqual(J1939Controller.auditRecord(request, outcome: .noResponse, failure: nil, vin: nil).outcome, .noResponse)
        let failed = J1939Controller.auditRecord(request, outcome: nil, failure: "x", vin: "V")
        XCTAssertEqual(failed.outcome, .failed)
        XCTAssertEqual(failed.commands, ["J1939 request PGN 65228"])
        for key in ["operation.j1939.clearActiveFaults", "operation.j1939.clearPreviousFaults"] {
            XCTAssertNotEqual(L10n.text(key, table: "AccessControl", language: .german), key)
            XCTAssertNotEqual(L10n.text(key, table: "AccessControl", language: .english), key)
        }
    }
}
