import Foundation

/// Identifies the selected serial adapter's baud rate before handing traffic to the session.
public actor AutomaticSerialELMTransport: ELMTransport {
    private let path: String
    private let baudRates: [Int]
    private let probeTimeout: Duration
    private let factory: @Sendable (String, Int) -> any ELMTransport
    private var active: (any ELMTransport)?
    private var generation: UInt64 = 0
    private var opening = false
    public private(set) var detectedBaudRate: Int?

    public init(path: String, authorization: AccessAuthorization? = nil) {
        self.path = path
        baudRates = [38400, 115200, 9600, 57600, 19200, 230400, 4800]
        probeTimeout = .milliseconds(700)
        factory = { SerialELMTransport(path: $0, baudRate: $1, authorization: authorization) }
    }

    init(
        path: String,
        baudRates: [Int] = [38400, 115200, 9600, 57600, 19200, 230400, 4800],
        probeTimeout: Duration = .milliseconds(700),
        factory: @escaping @Sendable (String, Int) -> any ELMTransport
    ) {
        self.path = path
        self.baudRates = baudRates
        self.probeTimeout = probeTimeout
        self.factory = factory
    }

    public func open() async throws {
        guard !opening else { throw TransportError.busy }
        opening = true
        defer { opening = false }
        generation &+= 1
        let token = generation
        let previous = active
        active = nil
        detectedBaudRate = nil
        await previous?.close()

        do {
            try checkCurrent(token)
            for baudRate in baudRates {
                try checkCurrent(token)
                let candidate = factory(path, baudRate)
                active = candidate
                // Access and configuration faults propagate immediately.
                try await candidate.open()
                try checkCurrent(token)
                let response: String
                do {
                    response = try await candidate.exchange("ATE0", timeout: probeTimeout)
                } catch {
                    await discardCurrent(token)
                    try checkCurrent(token)
                    guard error as? TransportError == .timedOut else { throw error }
                    continue
                }
                try checkCurrent(token)
                if response.components(separatedBy: .newlines).contains(where: {
                    $0.trimmingCharacters(in: .whitespaces) == "OK"
                }) {
                    detectedBaudRate = baudRate
                    return
                }
                await discardCurrent(token)
                try checkCurrent(token)
            }
            throw TransportError.unavailable("The adapter did not answer at a supported baud rate. Select a baud rate to connect manually.")
        } catch {
            await discardCurrent(token)
            throw error
        }
    }

    public func exchange(_ command: String, timeout: Duration) async throws -> String {
        guard !opening else { throw TransportError.busy }
        guard let active else { throw TransportError.notConnected }
        return try await active.exchange(command, timeout: timeout)
    }

    public func close() async {
        generation &+= 1
        detectedBaudRate = nil
        let previous = active
        active = nil
        await previous?.close()
    }

    private func checkCurrent(_ token: UInt64) throws {
        try Task.checkCancellation()
        guard generation == token else { throw TransportError.disconnected }
    }

    private func discardCurrent(_ token: UInt64) async {
        guard generation == token, let candidate = active else { return }
        active = nil
        await candidate.close()
    }
}
