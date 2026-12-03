import ApexCore
import SwiftUI

struct VehicleFactoryReference: View {
    let vehicle: CatalogVehicle
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        if let reference = vehicle.technicalReference {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    InstrumentCaption(copy("factory.title"), tint: Palette.accent)
                    Spacer()
                    if let url = URL(string: reference.sourceURL) {
                        Link(copy("factory.source"), destination: url)
                            .font(.system(size: 10)).foregroundStyle(Palette.accent)
                    }
                }
                row("factory.displacement", value: "\(L10n.integer(reference.displacementCC)) cm³")
                row("factory.power", value: "\(L10n.integer(reference.peakPowerKW)) kW / \(L10n.integer(reference.peakPowerPS)) PS · \(L10n.integer(reference.peakPowerRPM)) \(L10n.text("rpm"))")
                row("factory.torque", value: "\(L10n.integer(reference.peakTorqueNM)) Nm · \(speed(reference.peakTorqueRPM)) \(L10n.text("rpm"))")
            }
            .padding(17).instrumentPanel()
            .accessibilityElement(children: .contain)
        }
    }

    private func copy(_ key: String) -> String { L10n.text(key, table: "VehicleLibrary") }
    private func speed(_ range: ClosedRange<Int>) -> String {
        range.lowerBound == range.upperBound ? L10n.integer(range.lowerBound)
            : "\(L10n.integer(range.lowerBound))–\(L10n.integer(range.upperBound))"
    }
    private func row(_ key: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            Text(copy(key)).font(.system(size: 11)).foregroundStyle(Palette.muted)
            Spacer(minLength: 10)
            Text(value).font(.system(size: 11, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }
}
