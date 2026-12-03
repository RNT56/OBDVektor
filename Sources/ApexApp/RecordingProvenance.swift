import Foundation

extension DriveSession {
    /// Stable machine-readable provenance in exported measurement rows.
    var exportSource: String {
        if isReplay == true { return "replay" }
        return isDemo ? "demo" : "vehicle"
    }
}
