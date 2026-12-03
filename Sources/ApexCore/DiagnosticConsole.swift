import Foundation

extension ELM327Session {
    public static func consoleRead(_ input: String) -> String? {
        guard input.utf8.count <= 24, AdapterCommandPolicy.allows(input) else { return nil }
        let command = input.uppercased().replacingOccurrences(of: " ", with: "")
        if ["ATI", "ATDP", "ATDPN", "ATRV", "ATIGN", "AT@1", "AT@2", "STI"].contains(command) { return command }
        return ["01","02","03","05","06","07","09","0A","18","19","1A","21","22"].contains(String(command.prefix(2))) ? command : nil
    }

    public func readConsole(_ input: String) async throws -> String {
        guard let command = Self.consoleRead(input) else { throw TransportError.prohibitedCommand }
        guard !busy else { throw DiagnosticError.sessionBusy }
        busy = true
        defer { busy = false }
        return try await request(command)
    }
}
