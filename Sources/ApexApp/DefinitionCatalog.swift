import SwiftUI
import ApexCore

/// One definition pack as the user sees it, whether it is loaded or still on disk.
struct DefinitionListing: Identifiable, Equatable {
    let id: String
    let name: String
    let modules: Int
    /// Known without loading for on-demand packs.
    let values: Int?
    let verified: Bool
}

enum DefinitionMatcher {
    /// Lower-case letter and digit runs, with common make spellings folded together.
    static func tokens(_ text: String) -> [String] {
        let aliases = ["vw": "volkswagen", "mercedes": "mercedes", "benz": "mercedes", "chevy": "chevrolet", "vauxhall": "opel"]
        var result: [String] = []
        // Text in brackets is a qualifier such as "(E-GMP)" or "(Ph1)", not part of the model name.
        var depth = 0
        var current = ""
        func flush() {
            if !current.isEmpty { result.append(aliases[current] ?? current) }
            current = ""
        }
        for character in text.lowercased() {
            if character == "(" { depth += 1 } else if character == ")" { depth = max(0, depth - 1) }
            if depth == 0, character.isLetter || character.isNumber { current.append(character) } else { flush() }
        }
        flush()
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// 2 when a pack names this model, 1 when it names only the make, 0 otherwise. A pack name
    /// may list several models separated by "/"; every word of one of them must describe the vehicle.
    static func score(packName: String, make: String, model: String) -> Int {
        let makeTokens = Set(tokens(make))
        let vehicle = makeTokens.union(tokens(model))
        guard !makeTokens.isEmpty else { return 0 }
        var best = 0
        for alternative in packName.split(separator: "/") {
            let words = Set(tokens(String(alternative)))
            guard !words.isEmpty, words.isSubset(of: vehicle), !words.isDisjoint(with: makeTokens) else { continue }
            best = max(best, words.subtracting(makeTokens).isEmpty ? 1 : 2)
        }
        return best
    }

    static func suggestions(for vehicles: [(make: String, model: String)], among listings: [DefinitionListing], limit: Int = 6) -> [DefinitionListing] {
        var scored: [(listing: DefinitionListing, score: Int)] = []
        for listing in listings {
            let score = vehicles.map { DefinitionMatcher.score(packName: listing.name, make: $0.make, model: $0.model) }.max() ?? 0
            if score > 0 { scored.append((listing, score)) }
        }
        // Model-level packs first; a make-level pack is offered only when no model matched.
        let strongest = scored.map(\.score).max() ?? 0
        return scored.filter { $0.score == strongest }.sorted { ($0.listing.values ?? 0) > ($1.listing.values ?? 0) }.prefix(limit).map(\.listing)
    }

    static func search(_ listings: [DefinitionListing], query: String, enabled: (String) -> Bool, limit: Int = 30) -> (shown: [DefinitionListing], matches: Int) {
        let words = tokens(query)
        guard !words.isEmpty else { return (listings.filter { enabled($0.id) }, 0) }
        let found = listings.filter { listing in
            let text = (listing.name + " " + listing.id).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        return (Array(found.prefix(limit)), found.count)
    }
}

extension Workbench {
    /// Loaded packs followed by the on-demand packs that are still on disk.
    var definitionListings: [DefinitionListing] {
        let loaded = packLibrary.packs.map { pack in
            DefinitionListing(id: pack.id, name: pack.name, modules: pack.modules.count,
                              values: pack.modules.reduce(0) { $0 + ($1.parameters?.count ?? 0) }, verified: pack.verified)
        }
        let present = Set(loaded.map(\.id))
        return loaded + BrandPackLibrary.onDemandCatalog.filter { !present.contains($0.id) }.map {
            DefinitionListing(id: $0.id, name: $0.name, modules: $0.modules, values: $0.values, verified: false)
        }
    }

    /// The make and model candidates the app already holds for the connected vehicle.
    var identifiedVehicles: [(make: String, model: String)] {
        guard status == .live || status == .ethernet else { return [] }
        var result: [(String, String)] = []
        if let profile = selectedCatalogVehicle { result.append((profile.make, profile.model)) }
        for match in vinIdentification?.matches ?? [] {
            if let make = match.make { result.append((make, match.model ?? "")) }
        }
        return result
    }

    /// Packs that describe the connected vehicle and are not switched on yet.
    var suggestedDefinitions: [DefinitionListing] {
        var candidates = identifiedVehicles
        // The VIN's manufacturer also names packs directly, for vehicles the catalog does not know.
        var named: [DefinitionListing] = []
        if let vin = vehicle.vin {
            let listings = definitionListings
            for make in DiagnosticKnowledge.shared.manufacturers(forVIN: vin) {
                if candidates.isEmpty { candidates.append((make.name.components(separatedBy: ",").first ?? make.name, "")) }
                if identifiedVehicles.isEmpty {
                    named += (make.packs ?? []).compactMap { id in listings.first { $0.id == id } }
                }
            }
        }
        let matched = DefinitionMatcher.suggestions(for: candidates, among: definitionListings)
        var seen = Set<String>()
        return (matched + named).filter { !isPackEnabled($0.id) && seen.insert($0.id).inserted }.prefix(6).map { $0 }
    }
}

/// Offers the packs that match the connected vehicle. Nothing is switched on without a click.
struct VehicleDefinitionSuggestion: View {
    @EnvironmentObject private var store: Workbench

    var body: some View {
        let suggestions = store.suggestedDefinitions
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                InstrumentCaption(accessText("suggest.title"), tint: Palette.accent)
                ForEach(suggestions) { listing in
                    HStack(spacing: 10) {
                        Text(listing.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        if let values = listing.values {
                            Text(accessFormat("suggest.values", values)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 8)
                        Button(accessText("suggest.enable")) { store.setPack(listing.id, enabled: true) }.buttonStyle(ControlSurface())
                    }
                }
                Text(accessText("suggest.note")).font(.system(size: 10)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).instrumentPanel()
        }
    }
}

/// The definitions list in Settings: packs in use, and whatever a search finds among all of them.
struct DefinitionPackList: View {
    @EnvironmentObject private var store: Workbench
    @State private var query = ""

    var body: some View {
        let listings = store.definitionListings
        let result = DefinitionMatcher.search(listings, query: query, enabled: store.isPackEnabled)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted).accessibilityHidden(true)
                TextField(accessText("packs.search"), text: $query).textFieldStyle(.plain).font(.system(size: 12))
                    .accessibilityLabel(accessText("packs.search"))
            }
            .padding(8).background(Palette.bg, in: RoundedRectangle(cornerRadius: 7))
            ForEach(result.shown) { listing in
                HStack(spacing: 8) {
                    Toggle(listing.name, isOn: Binding(get: { store.isPackEnabled(listing.id) }, set: { store.setPack(listing.id, enabled: $0) }))
                        .toggleStyle(.switch).controlSize(.mini).font(.system(size: 12))
                    WorkspaceTag(text: accessText(listing.verified ? "tag.verified" : "tag.unverified"), color: listing.verified ? Palette.accent : Palette.amber)
                    Spacer()
                    Text(accessFormat("packs.modules", listing.modules)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                }
            }
            Text(accessFormat(query.isEmpty ? "packs.summary" : "packs.matches", query.isEmpty ? listings.count : result.matches))
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            if listings.contains(where: { $0.id.hasPrefix("obdb-") }) {
                Text(OBDbImport.credit).font(.system(size: 10)).foregroundStyle(Palette.muted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
