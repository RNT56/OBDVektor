import ApexAgentCore
import ApexCore
import Foundation

struct AgentEmissionAccess {
    struct Receipt { let ticket: UUID; let payload: AgentJSON }
    let ticket = UUID()
    var running = false
    var previous: Receipt?
}

/// One bounded request at a time shares the workbench's serialized acquisition loop.
@MainActor
final class AgentDiagnosticQueue {
    enum Operation { case sensors([UInt8]), scan, clearEmissions(UUID) }

    struct Job {
        let request: AgentInboxRequest
        let operation: Operation
        let permitted: @MainActor () -> Bool
    }

    private var waiting: (job: Job, continuation: CheckedContinuation<AgentInboxResponse, Never>)?
    private var claimed = false
    private var timeout: Task<Void, Never>?

    func submit(_ job: Job) async -> AgentInboxResponse {
        let id = job.request.id
        guard waiting == nil else { return .declined(id, "A workbench diagnostic request is in progress.") }
        guard job.permitted() else { return .declined(id, "The diagnostic session or agent access has ended.") }
        let seconds = min(60, max(0, job.request.expiresAt - Date().timeIntervalSince1970))
        return await withCheckedContinuation { continuation in
            waiting = (job, continuation)
            claimed = false
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                let message: String
                if case .clearEmissions = job.operation {
                    message = "The result is pending or expired. Retry with the same ticket to look up its outcome."
                } else { message = "The diagnostic request expired." }
                self?.finish(.declined(id, message))
            }
        }
    }

    func take() -> Job? {
        guard let job = waiting?.job, !claimed else { return nil }
        guard job.permitted() else {
            cancel()
            return nil
        }
        claimed = true
        return job
    }

    func finish(_ response: AgentInboxResponse) {
        guard let pending = waiting, pending.job.request.id == response.id else { return }
        waiting = nil
        claimed = false
        timeout?.cancel()
        timeout = nil
        pending.continuation.resume(returning: response)
    }

    func cancel() {
        if let waiting { finish(.declined(waiting.job.request.id, "The diagnostic session or agent access has ended.")) }
    }
}

extension AgentInboxResponse {
    static func declined(_ id: UUID, _ message: String) -> Self {
        .init(id: id, ok: false, payload: .null, error: message)
    }

    static func diagnostic(_ id: UUID, fields: [String: Any]) throws -> Self {
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        return try .init(id: id, ok: true, payload: JSONDecoder().decode(AgentJSON.self, from: bytes))
    }
}

extension Workbench {
    var canAuthorizeAgentEmissions: Bool {
        agentAccess.isEnabled && status == .live && !isReplay && accessCeiling >= .clear
    }

    var agentEmissionState: AgentJSON {
        guard canAuthorizeAgentEmissions, let access = agentEmissionAccess else { return .object(["enabled": .bool(false)]) }
        return .object(["enabled": .bool(true), "in_progress": .bool(access.running), "ticket": .string(access.ticket.uuidString)])
    }

    func setAgentEmissionPermission(_ enabled: Bool) {
        if enabled {
            guard canAuthorizeAgentEmissions, agentEmissionAccess == nil else { return }
            agentEmissionAccess = AgentEmissionAccess()
        } else { agentEmissionAccess = nil }
        agentAccess.refresh()
    }

    func agentScanFields(includeDescriptions: Bool = true) -> [String: Any] {
        let findings: [[String: Any]] = includeDescriptions ? DiagnosticExports.faultRows(self) : faults.map {
            ["code": $0.code, "status": $0.status, "ecu": $0.ecu]
        }
        return ["scannedAt": diagnosticsScannedAt?.ISO8601Format() as Any? ?? NSNull(),
         "findings": findings, "readiness": DiagnosticExports.readinessRows(readinessCoverage),
         "coverage": diagnosticCoverage.map { ["ecu": $0.ecu, "service": $0.service.rawValue, "state": $0.state.rawValue] }]
    }

