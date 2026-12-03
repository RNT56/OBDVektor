import ApexCore
import SwiftUI

private func libraryText(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }

/// Caps the number of columns to the actual fields and fills incomplete rows.
struct VehicleFilterLayout: Layout {
    var minimumWidth: CGFloat
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let ideal = max(minimumWidth, subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? minimumWidth)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal * CGFloat(subviews.count)
        let frames = frames(width: max(0, width), subviews: subviews)
        return CGSize(width: width, height: frames.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (index, frame) in frames(width: bounds.width, subviews: subviews).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        guard !subviews.isEmpty else { return [] }
        let columns = min(subviews.count, max(1, Int((width + spacing) / (minimumWidth + spacing))))
        var result: [CGRect] = []
        var y: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: columns) {
            let count = min(columns, subviews.count - start)
            let cellWidth = max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
            let height = (start..<(start + count)).map {
                subviews[$0].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height
            }.max() ?? 0
            for column in 0..<count {
                result.append(CGRect(x: CGFloat(column) * (cellWidth + spacing), y: y, width: cellWidth, height: height))
            }
            y += height + spacing
        }
        return result
    }
}

struct VehicleLibraryFamily: Identifiable, Sendable {
    let id: String
    let make: String
    let model: String
    let years: [Int]
    let records: [CatalogVehicle]
    let representative: CatalogVehicle

    init(records: [CatalogVehicle]) {
        let ordered = records.sorted { $0.year == $1.year ? $0.id < $1.id : $0.year > $1.year }
        representative = ordered[0]
        self.records = ordered
        make = representative.make
        model = VehicleLibrarySearch.familyModel(make: representative.make, model: representative.model)
        id = make + "|" + model
        years = Array(Set(records.map(\.year))).sorted()
    }
    static func key(_ vehicle: CatalogVehicle) -> String {
        vehicle.make + "|" + VehicleLibrarySearch.familyModel(make: vehicle.make, model: vehicle.model)
    }
    var yearLabel: String {
        guard let first = years.first, let last = years.last else { return "" }
        return first == last ? String(first) : "\(first)–\(last)"
    }
}

private struct PreparedVehicleLibrary: Sendable {
    let families: [VehicleLibraryFamily]
    let makes: [String]
    let years: [Int]
    let count: Int

    static let shared = Task.detached(priority: .userInitiated) { PreparedVehicleLibrary() }
    // Search indexing is intentionally independent of the first gallery presentation.
    // A canceled search may reuse the completed immutable index on its next attempt.
    static let searchIndex = Task.detached(priority: .userInitiated) { VehicleLibraryTextIndex() }

    private init() {
        let records = VehicleCatalog.shared.vehicles
        count = records.count
        let featured = ["Volkswagen|Phaeton", "Volkswagen|Golf", "BMW|3 Series", "Audi|A4",
                        "Škoda|Octavia", "Toyota|Corolla", "Renault|Clio", "Porsche|911",
                        "Ford|Mustang", "SEAT|Leon", "Peugeot|208", "Honda|Civic", "Tesla|Model 3"]
        let ranks = Dictionary(uniqueKeysWithValues: featured.enumerated().map { ($0.element, $0.offset) })
        var familyKeys: [String: String] = [:]
        families = Dictionary(grouping: records) { record in
            let raw = record.make + "|" + record.model
            if let key = familyKeys[raw] { return key }
            let key = VehicleLibraryFamily.key(record)
            familyKeys[raw] = key
            return key
        }
            .values.map(VehicleLibraryFamily.init)
            .sorted { lhs, rhs in
                let left = ranks[lhs.id, default: Int.max]
                let right = ranks[rhs.id, default: Int.max]
                if left != right { return left < right }
                return lhs.make == rhs.make ? lhs.model < rhs.model : lhs.make < rhs.make
            }
        makes = Array(Set(families.map(\.make))).sorted()
        years = Array(Set(records.map(\.year))).sorted(by: >)
    }

}

// Model names, engines and translated specifications repeat across model years.
// Search each distinct field once, then intersect its matching configuration IDs.
private struct VehicleLibraryTextIndex: Sendable {
    let recordsByField: [String: [String]]

