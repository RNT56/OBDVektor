import ApexCore
import Darwin
import Foundation

enum DiagnosticCaseArchiveError: LocalizedError {
    case conflict, unsupportedVersion, invalidFile, tooLarge, identityMismatch, identityConfirmationRequired, sourceMismatch, visitMissing

    var errorDescription: String? {
        switch self {
        case .conflict: L10n.text("archive.conflict", table: "CaseWorkspace")
        case .unsupportedVersion: L10n.text("archive.version", table: "CaseWorkspace")
        case .invalidFile: L10n.text("archive.invalid", table: "CaseWorkspace")
        case .tooLarge: L10n.text("archive.size", table: "CaseWorkspace")
        case .identityMismatch: L10n.text("archive.identityMismatch", table: "CaseWorkspace")
        case .identityConfirmationRequired: L10n.text("archive.identityConfirmation", table: "CaseWorkspace")
        case .sourceMismatch: L10n.text("archive.sourceMismatch", table: "CaseWorkspace")
        case .visitMissing: L10n.text("archive.visitMissing", table: "CaseWorkspace")
        }
    }
}

struct DiagnosticCaseArchiveIssue: Identifiable, Sendable {
    var id: String { filename }
    let filename: String
    let message: String
}

struct DiagnosticCaseArchiveListing: Sendable {
    let cases: [DiagnosticCase]
    let issues: [DiagnosticCaseArchiveIssue]
}

