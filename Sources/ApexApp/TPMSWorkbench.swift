import ApexCore
import Foundation

func tpmsText(_ key: String) -> String { L10n.text(key, table: "TPMS") }
func tpmsFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: tpmsText(key), locale: L10n.locale, arguments: arguments)
}

/// What the workspace last read from a TPMS module.
struct TPMSWorkspaceState {
    let snapshot: TPMSSnapshot
    /// Saved identifiers per wheel, newest first.
    let backups: [WheelPosition: [CodingBackup]]
}

extension TPMSDefinition {
    /// The evidence that vouches for the relearn routine: its own when it was drafted separately.
    var relearnEvidence: DefinitionEvidence? { relearn?.isAIDrafted == true ? relearn?.evidence : evidence }
}

extension ModuleOperation {
    var tpmsTitle: String {
        switch self {
        case .writeTPMS: return tpmsText("Sensor IDs")
        case .restoreTPMS(let tpms, let position, _):
            return tpms.item.wheel(position).map { TPMS.coding(for: $0, in: tpms.item).name.text } ?? tpmsText("Sensor IDs")
        case .relearnTPMS(let tpms): return tpms.item.relearn?.name.text ?? tpmsText("Sensor relearn")
        default: return tpmsText("Tyre pressure sensors")
        }
    }

    /// The defining requests, for the action log and the confirmation.
    var tpmsAuditCommand: String {
        switch self {
        case .writeTPMS(let tpms, let ids):
            return ids.sorted { $0.key < $1.key }.compactMap { position, id in
                tpms.item.wheel(position).map { "2E " + $0.writeDID.text + " " + HexBytes(id.bytes).text }
            }.joined(separator: " · ")
        case .restoreTPMS(let tpms, let position, let backup):
            return "2E " + (tpms.item.wheel(position)?.writeDID.text ?? "") + " " + backup.hex
        case .relearnTPMS(let tpms):
            guard let routine = tpms.item.relearn else { return "" }
            return "31 01 " + routine.rid.text + (routine.parameters.map { " " + $0.text } ?? "")
        default: return ""
        }
    }

    /// Wheel by wheel, what is stored now and what will be.
    private func tpmsChanges(in workspace: ModuleWorkspace?, names: Bool) -> [String] {
        let current = workspace?.tpms?.snapshot.ids ?? [:]
        func line(_ position: WheelPosition, _ new: String) -> String {
            (names ? position.name : position.rawValue) + ": " + (current[position]?.hex ?? "—") + " → " + new
        }
        switch self {
        case .writeTPMS(_, let ids): return ids.sorted { $0.key < $1.key }.map { line($0.key, $0.value.hex) }
        case .restoreTPMS(_, let position, let backup): return [line(position, TPMSSensorID(bytes: backup.bytes).hex)]
        default: return []
        }
    }

    func tpmsConfirmation(in workspace: ModuleWorkspace?) -> String {
        switch self {
        case .writeTPMS, .restoreTPMS:
            return (tpmsChanges(in: workspace, names: true) + [
                tpmsText("Each current sensor ID is saved as a backup first and every write is read back. A wrong ID leaves that wheel without pressure monitoring until it is corrected.")
            ]).joined(separator: "\n")
        case .relearnTPMS:
            return tpmsText("The module runs its learn mode itself. OBDVektor asks for the result and cannot interrupt the module once it has started.")
        default: return ""
        }
    }

    /// What the action log records beside the request: the item and, for sensor IDs, what changes.
    func auditDetail(in workspace: ModuleWorkspace) -> String {
        let changes: [String]
        switch self {
        case .writeTPMS, .restoreTPMS: changes = tpmsChanges(in: workspace, names: false)
        default: changes = []
        }
        return changes.isEmpty ? title : title + ": " + changes.joined(separator: "; ")
    }
}

