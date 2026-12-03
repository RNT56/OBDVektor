import SwiftUI
import ApexCore

struct VehicleProfilePage: View {
    @EnvironmentObject private var store: Workbench
    @State private var expandedECU: String?
    @State private var showsCatalog = false
    @State private var catalogFamily: VehicleLibraryFamily?

    private var hasIdentity: Bool {
        store.status.reachesModules || store.vinIdentification != nil ||
            store.vehicle.vin?.isEmpty == false ||
            !store.vehicle.information.isEmpty || !store.vehicle.ecuAddresses.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                WorkspaceHeaderLayout {
                    WorkspaceHeading(title: L10n.text("Vehicle profile"), subtitle: DeskCopy.text("vehicle.subtitle"), page: .vehicle)
                    if hasIdentity || store.selectedCatalogVehicle != nil {
                        Button(L10n.text("profile.choose", table: "VehicleLibrary")) { showsCatalog = true }
                            .buttonStyle(ControlSurface())
                    }
                }
                if !hasIdentity && store.selectedCatalogVehicle == nil {
                    WorkspaceFeature(title: L10n.text("profile.disconnected", table: "VehicleLibrary"),
                                     detail: L10n.text("profile.offlineDetail", table: "VehicleLibrary"),
                                     illustration: .identity) {
                        Button { store.showConnection = true } label: {
                            Label(L10n.text("hero.adapter", table: "VehicleLibrary"), systemImage: "cable.connector")
                        }.buttonStyle(ControlSurface(appearance: .solid)).disabled(store.status == .connecting)
                    }
                    WorkspaceRoute(title: L10n.text("profile.choose", table: "VehicleLibrary"), detail: DeskCopy.text("route.catalog"),
                                   symbol: AppPage.library.symbolName, tint: AppPage.library.tint) { showsCatalog = true }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    ResolvedVehicleHero(showDetails: false)
                    catalogReference
                }

                if hasIdentity {
                    VStack(alignment: .leading, spacing: 17) {
                        Label(L10n.text("Identification"), systemImage: "barcode.viewfinder")
                            .font(.system(size: 17, weight: .semibold))
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            Text(L10n.text("Vehicle identification number")).font(.system(size: 12)).foregroundStyle(Palette.muted)
                            Spacer()
                            VehicleVINDisplay(vin: store.vehicle.vin, fontSize: 13)
                        }
                        Divider()
                        identityField(L10n.text("Adapter"), store.vehicle.adapterName)
                        Divider()
                        identityField(L10n.text("Communication protocol"), store.vehicle.protocolName)
                        Divider()
                        identityField(L10n.text("Diagnostic source"), store.isReplay ? Cockpit.text("replay") : (store.vehicle.isDemo ? L10n.text("Simulated vehicle") : store.status.displayName))
                    }
                    .padding(22).instrumentPanel()

                    if !store.vehicle.information.isEmpty {
                        VStack(alignment: .leading, spacing: 15) {
                            Label(L10n.text("ECU identification and calibration"), systemImage: "memorychip")
                                .font(.system(size: 17, weight: .semibold))
                            ForEach(store.vehicle.information) { record in
                                Divider()
                                identityField(L10n.format("%@ · ECU %@", L10n.text(record.name), record.ecu), record.value, mono: true)
                            }
                        }
                        .padding(22).instrumentPanel()
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(L10n.text("Control modules")).font(.system(size: 17, weight: .semibold))
                            Spacer()
                            InstrumentCaption(L10n.format("%d responding", store.status == .ethernet ? (store.moduleScan?.modules.count ?? 0) : store.vehicle.ecuAddresses.count))
                        }
                        if store.status == .ethernet {
                            Text(DeskCopy.text("overview.ethernet.detail"))
                                .font(.system(size: 13)).foregroundStyle(Palette.muted)
                            Button { store.openModuleScan() } label: {
                                Label(DeskCopy.text("overview.ethernet.action"), systemImage: "point.3.connected.trianglepath.dotted")
                            }.buttonStyle(ControlSurface())
                        } else if store.vehicle.ecuAddresses.isEmpty {
                            Text(L10n.text("Connect a vehicle to discover its responding control modules."))
                                .font(.system(size: 13)).foregroundStyle(Palette.muted)
                        } else {
                            ForEach(store.vehicle.ecuAddresses, id: \.self) { ecu in
                                let readings = store.rawReadings.filter { $0.ecu == ecu }.sorted { $0.definition.id < $1.definition.id }
                                let isOpen = expandedECU == ecu
                                VStack(alignment: .leading, spacing: 0) {
                                    Button {
                                        expandedECU = isOpen ? nil : ecu
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "cpu").foregroundStyle(Palette.accent)
                                            Text(L10n.format("ECU %@", ecu)).font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            Spacer()
                                            Text(L10n.plural(readings.count, one: "1 measurement", other: "%d measurements"))
                                                .font(.system(size: 11)).foregroundStyle(Palette.muted)
                                            Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                                                .font(.system(size: 10)).foregroundStyle(Palette.muted)
                                        }
                                        .padding(13).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    if isOpen {
                                        if readings.isEmpty {
                                            Text(L10n.text("Awaiting measurements from this module."))
                                                .font(.system(size: 12)).foregroundStyle(Palette.muted)
                                                .padding([.horizontal, .bottom], 13)
                                        }
                                        ForEach(readings) { reading in
                                            HStack {
                                                Text(reading.definition.localizedName)
                                                Spacer()
                                                Text(measurementText(reading))
                                                    .monospacedDigit()
                                            }
                                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                                            .padding(.horizontal, 13).padding(.bottom, 9)
                                        }
                                    }
                                }.background(Palette.bg, in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                    .padding(22).instrumentPanel()
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 24)
            .frame(maxWidth: 1680)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showsCatalog) {
            VehicleLibrarySheet(initialQuery: store.selectedCatalogVehicle?.model ?? store.vinIdentification?.modelHint ?? "",
                               initialMake: store.selectedCatalogVehicle?.make ?? "").environmentObject(store)
        }
        .sheet(item: $catalogFamily) { family in
            VehicleLibraryDetailSheet(family: family, selectedID: store.selectedCatalogVehicle?.id).environmentObject(store)
        }
    }