/// A stable directory lock protects revision checks across windows and processes.
actor DiagnosticCaseArchive {
    static let shared = DiagnosticCaseArchive()
    private let directory: URL
    private let maximumFileBytes = 128 * 1_024 * 1_024

    init(directory: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? base.appendingPathComponent("Vector/Cases", isDirectory: true)
    }

    func list() throws -> DiagnosticCaseArchiveListing {
        try withLock {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "vectorcase" }
            var cases: [DiagnosticCase] = []
            var issues: [DiagnosticCaseArchiveIssue] = []
            for url in files {
                do { cases.append(try read(url)) }
                catch { issues.append(DiagnosticCaseArchiveIssue(filename: url.lastPathComponent, message: error.localizedDescription)) }
            }
            return DiagnosticCaseArchiveListing(cases: cases.sorted { $0.updatedAt > $1.updatedAt }, issues: issues)
        }
    }

    func load(id: UUID) throws -> DiagnosticCase {
        try withLock { try read(fileURL(id)) }
    }

    @discardableResult
    func save(_ diagnosticCase: DiagnosticCase, expectedRevision: Int? = nil) throws -> DiagnosticCase {
        try withLock {
            let url = fileURL(diagnosticCase.id)
            if FileManager.default.fileExists(atPath: url.path) {
                let current = try read(url)
                guard current.revision == (expectedRevision ?? diagnosticCase.revision) else { throw DiagnosticCaseArchiveError.conflict }
            } else {
                guard diagnosticCase.revision == 0, expectedRevision == nil || expectedRevision == 0 else { throw DiagnosticCaseArchiveError.conflict }
            }
            var saved = diagnosticCase
            saved.revision += 1
            saved.updatedAt = Date()
            try write(saved, to: url)
            return saved
        }
    }

    @discardableResult
    func appendVisit(_ visit: DiagnosticCaseVisit, to id: UUID, confirmedSameVehicle: Bool = false) throws -> DiagnosticCase {
        try withLock {
            var current = try read(fileURL(id))
            guard !current.visits.contains(where: { $0.id == visit.id }) else { return current }
            try requireCompatibleIdentity(visit, with: current.visits, confirmed: confirmedSameVehicle)
            var savedVisit = visit
            savedVisit.sameVehicleConfirmed = confirmedSameVehicle
            current.visits.append(savedVisit)
            current.revision += 1
            current.updatedAt = Date()
            try write(current, to: fileURL(id))
            return current
        }
    }

    @discardableResult
    func appendLeanWindow(caseID: UUID, visitID: UUID, window: CaseLeanGuideWindow) throws -> DiagnosticCase {
        try withLock {
            var current = try read(fileURL(caseID))
            guard let index = current.visits.firstIndex(where: { $0.id == visitID }) else { throw DiagnosticCaseArchiveError.visitMissing }
            guard !current.visits[index].leanWindows.contains(where: { $0.id == window.id }) else { return current }
            current.visits[index].leanWindows.append(window)
            current.revision += 1
            current.updatedAt = Date()
            try write(current, to: fileURL(caseID))
            return current
        }
    }

    @discardableResult
    func finishFreeze(caseID: UUID, visitID: UUID, result: FreezeFrameResult?, error: String?) throws -> DiagnosticCase {
        try withLock {
            var current = try read(fileURL(caseID))
            guard let index = current.visits.firstIndex(where: { $0.id == visitID }) else { throw DiagnosticCaseArchiveError.visitMissing }
            let visit = current.visits[index]
            if visit.freezeFrameAttempted {
                guard visit.freezeFrame == result, visit.freezeFrameError == error else { throw DiagnosticCaseArchiveError.conflict }
                return current
            }
            guard visit.freezeFrame == nil else { throw DiagnosticCaseArchiveError.conflict }
            current.visits[index].freezeFrame = result
            current.visits[index].freezeFrameAttempted = true
            current.visits[index].freezeFramePending = false
            current.visits[index].freezeFrameError = error
            if let error, !current.visits[index].errors.contains(error) { current.visits[index].errors.append(error) }
            current.revision += 1
            current.updatedAt = Date()
            try write(current, to: fileURL(caseID))
            return current
        }
    }

    @discardableResult
    func addNote(_ note: DiagnosticCaseNote, to id: UUID) throws -> DiagnosticCase {
        try withLock {
            var current = try read(fileURL(id))
            guard !current.notes.contains(where: { $0.id == note.id }) else { return current }
            current.notes.append(note)
            current.revision += 1
            current.updatedAt = Date()
            try write(current, to: fileURL(id))
            return current
        }
    }

    @discardableResult
    func setOutcome(_ text: String, for caseID: UUID, expectedRevision: Int) throws -> DiagnosticCase {
        try withLock {
            var current = try read(fileURL(caseID))
            if current.outcome == text { return current }
            guard current.revision == expectedRevision else { throw DiagnosticCaseArchiveError.conflict }
            current.outcome = text
            current.revision += 1
            current.updatedAt = Date()
            try write(current, to: fileURL(caseID))
            return current
        }
    }

    private func fileURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".vectorcase") }

    private func requireCompatibleIdentity(_ visit: DiagnosticCaseVisit, with previous: [DiagnosticCaseVisit], confirmed: Bool) throws {
        guard !previous.isEmpty else { return }
        guard previous.allSatisfy({ $0.origin == visit.origin }) else { throw DiagnosticCaseArchiveError.sourceMismatch }
        let knownVINs = Set(previous.compactMap { $0.snapshot.identity.vin?.uppercased() })
        if let vin = visit.snapshot.identity.vin?.uppercased() {
            guard knownVINs.isEmpty || knownVINs == [vin] else { throw DiagnosticCaseArchiveError.identityMismatch }
        }
        if visit.snapshot.identity.vin == nil || previous.contains(where: { $0.snapshot.identity.vin == nil }) {
            guard confirmed else { throw DiagnosticCaseArchiveError.identityConfirmationRequired }
        }
    }

    private func withLock<T>(_ operation: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(directory.appendingPathComponent(".archive.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        guard descriptor >= 0 else { throw posixError() }
        defer { Darwin.close(descriptor) }
        try requireRegularFile(descriptor)
        guard flock(descriptor, LOCK_EX) == 0 else { throw posixError() }
        defer { flock(descriptor, LOCK_UN) }
        return try operation()
    }

    private func read(_ url: URL) throws -> DiagnosticCase {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try requireRegularFile(descriptor)
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw posixError() }
        guard attributes.st_size <= maximumFileBytes else { throw DiagnosticCaseArchiveError.tooLarge }
        let data = try handle.readToEnd() ?? Data()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let value = try decoder.decode(DiagnosticCase.self, from: data)
        guard value.schemaVersion == 1 else { throw DiagnosticCaseArchiveError.unsupportedVersion }
        guard value.revision >= 0, value.id.uuidString + ".vectorcase" == url.lastPathComponent else { throw DiagnosticCaseArchiveError.invalidFile }
        return value
    }

    private func write(_ value: DiagnosticCase, to url: URL) throws {
        guard value.schemaVersion == 1 else { throw DiagnosticCaseArchiveError.unsupportedVersion }
        guard Set(value.visits.map(\.id)).count == value.visits.count else { throw DiagnosticCaseArchiveError.invalidFile }
        for index in value.visits.indices where index > 0 {
            let visit = value.visits[index]
            try requireCompatibleIdentity(visit, with: Array(value.visits[..<index]), confirmed: visit.sameVehicleConfirmed)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard data.count <= maximumFileBytes else { throw DiagnosticCaseArchiveError.tooLarge }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temporary) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard Darwin.rename(temporary.path, url.path) == 0 else { throw posixError() }
        let directoryDescriptor = Darwin.open(directory.path, O_RDONLY)
        if directoryDescriptor >= 0 { _ = fsync(directoryDescriptor); Darwin.close(directoryDescriptor) }
    }

    private func requireRegularFile(_ descriptor: Int32) throws {
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw posixError() }
        guard attributes.st_mode & S_IFMT == S_IFREG else { throw DiagnosticCaseArchiveError.invalidFile }
    }

    private func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
