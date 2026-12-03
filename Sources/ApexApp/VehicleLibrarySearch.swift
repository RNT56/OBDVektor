import ApexCore
import Combine
import Foundation

enum VehicleLibrarySearch {
    static func matches(_ terms: [String], in text: String) -> Bool {
        terms.allSatisfy { matches($0, in: text) }
    }

    static func matches(_ term: String, in text: String) -> Bool {
        guard text.contains(term) else { return false }
        if term == "mb" || term == "vw" || (term.count == 1 && term.first?.isLetter == true) {
            return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(Substring(term))
        }
        return true
    }

    static func normalize(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        guard folded.contains("er") else { return folded }
        return folded.replacingOccurrences(of: "([1-8])\\s+er\\b", with: "$1er", options: .regularExpression)
    }

    private struct FamilyEntry: Decodable {
        let make: String
        let model: String
        let aliases: [String]?
    }

    private static let familyNames: [String: String] = {
        guard let url = Bundle.module.url(forResource: "VehicleModelFamilies", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([FamilyEntry].self, from: data) else { return [:] }
        var names: [String: String] = [:]
        var conflicts = Set<String>()
        for entry in entries {
            for label in [entry.model] + (entry.aliases ?? []) {
                let key = familyLookupKey(make: entry.make, model: label)
                if let previous = names[key], previous != entry.model { conflicts.insert(key) }
                names[key] = entry.model
            }
        }
        for conflict in conflicts { names.removeValue(forKey: conflict) }
        return names
    }()

    private static func familyLookupKey(make: String, model: String) -> String {
        (make + "|" + model).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    // Collapse drive suffixes only when the catalog contains the base or a sibling drive.
    private static let driveFamilies: [String: String] = {
        var models: [String: Set<String>] = [:]
        for record in VehicleCatalog.shared.vehicles { models[record.make, default: []].insert(record.model) }
        let suffixes: Set<Substring> = ["2WD", "4WD", "AWD", "FWD", "RWD"]
        var result: [String: String] = [:]
        for (make, labels) in models {
            var siblings: [String: [String]] = [:]
            for label in labels {
                guard let space = label.lastIndex(of: " "), suffixes.contains(label[label.index(after: space)...]) else { continue }
                siblings[String(label[..<space]), default: []].append(label)
            }
            for (base, labelsWithDrive) in siblings where labels.contains(base) || labelsWithDrive.count > 1 {
                let name = familyNames[familyLookupKey(make: make, model: base)] ?? base
                for label in labelsWithDrive { result[familyLookupKey(make: make, model: label)] = name }
            }
        }
        return result
    }()

    static func familyModel(make: String, model: String) -> String {
        let key = familyLookupKey(make: make, model: model)
        if let name = familyNames[key] ?? driveFamilies[key] { return name }
        guard make == "BMW" || make == "Mercedes-Benz" else { return model }
        let name = normalize(model)
        if make == "BMW" {
            if name.range(of: "^serie [1-8]$", options: .regularExpression) != nil, let series = name.last { return "\(series) Series" }
            if let series = name.first, ("1"..."8").contains(String(series)),
               name.range(of: "^[1-8](?: series|er|[0-9]{2})", options: .regularExpression) != nil {
                return "\(series) Series"
            }
        }
        if make == "Mercedes-Benz", name.hasPrefix("classe "),
           let group = name.split(separator: " ").last, ["a", "b", "c", "e", "s", "g", "v", "cla", "cls", "sl", "slk", "gla"].contains(String(group)) {
            return group.uppercased() + "-Class"
        }
        if make == "Mercedes-Benz",
           let range = name.range(of: "^(?:gla|glb|glc|gle|gls|glk|cla|cle|cls|slk|slc|sl|c|e|s|a|b|g|v)(?= ?[0-9]| ?class| ?klasse)", options: .regularExpression) {
            return name[range].uppercased() + "-Class"
        }
        return model
    }

    static func aliases(make: String, model: String) -> String {
        let family = familyModel(make: make, model: model)
        var terms = [family]
        if make == "Volkswagen" { terms += ["VW"] }
        if make == "Mercedes-Benz" { terms += ["Mercedes Benz", "MercedesBenz", "MB"] }
        if make == "BMW", let number = family.first, family.hasSuffix(" Series") {
            terms += ["\(number)er", "\(number)er Reihe", "\(number) series", "\(number)-series", "BMW\(number)er"]
        }
        if make == "BMW", model.range(of: "^M[1-8](?:$| )", options: .regularExpression) != nil,
           let number = model.dropFirst().first {
            terms += ["\(number)er", "\(number) Series"]
        }
        if make == "Mercedes-Benz", family.hasSuffix("-Class") {
            let name = String(family.dropLast(6))
            terms += ["\(name) Klasse", "\(name)Class", "\(name)-Klasse"]
        }
        return terms.joined(separator: " ")
    }
}

@MainActor
final class VehicleConfigurationBrowser: ObservableObject {
    let family: VehicleLibraryFamily
    @Published var query = "" { didSet { rebuild() } }
    @Published var variant = "" {
        didSet {
            if let year, !years.contains(year) { self.year = nil }
            else { reconcileFuel() }
        }
    }
    @Published var year: Int? { didSet { reconcileFuel() } }
    @Published var fuel = "" { didSet { reconcileBasis() } }
    @Published var basis: CatalogYearBasis? { didSet { rebuild() } }
    @Published private(set) var filtered: [CatalogVehicle] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var explicitlySelected = false
    @Published private(set) var comparisonIDs: [String] = []
    let variants: [String]
    private let recordsByVariant: [String: [CatalogVehicle]]
    private let keywords: [String: String]

    init(family: VehicleLibraryFamily, selectedID: String? = nil) {
        self.family = family
        let record = selectedID.flatMap { id in family.records.first { $0.id == id } }
        func displayVariant(_ model: String) -> String {
            model.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .replacingOccurrences(of: "Perf Pack", with: "Performance Pack", options: .caseInsensitive)
        }
        let grouped = Dictionary(grouping: family.records) { displayVariant($0.model) }
        recordsByVariant = grouped
        variants = grouped.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.year = record?.year ?? (grouped.count == 1 ? family.representative.year : nil)
        if let record { self.variant = displayVariant(record.model) }
        self.selectedID = record?.id
        self.explicitlySelected = record != nil
        self.keywords = Dictionary(uniqueKeysWithValues: family.records.map { record in
            (record.id, VehicleLibrarySearch.normalize([record.model, displayVariant(record.model), String(record.year), record.engine, record.fuel,
                L10n.text(record.fuel, table: "VehicleLibraryData", language: .german), record.transmission,
                L10n.text(record.transmission, table: "VehicleLibraryData", language: .german), record.drive, record.sourceName,
                record.generation ?? "", record.id].joined(separator: " ")))
        })
        rebuild(preserving: record?.id)
    }

    var selected: CatalogVehicle? { filtered.first { $0.id == selectedID } ?? filtered.first }
    var showsVariantChoices: Bool {
        variants.count > 1 && variant.isEmpty && year == nil && fuel.isEmpty && basis == nil &&
            query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !explicitlySelected
    }
    func variantYears(_ name: String) -> String {
        guard let records = recordsByVariant[name], let latest = records.first?.year, let earliest = records.last?.year else { return "" }
        return earliest == latest ? String(latest) : "\(earliest)–\(latest)"
    }
    private var variantRecords: [CatalogVehicle] { variant.isEmpty ? family.records : recordsByVariant[variant] ?? [] }
    var years: [Int] { Array(Set(variantRecords.map(\.year))).sorted(by: >) }
    private var yearRecords: [CatalogVehicle] { variantRecords.filter { year == nil || $0.year == year } }
    var fuels: [String] { Array(Set(yearRecords.map(\.fuel).filter { !$0.isEmpty })).sorted() }
    var bases: [CatalogYearBasis] { CatalogYearBasis.allCases.filter { basis in yearRecords.contains { $0.yearBasis == basis && (fuel.isEmpty || $0.fuel == fuel) } } }
    var comparison: [CatalogVehicle] { comparisonIDs.compactMap { id in family.records.first { $0.id == id } } }

    func select(_ record: CatalogVehicle) {
        guard filtered.contains(where: { $0.id == record.id }) else { return }
        selectedID = record.id
        explicitlySelected = true
    }

    func moveSelection(_ offset: Int) {
        guard !filtered.isEmpty else { return }
        let current = explicitlySelected ? filtered.firstIndex(where: { $0.id == selectedID }) : nil
        let index = current.map { min(max($0 + offset, 0), filtered.count - 1) } ?? (offset > 0 ? 0 : filtered.count - 1)
        select(filtered[index])
    }

    func toggleComparison(_ record: CatalogVehicle) {
        guard family.records.contains(where: { $0.id == record.id }) else { return }
        if comparisonIDs.contains(record.id) { comparisonIDs.removeAll { $0 == record.id } }
        else if comparisonIDs.count < 2 { comparisonIDs.append(record.id) }
    }

    private func reconcileFuel() {
        if !fuel.isEmpty, !fuels.contains(fuel) { fuel = "" }
        else { reconcileBasis() }
    }

    private func reconcileBasis() {
        if let basis, !bases.contains(basis) { self.basis = nil }
        else { rebuild() }
    }

    func clearFilters() {
        explicitlySelected = false
        query = ""
        variant = ""
        year = nil
        fuel = ""
        basis = nil
    }

    private func rebuild(preserving initialID: String? = nil) {
        let terms = VehicleLibrarySearch.normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        filtered = variantRecords.filter { record in
            (year == nil || record.year == year) && (fuel.isEmpty || record.fuel == fuel) &&
            (basis == nil || record.yearBasis == basis) && VehicleLibrarySearch.matches(terms, in: keywords[record.id, default: ""])
        }
        let wanted = initialID ?? (explicitlySelected ? selectedID : nil)
        let retained = wanted.flatMap { id in filtered.first { $0.id == id }?.id }
        selectedID = retained ?? filtered.first?.id
        explicitlySelected = retained != nil
    }
}
