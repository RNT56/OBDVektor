import ApexCore
import Foundation

enum VehicleLibraryPresentation {
    static func variantCount(_ count: Int) -> String {
        count == 1 ? L10n.text("library.oneVariant", table: "VehicleLibrary")
            : L10n.format("library.variants", table: "VehicleLibrary", count)
    }

    static func value(_ source: String) -> String {
        let exact = L10n.text(source, table: "VehicleLibraryData")
        guard exact == source, L10n.language == .german else { return exact }
        return source.components(separatedBy: " · ").map { part in
            let translated = L10n.text(part, table: "VehicleLibraryData")
            guard translated == part else { return translated }
            return part
                .replacingOccurrences(of: "Automated manual", with: "Automatisiertes Schaltgetriebe")
                .replacingOccurrences(of: "Continuously variable", with: "Stufenlose Übersetzung")
                .replacingOccurrences(of: "Automatic", with: "Automatik")
                .replacingOccurrences(of: "Manual", with: "Schaltgetriebe")
                .replacingOccurrences(of: "variable gear ratios", with: "variable Übersetzung")
                .replacingOccurrences(of: "Doubled", with: "mit zusätzlicher Übersetzungsstufe")
                .replacingOccurrences(of: "Original make / model:", with: "Ursprüngliche Marke / Modell:")
                .replacingOccurrences(of: "Source energy / transmission codes:", with: "Quellcodes für Kraftstoff / Getriebe:")
                .replacingOccurrences(of: "Source record updates:", with: "Aktualisierung der Quelldaten:")
                .replacingOccurrences(of: "source identifiers", with: "Quellkennungen")
                .replacingOccurrences(of: "source homologation rows share the displayed specifications", with: "Quelldatensätze weisen die angezeigten Merkmale auf")
                .replacingOccurrences(of: "([0-9]+)-spd", with: "$1-Gang", options: .regularExpression)
                .replacingOccurrences(of: "cylinders", with: "Zylinder")
                .replacingOccurrences(of: "(?<=[0-9])\\.(?=[0-9]+(?: L| V| W| kW))", with: ",", options: .regularExpression)
        }.joined(separator: " · ")
    }
}
