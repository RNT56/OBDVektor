import Foundation
import Darwin

public enum AgentJSON: Codable, Equatable, Sendable {
    case object([String: AgentJSON]), array([AgentJSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let result = try? value.decode(Bool.self) { self = .bool(result) }
        else if let result = try? value.decode(Double.self) { self = .number(result) }
        else if let result = try? value.decode(String.self) { self = .string(result) }
        else if let result = try? value.decode([String: AgentJSON].self) { self = .object(result) }
        else { self = .array(try value.decode([AgentJSON].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let result): try value.encode(result)
        case .array(let result): try value.encode(result)
        case .string(let result): try value.encode(result)
        case .number(let result): try value.encode(result)
        case .bool(let result): try value.encode(result)
        case .null: try value.encodeNil()
        }
    }

    public subscript(_ key: String) -> AgentJSON {
        guard case .object(let values) = self else { return .null }
        return values[key] ?? .null
    }
}

public struct AgentSnapshot: Codable, Equatable, Sendable {
    public let sessionID: UUID
    public let publishedAt: Double
    public let expiresAt: Double
    public let context: AgentJSON

    public init(sessionID: UUID, context: AgentJSON, now: Date = Date()) {
        self.sessionID = sessionID
        publishedAt = now.timeIntervalSince1970
        expiresAt = now.addingTimeInterval(4).timeIntervalSince1970
        self.context = context
    }
}

public struct AgentRequestActivity: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let client: String
    public let method: String
    public let outcome: String

    public init(client: String, method: String, outcome: String) {
        id = UUID()
        timestamp = Date()
        self.client = String(client.filter { $0.isLetter || $0.isNumber || " ._-".contains($0) }.prefix(80))
        self.method = String(method.prefix(80))
        self.outcome = outcome
    }
}

public enum AgentStoreError: Error, LocalizedError, Sendable {
    case unsafePermissions, unavailable, expired, oversized, malformed
    public var errorDescription: String? {
        switch self {
        case .unsafePermissions: "Agent access files require private owner-only permissions."
        case .unavailable: "Agent access is off. Open OBDVektor and enable agent access."
        case .expired: "The OBDVektor snapshot has expired. Keep OBDVektor open with agent access enabled."
        case .oversized: "The agent snapshot exceeds its size limit."
        case .malformed: "The agent snapshot could not be read."
        }
    }
}

/// File descriptors anchor every operation to an owner-only directory. This module has no vehicle dependency.
public struct AgentSnapshotStore: Sendable {
    public let directory: URL
    private static let maximumSnapshotSize = 2_097_152
    private static let maximumActivitySize = 131_072
    private static let activityLock = NSLock()

    public static var defaultDirectory: URL {
        let home = getpwuid(geteuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".vector-agent", isDirectory: true)
    }

    public init(directory: URL = Self.defaultDirectory, create: Bool = false) throws {
        // Foundation can preserve /var aliases. POSIX realpath resolves every parent component.
        // The final component stays unresolved so a directory symlink is rejected by O_NOFOLLOW.
        guard let parent = realpath(directory.deletingLastPathComponent().path, nil) else { throw AgentStoreError.unavailable }
        defer { free(parent) }
        self.directory = URL(fileURLWithPath: String(cString: parent), isDirectory: true)
            .appendingPathComponent(directory.lastPathComponent, isDirectory: true)
        let descriptor = try openDirectory(create: create)
        Darwin.close(descriptor)
    }

    public func publish(_ snapshot: AgentSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        guard data.count <= Self.maximumSnapshotSize else { throw AgentStoreError.oversized }
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        try checkExisting("snapshot.json", directoryFD: directoryFD)
        let temporary = ".snapshot-\(UUID().uuidString)"
        let file = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw AgentStoreError.unavailable }
        defer {
            Darwin.close(file)
            unlinkat(directoryFD, temporary, 0)
        }
        try checkFile(file)
        try write(data, to: file)
        guard fsync(file) == 0, renameat(directoryFD, temporary, directoryFD, "snapshot.json") == 0 else {
            throw AgentStoreError.unavailable
        }
    }

    public func read(now: Date = Date()) throws -> AgentSnapshot {
        let data = try readFile("snapshot.json", limit: Self.maximumSnapshotSize)
        guard let snapshot = try? JSONDecoder().decode(AgentSnapshot.self, from: data),
              case .object = snapshot.context,
              snapshot.publishedAt.isFinite, snapshot.expiresAt.isFinite,
              snapshot.expiresAt - snapshot.publishedAt > 0,
              snapshot.expiresAt - snapshot.publishedAt <= 4.1,
              snapshot.publishedAt <= now.timeIntervalSince1970 + 1 else { throw AgentStoreError.malformed }
        guard snapshot.expiresAt > now.timeIntervalSince1970 else { throw AgentStoreError.expired }
        return snapshot
    }

