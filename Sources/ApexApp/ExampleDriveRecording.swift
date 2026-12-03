#if DEBUG
import Foundation

/// A reproducible two-minute illustration of a compact petrol car driving in town.
/// All values and acquisition offsets are simulated. No vehicle identity is implied.
enum ExampleDriveRecording {
    static let id = UUID(uuidString: "F1AAB843-F28F-4307-A363-1968B131691C")!
    static let vehicleName = "Example drive · Simulated compact petrol"
    static let startedAt = Date(timeIntervalSince1970: 1_796_119_200)
    static let duration = 120
    static let metrics: [TelemetryMetric] = [.rpm, .speed, .coolant, .voltage, .engineLoad, .throttle, .maf, .shortTrim]

    static func make() -> LoadedRecording {
        let frames = (0...duration).map { second in
            let time = Double(second)
            let values = simulatedValues(at: time)
            let measurements = metrics.enumerated().map { index, metric in
                RecordedMeasurement(pid: metric.pid, name: metric.definition.name,
                    value: values[metric]!, unit: metric.definition.unit, ecu: "SIMULATOR",
                    timestamp: startedAt.addingTimeInterval(time + Double(index) * 0.01))
            }
            return RecordedFrame(timestamp: measurements.last!.timestamp,
                values: Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) }),
                measurements: measurements)
        }
        let session = DriveSession(id: id, startedAt: startedAt, endedAt: frames.last!.timestamp,
            vehicleName: vehicleName, isDemo: true, sampleCount: frames.count,
            peakRPM: frames.compactMap { $0.values[TelemetryMetric.rpm.rawValue] }.max() ?? 0,
            peakSpeed: frames.compactMap { $0.values[TelemetryMetric.speed.rawValue] }.max() ?? 0,
            isReplay: false)
        return LoadedRecording(session: session, frames: frames)
    }

    private static func simulatedValues(at time: Double) -> [TelemetryMetric: Double] {
        let roadSpeed = speed(at: time)
        let acceleration = speed(at: min(time + 0.5, Double(duration))) - speed(at: max(0, time - 0.5))
        let accelerating = max(0, acceleration)
        let braking = acceleration < -0.5
        let gearRatio: Double
        switch roadSpeed {
        case ..<18: gearRatio = 120
        case ..<34: gearRatio = 73
        case ..<52: gearRatio = 53
        case ..<72: gearRatio = 40
        default: gearRatio = 31
        }
        let rpm = max(780 + sin(time * 0.7) * 12, roadSpeed * gearRatio + accelerating * 45)
        let load = roadSpeed < 1 ? 17 : (braking ? 10 : 24 + roadSpeed * 0.12 + accelerating * 8)
        let values: [TelemetryMetric: Double] = [
            .rpm: rpm,
            .speed: roadSpeed,
            .coolant: 70 + 14 * time / Double(duration),
            .voltage: 14.22 + sin(time / 9) * 0.045 - accelerating * 0.008,
            .engineLoad: load,
            .throttle: roadSpeed < 1 ? 3.9 : (braking ? 2 : 11 + roadSpeed * 0.08 + accelerating * 6),
            .maf: rpm * load / 4_000,
            .shortTrim: sin(time / 5) * 2.3
        ]
        return values.reduce(into: [:]) { result, entry in
            result[entry.key] = DemoRawSignals.quantizedValue(pid: entry.key.pid, value: entry.value) ?? entry.value
        }
    }

    private static func speed(at time: Double) -> Double {
        switch time {
        case ..<10: return 0
        case ..<28: return 48 * ramp((time - 10) / 18)
        case ..<43: return 48 + sin((time - 28) * .pi / 15) * 1.5
        case ..<55: return 48 * (1 - ramp((time - 43) / 12))
        case ..<63: return 0
        case ..<86: return 80 * ramp((time - 63) / 23)
        case ..<100: return 80 + sin((time - 86) * .pi / 14) * 1.5
        case ..<116: return 80 * (1 - ramp((time - 100) / 16))
        default: return 0
        }
    }

    private static func ramp(_ progress: Double) -> Double { progress * progress * (3 - 2 * progress) }
}

extension RecordingArchive {
    /// Runs on the archive actor so repeated clicks reuse the same local example.
    func saveExampleDriveRecording() throws -> DriveSession {
        let example = ExampleDriveRecording.make()
        let filename = "\(ExampleDriveRecording.id.uuidString).vectorlog"
        do {
            let existing = try load(filename: filename)
            guard existing.session.isDemo, existing.session.isReplay != true,
                  existing.session.vehicleName == ExampleDriveRecording.vehicleName,
                  existing.session.startedAt == ExampleDriveRecording.startedAt,
                  existing.frames.count <= example.frames.count,
                  zip(existing.frames, example.frames).allSatisfy({ stored, expected in
                      abs(stored.timestamp.timeIntervalSince(expected.timestamp)) < 0.00001 && stored.values == expected.values
                  }) else { throw CocoaError(.fileWriteFileExists) }
            if existing.frames.count == example.frames.count { return existing.session }
        } catch {
            let error = error as NSError
            guard error.domain == NSCocoaErrorDomain,
                  [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) else { throw error }
        }
        return try save(session: example.session, frames: example.frames)
    }
}
#endif