extension Workbench {
    private func tpmsState(
        _ tpms: ModuleCapabilities.Sourced<TPMSDefinition>, client: UDSClient, workspace: ModuleWorkspace, store: CodingBackupStore
    ) async throws -> TPMSWorkspaceState {
        let snapshot = try await TPMS.read(tpms, parameters: workspace.capabilities.parameters, client: client)
        var backups: [WheelPosition: [CodingBackup]] = [:]
        for wheel in tpms.item.wheels {
            guard let did = wheel.writeDID.word else { continue }
            backups[wheel.position] = await store.backups(for: workspace.address, did: did)
        }
        return .init(snapshot: snapshot, backups: backups)
    }

    /// Runs one TPMS operation for `performModuleOperation`, which owns the access grant and the
    /// action log. The sensors are read again afterwards, also after a failure, so the workspace
    /// shows what the module holds and not what was intended.
    func performTPMSOperation(
        _ operation: ModuleOperation, client: UDSClient, workspace: ModuleWorkspace, vin: String?, store: CodingBackupStore
    ) async -> (update: (inout ModuleWorkspace) -> Void, failure: (any Error)?) {
        let tpms: ModuleCapabilities.Sourced<TPMSDefinition>
        switch operation {
        case .readTPMS(let item), .writeTPMS(let item, _), .restoreTPMS(let item, _, _), .relearnTPMS(let item): tpms = item
        default: return ({ _ in }, nil)
        }
        let allow = allowUnverifiedDefinitions
        let drafts = allowAIWriteDrafts
        let unsourced = allowExperimentalWriteDiscovery
        let security = workspace.capabilities.security
        var failure: (any Error)?
        var result: String?
        do {
            switch operation {
            case .writeTPMS(_, let ids):
                let changes = try await TPMS.writeIDs(
                    ids, tpms: tpms, client: client, security: security, store: store, vin: vin,
                    allowUnverified: allow, allowAIDrafts: drafts, allowUnsourcedAIDrafts: unsourced)
                switch changes.count {
                case 0: result = tpmsText("The module already holds these sensor IDs.")
                case 1: result = tpmsText("One sensor ID written and read back.")
                default: result = tpmsFormat("%d sensor IDs written and read back.", changes.count)
                }
            case .restoreTPMS(_, let position, let backup):
                _ = try await TPMS.restore(
                    backup, position: position, tpms: tpms, client: client, security: security, store: store, vin: vin,
                    allowUnverified: allow, allowAIDrafts: drafts, allowUnsourcedAIDrafts: unsourced)
                result = tpmsFormat("Sensor ID restored and read back: %@.", position.name)
            case .relearnTPMS:
                let outcome = try await TPMS.relearn(
                    tpms, client: client, security: security, allowUnverified: allow,
                    allowAIDrafts: drafts, allowUnsourcedAIDrafts: unsourced)
                switch outcome {
                case .started: result = tpmsText("The module accepted the relearn start. It reports no result; follow the vehicle's procedure.")
                case .reported(let bytes):
                    result = tpmsFormat("The module accepted the relearn start and answered %@. The loaded definition does not say what this result means.", bytes.isEmpty ? "—" : HexBytes(bytes).text)
                case .completed(let bytes): result = tpmsFormat("The module reports the relearn as finished (%@).", HexBytes(bytes).text)
                }
            default: break
            }
        } catch { failure = error }
        var state: TPMSWorkspaceState?
        do { state = try await tpmsState(tpms, client: client, workspace: workspace, store: store) } catch {
            if failure == nil { failure = error }
        }
        let update: (inout ModuleWorkspace) -> Void = { [state, result] workspace in
            if let state { workspace.tpms = state }
            if let result { workspace.result = result }
        }
        return (update, failure)
    }

    /// Scanned modules whose loaded definitions describe the tyre pressure sensors.
    var tpmsModules: [ScannedModule] {
        (moduleScan?.modules ?? []).filter { module in
            let address = ModuleAddress(request: module.requestID, response: UInt16(module.responseID, radix: 16) ?? module.requestID)
            return activeLibrary.capabilities(for: address, fingerprint: profileBuilder.fingerprint).tpms != nil
        }
    }
}
