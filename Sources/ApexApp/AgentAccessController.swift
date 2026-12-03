import AppKit
import ApexAgentCore
import ApexCore
import Combine
import Foundation

enum AgentClient: String, CaseIterable, Identifiable {
    case claude, claudeCode, cursor, vscode, codex, gemini
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: "Claude Desktop"
        case .claudeCode: "Claude Code"
        case .vscode: "VS Code"
        case .gemini: "Gemini CLI"
        case .cursor: "Cursor"
        case .codex: "Codex"
        }
    }
}

@MainActor
final class AgentAccessController: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var activities: [AgentRequestActivity] = []
    @Published private var errorKey: String?
    var error: String? { errorKey.map { L10n.text($0, table: "AgentAccess") } }
    @Published var selectedClient: AgentClient = .claude
    @Published var includeVIN = false {
        didSet { if isEnabled { refresh() } }
    }
    private let directory: URL
    private let helperOverride: URL?
    private var store: AgentSnapshotStore?
    private var provider: (@MainActor (Bool) throws -> String)?
    private var inboxHandler: (@MainActor (AgentInboxRequest, Bool) async -> AgentInboxResponse)?
    private var heartbeat: Task<Void, Never>?
    private var inboxPoller: Task<Void, Never>?
    private var processingRequestIDs = Set<UUID>()
    private var sessionID = UUID()
    var onRevoke: (@MainActor () -> Void)?

    init(directory: URL = AgentSnapshotStore.defaultDirectory, helperURL: URL? = nil) {
        self.directory = directory
        helperOverride = helperURL
    }

    deinit {
        heartbeat?.cancel()
        inboxPoller?.cancel()
    }

    func setProvider(_ provider: @escaping @MainActor (Bool) throws -> String) { self.provider = provider }
    func setInboxHandler(_ handler: @escaping @MainActor (AgentInboxRequest, Bool) async -> AgentInboxResponse) {
        self.inboxHandler = handler
    }

    var helperURL: URL {
        if let helperOverride { return helperOverride }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/OBDVektorAgentBridge")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        return (Bundle.main.executableURL?.deletingLastPathComponent() ?? Bundle.main.bundleURL)
            .appendingPathComponent("OBDVektorAgentBridge")
    }

    var configuration: String {
        let arguments = ["--snapshot-directory", directory.path]
        if selectedClient == .codex {
            func quoted(_ value: String) -> String {
                String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
            }
            return "[mcp_servers.vector]\ncommand = \(quoted(helperURL.path))\nargs = [\(arguments.map(quoted).joined(separator: ", "))]\n"
        }
        let value: [String: Any] = [selectedClient == .vscode ? "servers" : "mcpServers": ["vector": ["command": helperURL.path, "args": arguments]]]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    func copyConfiguration() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(configuration, forType: .string)
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled { stopAccess(); return }
        guard !isEnabled else { return }
        errorKey = nil
        guard provider != nil, FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            errorKey = "helper_unavailable"
            return
        }
        do {
            store = try AgentSnapshotStore(directory: directory, create: true)
            sessionID = UUID()
            isEnabled = true
            refresh()
            guard isEnabled else { return }
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                    self?.refresh()
                }
            }
            inboxPoller = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(120)) }
                    catch { return }
                    await self?.pollInbox()
                }
            }
        } catch {
            self.errorKey = "permissions_error"
        }
    }

    func stopAccess() {
        onRevoke?()
        heartbeat?.cancel()
        heartbeat = nil
        inboxPoller?.cancel()
        inboxPoller = nil
        processingRequestIDs.removeAll()
        isEnabled = false
        do { try store?.revoke() }
        catch { self.errorKey = "revoke_error" }
    }

    func accepts(_ request: AgentInboxRequest) -> Bool {
        isEnabled && sessionID == request.sessionID && Date().timeIntervalSince1970 < request.expiresAt
    }

    func pollInbox() async {
        guard isEnabled, let store, let inboxHandler else { return }
        guard let requests = try? store.pendingRequests() else { return }
        for request in requests where accepts(request) && !processingRequestIDs.contains(request.id) {
            processingRequestIDs.insert(request.id)
            let response = await inboxHandler(request, includeVIN)
            processingRequestIDs.remove(request.id)
            guard accepts(request) else { continue }
            if ["vector_scan_faults", "vector_clear_emissions"].contains(request.tool), response.ok {
                // A client can request the explanation prompt immediately after its scan.
                refresh()
                guard accepts(request) else { continue }
            }
            try? store.completeRequest(id: request.id, response: response)
            activities = (try? store.activities()) ?? activities
        }
    }

    func refresh() {
        guard isEnabled, let store, let provider else { return }
        do {
            let context = try JSONDecoder().decode(AgentJSON.self, from: Data(try provider(includeVIN).utf8))
            guard case .object = context else { throw AgentStoreError.malformed }
            try store.publish(.init(sessionID: sessionID, context: context))
            activities = (try? store.activities()) ?? []
        } catch {
            stopAccess()
            self.errorKey = "snapshot_error"
        }
    }
}