    init() {
        var fields: [String: [String]] = [:]
        var normalized: [String: String] = [:]
        var models: [String: String] = [:]
        var translations: [String: String] = [:]
        func searchableValue(_ raw: String) -> String {
            if let cached = translations[raw] { return cached }
            let german = L10n.text(raw, table: "VehicleLibraryData", language: .german)
            let english = L10n.text(raw, table: "VehicleLibraryData", language: .english)
            let value = [raw, german, english].joined(separator: " ")
            translations[raw] = value
            return value
        }
        for record in VehicleCatalog.shared.vehicles {
            let key = record.make + "|" + record.model
            let model: String
            if let cached = models[key] { model = cached }
            else {
                model = [record.make, record.model, VehicleLibrarySearch.aliases(make: record.make, model: record.model)].joined(separator: " ")
                models[key] = model
            }
            let categories = [record.fuel, record.drive, record.transmission, record.bodyStyle].map(searchableValue)
            for raw in [model, String(record.year), record.engine] + categories where !raw.isEmpty {
                let field: String
                if let cached = normalized[raw] { field = cached }
                else {
                    field = VehicleLibrarySearch.normalize(raw)
                    normalized[raw] = field
                }
                fields[field, default: []].append(record.id)
            }
        }
        recordsByField = fields
    }

    func matchingIDs(_ terms: [String]) -> Set<String> {
        var result: Set<String>?
        for term in terms {
            var matches = Set<String>()
            for (field, ids) in recordsByField {
                if Task.isCancelled { return [] }
                if VehicleLibrarySearch.matches(term, in: field) { matches.formUnion(ids) }
            }
            if result == nil { result = matches }
            else { result?.formIntersection(matches) }
            if result?.isEmpty == true { return [] }
        }
        return result ?? []
    }
}

@MainActor
final class VehicleLibraryIndex: ObservableObject {
    @Published private(set) var families: [VehicleLibraryFamily] = []
    @Published private(set) var visible: [VehicleLibraryFamily] = []
    @Published private(set) var makes: [String] = []
    @Published private(set) var years: [Int] = []
    @Published private(set) var variantCount = 0
    @Published private(set) var loading = true
    @Published private(set) var matchingCount = 0
    @Published private(set) var matchingVariantCount = 0
    @Published private(set) var filtering = false
    private(set) var illustratedIDs: Set<String> = []
    private var filtered: [VehicleLibraryFamily] = []
    private var displayedCount = 90
    private var filterGeneration = 0
    private static let gallery = Task { @MainActor in
        let source = await PreparedVehicleLibrary.shared.value
        let illustrated = Set(source.families.compactMap { family -> String? in
            let hasArtwork = VehicleFamilyPhotoLibrary.shared.photograph(make: family.make, model: family.model) != nil ||
                VehicleArtworkDescriptor.resolve(family.representative).representedModel != nil
            return hasArtwork ? family.id : nil
        })
        let groups = Dictionary(grouping: source.families) { illustrated.contains($0.id) }
        return (source, illustrated, (groups[true] ?? []) + (groups[false] ?? []))
    }

    func load() async {
        guard loading else { return }
        let (source, illustrated, ordered) = await Self.gallery.value
        guard loading, !Task.isCancelled else { return }
        families = source.families
        illustratedIDs = illustrated
        makes = source.makes
        years = source.years
        variantCount = source.count
        filtered = ordered
        matchingCount = ordered.count
        matchingVariantCount = source.count
        visible = Array(ordered.prefix(displayedCount))
        loading = false
    }