    func diagnosticInbox(_ request: AgentInboxRequest, arguments: [String: Any]) async -> AgentInboxResponse? {
        let names = ["vector_read_sensors", "vector_scan_faults", "vector_show_code_explanation", "vector_clear_emissions"]
        guard names.contains(request.tool) else { return nil }
        let id = request.id
        if let error = AgentToolCatalog.validate(tool: request.tool, arguments: arguments) { return .declined(id, error) }
        let token = caseConnectionID
        let permitted: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.agentAccess.accepts(request) && self.caseConnectionID == token && self.status.isConnected
        }
        guard permitted() else { return .declined(id, "An active workbench connection and agent access are required.") }
        if request.tool == "vector_show_code_explanation" {
            guard !hideAI, arguments["session"] as? String == token.uuidString,
                  let fault = faults.first(where: { $0.code == arguments["code"] as? String && $0.ecu == arguments["ecu"] as? String }),
                  let data = try? JSONSerialization.data(withJSONObject: arguments),
                  let explanation = FindingExplanation.parse(String(decoding: data, as: UTF8.self), vin: vehicle.vin) else {
                return .declined(id, "The finding, session or explanation is unavailable.")
            }
            let source = AssistantPrivacy.redact(request.client, knownVINs: Set([vehicle.vin].compactMap { $0 }))
            saveExplanation(explanation, key: explanationKey(fault), model: "MCP · " + source)
            return .init(id: id, ok: true, payload: .object(["saved": .bool(true), "code": .string(fault.code), "ecu": .string(fault.ecu)]))
        }
        let operation: AgentDiagnosticQueue.Operation
        if request.tool == "vector_clear_emissions" {
            guard arguments["session"] as? String == token.uuidString, canAuthorizeAgentEmissions,
                  let access = agentEmissionAccess, let raw = arguments["ticket"] as? String, let ticket = UUID(uuidString: raw) else {
                return .declined(id, "The operator must enable direct emissions clearing for this connection.")
            }
            if let previous = access.previous, previous.ticket == ticket {
                return .init(id: id, ok: true, payload: previous.payload)
            }
            guard access.ticket == ticket, !access.running else {
                return .declined(id, "This emissions-clear ticket is stale or already running.")
            }
            operation = .clearEmissions(ticket)
        } else if request.tool == "vector_read_sensors" {
            let pids = (arguments["pids"] as? [String] ?? []).compactMap { UInt8($0, radix: 16) }
            guard !pids.isEmpty, pids.allSatisfy(supportedPIDs.contains) else { return .declined(id, "Choose advertised PIDs from vector_capabilities.") }
            operation = .sensors(pids)
        } else { operation = .scan }
        let job = AgentDiagnosticQueue.Job(request: request, operation: operation, permitted: permitted)
#if DEBUG
        if status == .demo { return await performDiagnosticJob(job, session: nil) }
#endif
        return await agentDiagnosticQueue.submit(job)
    }

    func performDiagnosticJob(_ job: AgentDiagnosticQueue.Job, session: ELM327Session?) async -> AgentInboxResponse {
        let id = job.request.id
        let expired = AgentInboxResponse.declined(id, "The diagnostic session or agent access has ended.")
        guard job.permitted() else { return expired }
        var result: [String: Any] = ["session": caseConnectionID.uuidString,
                                     "source": isReplay ? "replay" : status.isDemo ? "simulation" : "vehicle"]
        do {
            switch job.operation {
            case .clearEmissions(let ticket):
                guard let session else { return .declined(id, "Direct clearing requires a live vehicle.") }
                return await performAgentEmissionClear(job, ticket: ticket, session: session)
            case .sensors(let pids):
                var samples: [[String: Any]] = []
                for pid in pids {
                    guard job.permitted() else { return expired }
                    let sample: RawSignalResult
                    if let session { sample = try await session.readRawSignal(pid: pid) }
                    else {
#if DEBUG
                        let metric = TelemetryMetric(pid: pid)
                        sample = demoRawResult(pid: pid, value: metric.flatMap { readings[$0] })
#else
                        return expired
#endif
                    }
                    guard job.permitted() else { return expired }
                    let metric = TelemetryMetric(pid: pid)?.definition
                    let replies: [[String: Any]] = sample.responses.map {
                        ["ecu": $0.ecu, "bytes": $0.hex, "value": $0.decodedValue as Any? ?? NSNull()]
                    }
                    samples.append(["pid": String(format: "%02X", pid), "sampledAt": sample.timestamp.ISO8601Format(),
                                    "unit": metric?.unit as Any? ?? NSNull(), "name": metric?.name as Any? ?? NSNull(),
                                    "state": replies.isEmpty ? "no_response" : "success", "responses": replies])
                }
                result["sensors"] = samples
            case .scan:
                if let session {
                    let snapshot = try await session.refreshDiagnostics()
                    guard job.permitted() else { return expired }
                    apply(snapshot)
                } else {
#if DEBUG
                    refreshDemoDiagnostics(at: Date())
#else
                    return expired
#endif
                }
                result.merge(agentScanFields()) { _, value in value }
            }
            guard job.permitted() else { return expired }
            return try .diagnostic(id, fields: result)
        } catch { return .declined(id, L10n.error(error)) }
    }
}
