import Foundation
import Darwin

/// A prompt-delimited ELM327 connection. One command is in flight at a time.
public protocol ELMTransport: Sendable {
    func open() async throws
    func exchange(_ command: String, timeout: Duration) async throws -> String
    func close() async
}

public enum TransportError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint(String)
    case unsupportedBaudRate(Int)
    case unavailable(String)
    case system(String, Int32)
    case notConnected
    case busy
    case timedOut
    case disconnected
    case responseTooLarge
    case prohibitedCommand
    /// The request is defined for a tier, but no current grant covers it.
    case accessDenied(AccessTier)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let message), .unavailable(let message): L10n.text(message)
        case .system(let operation, let code): L10n.format("%@ · %@", L10n.text(operation), L10n.systemError(code))
        case .unsupportedBaudRate(let rate): L10n.format("The adapter baud rate %d is unsupported.", rate)
        case .notConnected: L10n.text("Connect an adapter to continue.")
        case .busy: L10n.text("The adapter is processing another request.")
        case .timedOut: L10n.text("The adapter did not respond in time. Reconnect to retry.")
        case .disconnected: L10n.text("The adapter connection closed.")
        case .responseTooLarge: L10n.text("The adapter response exceeded the connection limit.")
        case .prohibitedCommand: L10n.text("This command is outside the diagnostics interface.")
        case .accessDenied: L10n.text("This action was not confirmed for the current access level.")
        }
    }
}

public struct SerialDevice: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }
}

public enum SerialDiscovery {
    /// macOS callout devices include USB adapters and paired Bluetooth SPP devices.
    public static func devices() -> [SerialDevice] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { $0.hasPrefix("cu.") && !$0.contains("debug-console") && !$0.contains("Bluetooth-Incoming-Port") }
            .sorted().map { SerialDevice(path: "/dev/\($0)", name: String($0.dropFirst(3))) }
    }
}

/// Validates requests at the hardware boundary, including callers outside the session engine.
public enum AdapterCommandPolicy {
    // Adapter-local initialization and formatting only. Keep automatic frame
    // construction enabled; vehicle services below each have an exact shape.
    private static let setup: Set<String> = [
        "ATZ", "ATE0", "ATL0", "ATS1", "ATH1", "ATDP", "ATDPN", "ATI", "ATRV", "ATIGN", "AT@1", "AT@2", "ATCAF1",
        // Module scan addressing: one receive window over the 11-bit diagnostic range,
        // a fixed "continue" flow-control frame, and the commands that undo both.
        "ATCF700", "ATCM700", "ATAR", "ATFCSD300000", "ATFCSM0", "ATFCSM1",
        // 29-bit addressing: the diagnostic priority and the functional request header.
        "ATCP18", "ATSHDB33F1",
        // Identifies an OBDLink (STN) adapter, which can send requests longer than one frame.
        "STI"
    ]

    /// 11-bit identifiers reserved for diagnostic requests. Normal vehicle traffic uses lower IDs.
    public static let diagnosticRequestIDs: ClosedRange<UInt16> = 0x700...0x7FF
    /// ISO 14229 identification records (VIN, part, hardware and software numbers).
    public static let identificationDIDs: ClosedRange<UInt16> = 0xF180...0xF19F

    /// True for requests that cannot change vehicle state. Captures, replays and every caller
    /// without an authorization are held to this.
    public static func allows(_ command: String) -> Bool { tier(for: command) == .read }

