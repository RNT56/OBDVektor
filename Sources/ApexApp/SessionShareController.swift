import ApexCore
import Foundation

func shareText(_ key: String) -> String { L10n.text(key, table: "SessionShare") }
func shareFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: shareText(key), locale: L10n.locale, arguments: arguments)
}

/// Owns the share server for the app. The only direction is outward: snapshots go in, nothing comes back
/// except how many people are watching.
@MainActor
final class SessionShareController: ObservableObject {
    @Published private(set) var isSharing = false
    @Published private(set) var isStarting = false
    @Published private(set) var links: [URL] = []
    /// True when no network address was found and the link only works on this Mac.
    @Published private(set) var isLoopbackOnly = false
    @Published private(set) var viewerCount = 0
    @Published private var error: (any Error)?
    var errorText: String? { error.map(L10n.error) }
    /// Applies to what viewers see, independent of how the app itself displays the VIN.
    @Published var hideVIN = true {
        didSet { if hideVIN != oldValue { scheduleFlush() } }
    }

    private let server: SessionShareServer
    private let minimumInterval: TimeInterval
    private var latest: SharedSessionSnapshot?
    private var isDirty = false
    private var lastFlush = Date.distantPast
    private var flushTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var startupTask: Task<UInt16, any Error>?
    private var lifecycleID = UUID()

    /// - Parameter minimumInterval: Viewers get at most one update per interval; live values change far faster than a browser needs.
    init(server: SessionShareServer = SessionShareServer(), minimumInterval: TimeInterval = 0.5) {
        self.server = server
        self.minimumInterval = minimumInterval.isFinite ? max(0, minimumInterval) : 0.5
    }

    func start() async {
        guard !isSharing, !isStarting else { return }
        let lifecycle = UUID()
        lifecycleID = lifecycle
        isStarting = true
        error = nil
        defer {
            if lifecycleID == lifecycle {
                isStarting = false
                startupTask = nil
            }
        }
        do {
            // A rapid restart waits until the previous listener and its viewers have closed.
            await stopTask?.value
            guard lifecycleID == lifecycle else { return }
            let startup = Task { [server] in try await server.start() }
            startupTask = startup
            _ = try await startup.value
            guard lifecycleID == lifecycle else { return }
            var found = await server.links()
            let loopbackOnly = found.isEmpty
            if found.isEmpty, let local = await server.loopbackLink() { found = [local] }
            guard lifecycleID == lifecycle else { return }
            isLoopbackOnly = loopbackOnly
            links = found
            viewerCount = 0
            isSharing = true
            watchViewers()
            scheduleFlush()
        } catch {
            guard lifecycleID == lifecycle else { return }
            self.error = error
        }
    }

    func stop() {
        lifecycleID = UUID()
        let startup = startupTask
        startupTask = nil
        startup?.cancel()
        flushTask?.cancel(); flushTask = nil
        watchTask?.cancel(); watchTask = nil
        isSharing = false
        isStarting = false
        isLoopbackOnly = false
        links = []
        viewerCount = 0
        lastFlush = .distantPast
        let previousStop = stopTask
        stopTask = Task { [server] in
            await previousStop?.value
            _ = try? await startup?.value
            await server.stop()
        }
    }

    /// Call as often as the session changes; delivery is throttled and always ends with the newest state.
    func update(_ snapshot: SharedSessionSnapshot) {
        guard snapshot != latest else { return }
        latest = snapshot
        scheduleFlush()
    }

    /// Same shape as the app's own hidden VIN: only the last four characters remain.
    static func maskedVIN(_ vin: String) -> String {
        guard !vin.isEmpty else { return vin }
        let visible = vin.count > 4 ? 4 : 0
        return String(repeating: "•", count: vin.count - visible) + String(vin.suffix(visible))
    }

    func outgoing(_ snapshot: SharedSessionSnapshot) -> SharedSessionSnapshot {
        guard hideVIN else { return snapshot }
        var copy = snapshot
        copy.vin = Self.maskedVIN(snapshot.vin)
        return copy
    }

    private func scheduleFlush() {
        isDirty = true
        guard isSharing, flushTask == nil, latest != nil else { return }
        let wait = max(0, minimumInterval - Date().timeIntervalSince(lastFlush))
        flushTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.isDirty = false
            self.lastFlush = Date()
            if let snapshot = self.latest { await self.server.publish(self.outgoing(snapshot)) }
            guard !Task.isCancelled else { return }
            self.flushTask = nil
            if self.isDirty { self.scheduleFlush() }
        }
    }

    private func watchViewers() {
        watchTask?.cancel()
        watchTask = Task { [weak self, server] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                let running = await server.isRunning
                let count = await server.viewerCount
                guard let self, !Task.isCancelled else { return }
                // The listener can die on its own, for example when the network interface goes away.
                guard running else {
                    self.stop()
                    self.error = SessionShareError.networkChanged
                    return
                }
                if self.viewerCount != count { self.viewerCount = count }
            }
        }
    }
}
