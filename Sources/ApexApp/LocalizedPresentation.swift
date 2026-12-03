import ApexCore
import Foundation

extension VehicleProfile {
    var localizedName: String {
        if name.hasPrefix("Vehicle · ") { return L10n.format("Vehicle · %@", String(name.dropFirst(10))) }
        return L10n.text(name)
    }

    var localizedSubtitle: String {
        if subtitle.hasPrefix("OBD-II · ") {
            return L10n.plural(ecuAddresses.count, one: "OBD-II · 1 responding ECU", other: "OBD-II · %d responding ECUs")
        }
        return L10n.text(subtitle)
    }
}

extension VehicleFault {
    var localizedTitle: String {
        FaultReference.shared.title(code: code) ?? L10n.text("Diagnostic trouble code")
    }
    var localizedStatus: String { DiagnosticFindingStatus(status).title }
    var localizedDetail: String { L10n.format("Reported by ECU %@", ecu) }
}

extension ReadinessItem {
    var localizedName: String { L10n.text(name) }
}

extension DriveSession {
    var localizedVehicleName: String {
        if vehicleName.hasPrefix("Vehicle · ") { return L10n.format("Vehicle · %@", String(vehicleName.dropFirst(10))) }
        return L10n.text(vehicleName)
    }
}