    /// The access level a request needs, or nil when no level admits it.
    public static func tier(for command: String) -> AccessTier? {
        if let extended = stnRequest(command) { return extended.tier }
        guard command.utf8.count <= 1024,
              command.unicodeScalars.allSatisfy({ $0.isASCII && ($0 == " " || $0 == "@" || CharacterSet.alphanumerics.contains($0)) })
        else { return nil }
        let compact = command.uppercased().replacingOccurrences(of: " ", with: "")
        if setup.contains(compact) { return .read }
        if compact.hasPrefix("ATSP"), compact.count == 5 {
            return "0123456789".contains(compact.suffix(1)) ? .read : nil
        }
        if compact.hasPrefix("ATST"), compact.count == 6 { return UInt8(compact.suffix(2), radix: 16) != nil ? .read : nil }
        // Physical addressing selects which module answers. The service sent to it sets the tier.
        for prefix in ["ATSH", "ATFCSH"] where compact.hasPrefix(prefix) && compact.count == prefix.count + 3 {
            guard let identifier = UInt16(compact.suffix(3), radix: 16) else { return nil }
            return diagnosticRequestIDs.contains(identifier) ? .read : nil
        }
        // 29-bit physical addressing: tester 0xF1 to one module, and the matching flow-control header.
        for (prefix, lead) in [("ATSH", "DA"), ("ATFCSH", "18DA")] where compact.hasPrefix(prefix + lead) && compact.count == prefix.count + lead.count + 4 {
            return compact.hasSuffix("F1") && UInt8(compact.dropLast(2).suffix(2), radix: 16) != nil ? .read : nil
        }
        guard compact.count >= 2, compact.count.isMultiple(of: 2), compact.allSatisfy(\.isHexDigit) else { return nil }
        let bytes = compact.count / 2
        switch compact.prefix(2) {
        case "03", "07", "0A": return bytes == 1 ? .read : nil
        case "01", "06", "09": return bytes == 2 ? .read : nil
        case "02", "05": return bytes == 3 ? .read : nil
        // UDS ReadDataByIdentifier for one record. Modules guard protected records themselves.
        case "22": return bytes == 3 ? .read : nil
        // KWP2000 ReadDataByLocalIdentifier and ReadEcuIdentification, the reads of pre-UDS modules.
        case "21", "1A": return bytes == 2 ? .read : nil
        // UDS ReadDTCInformation, reportDTCByStatusMask only.
        case "19": return bytes == 3 && compact.dropFirst(2).hasPrefix("02") ? .read : nil
        // KWP2000 ReadDTCsByStatus for all groups, the fault memory read of pre-UDS modules.
        case "18": return bytes == 4 && (compact.hasSuffix("FF00") || compact.hasSuffix("FFFF")) && ["00", "02", "03"].contains(String(compact.dropFirst(2).prefix(2))) ? .read : nil

        // OBD service 04 and UDS ClearDiagnosticInformation for all groups.
        case "04": return bytes == 1 ? .clear : nil
        // The second form is the KWP2000 request for all groups.
        case "14": return compact == "14FFFFFF" || compact == "14FF00" ? .clear : nil

        // Default and extended sessions, and the keep-alive an extended session needs.
        // The programming session (10 02) is never admitted.
        // 10 89 is the KWP2000 diagnostic session of VW modules, which their reads require.
        case "10": return compact == "1001" || compact == "1003" || compact == "1089" ? .actuate : nil
        case "3E": return compact == "3E00" || compact == "3E80" ? .actuate : nil
        // InputOutputControlByIdentifier: record, control parameter, optional state.
        case "2F": return (4...32).contains(bytes) ? .actuate : nil
        // RoutineControl: start, stop or request results for one routine.
        case "31":
            guard (4...64).contains(bytes) else { return nil }
            return ["01", "02", "03"].contains(String(compact.dropFirst(2).prefix(2))) ? .actuate : nil

        // SecurityAccess, WriteDataByIdentifier, and the hard or soft reset that applies a coding.
        case "27": return (2...64).contains(bytes) ? .code : nil
        case "2E": return (4...255).contains(bytes) ? .code : nil
        case "11": return compact == "1101" || compact == "1103" ? .code : nil

        // Memory access, flashing, communication control and DTC-setting control have no tier.
        default: return nil
        }
    }
}

extension AdapterCommandPolicy {
    /// The OBDLink command that sends one request of any length to one module:
    /// `STPX H:7E0, D:2EF190…, R:1`, optionally with a `T:` timeout in milliseconds.
    /// Its tier is the tier of the request it carries.
    static func stnRequest(_ command: String) -> (tier: AccessTier?, header: String, data: String)? {
        let compact = command.uppercased().replacingOccurrences(of: " ", with: "")
        guard compact.hasPrefix("STPX"), compact.utf8.count <= 8300 else { return nil }
        var fields: [Character: String] = [:]
        for part in compact.dropFirst(4).split(separator: ",", omittingEmptySubsequences: false) {
            guard part.count >= 3, let name = part.first, part.dropFirst().first == ":", "HDRT".contains(name),
                  fields[name] == nil, part.dropFirst(2).allSatisfy(\.isHexDigit)
            else { return (nil, "", "") }
            fields[name] = String(part.dropFirst(2))
        }
        guard let header = fields["H"], let data = fields["D"], let responses = fields["R"], ["1", "2"].contains(responses),
              fields["T"].map({ $0.count <= 4 && $0.allSatisfy(\.isNumber) }) ?? true
        else { return (nil, "", "") }
        let addressed: Bool
        switch header.count {
        case 3: addressed = UInt16(header, radix: 16).map(diagnosticRequestIDs.contains) ?? false
        case 8: addressed = header.hasPrefix("18DA") && header.hasSuffix("F1")
        default: addressed = false
        }
        return (addressed ? tier(for: data) : nil, header, data)
    }
}

