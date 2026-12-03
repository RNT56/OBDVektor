import AppKit
import ApexCore
import SwiftUI

struct VehicleFamilyPhotoRecord: Decodable, Identifiable {
    struct Match: Decodable {
        let make: String
        let model: String
        let aliases: [String]?
    }

    var id: String { entityID }
    let entityID: String
    let resource: String
    let labels: [String: String]
    let matches: [Match]
    let artist: String
    let attribution: String
    let credit: String
    let license: String
    let licenseURL: String
    let sourceURL: String
    let entityURL: String
    let commonsTitle: String
    let modifications: String
    let modificationsDE: String?

    var familyName: String { familyName(in: L10n.language) }

    func familyName(in language: AppLanguage) -> String {
        for key in [language.rawValue, "en"] {
            if let label = labels[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                return label
            }
        }
        return matches.first.map { "\($0.make) \($0.model)" } ?? entityID
    }

    var contributor: String { attribution.isEmpty ? artist : attribution }
}

@MainActor
final class VehicleFamilyPhotoLibrary {
    struct Index: Decodable {
        let schemaVersion: Int
        let photographs: [VehicleFamilyPhotoRecord]
    }

    static let shared = VehicleFamilyPhotoLibrary()
    let photographs: [VehicleFamilyPhotoRecord]
    private let matches: [String: VehicleFamilyPhotoRecord]
    private let imageCache = NSCache<NSString, NSImage>()

    init(photographs: [VehicleFamilyPhotoRecord]? = nil) {
        let records = photographs ?? Self.loadPhotographs()
        self.photographs = records
        var matches: [String: VehicleFamilyPhotoRecord] = [:]
        var ambiguous = Set<String>()
        for photograph in records {
            for match in photograph.matches {
                for model in [match.model] + (match.aliases ?? []) {
                    let key = Self.key(make: match.make, model: model)
                    if let existing = matches[key], existing.id != photograph.id {
                        ambiguous.insert(key)
                    } else {
                        matches[key] = photograph
                    }
                }
            }
        }
        for key in ambiguous { matches.removeValue(forKey: key) }
        self.matches = matches
        imageCache.countLimit = 12
        imageCache.totalCostLimit = 16 * 1024 * 1024
    }

    func photograph(make: String, model: String) -> VehicleFamilyPhotoRecord? {
        // Exact normalized family names and curated aliases only. Never infer a
        // model year, generation, trim or a family from a partial string.
        matches[Self.key(make: make, model: model)]
    }

    func image(for photograph: VehicleFamilyPhotoRecord) -> NSImage? {
        let key = photograph.resource as NSString
        if let image = imageCache.object(forKey: key) { return image }
        guard let url = Bundle.module.url(forResource: photograph.resource, withExtension: "jpg"),
              let image = NSImage(contentsOf: url), image.isValid else { return nil }
        imageCache.setObject(image, forKey: key, cost: 640 * 640 * 4)
        return image
    }

    private static func loadPhotographs() -> [VehicleFamilyPhotoRecord] {
        guard let url = Bundle.module.url(forResource: "VehicleFamilyPhotos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(Index.self, from: data),
              index.schemaVersion == 1 else { return [] }
        return index.photographs
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func key(make: String, model: String) -> String {
        let normalizedMake = normalized(make)
        let canonicalMake = [
            "vw": "volkswagen",
            "mercedes": "mercedesbenz",
            "chevy": "chevrolet"
        ][normalizedMake] ?? normalizedMake
        return canonicalMake + ":" + normalized(model)
    }
}

struct VehicleFamilyPhotoArtwork: View {
    @Environment(\.locale) private var locale
    let photograph: VehicleFamilyPhotoRecord
    var showsProvenance = true
    @State private var showsCredits = false

    var body: some View {
        let _ = locale
        ZStack(alignment: .bottomTrailing) {
            Color(white: 0.07)
            if let image = VehicleFamilyPhotoLibrary.shared.image(for: photograph) {
                GeometryReader { geometry in
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
                    .accessibilityLabel(familyPhotoText("Representative model family", "Repräsentative Modellfamilie") + " " + photograph.familyName)
            }
            if showsProvenance {
                Button { showsCredits = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle").font(.caption2)
                        Text(familyPhotoText("Family photograph", "Modellfamilienfoto"))
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.black.opacity(0.76), in: Capsule())
                }
                .buttonStyle(.plain).padding(10)
                .accessibilityLabel(familyPhotoText("Photograph attribution", "Bildnachweis") + " " + photograph.familyName)
                .help(familyPhotoText("View photograph and credits", "Foto und Bildnachweis anzeigen"))
                .popover(isPresented: $showsCredits, arrowEdge: .bottom) {
                    VehicleFamilyPhotoCredits(photograph: photograph)
                }
            }
        }
    }
}

struct VehicleFamilyPhotoCredits: View {
    @Environment(\.locale) private var locale
    let photograph: VehicleFamilyPhotoRecord

    var body: some View {
        let _ = locale
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                if let image = VehicleFamilyPhotoLibrary.shared.image(for: photograph) {
                    Image(nsImage: image)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity).frame(height: 190)
                        .background(Palette.bg, in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityLabel(photograph.familyName)
                }
                Text(photograph.familyName).font(.system(size: 15, weight: .semibold))
                Text(familyPhotoText(
                    "A representative photograph from the model family. Generation, year, trim and specification may differ.",
                    "Ein repräsentatives Foto der Modellfamilie. Generation, Baujahr, Ausstattung und Spezifikation können abweichen."
                )).font(.system(size: 12)).foregroundStyle(Palette.muted)
                Text(photograph.commonsTitle).font(.system(size: 11)).textSelection(.enabled)
                Text(photograph.artist).font(.system(size: 12)).textSelection(.enabled)
                if !photograph.attribution.isEmpty && photograph.attribution != photograph.artist {
                    Text(photograph.attribution).font(.system(size: 12)).textSelection(.enabled)
                }
                if !photograph.credit.isEmpty {
                    Text(photograph.credit).font(.system(size: 11)).foregroundStyle(Palette.muted)
                        .textSelection(.enabled)
                }
                Text(familyPhotoText(photograph.modifications, photograph.modificationsDE ?? photograph.modifications))
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                HStack(spacing: 14) {
                    if let source = URL(string: photograph.sourceURL) {
                        Link(familyPhotoText("Source and creator", "Quelle und Urheber"), destination: source)
                    }
                    if let license = URL(string: photograph.licenseURL) {
                        Link(photograph.license, destination: license)
                    }
                    if let entity = URL(string: photograph.entityURL) {
                        Link("Wikidata", destination: entity)
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Palette.accent)
            }
            .padding(20)
        }
        .frame(width: 440, height: 490)
        .background(Palette.panel).foregroundStyle(Palette.text)
    }

}

private func familyPhotoText(_ english: String, _ german: String) -> String {
    L10n.language == .german ? german : english
}
