import SwiftUI
import ApexCore

func j1939Copy(_ key: String) -> String { L10n.text(key, table: "J1939") }
func j1939Format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: j1939Copy(key), locale: L10n.locale, arguments: arguments)
}

/// One erase the user can ask for. It names a single control unit and maps to one request.
struct J1939ClearRequest: Identifiable, Equatable {
    let scope: J1939ClearScope
    let address: UInt8
    let name: String

    var id: String { "\(address)-\(scope.pgn)" }
    var operation: String { scope == .active ? "j1939.clearActiveFaults" : "j1939.clearPreviousFaults" }
}

/// Drives the J1939 page: owns the monitor, mirrors its snapshot, and runs the confirmed actions.
@MainActor
final class J1939Controller: ObservableObject {
    @Published private(set) var snapshot = J1939Snapshot()
    @Published var selectedAddress: UInt8?
    /// A clear the user has asked for and not yet confirmed.
    @Published var pendingClear: J1939ClearRequest?
    @Published private(set) var clearInProgress = false
    @Published private(set) var requestInProgress = false
    @Published private(set) var notice: String?
    @Published private(set) var noticeIsWarning = false
    /// The level enabled in Settings. The page keeps it in step with the workbench.
    @Published var accessCeiling: AccessTier = .read

    private let auditLog: WriteAuditLog
    private let pollInterval: Duration
    private var monitor: J1939Monitor?
    private var authorization: AccessAuthorization?
    private var poll: Task<Void, Never>?

    init(auditLog: WriteAuditLog = .shared, pollInterval: Duration = .milliseconds(250)) {
        self.auditLog = auditLog
        self.pollInterval = pollInterval
    }

    var isAttached: Bool { monitor != nil }
    var selectedSource: J1939SourceSnapshot? { selectedAddress.flatMap { snapshot.source($0) } }

    /// Opens the bus and listens. Nothing is transmitted until the user requests something.
    func start(bus: any CANBus, authorization: AccessAuthorization) {
        let previous = monitor
        poll?.cancel()
        let monitor = J1939Monitor(bus: bus, authorization: authorization)
        self.monitor = monitor
        self.authorization = authorization
        snapshot = J1939Snapshot()
        selectedAddress = nil
        pendingClear = nil
        notice = nil
        poll = Task { [weak self, pollInterval] in
            await previous?.stop()
            do {
                try await monitor.start()
            } catch {
                self?.show(L10n.error(error), warning: true)
                return
            }
            while !Task.isCancelled {
                let next = await monitor.snapshot()
                if Task.isCancelled { break }
                self?.apply(next, from: monitor)
                do { try await Task.sleep(for: pollInterval) } catch { break }
            }
        }
    }

    func stop() {
        poll?.cancel()
        poll = nil
        pendingClear = nil
        guard let monitor else { return }
        self.monitor = nil
        authorization = nil
        snapshot.isRunning = false
        Task { await monitor.stop() }
    }

    private func apply(_ next: J1939Snapshot, from source: J1939Monitor) {
        guard source === monitor else { return }
        if next != snapshot { snapshot = next }
        if selectedAddress.flatMap({ next.source($0) }) == nil { selectedAddress = next.sources.first?.address }
    }

    private func show(_ text: String?, warning: Bool) {
        notice = text
        noticeIsWarning = warning
    }

    var canRequest: Bool {
        monitor != nil && snapshot.isRunning && snapshot.addressState != .contested && !requestInProgress && !clearInProgress
    }
    /// Clearing needs a running monitor, the clear tier enabled in Settings, and no other action running.
    var canClear: Bool { canRequest && accessCeiling >= .clear }

    func requestStoredFaults() {
        read { monitor, address in _ = try await monitor.requestStoredFaults(from: address) }
    }

    func requestIdentification() {
        read { monitor, address in _ = try await monitor.requestIdentification(from: address) }
    }

    private func read(_ action: @escaping @Sendable (J1939Monitor, UInt8) async throws -> Void) {
        guard canRequest, let monitor, let address = selectedAddress else { return }
        requestInProgress = true
        show(nil, warning: false)
        Task { [weak self] in
            var failure: String?
            do { try await action(monitor, address) } catch { failure = L10n.error(error) }
            let next = await monitor.snapshot()
            guard let self else { return }
            self.requestInProgress = false
            self.apply(next, from: monitor)
            if let failure { self.show(failure, warning: true) }
        }
    }

    /// Asks for confirmation. Nothing is sent until `confirmClear()`.
    func requestClear(_ scope: J1939ClearScope) {
        guard canClear, let source = selectedSource else { return }
        pendingClear = J1939ClearRequest(scope: scope, address: source.address, name: source.name)
    }

    func cancelClear() { pendingClear = nil }

    /// Opens a 30-second clear grant for this one confirmed action, sends it, and closes the grant.
    func confirmClear() {
        guard let request = pendingClear else { return }
        pendingClear = nil
        guard canClear, let monitor, let authorization else { return }
        clearInProgress = true
        show(nil, warning: false)
        let ceiling = accessCeiling
        let vin = snapshot.sources.lazy.compactMap(\.identification.vin).first
        Task { [weak self, auditLog] in
            var outcome: J1939ClearOutcome?
            var failure: String?
            var grantID: UUID?
            do {
                guard ceiling >= .clear else { throw TransportError.accessDenied(.clear) }
                grantID = try await authorization.grant(.clear, operation: request.operation, duration: 30)
                outcome = try await monitor.clearFaults(request.scope, from: request.address)
            } catch { failure = L10n.error(error) }
            if let grantID { await authorization.revoke(grantID) }
            var logFailure: String?
            do {
                try await auditLog.append(Self.auditRecord(request, outcome: outcome, failure: failure, vin: vin))
            } catch { logFailure = L10n.error(error) }
            let next = await monitor.snapshot()
            guard let self else { return }
            self.clearInProgress = false
            self.apply(next, from: monitor)
            if let logFailure {
                self.show(j1939Format("The action log could not be written · %@", logFailure), warning: true)
            } else if let failure {
                self.show(j1939Format("Fault memory was not cleared · %@", failure), warning: true)
            } else {
                switch outcome {
                case .cleared?: self.show(j1939Copy("The control unit confirmed the clear request."), warning: false)
                case .declined(let control)?:
                    self.show(j1939Format("The control unit declined to clear its fault memory (acknowledgement %d).", Int(control)), warning: true)
                default: self.show(j1939Copy("The control unit did not confirm the clear request."), warning: true)
                }
            }
        }
    }

    nonisolated static func auditRecord(
        _ request: J1939ClearRequest, outcome: J1939ClearOutcome?, failure: String?, vin: String?
    ) -> WriteAuditRecord {
        let result: WriteAuditRecord.Outcome
        var detail = failure
        switch outcome {
        case .cleared?: result = .completed
        case .declined(let control)?:
            result = .declined
            detail = String(format: "acknowledgement 0x%02X", control)
        case .noResponse?: result = .noResponse
        case nil: result = .failed
        }
        return WriteAuditRecord(
            tier: .clear, operation: request.operation, target: String(format: "J1939 SA 0x%02X", request.address), vin: vin,
            commands: [String(format: "J1939 request PGN %d", request.scope.pgn)], outcome: result, detail: detail)
    }
}
