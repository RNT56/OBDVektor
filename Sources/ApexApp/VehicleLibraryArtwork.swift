import AppKit
import ApexCore
import SwiftUI

private func vehicleText(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }

struct VehicleArtworkDescriptor: Equatable {
    let resource: String
    let labelKey: String
    let representedModel: String?
    let reference: String?

    static func resolve(_ vehicle: CatalogVehicle?, bodyStyle: String? = nil, identity: VINDecodedVehicle? = nil) -> VehicleArtworkDescriptor {
        let make = (vehicle?.make ?? identity?.make ?? "").lowercased()
        let model = (vehicle?.model ?? identity?.model ?? "").lowercased()
        let style = normalizedBodyStyle(vehicle, source: bodyStyle ?? identity?.bodyStyle)
        if let year = vehicle?.year ?? identity?.year {
            if make.contains("volkswagen"), model.contains("phaeton") {
                let facelift = year >= 2010
                return .init(resource: facelift ? "vehicle-phaeton-facelift" : "vehicle-phaeton-early", labelKey: "art.model", representedModel: "Volkswagen Phaeton · \(facelift ? "2010–2016" : "2002–2009")", reference: "https://www.volkswagen-newsroom.com/en/phaeton-20022016-19707")
            }
            if make == "porsche", model.contains("911"), !model.contains("cabriolet"), !model.contains("targa"), style != "convertible", (2020...2024).contains(year) {
                return .init(resource: "carrera", labelKey: "art.model", representedModel: "Porsche 911 · 992", reference: nil)
            }
            if make.contains("volkswagen"), ["golf", "e-golf"].contains(model), (2015...2021).contains(year) {
                return .init(resource: "vehicle-golf-mk7", labelKey: "art.model", representedModel: "Volkswagen Golf · Mk7", reference: nil)
            }
        }
        return .init(resource: "vehicle-body-\(style)", labelKey: "art.body.\(style)", representedModel: nil, reference: nil)
    }

    static func normalizedBodyStyle(_ vehicle: CatalogVehicle?, source: String? = nil) -> String {
        let style = (source ?? vehicle?.bodyStyle ?? "").lowercased()
        let model = vehicle?.model.lowercased() ?? ""
        if vehicle?.make.lowercased().contains("volkswagen") == true, model.contains("phaeton") { return "sedan" }
        if style.contains("pickup") || style.contains("pick-up") { return "pickup" }
        if style == "ts terrains/chemins" { return "suv" }
        if style == "break" { return "wagon" }
        if style.contains("monospace") || style.contains("combispace") || style.contains("minispace") { return "mpv" }
        if style == "minibus" { return "van" }
        if style.contains("sport utility") || style.contains("suv") { return "suv" }
        if style.contains("wagon") || style.contains("estate") { return "wagon" }
        if style.contains("minivan") || style.contains("mpv") { return "mpv" }
        if style.contains("van") { return "van" }
        if style.contains("convertible") || style.contains("cabriolet") || model.contains("cabriolet") || model.contains("convertible") || model.contains("roadster") { return "convertible" }
        if style.contains("hatchback") || style.contains("liftback") { return "hatchback" }
        if style.contains("coupe") || model.contains("coupe") { return "coupe" }
        if style.contains("sedan") || style.contains("saloon") { return "sedan" }
        if style.contains("cars") || style.contains("passenger car") || style.contains("seater") || style == "berline" { return "passenger" }
        return "unknown"
    }
}

@MainActor
private final class VehicleImageCache {
    static let shared = VehicleImageCache()
    private let images = NSCache<NSString, NSImage>()
    func image(_ resource: String) -> NSImage? {
        if let existing = images.object(forKey: resource as NSString) { return existing }
        let name = ["vehicle-body-passenger", "vehicle-body-unknown"].contains(resource) ? "vehicle-body-sedan" : resource
        guard let url = Bundle.module.url(forResource: name, withExtension: "jpg"), let image = NSImage(contentsOf: url) else { return nil }
        images.setObject(image, forKey: resource as NSString)
        return image
    }
}

struct VehicleCatalogArtwork: View {
    @Environment(\.locale) private var locale
    let vehicle: CatalogVehicle?
    var bodyStyle: String? = nil
    var identity: VINDecodedVehicle? = nil
    var familyMake: String? = nil
    var familyModel: String? = nil
    var imageScale: CGFloat = 1
    var prefersFamilyPhotograph = false
    var showsProvenance = true
    @State private var showProvenance = false

    private var descriptor: VehicleArtworkDescriptor { .resolve(vehicle, bodyStyle: bodyStyle, identity: identity) }
    private var familyPhotograph: VehicleFamilyPhotoRecord? {
        guard prefersFamilyPhotograph || descriptor.representedModel == nil,
              let make = familyMake ?? vehicle?.make ?? identity?.make, let model = familyModel ?? vehicle?.model ?? identity?.model,
              let photograph = VehicleFamilyPhotoLibrary.shared.photograph(make: make, model: model),
              VehicleFamilyPhotoLibrary.shared.image(for: photograph) != nil else { return nil }
        return photograph
    }

