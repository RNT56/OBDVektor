import ApexCore
import SwiftUI

struct VehicleComparisonRow: Identifiable {
    let id: String
    let left: String
    let right: String
    var differs: Bool { left != right }
}

enum VehicleCatalogComparison {
    static func rows(left: CatalogVehicle, right: CatalogVehicle) -> [VehicleComparisonRow] {
        func row(_ key: String, _ lhs: String, _ rhs: String) -> VehicleComparisonRow {
            .init(id: key, left: lhs.isEmpty ? "—" : lhs, right: rhs.isEmpty ? "—" : rhs)
        }
        var result = [
            row("configuration.model", left.model, right.model),
            row("detail.yearBasis", left.yearLabel, right.yearLabel),
            row("detail.referenceDate", left.referenceDate ?? "", right.referenceDate ?? ""),
            row("configuration.engine", left.engine, right.engine),
            row("detail.fuel", left.fuel, right.fuel),
            row("configuration.transmission", left.transmission, right.transmission),
            row("configuration.drive", left.drive, right.drive),
            row("detail.body", left.bodyStyle, right.bodyStyle),
            row("detail.generation", left.generation ?? "", right.generation ?? ""),
            row("detail.source", left.sourceName, right.sourceName),
            row("configuration.region", left.region, right.region),
            row("configuration.sourceID", left.id, right.id),
            row("configuration.sourceDetails", left.qualifiers.joined(separator: " · "), right.qualifiers.joined(separator: " · "))
        ]
        if left.technicalReference != nil || right.technicalReference != nil {
            result += [
                row("factory.displacement", displacement(left), displacement(right)),
                row("factory.power", power(left), power(right)),
                row("factory.torque", torque(left), torque(right))
            ]
        }
        return result.filter { $0.left != "—" || $0.right != "—" }
    }

    private static func displacement(_ vehicle: CatalogVehicle) -> String {
        vehicle.technicalReference.map { L10n.integer($0.displacementCC) + " cm³" } ?? ""
    }
    private static func power(_ vehicle: CatalogVehicle) -> String {
        vehicle.technicalReference.map { "\($0.peakPowerKW) kW / \($0.peakPowerPS) PS · \(L10n.integer($0.peakPowerRPM)) \(L10n.text("rpm"))" } ?? ""
    }
    private static func torque(_ vehicle: CatalogVehicle) -> String {
        vehicle.technicalReference.map { reference in
            let low = L10n.integer(reference.peakTorqueRPM.lowerBound)
            let high = L10n.integer(reference.peakTorqueRPM.upperBound)
            let speed = low == high ? low : low + "–" + high
            return "\(reference.peakTorqueNM) Nm · \(speed) \(L10n.text("rpm"))"
        } ?? ""
    }
}

struct VehicleConfigurationComparisonSheet: View {
    let left: CatalogVehicle
    let right: CatalogVehicle
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var differencesOnly = false
    private func copy(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }

    var body: some View {
        let _ = locale
        let rows = VehicleCatalogComparison.rows(left: left, right: right)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                WorkspaceHeading(title: copy("compare.title"), subtitle: copy("compare.reference"),
                                 page: .library, symbol: "rectangle.split.2x1")
                Spacer()
                Toggle(copy("compare.differences"), isOn: $differencesOnly).toggleStyle(.switch).controlSize(.small)
                    .font(.system(size: 11))
                SheetCloseButton(title: copy("action.done")) { dismiss() }
            }
            HStack(spacing: 18) {
                comparisonHeader(left)
                comparisonHeader(right)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows.filter { !differencesOnly || $0.differs }) { row in
                        VStack(alignment: .leading, spacing: 9) {
                            Text(copy(row.id)).font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
                            HStack(alignment: .top, spacing: 20) {
                                comparisonValue(row.left, differs: row.differs)
                                comparisonValue(row.right, differs: row.differs)
                            }
                        }
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(row.differs ? Palette.selectionWash.opacity(0.035) : .clear)
                        Divider()
                    }
                    if differencesOnly && !rows.contains(where: \.differs) {
                        Text(copy("compare.identical")).font(.system(size: 12)).foregroundStyle(Palette.muted).padding(25)
                    }
                }
            }.instrumentPanel()
            Text(copy("compare.context")).font(.system(size: 10)).foregroundStyle(Palette.muted)
        }
        .padding(24).frame(minWidth: 700, idealWidth: 880, maxWidth: 1100, minHeight: 610, idealHeight: 730, maxHeight: 850)
        .background(Palette.bg).foregroundStyle(Palette.text)
    }

    private func comparisonHeader(_ record: CatalogVehicle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VehicleCatalogArtwork(vehicle: record).frame(height: 110).clipShape(RoundedRectangle(cornerRadius: 9))
            Text(record.make + " " + record.model).font(.system(size: 15, weight: .medium)).lineLimit(2)
            Text(VehicleLibraryPresentation.value(record.engine)).font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(3)
            Text(record.yearLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.accent)
            if let url = URL(string: record.source), url.scheme == "https" {
                Link(record.sourceName, destination: url).font(.system(size: 10)).foregroundStyle(Palette.muted)
            }
            if let source = record.technicalReference?.sourceURL, let url = URL(string: source) {
                Link(copy("factory.title"), destination: url).font(.system(size: 10)).foregroundStyle(Palette.accent)
            }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }
    private func comparisonValue(_ value: String, differs: Bool) -> some View {
        Text(VehicleLibraryPresentation.value(value)).font(.system(size: 12, weight: differs ? .medium : .regular))
            .foregroundStyle(differs ? Palette.text : Palette.muted).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
