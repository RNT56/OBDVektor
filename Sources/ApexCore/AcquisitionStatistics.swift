import Foundation

/// A single-owner counter for distinct received values, independent of wall-clock intervals.
public final class AcquisitionStatistics {
    public struct Measurement: Sendable {
        public let ecu: String
        public let pid: UInt8
        public let timestamp: Date
        public let value: Double

        public init(ecu: String, pid: UInt8, timestamp: Date, value: Double) {
            self.ecu = ecu
            self.pid = pid
            self.timestamp = timestamp
            self.value = value
        }
    }

    private struct Source: Hashable {
        let ecu: String
        let pid: UInt8
    }
    private struct Batch {
        let receivedAt: ContinuousClock.Instant
        var count: Int
    }
    private let window: Duration = .seconds(3)
    private var latestBySource: [Source: Date] = [:]
    private var batches: [Batch] = []
    private var observationStart: ContinuousClock.Instant?
    private var lastFreshReceipt: ContinuousClock.Instant?
    public private(set) var lastMeasurementAt: Date?

    public init() {}

    /// Repeated, non-finite, and older source values cannot become another received sample.
    /// Historical demo seeding can establish source timestamps without entering the rate window.
    @discardableResult
    public func observe(
        _ measurements: [Measurement],
        at receivedAt: ContinuousClock.Instant = .now,
        contributesToRate: Bool = true
    ) -> Int {
        var count = 0
        for measurement in measurements {
            guard measurement.value.isFinite, measurement.timestamp.timeIntervalSince1970.isFinite else { continue }
            let source = Source(ecu: measurement.ecu, pid: measurement.pid)
            if let previous = latestBySource[source], measurement.timestamp <= previous { continue }
            latestBySource[source] = measurement.timestamp
            lastMeasurementAt = max(lastMeasurementAt ?? measurement.timestamp, measurement.timestamp)
            count += 1
        }
        guard contributesToRate else { return count }
        if let previous = lastFreshReceipt,
           receivedAt < previous || previous.duration(to: receivedAt) >= window {
            resetWindow()
        }
        let cutoff = receivedAt.advanced(by: .zero - window)
        batches.removeAll { $0.receivedAt <= cutoff }
        guard count > 0 else { return 0 }
        defer { lastFreshReceipt = receivedAt }
        guard observationStart != nil else {
            // A first batch gives a starting observation, with no preceding measured interval.
            observationStart = receivedAt
            return count
        }
        if let last = batches.indices.last, batches[last].receivedAt == receivedAt {
            batches[last].count += count
        } else {
            batches.append(.init(receivedAt: receivedAt, count: count))
        }
        return count
    }

    /// Values received in the open-left observed window, divided by its monotonic duration.
    public func rate(at now: ContinuousClock.Instant = .now) -> Double {
        guard let observationStart, let lastFreshReceipt,
              now >= lastFreshReceipt, lastFreshReceipt.duration(to: now) < window else { return 0 }
        let start = max(observationStart, now.advanced(by: .zero - window))
        let elapsed = start.duration(to: now)
        guard elapsed > .zero else { return 0 }
        let components = elapsed.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        let count = batches.reduce(0) { total, batch in
            total + (batch.receivedAt > start && batch.receivedAt <= now ? batch.count : 0)
        }
        return Double(count) / seconds
    }

    /// Pause and resume reset observation timing while preserving source deduplication.
    public func resetWindow() {
        batches.removeAll(keepingCapacity: true)
        observationStart = nil
        lastFreshReceipt = nil
    }

    /// A different connection can report the same source identities and timestamps afresh.
    public func reset() {
        resetWindow()
        latestBySource.removeAll(keepingCapacity: true)
        lastMeasurementAt = nil
    }
}
