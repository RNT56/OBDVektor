import Foundation
import Darwin
import ApexCore
import AppKit

extension ConnectionMethod {
    var symbol: String {
        switch self {
        case .serial: "cable.connector.horizontal"
        case .wifi: "wifi"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        }
    }
}

enum ConnectionStudio {
    static func text(_ key: String) -> String { L10n.text(key, table: "ConnectionStudio") }
    static let baudRates = [0, 4800, 9600, 19200, 38400, 57600, 115200, 230400]

    @MainActor static func openSystemSettings() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    static func isNumericAddress(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 255,
              host.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else { return false }
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        if parts.count == 2 {
            let zone = parts[1]
            guard !zone.isEmpty, zone.utf8.count <= 64,
                  zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }) else { return false }
        }
        var ipv6 = in6_addr()
        if String(parts[0]).withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 { return true }
        guard parts.count == 1 else { return false }
        var ipv4 = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &ipv4) } == 1
    }
}

enum ConnectionSetupError: LocalizedError {
    case serialSelection, serialMissing, address, port, baud, bluetoothSelection, savedTarget
    var errorDescription: String? {
        switch self {
        case .serialSelection: ConnectionStudio.text("error.serial")
        case .serialMissing: ConnectionStudio.text("error.serialMissing")
        case .address: ConnectionStudio.text("error.address")
        case .port: ConnectionStudio.text("error.port")
        case .baud: ConnectionStudio.text("error.baud")
        case .bluetoothSelection: ConnectionStudio.text("error.bluetooth")
        case .savedTarget: ConnectionStudio.text("error.savedTarget")
        }
    }
}

/// A bounded local endpoint preference. Vehicle identity, responses, and
/// credentials never enter this representation.
struct SavedAdapterConnection: Codable, Equatable, Sendable {
    enum Endpoint: Codable, Equatable, Sendable {
        case serial(path: String, baud: Int)
        case wifi(host: String, port: UInt16)
        case bluetooth(id: UUID)
    }

    let version: Int
    let endpoint: Endpoint
    let protocolSelection: DiagnosticProtocol

    init(endpoint: Endpoint, protocolSelection: DiagnosticProtocol = .automatic) throws {
        version = 1
        self.endpoint = endpoint
        self.protocolSelection = protocolSelection
        try validate()
    }

    var method: ConnectionMethod {
        switch endpoint {
        case .serial: .serial
        case .wifi: .wifi
        case .bluetooth: .bluetooth
        }
    }

    var displayName: String {
        switch endpoint {
        case .serial(let path, _): String(path.dropFirst("/dev/cu.".count))
        case .wifi(let host, let port): host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        case .bluetooth(let id): L10n.format("Bluetooth LE · %@", table: "ConnectionStudio", String(id.uuidString.suffix(8)))
        }
    }

    func validate() throws {
        guard version == 1 else { throw ConnectionSetupError.savedTarget }
        switch endpoint {
        case .serial(let path, let baud):
            let suffix = path.dropFirst("/dev/cu.".count)
            guard path.hasPrefix("/dev/cu."), !suffix.isEmpty, path.utf8.count <= 255,
                  !suffix.contains("/"), !suffix.contains("\\"),
                  path.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 32 && $0.value < 127 }) else {
                throw ConnectionSetupError.serialSelection
            }
            guard ConnectionStudio.baudRates.contains(baud) else { throw ConnectionSetupError.baud }
        case .wifi(let host, let port):
            guard ConnectionStudio.isNumericAddress(host) else { throw ConnectionSetupError.address }
            guard port > 0 else { throw ConnectionSetupError.port }
        case .bluetooth: break
        }
    }
}

enum AdapterConnectionPreferences {
    static let key = "vector.connection.lastSuccessful.v1"

    static func load(from preferences: UserDefaults) -> SavedAdapterConnection? {
        guard let data = preferences.data(forKey: key), data.count <= 4096,
              let target = try? JSONDecoder().decode(SavedAdapterConnection.self, from: data),
              (try? target.validate()) != nil else { return nil }
        return target
    }

    static func save(_ target: SavedAdapterConnection, to preferences: UserDefaults) {
        guard (try? target.validate()) != nil, let data = try? JSONEncoder().encode(target), data.count <= 4096 else { return }
        preferences.set(data, forKey: key)
    }

    static func forget(from preferences: UserDefaults) { preferences.removeObject(forKey: key) }
}