    private var catalogReference: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label(L10n.text("profile.reference", table: "VehicleLibrary"), systemImage: "books.vertical")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if let profile = store.selectedCatalogVehicle {
                    Button(L10n.text("profile.inspect", table: "VehicleLibrary")) { inspect(profile) }
                        .buttonStyle(ControlSurface())
                }
            }
            if let profile = store.selectedCatalogVehicle {
                identityField(L10n.text("configuration.model", table: "VehicleLibrary"), profile.make + " " + profile.model)
                identityField(L10n.text("configuration.engine", table: "VehicleLibrary"), VehicleLibraryPresentation.value(profile.engine))
                identityField(L10n.text("detail.yearBasis", table: "VehicleLibrary"), profile.yearLabel)
                identityField(L10n.text("detail.source", table: "VehicleLibrary"), profile.sourceName)
                Text(L10n.text(store.selectedProfileOrigin == .manual ? "hero.manual" : store.selectedProfileOrigin == .demo ? "hero.simulated" : "hero.vin", table: "VehicleLibrary"))
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Palette.accent)
                VehicleFactoryReference(vehicle: profile)
            } else {
                Text(L10n.text("profile.unselected", table: "VehicleLibrary"))
                    .font(.system(size: 12)).foregroundStyle(Palette.muted)
                if let identity = store.vinIdentification?.matches.first, store.vinIdentification?.confidence == .exactModel {
                    Text([identity.make, identity.model, String(identity.year)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.accent)
                }
            }
        }.padding(22).instrumentPanel()
    }

    private func inspect(_ profile: CatalogVehicle) {
        Task {
            let records = await Task.detached(priority: .userInitiated) {
                let familyID = VehicleLibraryFamily.key(profile)
                return VehicleCatalog.shared.vehicles.filter { $0.make == profile.make && VehicleLibraryFamily.key($0) == familyID }
            }.value
            if !records.isEmpty { catalogFamily = VehicleLibraryFamily(records: records) }
        }
    }

    private func measurementText(_ reading: MetricReading) -> String {
        let metric = TelemetryMetric.allCases.first { $0.pid == reading.definition.id }
        let value = metric.map { store.displayNumber(reading.value, for: $0) } ?? reading.value
        let unit = metric.map { store.unit($0) } ?? L10n.text(reading.definition.unit)
        return "\(L10n.number(value, decimals: reading.definition.decimals)) \(unit)"
    }

    private func identityField(_ title: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.muted)
            Spacer()
            Text(L10n.text(value))
                .font(.system(size: 13, weight: .medium, design: mono ? .monospaced : .default))
                .multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
