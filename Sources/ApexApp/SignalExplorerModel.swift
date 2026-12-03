import ApexCore
import Foundation

enum SignalExplorerStrings {
    static func text(_ key: String) -> String { L10n.text(key, table: "SignalExplorer") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
}

enum SignalCatalogScope: String, CaseIterable, Identifiable {
    case available, all, pinned
    var id: String { rawValue }
    var title: String { SignalExplorerStrings.text("scope." + rawValue) }
}

enum SignalSystem: String, CaseIterable, Identifiable {
    case powertrain, motion, thermal, fuel, air, emissions, electrical, diagnostics, raw
    var id: String { rawValue }
    var title: String { SignalExplorerStrings.text("system." + rawValue) }
    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    init(category: String?) {
        self = Self(rawValue: category?.lowercased() ?? "") ?? .raw
    }
}

struct SignalCatalogEntry: Identifiable, Hashable {
    let pid: UInt8
    var id: UInt8 { pid }
    var metric: TelemetryMetric? { TelemetryMetric(pid: pid) }
    var hex: String { String(format: "%02X", pid) }
    var system: SignalSystem { SignalSystem(category: metric?.definition.category) }
    var title: String { metric?.name ?? StandardPIDReference.byPID[pid]?.first?.name ?? SignalExplorerStrings.format("raw.name", hex) }

    func matches(_ query: String, sources: [String]) -> Bool {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let definition = metric?.definition
        let searchText = [
            title, definition?.name ?? "", definition?.unit ?? "", system.title,
            definition?.category ?? "", "PID " + hex, "0x" + hex, "01 " + hex,
            sources.map { "ECU " + $0 }.joined(separator: " ")
        ].joined(separator: " ")
        return tokens.allSatisfy { searchText.localizedStandardContains($0) }
    }
}

struct SignalCatalogFilter {
    var query = ""
    var scope = SignalCatalogScope.available
    var system: SignalSystem?
    var ecu: String?

    static func catalog(advertised: Set<UInt8>) -> [SignalCatalogEntry] {
        let known = Set(TelemetryMetric.allCases.map(\.pid))
        // Capability bitmaps remain in the parameter inspector.
        let raw = advertised.filter { $0 != 0 && $0 % 0x20 != 0 }
        return known.union(StandardPIDReference.byPID.keys).union(raw).sorted().map(SignalCatalogEntry.init(pid:))
    }

    func apply(to entries: [SignalCatalogEntry], advertised: Set<UInt8>,
               pinned: Set<UInt8>, sources: [String: Set<UInt8>]) -> [SignalCatalogEntry] {
        entries.filter { entry in
            let sourceIDs = sources.keys.filter { sources[$0]?.contains(entry.pid) == true }.sorted()
            let matchesSource = ecu.map { sourceIDs.contains($0) } ?? true
            let inScope: Bool
            switch scope {
            case .available: inScope = advertised.contains(entry.pid)
            case .all: inScope = true
            case .pinned: inScope = pinned.contains(entry.pid)
            }
            return inScope
                && (system == nil || entry.system == system)
                && matchesSource
                && entry.matches(query, sources: sourceIDs)
        }
        .sorted { lhs, rhs in
            if lhs.system != rhs.system { return lhs.system.order < rhs.system.order }
            return lhs.pid < rhs.pid
        }
    }
}

enum SignalAvailability: String {
    case measured, waiting, paused, hidden, unsupported, undiscovered, raw
    var title: String { SignalExplorerStrings.text("status." + rawValue) }

    static func resolve(connected: Bool, advertised: Bool, hasReading: Bool,
                        paused: Bool, hidden: Bool, decoded: Bool) -> SignalAvailability {
        guard connected else { return .undiscovered }
        guard advertised else { return .unsupported }
        guard decoded else { return .raw }
        if paused { return .paused }
        if hidden { return .hidden }
        return hasReading ? .measured : .waiting
    }
}