public actor SerialELMTransport: ELMTransport {
    private let connection: POSIXELMConnection

    public init(path: String, baudRate: Int = 38400, authorization: AccessAuthorization? = nil) {
        connection = POSIXELMConnection(endpoint: .serial(path: path, baudRate: baudRate), authorization: authorization)
    }

    public func open() async throws { try await connection.open() }
    public func exchange(_ command: String, timeout: Duration = .seconds(5)) async throws -> String {
        try await connection.exchange(command, timeout: timeout)
    }
    public func close() async { await connection.close() }
}

public actor TCPELMTransport: ELMTransport {
    private let connection: POSIXELMConnection

    /// Wi-Fi adapters publish a numeric IPv4 or IPv6 address and TCP port.
    public init(host: String, port: UInt16 = 35000, authorization: AccessAuthorization? = nil) {
        connection = POSIXELMConnection(endpoint: .tcp(host: host, port: port), authorization: authorization)
    }

    public func open() async throws { try await connection.open() }
    public func exchange(_ command: String, timeout: Duration = .seconds(5)) async throws -> String {
        try await connection.exchange(command, timeout: timeout)
    }
    public func close() async { await connection.close() }
}

private actor POSIXELMConnection {
    enum Endpoint: Sendable {
        case serial(path: String, baudRate: Int)
        case tcp(host: String, port: UInt16)
    }

    private let endpoint: Endpoint
    private let authorization: AccessAuthorization?
    private var descriptor: Int32 = -1
    private var originalTerminal: termios?
    private var generation: UInt64 = 0
    private var busy = false
    private let clock = ContinuousClock()

    init(endpoint: Endpoint, authorization: AccessAuthorization?) {
        self.endpoint = endpoint
        self.authorization = authorization
    }

    deinit {
        if descriptor >= 0 {
            if var terminal = originalTerminal { tcsetattr(descriptor, TCSANOW, &terminal) }
            Darwin.close(descriptor)
        }
    }

    func open() async throws {
        guard !busy else { throw TransportError.busy }
        close()
        busy = true
        defer { busy = false }
        do {
            try Task.checkCancellation()
            switch endpoint {
            case let .serial(path, baudRate): try openSerial(path: path, baudRate: baudRate)
            case let .tcp(host, port): try await openTCP(host: host, port: port)
            }
        } catch {
            close()
            throw error
        }
    }

    func close() {
        generation &+= 1
        if descriptor >= 0 {
            if var terminal = originalTerminal { tcsetattr(descriptor, TCSANOW, &terminal) }
            Darwin.close(descriptor)
        }
        descriptor = -1
        originalTerminal = nil
    }

    func exchange(_ command: String, timeout: Duration) async throws -> String {
        try await AdapterCommandPolicy.authorize(command, with: authorization)
        guard !busy else { throw TransportError.busy }
        guard descriptor >= 0 else { throw TransportError.notConnected }
        guard timeout > .zero else { throw TransportError.timedOut }
        busy = true
        defer { busy = false }
        let token = generation
        let deadline = clock.now.advanced(by: min(timeout, .seconds(60)))
        do {
            let bytes = Array((command.uppercased() + "\r").utf8)
            var written = 0
            while written < bytes.count {
                try validate(token: token, deadline: deadline)
                let count = bytes.withUnsafeBytes { buffer in
                    Darwin.write(descriptor, buffer.baseAddress!.advanced(by: written), bytes.count - written)
                }
                if count > 0 { written += count }
                else if count == -1 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { throw systemError("Write failed") }
                else { try await pause() }
            }
            var response: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 2048)
            while true {
                try validate(token: token, deadline: deadline)
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    if let prompt = buffer.prefix(count).firstIndex(of: 62) {
                        response.append(contentsOf: buffer[..<prompt])
                        guard response.count <= 65_536 else { throw TransportError.responseTooLarge }
                        return String(decoding: response, as: UTF8.self)
                    }
                    response.append(contentsOf: buffer.prefix(count))
                    guard response.count <= 65_536 else { throw TransportError.responseTooLarge }
                } else if count == 0 {
                    // Raw serial ports may return zero while idle with VMIN=0.
                    if case .tcp = endpoint { throw TransportError.disconnected }
                    var event = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                    if poll(&event, 1, 0) > 0 && event.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                        throw TransportError.disconnected
                    }
                    try await pause()
                } else if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    try await pause()
                } else { throw systemError("Read failed") }
            }
        } catch {
            // A delayed reply after a timeout must never become the next command's response.
            if token == generation { close() }
            throw error
        }
    }

    private func openSerial(path: String, baudRate: Int) throws {
        guard path.hasPrefix("/dev/cu."), !path.contains("/../"), !path.contains("\0") else {
            throw TransportError.invalidEndpoint("Select a macOS serial callout device.")
        }
        let rates: [Int: speed_t] = [4800: speed_t(B4800), 9600: speed_t(B9600), 19200: speed_t(B19200), 38400: speed_t(B38400), 57600: speed_t(B57600), 115200: speed_t(B115200), 230400: speed_t(B230400)]
        guard let speed = rates[baudRate] else { throw TransportError.unsupportedBaudRate(baudRate) }
        descriptor = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw systemError("Unable to open the adapter") }
        guard ioctl(descriptor, TIOCEXCL) == 0 else { throw systemError("The serial adapter is in use") }
        var terminal = termios()
        guard tcgetattr(descriptor, &terminal) == 0 else { throw systemError("Unable to read serial settings") }
        originalTerminal = terminal
        cfmakeraw(&terminal)
        cfsetispeed(&terminal, speed)
        cfsetospeed(&terminal, speed)
        terminal.c_cflag |= tcflag_t(CLOCAL | CREAD)
        terminal.c_cflag &= ~tcflag_t(CSTOPB | PARENB | CSIZE | CCTS_OFLOW | CRTS_IFLOW)
        terminal.c_cflag |= tcflag_t(CS8)
        guard tcsetattr(descriptor, TCSANOW, &terminal) == 0 else { throw systemError("Unable to configure the serial adapter") }
        tcflush(descriptor, TCIOFLUSH)
    }

    private func openTCP(host: String, port: UInt16) async throws {
        guard port > 0 else { throw TransportError.invalidEndpoint("Enter an adapter port between 1 and 65535.") }
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var addresses: UnsafeMutablePointer<addrinfo>?
        let result = getaddrinfo(host.trimmingCharacters(in: .whitespacesAndNewlines), String(port), &hints, &addresses)
        guard result == 0, let address = addresses else {
            throw TransportError.invalidEndpoint("Enter the adapter's IPv4 or IPv6 address.")
        }
        defer { freeaddrinfo(addresses) }
        descriptor = socket(address.pointee.ai_family, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else { throw systemError("Unable to create the adapter connection") }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
              fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { throw systemError("Unable to configure the adapter connection") }
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &enabled, socklen_t(MemoryLayout<Int32>.size))
        let status = Darwin.connect(descriptor, address.pointee.ai_addr, address.pointee.ai_addrlen)
        if status == 0 { return }
        guard errno == EINPROGRESS else { throw systemError("Unable to connect to the adapter") }
        let token = generation
        let deadline = clock.now.advanced(by: .seconds(8))
        while true {
            try validate(token: token, deadline: deadline)
            var event = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&event, 1, 0)
            if ready > 0 {
                var connectionError: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &connectionError, &length) == 0 else { throw systemError("Adapter connection failed") }
                guard connectionError == 0 else { throw TransportError.system("Adapter connection failed", connectionError) }
                return
            }
            if ready == -1 && errno != EINTR { throw systemError("Adapter connection failed") }
            try await pause()
        }
    }

    private func validate(token: UInt64, deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard descriptor >= 0, generation == token else { throw TransportError.disconnected }
        guard clock.now < deadline else { throw TransportError.timedOut }
    }

    private func pause() async throws { try await Task.sleep(for: .milliseconds(8)) }

    private func systemError(_ message: String) -> TransportError {
        let code = errno
        return .system(message, code)
    }
}