    func filter(query: String, make: String, year: Int?, body: String) async {
        guard !loading else { return }
        filterGeneration += 1
        let generation = filterGeneration
        filtering = true
        defer { if generation == filterGeneration { filtering = false } }
        let tokens = VehicleLibrarySearch.normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.isEmpty, year == nil, body.isEmpty {
            publish(make.isEmpty ? families : families.filter { $0.make == make })
            return
        }
        let source = families
        let searchIndex = tokens.isEmpty ? nil : await PreparedVehicleLibrary.searchIndex.value
        guard !Task.isCancelled, generation == filterGeneration else { return }
        let worker = Task.detached(priority: .userInitiated) {
            let ids = searchIndex?.matchingIDs(tokens)
            var result: [VehicleLibraryFamily] = []
            for family in source {
                if Task.isCancelled { break }
                guard make.isEmpty || family.make == make else { continue }
                let records = family.records.filter { record in
                    guard year == nil || record.year == year else { return false }
                    guard body.isEmpty || VehicleArtworkDescriptor.normalizedBodyStyle(record) == body else { return false }
                    return ids?.contains(record.id) ?? true
                }
                if records.count == family.records.count { result.append(family) }
                else if !records.isEmpty { result.append(VehicleLibraryFamily(records: records)) }
            }
            return result
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, generation == filterGeneration else { return }
        publish(result)
    }

    private func publish(_ result: [VehicleLibraryFamily]) {
        let sections = Dictionary(grouping: result) { illustratedIDs.contains($0.id) }
        filtered = (sections[true] ?? []) + (sections[false] ?? [])
        matchingCount = result.count
        matchingVariantCount = result.reduce(0) { $0 + $1.records.count }
        displayedCount = 90
        visible = Array(filtered.prefix(displayedCount))
    }

    func showMore() {
        displayedCount += 90
        visible = Array(filtered.prefix(displayedCount))
    }
}

struct VehicleLibraryPage: View {
    @EnvironmentObject private var store: Workbench
    @StateObject private var index = VehicleLibraryIndex()
    @State private var query = ""
    @State private var make = ""
    @State private var year: Int?
    @State private var bodyStyle = ""
    @State private var selectedFamily: VehicleLibraryFamily?
    @State private var showVIN = false
    @State private var appliedFilter: Filter?
    @State private var submittedFilter: Filter?
    @FocusState private var searchFocused: Bool
    private let columns = [GridItem(.adaptive(minimum: 235, maximum: 380), spacing: 15)]
    private struct Filter: Equatable {
        let query: String
        let make: String
        let year: Int?
        let body: String
    }
    private var filter: Filter { Filter(query: query, make: make, year: year, body: bodyStyle) }
    private var updating: Bool { appliedFilter != filter || index.filtering }
    private var hasFilters: Bool { !query.isEmpty || !make.isEmpty || year != nil || !bodyStyle.isEmpty }

    init(initialQuery: String = "", initialMake: String = "") {
        _query = State(initialValue: initialQuery)
        _make = State(initialValue: initialMake)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                WorkspaceHeaderLayout {
                    WorkspaceHeading(title: libraryText("library.title"), subtitle: libraryText("library.subtitle"), page: .library)
                    Button { showVIN = true } label: { Label(libraryText("vin.action"), systemImage: "barcode.viewfinder") }
                        .buttonStyle(ControlSurface())
                }
                filters
                if index.loading || appliedFilter == nil {
                    ProgressView(libraryText("library.loading")).frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    HStack {
                        Text(L10n.format(index.matchingCount == 1 ? "library.countOne" : "library.count", table: "VehicleLibrary", index.matchingCount, index.matchingVariantCount))
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                        Spacer()
                        if updating {
                            ProgressView().controlSize(.mini)
                                .accessibilityLabel(libraryText("library.filtering"))
                            Text(libraryText("library.filtering"))
                                .font(.system(size: 10)).foregroundStyle(Palette.muted)
                        } else {
                            Text(libraryText("library.offline")).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(Palette.accent)
                        }
                    }
                    .frame(minHeight: 18)
                    if index.visible.isEmpty {
                        VStack(spacing: 15) {
                            ContentUnavailableView(libraryText("library.empty"), systemImage: "magnifyingglass", description: Text(libraryText("library.empty.detail")))
                            Button(libraryText("search.reset"), action: resetFilters).buttonStyle(ControlSurface())
                        }.frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        catalogResults
                            .disabled(updating)
                            .opacity(updating ? 0.6 : 1)
                        if index.visible.count < index.matchingCount {
                            Button(libraryText("library.more"), action: index.showMore).buttonStyle(ControlSurface()).frame(maxWidth: .infinity).padding(.top, 8)
                        }
                    }
                    Text(libraryText("library.coverage")).font(.system(size: 10)).foregroundStyle(Palette.muted).padding(.top, 7)
                }
            }
            .padding(27).frame(maxWidth: 1680).frame(maxWidth: .infinity)
        }
        .foregroundStyle(Palette.text)
        .task(id: filter) {
            let requested = filter
            if submittedFilter != requested { submittedFilter = nil }
            await index.load()
            guard !Task.isCancelled else { return }
            if let appliedFilter, appliedFilter.query != requested.query, !requested.query.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }
            if appliedFilter != nil || hasFilters {
                await index.filter(query: requested.query, make: requested.make, year: requested.year, body: requested.body)
            }
            guard !Task.isCancelled, filter == requested else { return }
            appliedFilter = requested
            if submittedFilter == requested {
                submittedFilter = nil
                if index.matchingCount == 1 { selectedFamily = index.visible.first }
            }
        }
        .sheet(item: $selectedFamily) { VehicleLibraryDetailSheet(family: $0).environmentObject(store) }
        .sheet(isPresented: $showVIN) { VehicleVINExplorerSheet().environmentObject(store) }
        .background {
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command).hidden()
        }
    }

    private var filters: some View {
        VStack(spacing: 14) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField(libraryText("library.search"), text: $query).textFieldStyle(.plain).font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit(openSingleMatch)
                if !query.isEmpty {
                    Button { query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted) }
                        .buttonStyle(.plain).help(libraryText("library.clear"))
                        .accessibilityLabel(libraryText("library.clear"))
                }
            }
            .searchFieldSurface(focused: searchFocused)
            VehicleFilterLayout(minimumWidth: 240) {
                VectorSelect(libraryText("library.make"), selection: $make,
                    options: [VectorOption("", libraryText("library.allMakes"))] + index.makes.map { VectorOption($0, $0) },
                    showsLabel: true, icon: "car.side", expands: true)
                VectorSelect(libraryText("library.year"), selection: $year,
                    options: [VectorOption(Optional<Int>.none, libraryText("library.allYears"))] + index.years.map { VectorOption(Optional($0), String($0)) },
                    showsLabel: true, icon: "calendar", expands: true)
                VectorSelect(libraryText("library.body"), selection: $bodyStyle,
                    options: [VectorOption("", libraryText("library.allBodies"))] + ["sedan", "suv", "wagon", "hatchback", "coupe", "convertible", "mpv", "pickup", "van", "passenger", "unknown"].map {
                        VectorOption($0, libraryText("body.\($0)"))
                    }, showsLabel: true, icon: "square.grid.2x2", expands: true)
            }
            if hasFilters {
                HStack {
                    Spacer()
                    Button(libraryText("search.reset"), action: resetFilters)
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.accent)
                }
            }

        }.padding(17).instrumentPanel()
    }
    private var catalogResults: some View {
        let sections = Dictionary(grouping: index.visible) { index.illustratedIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 18) {
            ForEach([true, false], id: \.self) { illustrated in
                if let families = sections[illustrated] {
                    if !illustrated {
                        InstrumentCaption(libraryText("library.index"))
                    }
                    LazyVGrid(columns: columns, spacing: illustrated ? 15 : 8) {
                        ForEach(families) { family in
                            VehicleFamilyCard(family: family, illustrated: illustrated) { selectedFamily = family }
                        }
                    }
                }
            }
        }
    }

    private func resetFilters() {
        query = ""
        make = ""
        year = nil
        bodyStyle = ""
        searchFocused = true
    }
    private func openSingleMatch() {
        if updating { submittedFilter = filter }
        else if index.matchingCount == 1 { selectedFamily = index.visible.first }
    }
}