    var body: some View {
        let _ = locale
        let photograph = familyPhotograph
        ZStack(alignment: .bottomTrailing) {
            Color(white: 0.07)
            if let photograph {
                VehicleFamilyPhotoArtwork(photograph: photograph, showsProvenance: showsProvenance)
            } else if let image = VehicleImageCache.shared.image(descriptor.resource) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .mask { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.02), .init(color: .black, location: 0.98), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing) }
                    .scaleEffect(imageScale)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "car.side").font(.system(size: 65, weight: .ultraLight))
                    .foregroundStyle(Palette.muted.opacity(0.35)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showsProvenance && photograph == nil {
                Button { showProvenance = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").font(.caption2)
                        Text(vehicleText(descriptor.labelKey)).font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.black.opacity(0.76), in: Capsule())
                }
                .buttonStyle(.plain).padding(10)
                .popover(isPresented: $showProvenance, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(vehicleText(descriptor.labelKey)).font(.system(size: 14, weight: .semibold))
                        Text(vehicleText(descriptor.representedModel == nil ? "art.body.description" : "art.model.description"))
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                        if let model = descriptor.representedModel { Text(model).font(.system(size: 11, design: .monospaced)) }
                        if let reference = descriptor.reference, let url = URL(string: reference) {
                            Link(vehicleText("art.reference"), destination: url).font(.system(size: 12)).foregroundStyle(Palette.accent)
                        }
                    }.padding(20).frame(width: 290).background(Palette.panel).foregroundStyle(Palette.text)
                }
            }
        }
    }
}

struct ResolvedVehicleHero: View {
    @EnvironmentObject private var store: Workbench
    let showDetails: Bool
    var compact = false
    private var profile: CatalogVehicle? { store.selectedCatalogVehicle }
    private var vinFamily: VINDecodedVehicle? {
        guard profile == nil, store.vinIdentification?.confidence == .exactModel else { return nil }
        return store.vinIdentification?.matches.first
    }
    private var connected: Bool { store.status.reachesModules }
    private var title: String {
        profile?.model ?? (store.status == .ethernet ? store.status.displayName : (connected ? store.vehicle.localizedName : vehicleText("hero.connect")))
    }
    private var subtitle: String {
        VehicleLibraryPresentation.value(profile?.engine ?? (store.status == .ethernet ? store.statusMessage : (connected ? store.vehicle.localizedSubtitle : store.statusMessage)))
    }
    private var eyebrow: String {
        if let profile { return "\(profile.make)  /  \(profile.yearLabel)" }
        if let match = vinFamily { return [match.make, String(match.year)].compactMap { $0 }.joined(separator: "  /  ") }
        return vehicleText("hero.vehicle")
    }
    private var identityLabel: String {
        if store.isReplay { return vehicleText("hero.replay") }
        if store.vehicle.isDemo { return vehicleText("hero.simulated") }
        if store.status == .ethernet { return store.status.displayName }
        if profile != nil { return vehicleText(store.selectedProfileOrigin == .manual ? "hero.manual" : "hero.vin") }
        if vinFamily != nil { return vehicleText("hero.vinFamily") }
        return vehicleText(connected ? "hero.observed" : "hero.offline")
    }

    var body: some View {
        GeometryReader { proxy in
            let showSpecifications = compact && proxy.size.width >= 780 && profile != nil
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentCaption(eyebrow, tint: Palette.accent)
                    Text(title)
                        .font(.system(size: proxy.size.width > 880 ? 37 : 30, weight: .semibold))
                        .tracking(-0.9).lineLimit(2).minimumScaleFactor(0.82)
                        .accessibilityAddTraits(.isHeader)
                    if !showSpecifications {
                        Text(subtitle).font(.body).foregroundStyle(Palette.muted).lineLimit(2)
                    }
                    if !showSpecifications, let profile {
                        Text([profile.generation, profile.drive.isEmpty ? nil : VehicleLibraryPresentation.value(profile.drive)]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if showDetails {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { profileActions }
                            VStack(alignment: .leading, spacing: 5) { profileActions }
                        }
                    }
                }
                .padding(compact ? 16 : 20)
                .frame(maxWidth: .infinity, alignment: .leading)

                if showSpecifications, let profile {
                    Divider().frame(height: 75)
                    VStack(alignment: .leading, spacing: 10) {
                        spec(vehicleText("configuration.engine"), value: subtitle)
                        if !profile.drive.isEmpty {
                            spec(vehicleText("configuration.drive"), value: VehicleLibraryPresentation.value(profile.drive))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(width: min(proxy.size.width * 0.29, 300), alignment: .leading)
                }

                VehicleCatalogArtwork(vehicle: profile, identity: vinFamily, prefersFamilyPhotograph: true)
                    .overlay(alignment: .topTrailing) {
                        Text(identityLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.78), in: Capsule())
                            .padding(9)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(width: min(proxy.size.width * 0.43, compact ? 270 : 386))
                    .padding(6)
            }
        }
        .frame(height: compact ? 161 : 220)
        .instrumentPanel(18)
    }

    private func spec(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(Palette.muted)
            Text(value).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private var profileActions: some View {
        Button {
            if connected { store.selectedPage = .vehicle }
            else { store.showConnection = true }
        } label: {
            Label(vehicleText(connected ? "hero.profile" : "hero.adapter"),
                  systemImage: connected ? "car.side" : "cable.connector")
        }
        .buttonStyle(ControlSurface(appearance: .glass))

        if connected, store.vehicle.vin != nil {
            VehicleVINDisplay(vin: store.vehicle.vin, fontSize: 10)
                .foregroundStyle(Palette.muted)
        }
    }
}
