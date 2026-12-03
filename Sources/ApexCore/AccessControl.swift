import Foundation

/// How far a request may reach into the vehicle. Each tier includes the ones below it.
public enum AccessTier: Int, Codable, Comparable, CaseIterable, Sendable {
    /// Reads that leave the vehicle unchanged.
    case read
    /// Erases stored fault memory and the evidence attached to it.
    case clear
    /// Drives outputs and runs module routines.
    case actuate
    /// Changes stored configuration.
    case code

    /// The highest tier a grant can carry. Actuation and coding additionally need a definition,
    /// and an unverified definition needs the user's standing acknowledgement.
    public static let highestGrantable: AccessTier = .code

    public static func < (left: AccessTier, right: AccessTier) -> Bool { left.rawValue < right.rawValue }
}

public struct AccessGrant: Sendable, Equatable {
    /// Identifies the grant to the action that opened it, so only that action can close it.
    public let id: UUID
    public let tier: AccessTier
    /// What the user confirmed, recorded with every request the grant admits.
    public let operation: String
    public let expiresAt: Date
}

public enum AccessGrantError: LocalizedError, Sendable, Equatable {
    case tierUnavailable(AccessTier)
    case grantActive

    public var errorDescription: String? {
        switch self {
        case .tierUnavailable: L10n.text("This access level is not available.")
        case .grantActive: L10n.text("Another confirmed action is still running.")
        }
    }
}

public struct AccessAuditEntry: Identifiable, Codable, Sendable, Equatable {
    public enum Decision: String, Codable, Sendable { case permitted, deniedNoGrant, deniedExpired, deniedTier }
    public let id: UUID
    public let timestamp: Date
    public let command: String
    public let tier: AccessTier
    public let operation: String?
    public let decision: Decision
}

/// Holds the single short-lived grant that lets requests above the read tier through the
/// hardware boundary. Only a user's confirmation creates a grant; nothing persists one.
public actor AccessAuthorization {
    public static let maximumDuration: TimeInterval = 120
    private static let trailLimit = 500

    private let now: @Sendable () -> Date
    private var grant: AccessGrant?
    public private(set) var trail: [AccessAuditEntry] = []

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public var activeGrant: AccessGrant? {
        guard let grant, grant.expiresAt > now() else { return nil }
        return grant
    }

    @discardableResult
    public func grant(_ tier: AccessTier, operation: String, duration: TimeInterval = 30) throws -> UUID {
        guard tier > .read, tier <= AccessTier.highestGrantable else {
            throw AccessGrantError.tierUnavailable(tier)
        }
        guard activeGrant == nil else { throw AccessGrantError.grantActive }
        let bounded = min(max(duration, 1), Self.maximumDuration)
        let id = UUID()
        grant = AccessGrant(id: id, tier: tier, operation: operation, expiresAt: now().addingTimeInterval(bounded))
        return id
    }

    /// Ends the grant with this identifier. An action whose own grant was refused holds no
    /// identifier, so it cannot end the grant of the action that is still running.
    public func revoke(_ id: UUID) {
        if grant?.id == id { grant = nil }
    }

    /// Ends whatever grant is active. For disconnects and tests; actions use `revoke(_:)`.
    public func revoke() { grant = nil }

    /// Called by a hardware transport for a request above the read tier.
    func authorize(_ command: String, tier: AccessTier) throws {
        let time = now()
        let decision: AccessAuditEntry.Decision
        if let grant {
            decision = grant.expiresAt <= time ? .deniedExpired : (grant.tier < tier ? .deniedTier : .permitted)
        } else {
            decision = .deniedNoGrant
        }
        trail.append(.init(id: UUID(), timestamp: time, command: command, tier: tier,
                           operation: grant?.operation, decision: decision))
        if trail.count > Self.trailLimit { trail.removeFirst(trail.count - Self.trailLimit) }
        guard decision == .permitted else { throw TransportError.accessDenied(tier) }
    }
}

extension AdapterCommandPolicy {
    /// The check every hardware transport applies before a request reaches the adapter.
    static func authorize(_ command: String, with authorization: AccessAuthorization?) async throws {
        guard let tier = tier(for: command) else { throw TransportError.prohibitedCommand }
        guard tier > .read else { return }
        guard let authorization else { throw TransportError.accessDenied(tier) }
        let request = stnRequest(command)?.data ?? command.uppercased().replacingOccurrences(of: " ", with: "")
        try await authorization.authorize(request, tier: tier)
    }
}

/// One confirmed action that reached the vehicle, as kept in the local action log.
public struct WriteAuditRecord: Identifiable, Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable { case completed, declined, unconfirmed, noResponse, failed }
    public let id: UUID
    public let timestamp: Date
    public let tier: AccessTier
    /// Stable identifier of the action, such as `obd.clearFaultMemory`.
    public let operation: String
    /// The module or modules addressed.
    public let target: String
    public let vin: String?
    public let commands: [String]
    public let outcome: Outcome
    public let detail: String?

    public init(
        id: UUID = UUID(), timestamp: Date = Date(), tier: AccessTier, operation: String, target: String,
        vin: String?, commands: [String], outcome: Outcome, detail: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.tier = tier
        self.operation = operation
        self.target = target
        self.vin = vin
        self.commands = commands
        self.outcome = outcome
        self.detail = detail
    }
}

/// An append-only JSON Lines file. Records are never rewritten or removed by the app.
public actor WriteAuditLog {
    public static let shared = WriteAuditLog(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vector/Audit", isDirectory: true))

    public nonisolated let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appendingPathComponent("write-actions.jsonl")
    }

    public func append(_ record: WriteAuditRecord) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(record)
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            guard FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// Newest first. Lines that fail to decode are skipped, never repaired.
    public func recent(limit: Int = 50) -> [WriteAuditRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let records = data.split(separator: 0x0A).compactMap { try? decoder.decode(WriteAuditRecord.self, from: Data($0)) }
        return Array(records.suffix(max(0, limit)).reversed())
    }
}