    public func revoke() throws {
        let descriptor = try openDirectory()
        defer { Darwin.close(descriptor) }
        guard unlinkat(descriptor, "snapshot.json", 0) == 0 || errno == ENOENT else { throw AgentStoreError.unavailable }
        for name in listInboxFileNames(directoryFD: descriptor) {
            _ = unlinkat(descriptor, name, 0)
        }
    }

    // MARK: - Owner-only request/response inbox

    private static let maximumInboxItemSize = 131_072
    private static let maximumPendingRequests = 16

    public func enqueueRequest(_ request: AgentInboxRequest) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(request)
        guard data.count <= Self.maximumInboxItemSize else { throw AgentStoreError.oversized }
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let pendingCount = listInboxFileNames(directoryFD: directoryFD).filter { $0.hasPrefix("req-") }.count
        guard pendingCount < Self.maximumPendingRequests else { throw AgentStoreError.oversized }
        let filename = "req-\(request.id.uuidString).json"
        try writeAtomicFile(filename, data: data, directoryFD: directoryFD)
    }

    public func pendingRequests(now: Date = Date()) throws -> [AgentInboxRequest] {
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let names = listInboxFileNames(directoryFD: directoryFD).filter { $0.hasPrefix("req-") && $0.hasSuffix(".json") }
        var valid: [AgentInboxRequest] = []
        let nowUnix = now.timeIntervalSince1970
        for name in names {
            guard let data = try? readFileInDirectory(name, directoryFD: directoryFD, limit: Self.maximumInboxItemSize),
                  let request = try? JSONDecoder().decode(AgentInboxRequest.self, from: data),
                  request.expiresAt.isFinite, request.createdAt.isFinite else {
                _ = unlinkat(directoryFD, name, 0)
                continue
            }
            if request.expiresAt <= nowUnix {
                _ = unlinkat(directoryFD, name, 0)
                continue
            }
            valid.append(request)
        }
        return valid.sorted { $0.createdAt < $1.createdAt }
    }

    public func completeRequest(id: UUID, response: AgentInboxResponse) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(response)
        guard data.count <= Self.maximumInboxItemSize else { throw AgentStoreError.oversized }
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let resName = "res-\(id.uuidString).json"
        try writeAtomicFile(resName, data: data, directoryFD: directoryFD)
        _ = unlinkat(directoryFD, "req-\(id.uuidString).json", 0)
    }

    public func readResponse(id: UUID) throws -> AgentInboxResponse? {
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let resName = "res-\(id.uuidString).json"
        let descriptor = openat(directoryFD, resName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            throw AgentStoreError.unsafePermissions
        }
        let data: Data
        do {
            defer { Darwin.close(descriptor) }
            try checkFile(descriptor)
            data = try readDescriptor(descriptor, limit: Self.maximumInboxItemSize)
        }
        _ = unlinkat(directoryFD, resName, 0)
        guard let response = try? JSONDecoder().decode(AgentInboxResponse.self, from: data) else {
            throw AgentStoreError.malformed
        }
        return response
    }

    public func cleanupRequest(id: UUID) {
        guard let directoryFD = try? openDirectory() else { return }
        defer { Darwin.close(directoryFD) }
        _ = unlinkat(directoryFD, "req-\(id.uuidString).json", 0)
        _ = unlinkat(directoryFD, "res-\(id.uuidString).json", 0)
    }

    private func writeAtomicFile(_ name: String, data: Data, directoryFD: Int32) throws {
        try checkExisting(name, directoryFD: directoryFD)
        let temporary = ".tmp-\(UUID().uuidString)"
        let file = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw AgentStoreError.unavailable }
        defer {
            Darwin.close(file)
            unlinkat(directoryFD, temporary, 0)
        }
        try checkFile(file)
        try write(data, to: file)
        guard fsync(file) == 0, renameat(directoryFD, temporary, directoryFD, name) == 0 else {
            throw AgentStoreError.unavailable
        }
    }

    private func listInboxFileNames(directoryFD: Int32) -> [String] {
        let dupFD = dup(directoryFD)
        guard dupFD >= 0, let dir = fdopendir(dupFD) else {
            if dupFD >= 0 { Darwin.close(dupFD) }
            return []
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)) { String(cString: $0) }
            }
            if (name.hasPrefix("req-") || name.hasPrefix("res-")) && name.hasSuffix(".json") {
                names.append(name)
            }
        }
        return names
    }

    private func readFileInDirectory(_ name: String, directoryFD: Int32, limit: Int) throws -> Data {
        let descriptor = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw AgentStoreError.unavailable }
        defer { Darwin.close(descriptor) }
        try checkFile(descriptor)
        return try readDescriptor(descriptor, limit: limit)
    }

    private func readDescriptor(_ descriptor: Int32, limit: Int) throws -> Data {
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_size <= limit else { throw AgentStoreError.oversized }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw AgentStoreError.unavailable
            }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= limit else { throw AgentStoreError.oversized }
        }
    }

    public func appendActivity(_ activity: AgentRequestActivity) throws {
        Self.activityLock.lock()
        defer { Self.activityLock.unlock() }
        var data = try JSONEncoder().encode(activity)
        data.append(10)
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let file = openat(directoryFD, "activity.jsonl", O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw AgentStoreError.unavailable }
        defer { Darwin.close(file) }
        try checkFile(file)
        guard flock(file, LOCK_EX) == 0 else { throw AgentStoreError.unavailable }
        defer { flock(file, LOCK_UN) }
        var status = stat()
        guard fstat(file, &status) == 0 else { throw AgentStoreError.unavailable }
        if status.st_size + off_t(data.count) > Self.maximumActivitySize {
            guard ftruncate(file, 0) == 0 else { throw AgentStoreError.unavailable }
        }
        try write(data, to: file)
    }

    public func activities() throws -> [AgentRequestActivity] {
        let data = try readFile("activity.jsonl", limit: Self.maximumActivitySize, sharedLock: true)
        return data.split(separator: 10).suffix(50).compactMap { try? JSONDecoder().decode(AgentRequestActivity.self, from: Data($0)) }.reversed()
    }

    private func openDirectory(create: Bool = false) throws -> Int32 {
        let components = directory.pathComponents.filter { $0 != "/" }
        var descriptor = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw AgentStoreError.unavailable }
        do {
            for (index, component) in components.enumerated() {
                if create, index == components.count - 1 {
                    guard mkdirat(descriptor, component, 0o700) == 0 || errno == EEXIST else { throw AgentStoreError.unavailable }
                }
                let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw AgentStoreError.unavailable }
                Darwin.close(descriptor)
                descriptor = next
            }
            var status = stat()
            guard fstat(descriptor, &status) == 0,
                  status.st_uid == geteuid(), status.st_mode & 0o7777 == 0o700 else { throw AgentStoreError.unsafePermissions }
            try checkACL(descriptor)
            return descriptor
        } catch {
            Darwin.close(descriptor)
            throw error
        }
    }

    private func checkExisting(_ name: String, directoryFD: Int32) throws {
        let descriptor = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if descriptor < 0 {
            guard errno == ENOENT else { throw AgentStoreError.unsafePermissions }
            return
        }
        defer { Darwin.close(descriptor) }
        try checkFile(descriptor)
    }

    private func checkFile(_ descriptor: Int32) throws {
        var status = stat()
        guard fstat(descriptor, &status) == 0,
              status.st_mode & S_IFMT == S_IFREG,
              status.st_uid == geteuid(), status.st_mode & 0o7777 == 0o600,
              status.st_nlink == 1 else { throw AgentStoreError.unsafePermissions }
        try checkACL(descriptor)
    }

    private func checkACL(_ descriptor: Int32) throws {
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            // Darwin reports ENOENT when an existing descriptor has no extended ACL.
            guard errno == ENOTSUP || errno == ENOENT else { throw AgentStoreError.unsafePermissions }
            return
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, errno == EINVAL else {
            throw AgentStoreError.unsafePermissions
        }
    }

    private func readFile(_ name: String, limit: Int, sharedLock: Bool = false) throws -> Data {
        let directoryFD = try openDirectory()
        defer { Darwin.close(directoryFD) }
        let descriptor = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw AgentStoreError.unavailable }
        defer { Darwin.close(descriptor) }
        try checkFile(descriptor)
        if sharedLock {
            guard flock(descriptor, LOCK_SH) == 0 else { throw AgentStoreError.unavailable }
        }
        defer { if sharedLock { flock(descriptor, LOCK_UN) } }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_size <= limit else { throw AgentStoreError.oversized }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw AgentStoreError.unavailable
            }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= limit else { throw AgentStoreError.oversized }
        }
    }

    private func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw AgentStoreError.unavailable }
                offset += count
            }
        }
    }
}
