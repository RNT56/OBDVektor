import ApexCore
import SwiftUI

private func vinText(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }

struct VehicleVINExplorerSheet: View {
    @EnvironmentObject private var store: Workbench
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var attributeFilter = ""
    @State private var identification: VINIdentification?
    @State private var loading = false
    @State private var lookupID = UUID()
    @State private var selectedFamily: VehicleLibraryFamily?
    @State private var showReferenceSearch = false
    @State private var referenceQuery = ""
    private var inputBinding: Binding<String> {
        Binding(get: { input }, set: { value in
            input = value
            lookupID = UUID()
            loading = false
            identification = nil
        })
    }

    private var candidateFamilies: [VehicleLibraryFamily] {
        guard let identification else { return [] }
        return Dictionary(grouping: identification.candidates, by: VehicleLibraryFamily.key)
            .values.filter { !$0.isEmpty }.map(VehicleLibraryFamily.init)
            .sorted { $0.id < $1.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                WorkspaceHeading(title: vinText("vin.title"), subtitle: vinText("vin.subtitle"),
                                 page: .library, symbol: "barcode.viewfinder")
                Spacer()
                SheetCloseButton(title: vinText("action.close")) { dismiss() }
            }
            HStack(spacing: 12) {
                Image(systemName: "barcode.viewfinder").foregroundStyle(Palette.muted)
                VehicleVINInput(vin: inputBinding, placeholder: vinText("vin.placeholder"))
                    .onSubmit(decode)
                Button(vinText("vin.decode"), action: decode).buttonStyle(ControlSurface(appearance: .solid))
                    .disabled(loading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(16).instrumentPanel()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    if loading {
                        ProgressView(vinText("vin.decoding")).frame(maxWidth: .infinity, minHeight: 230)
                    } else if let result = identification {
                        if result.isValid { identity(result) }
                        else {
                            ContentUnavailableView(vinText("vin.invalid"), systemImage: "barcode", description: Text(result.notes.first ?? vinText("vin.invalid.detail")))
                                .frame(maxWidth: .infinity, minHeight: 230)
                        }
                    } else {
                        ContentUnavailableView(vinText("vin.initial"), systemImage: "barcode.viewfinder", description: Text(vinText("vin.initial.detail")))
                            .frame(maxWidth: .infinity, minHeight: 230)
                    }
                }
            }
            HStack(alignment: .center) {
                Text(vinText("vin.observed")).font(.system(size: 10)).foregroundStyle(Palette.muted).frame(maxWidth: 560, alignment: .leading)
                Spacer()
                if let result = identification, result.isValid {
                    Button(diagnosticText("report.vin")) {
                        DiagnosticExports.save(store, filename: "vin_details.json") { try DiagnosticExports.vinData(result, hideVIN: store.hideVINByDefault) }
                    }.buttonStyle(ControlSurface())
                }
                Button(vinText("action.done")) { dismiss() }.buttonStyle(ControlSurface()).keyboardShortcut(.cancelAction)
            }
        }
        .padding(27).frame(width: 780, height: 660)
        .background(Palette.bg).foregroundStyle(Palette.text)
        .onAppear { if input.isEmpty { input = store.vehicle.vin ?? "" } }
        .onDisappear { lookupID = UUID() }
        .sheet(item: $selectedFamily) { VehicleLibraryDetailSheet(family: $0).environmentObject(store) }
        .sheet(isPresented: $showReferenceSearch) { VehicleLibrarySheet(initialQuery: referenceQuery).environmentObject(store) }
    }

    private func decode() {
        let vin = input.uppercased().filter { !$0.isWhitespace }
        input = vin
        let token = UUID()
        lookupID = token
        loading = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { VehicleCatalog.shared.identify(vin: vin) }.value
            guard lookupID == token else { return }
            identification = result
            loading = false
        }
    }

    private func identity(_ result: VINIdentification) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    VehicleVINDisplay(vin: result.vin, fontSize: 16)
                    Spacer()
                    Text(vinText(result.confidence == .exactModel ? "vin.exact" : result.confidence == .manufacturer ? "vin.partial" : "vin.unknown"))
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(result.confidence == .exactModel ? Palette.accent : Palette.muted)
                }
                row("vin.manufacturer", value: result.manufacturer)
                row("vin.country", value: result.country)
                row("vin.years", value: result.possibleYears.map(String.init).joined(separator: " / "))
                row("vin.checksum", value: result.checksum)
                if let hint = result.modelHint { Text(hint).font(.system(size: 22, weight: .medium)).tracking(-0.5).foregroundStyle(Palette.accent) }
            }.padding(20).instrumentPanel()
            if !result.matches.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(vinText("vin.matches")).font(.system(size: 14, weight: .medium))
                    TextField(diagnosticText("filter.vin"), text: $attributeFilter).textFieldStyle(.roundedBorder)
                    ForEach(result.matches) { match in
                        VStack(alignment: .leading, spacing: 6) {
                            Text([match.make, match.model, String(match.year)].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12, weight: .medium))
                            Text([match.engine, match.fuel, match.bodyStyle].compactMap { $0 }.filter { !$0.isEmpty }.map(VehicleLibraryPresentation.value).joined(separator: " · "))
                                .font(.system(size: 11)).foregroundStyle(Palette.muted)
                            if !match.metadata.isEmpty {
                                DisclosureGroup(vinText("vin.attributes")) {
                                    VStack(spacing: 9) {
                                        ForEach(match.metadata.keys.filter { attributeFilter.isEmpty || vinText($0).localizedStandardContains(attributeFilter) || (match.metadata[$0] ?? "").localizedStandardContains(attributeFilter) }.sorted(), id: \.self) { key in
                                            HStack(alignment: .top) {
                                                Text(vinText(key)).foregroundStyle(Palette.muted)
                                                Spacer(minLength: 20)
                                                Text(VehicleLibraryPresentation.value(match.metadata[key, default: ""])).multilineTextAlignment(.trailing).textSelection(.enabled)
                                            }.font(.system(size: 10))
                                        }
                                    }.padding(.top, 10)
                                }.font(.system(size: 11)).tint(Palette.accent).padding(.top, 6)
                            }
                        }.padding(.vertical, 5)
                    }
                }.padding(20).instrumentPanel()
            }
            VStack(alignment: .leading, spacing: 13) {
                Text(vinText("vin.candidates")).font(.system(size: 14, weight: .medium))
                if candidateFamilies.isEmpty {
                    Text(vinText("vin.noCandidates")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    if let model = result.modelHint {
                        Button(vinText("vin.searchReferences")) {
                            referenceQuery = [result.matches.first?.make, model,
                                result.possibleYears.count == 1 ? result.possibleYears.first.map(String.init) : nil]
                                .compactMap { $0 }.joined(separator: " ")
                            showReferenceSearch = true
                        }.buttonStyle(ControlSurface())
                    }
                } else {
                    if result.candidates.count > 1 {
                        Text(vinText("vin.chooseConfiguration")).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    ForEach(candidateFamilies) { family in
                        Button { selectedFamily = family } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("\(family.make) \(family.model)").font(.system(size: 13, weight: .medium))
                                    Text("\(family.yearLabel) · \(VehicleLibraryPresentation.variantCount(family.records.count))")
                                        .font(.system(size: 10)).foregroundStyle(Palette.muted)
                                }
                                Spacer()
                                Label(vinText("vin.choose"), systemImage: "arrow.up.right").font(.system(size: 11)).foregroundStyle(Palette.accent)
                            }.padding(14).background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(20).instrumentPanel()
            ForEach(result.notes, id: \.self) { Text($0).font(.system(size: 10)).foregroundStyle(Palette.muted) }
        }
    }

    private func row(_ key: String, value: String?) -> some View {
        HStack(alignment: .top) {
            Text(vinText(key)).font(.system(size: 11)).foregroundStyle(Palette.muted)
            Spacer(minLength: 20)
            Text(VehicleLibraryPresentation.value(value.flatMap { $0.isEmpty ? nil : $0 } ?? "—")).font(.system(size: 11, weight: .medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
