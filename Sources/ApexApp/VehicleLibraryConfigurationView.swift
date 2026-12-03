import ApexCore
import SwiftUI

private func configurationText(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }

struct VehicleLibraryDetailSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser: VehicleConfigurationBrowser
    @State private var compactTab = "configurations"
    @State private var showsComparison = false
    @FocusState private var searchFocused: Bool

    init(family: VehicleLibraryFamily, selectedID: String? = nil) {
        _browser = StateObject(wrappedValue: VehicleConfigurationBrowser(family: family, selectedID: selectedID))
        _compactTab = State(initialValue: selectedID == nil ? "configurations" : "details")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            header
            GeometryReader { geometry in
                if geometry.size.width >= 870 {
                    HStack(alignment: .top, spacing: 18) {
                        configurationBrowser.frame(width: 310)
                        focusedConfiguration
                    }
                } else {
                    VStack(spacing: 14) {
                        VectorSegments(configurationText("configuration.view"), selection: $compactTab, options: [
                            VectorOption("configurations", configurationText("configuration.list"), icon: "list.bullet"),
                            VectorOption("details", configurationText("configuration.details"), icon: "car.side")
                        ])
                        if compactTab == "configurations" { configurationBrowser }
                        else { focusedConfiguration }
                    }
                }
            }
            comparisonBar
            actions
        }
        .padding(24)
        .frame(minWidth: 740, idealWidth: 1020, maxWidth: 1160, minHeight: 610, idealHeight: 730, maxHeight: 850)
        .background(Palette.bg).foregroundStyle(Palette.text)
        .sheet(isPresented: $showsComparison) {
            if browser.comparison.count == 2 {
                VehicleConfigurationComparisonSheet(left: browser.comparison[0], right: browser.comparison[1])
            }
        }
        .background { Button("") { searchFocused = true; compactTab = "configurations" }.keyboardShortcut("f", modifiers: .command).hidden() }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                InstrumentCaption(browser.family.make, tint: Palette.accent)
                Text(browser.family.model).font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                Text(browser.family.yearLabel + " · " + VehicleLibraryPresentation.variantCount(browser.family.records.count))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
            }
            Spacer()
            Text(configurationText("detail.catalog")).font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted).padding(.top, 5)
            SheetCloseButton(title: configurationText("action.close")) { dismiss() }
        }
    }

    private var configurationBrowser: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField(configurationText("configuration.search"), text: $browser.query)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .onSubmit {
                        if browser.filtered.count == 1, let record = browser.filtered.first {
                            browser.select(record)
                            compactTab = "details"
                        }
                    }
            }.font(.callout).searchFieldSurface(focused: searchFocused)
            VehicleFilterLayout(minimumWidth: 220, spacing: 10) {
                if browser.variants.count > 1 && !browser.showsVariantChoices {
                    VectorSelect(configurationText("configuration.variant"), selection: $browser.variant,
                        options: [VectorOption("", configurationText("configuration.allVariants"))] + browser.variants.map { VectorOption($0, $0) },
                        showsLabel: true, icon: "car.side", expands: true)
                }
                yearFilter
                if browser.fuels.count > 1 || !browser.fuel.isEmpty { fuelFilter }
                if browser.bases.count > 1 { yearBasisFilter }
            }
            HStack {
                Text(browser.showsVariantChoices ? L10n.format("configuration.variantChoices", table: "VehicleLibrary", browser.variants.count) : VehicleLibraryPresentation.variantCount(browser.filtered.count)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                Spacer()
                Button(configurationText("search.reset"), action: browser.clearFilters).buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Palette.accent)
            }
            if browser.showsVariantChoices {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(browser.variants, id: \.self) { name in
                            Button { browser.variant = name } label: {
                                HStack(spacing: 10) {
                                    Text(name).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.leading)
                                    Spacer()
                                    Text(browser.variantYears(name)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Palette.accent)
                                }.padding(12).background(Palette.panel, in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            } else if browser.filtered.isEmpty {
                ContentUnavailableView(configurationText("configuration.empty"), systemImage: "line.3.horizontal.decrease", description: Text(configurationText("configuration.empty.detail")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(browser.filtered) { record in recordRow(record).id(record.id) }
                        }
                    }
                    .onChange(of: browser.selectedID) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
                    .onAppear { if let id = browser.selectedID { reader.scrollTo(id, anchor: .center) } }
                }
            }
        }
        .focusable()
        .onKeyPress(.downArrow) {
            guard !searchFocused, !browser.showsVariantChoices else { return .ignored }
            browser.moveSelection(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !searchFocused, !browser.showsVariantChoices else { return .ignored }
            browser.moveSelection(-1)
            return .handled
        }
        .onKeyPress(.return) {
            guard !searchFocused, browser.explicitlySelected else { return .ignored }
            compactTab = "details"
            return .handled
        }
    }

    private var yearFilter: some View {
        VStack(alignment: .leading, spacing: 6) {
            filterCaption("library.year")
            VectorSelect(configurationText("library.year"), selection: $browser.year,
                options: [VectorOption(Optional<Int>.none, configurationText("library.allYears"))] + browser.years.map { VectorOption(Optional($0), String($0)) },
                icon: "calendar", expands: true)
        }
    }

    private var fuelFilter: some View {
        VStack(alignment: .leading, spacing: 6) {
            filterCaption("detail.fuel")
            VectorSelect(configurationText("detail.fuel"), selection: $browser.fuel,
                options: [VectorOption("", configurationText("configuration.allFuels"))] + browser.fuels.map { VectorOption($0, VehicleLibraryPresentation.value($0)) },
                icon: "fuelpump", expands: true)
        }
    }

    private var yearBasisFilter: some View {
        VStack(alignment: .leading, spacing: 6) {
            filterCaption("detail.yearBasis")
            VectorSelect(configurationText("detail.yearBasis"), selection: $browser.basis,
                options: [VectorOption(Optional<CatalogYearBasis>.none, configurationText("configuration.allSources"))] + browser.bases.map { VectorOption(Optional($0), $0.label) },
                icon: "books.vertical", expands: true)
        }
    }

    private func filterCaption(_ key: String) -> some View {
        Text(configurationText(key)).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
            .padding(.leading, 2).accessibilityHidden(true)
    }

    private func recordRow(_ record: CatalogVehicle) -> some View {
        let focused = browser.selected?.id == record.id
        let comparing = browser.comparisonIDs.contains(record.id)
        return HStack(alignment: .top, spacing: 5) {
            Button {
                browser.select(record)
                compactTab = "details"
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    if record.model != browser.family.model {
                        Text(record.model).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.accent)
                    }
                    Text(VehicleLibraryPresentation.value(record.engine.isEmpty ? record.model : record.engine))
                        .font(.system(size: 12, weight: .medium)).multilineTextAlignment(.leading)
                    Text([record.fuel, record.transmission, record.drive].filter { !$0.isEmpty }.map(VehicleLibraryPresentation.value).joined(separator: " · "))
                        .font(.system(size: 10)).foregroundStyle(Palette.muted).multilineTextAlignment(.leading)
                    Text(record.yearLabel + " · " + record.sourceName)
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(Palette.muted).multilineTextAlignment(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { browser.toggleComparison(record) } label: {
                Image(systemName: comparing ? "checkmark.square.fill" : "square").font(.system(size: 15))
                    .foregroundStyle(comparing ? Palette.accent : Palette.muted).frame(width: 30, height: 36)
            }
            .buttonStyle(.plain).padding(.top, 4)
            .disabled(!comparing && browser.comparisonIDs.count == 2)
            .help(configurationText(comparing ? "compare.remove" : "compare.add"))
            .accessibilityLabel(configurationText(comparing ? "compare.remove" : "compare.add") + " " + record.model + " " + record.engine + " " + record.yearLabel)
        }
        .background(focused ? Palette.selectionWash.opacity(0.055) : Palette.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? Palette.selectionWash.opacity(0.5) : Palette.line) }
    }

    @ViewBuilder private var focusedConfiguration: some View {
        if browser.showsVariantChoices {
            VStack(alignment: .leading, spacing: 16) {
                if VehicleFamilyPhotoLibrary.shared.photograph(make: browser.family.make, model: browser.family.model) != nil ||
                    VehicleArtworkDescriptor.resolve(browser.family.representative).representedModel != nil {
                    VehicleCatalogArtwork(vehicle: browser.family.representative, familyMake: browser.family.make,
                                          familyModel: browser.family.model, prefersFamilyPhotograph: true)
                        .frame(maxWidth: .infinity, maxHeight: 305).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                Label(configurationText("configuration.pickVariant"), systemImage: "list.bullet.indent")
                    .font(.system(size: 13)).foregroundStyle(Palette.muted)
                VStack(spacing: 10) {
                    detailRow("library.year", value: browser.family.yearLabel)
                    detailRow("detail.fuel", value: browser.fuels.map(VehicleLibraryPresentation.value).joined(separator: ", "))
                    detailRow("detail.source", value: Set(browser.family.records.map(\.sourceName)).sorted().joined(separator: ", "))
                }.padding(14).instrumentPanel()
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else if let record = browser.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VehicleCatalogArtwork(vehicle: record, familyMake: browser.family.make, familyModel: browser.family.model)
                        .frame(height: 168).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 8) {
                        InstrumentCaption(configurationText(browser.explicitlySelected ? "configuration.selected" : "configuration.preview"), tint: Palette.accent)
                        Text(record.model).font(.system(size: 20, weight: .medium)).tracking(-0.5)
                        Text(VehicleLibraryPresentation.value(record.engine)).font(.system(size: 12)).foregroundStyle(Palette.muted)
                        if !browser.explicitlySelected {
                            Text(configurationText("configuration.choose")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                        }
                    }
                    VehicleFactoryReference(vehicle: record)
                    VStack(spacing: 12) {
                        detailRow("detail.yearBasis", value: record.yearLabel)
                        if let date = record.referenceDate { detailRow("detail.referenceDate", value: date) }
                        detailRow("detail.fuel", value: VehicleLibraryPresentation.value(record.fuel))
                        detailRow("configuration.transmission", value: VehicleLibraryPresentation.value(record.transmission))
                        detailRow("configuration.drive", value: VehicleLibraryPresentation.value(record.drive))
                        detailRow("detail.body", value: VehicleLibraryPresentation.value(record.bodyStyle))
                        if let generation = record.generation { detailRow("detail.generation", value: generation) }
                        detailRow("detail.source", value: record.sourceName)
                        if let url = URL(string: record.source), url.scheme == "https" {
                            Link(configurationText("detail.viewSource"), destination: url).font(.system(size: 11)).foregroundStyle(Palette.accent).frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }.padding(17).instrumentPanel()
                    DisclosureGroup(configurationText("configuration.sourceDetails")) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(record.id).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                            ForEach(record.qualifiers, id: \.self) {
                                Text(VehicleLibraryPresentation.value($0)).font(.system(size: 11)).foregroundStyle(Palette.muted)
                            }
                        }.padding(.top, 10)
                    }.font(.system(size: 11)).tint(Palette.accent)
                }.padding(.trailing, 3)
            }
        } else {
            ContentUnavailableView(configurationText("configuration.empty"), systemImage: "car.side", description: Text(configurationText("configuration.empty.detail")))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var comparisonBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(configurationText("compare.title"), systemImage: "rectangle.split.2x1")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.text)
                Spacer(minLength: 4)
                Text("\(browser.comparisonIDs.count) / 2").font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.muted)
                Button(configurationText("compare.action")) { showsComparison = true }
                    .buttonStyle(ControlSurface()).disabled(browser.comparisonIDs.count != 2)
            }
            if !browser.comparison.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    ForEach(browser.comparison) { record in comparisonChip(record) }
                }
            }
        }.padding(12).instrumentPanel()
    }

    private func comparisonChip(_ record: CatalogVehicle) -> some View {
        let engineLabel = VehicleLibraryPresentation.value(record.engine)
        let sourceLabel = record.yearLabel + " · " + record.sourceName
        let removeLabel = configurationText("compare.remove")
        let context = [removeLabel, record.engine, record.yearLabel, record.id].joined(separator: " · ")
        return Button { browser.toggleComparison(record) } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(engineLabel).font(.system(size: 11, weight: .medium)).lineLimit(2)
                    Text(sourceLabel).font(.system(size: 9)).foregroundStyle(Palette.muted).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "xmark").font(.system(size: 9)).foregroundStyle(Palette.muted).padding(.top, 2)
            }.padding(10).background(Palette.bg, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(context).accessibilityLabel(context)
    }

    private var actions: some View {
        HStack {
            if !browser.showsVariantChoices, let record = browser.selected {
                Spacer()
                Button(configurationText("detail.use")) { store.useCatalogProfile(record); store.selectedPage = .vehicle; dismiss() }
                    .buttonStyle(ControlSurface(appearance: .solid)).disabled(!browser.explicitlySelected || store.status != .live)
            }
        }
    }

    private func detailRow(_ key: String, value: String) -> some View {
        HStack(alignment: .top) {
            Text(configurationText(key)).font(.system(size: 11)).foregroundStyle(Palette.muted)
            Spacer(minLength: 15)
            Text(value.isEmpty ? "—" : value).font(.system(size: 11, weight: .medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