private struct VehicleFamilyCard: View {
    @Environment(\.locale) private var locale
    let family: VehicleLibraryFamily
    let illustrated: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 0) {
            if illustrated {
                VehicleCatalogArtwork(vehicle: family.representative, familyMake: family.make, familyModel: family.model, prefersFamilyPhotograph: true)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit).clipped().onTapGesture(perform: action)
            }
            Button(action: action) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(family.make).font(.subheadline.weight(.semibold)).foregroundStyle(AppPage.library.tint)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(alignment: .firstTextBaseline) {
                        Text(family.model).font(.system(size: 21, weight: .semibold)).tracking(-0.55)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(minHeight: 26, alignment: .topLeading)
                        Spacer(minLength: 5)
                        Image(systemName: "arrow.up.right").font(.system(size: 10)).foregroundStyle(hovering ? Palette.accent : Palette.muted)
                    }
                    Divider()
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(family.yearLabel).monospacedDigit()
                        Spacer(minLength: 2)
                        Text(VehicleLibraryPresentation.variantCount(family.records.count)).multilineTextAlignment(.trailing)
                    }.font(.callout).foregroundStyle(Palette.muted)
                }
                .padding(17).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .background(Palette.panel).clipShape(RoundedRectangle(cornerRadius: 15))
        .instrumentPanel(15)
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(hovering ? AppPage.library.tint : .clear).allowsHitTesting(false) }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .foregroundStyle(Palette.text)
    }
}

struct VehicleLibrarySheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    var initialQuery = ""
    var initialMake = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(libraryText("action.done")) { dismiss() }.buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 27).padding(.top, 18)
            VehicleLibraryPage(initialQuery: initialQuery, initialMake: initialMake).environmentObject(store)
        }.frame(minWidth: 850, idealWidth: 1060, minHeight: 650).background(Palette.bg)
    }
}

