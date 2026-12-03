import ApexCore
import Foundation

struct PlotSample: Equatable, Sendable {
    let timestamp: Date
    let value: Double
}

struct IndexedTracePoint: Sendable {
    let sample: PlotSample
    let segment: Int
}

/// The index retains original observations. Cursor queries and viewport slicing never interpolate values.
struct ChartSampleIndex {
    let indexed: [IndexedTracePoint]
    let cadence: TimeInterval?
    let gap: TimeInterval

    init(samples: [TelemetrySample], transform: (Double) -> Double) {
        self.init(samples: samples.map { PlotSample(timestamp: $0.timestamp, value: transform($0.value)) })
    }

    init(samples: [PlotSample]) {
        let ordered = zip(samples, samples.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp }
            ? samples : samples.sorted { $0.timestamp < $1.timestamp }
        let validTimes = ordered.filter { $0.value.isFinite && $0.timestamp.timeIntervalSince1970.isFinite }
        let intervals = Array(zip(validTimes, validTimes.dropFirst()).suffix(32))
            .map { $1.timestamp.timeIntervalSince($0.timestamp) }.filter { $0 > 0 && $0 <= 15 }.sorted()
        let observedCadence = intervals.isEmpty ? nil : intervals[intervals.count / 2]
        cadence = observedCadence
        let gapLimit = max(2, min(10, (observedCadence ?? 1) * 3))
        gap = gapLimit
        var result: [IndexedTracePoint] = []
        result.reserveCapacity(validTimes.count)
        var segment = 0
        var previous: Date?
        var interrupted = false
        for sample in ordered {
            guard sample.value.isFinite, sample.timestamp.timeIntervalSince1970.isFinite else {
                interrupted = true
                continue
            }
            if interrupted || previous.map({ sample.timestamp.timeIntervalSince($0) > gapLimit }) == true { segment += 1 }
            interrupted = false
            if previous == sample.timestamp { result.removeLast() }
            result.append(IndexedTracePoint(sample: sample, segment: segment))
            previous = sample.timestamp
        }
        indexed = result
    }

    func series(start: Date, end: Date, breaks: [Date] = []) -> TraceSeries {
        let upper = upperBound(end)
        let lower = lowerBound(start)
        let visible = lower < upper ? Array(indexed[lower..<upper]) : []
        let boundaries = breaks.filter { $0.timeIntervalSince1970.isFinite && $0 >= start && $0 <= end }.sorted()
        var segmented: [IndexedTracePoint] = []
        segmented.reserveCapacity(visible.count)
        var previous: IndexedTracePoint?
        var boundary = 0
        var segment = 0
        for point in visible {
            var interrupted = false
            while boundary < boundaries.count, boundaries[boundary] <= point.sample.timestamp {
                if let previous, boundaries[boundary] > previous.sample.timestamp { interrupted = true }
                boundary += 1
            }
            if let previous, interrupted || previous.segment != point.segment { segment += 1 }
            segmented.append(IndexedTracePoint(sample: point.sample, segment: segment))
            previous = point
        }
        return TraceSeries(indexed: segmented, latest: upper > 0 ? indexed[upper - 1].sample : nil,
                           cadence: cadence, gap: gap, start: start, end: end)
    }

    private func lowerBound(_ date: Date) -> Int {
        var low = 0
        var high = indexed.count
        while low < high {
            let middle = low + (high - low) / 2
            if indexed[middle].sample.timestamp < date { low = middle + 1 } else { high = middle }
        }
        return low
    }
    private func upperBound(_ date: Date) -> Int {
        var low = 0
        var high = indexed.count
        while low < high {
            let middle = low + (high - low) / 2
            if indexed[middle].sample.timestamp <= date { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

struct TraceSeries {
    let points: [PlotSample]
    let indexed: [IndexedTracePoint]
    let latest: PlotSample?
    let plotPoints: [IndexedTracePoint]
    let minimum: Double?
    let maximum: Double?
    let mean: Double?
    let cadence: TimeInterval?
    let gap: TimeInterval
    let start: Date
    let end: Date

    init(samples: [TelemetrySample], start: Date, end: Date, breaks: [Date] = [], transform: (Double) -> Double) {
        self = ChartSampleIndex(samples: samples, transform: transform).series(start: start, end: end, breaks: breaks)
    }

    fileprivate init(indexed: [IndexedTracePoint], latest: PlotSample?, cadence: TimeInterval?, gap: TimeInterval, start: Date, end: Date) {
        self.indexed = indexed
        plotPoints = Self.downsample(indexed, maximumPoints: 1200)
        let observations = indexed.map(\.sample)
        points = observations
        self.latest = latest
        self.cadence = cadence
        self.gap = gap
        self.start = start
        self.end = end
        minimum = observations.lazy.map(\.value).min()
        maximum = observations.lazy.map(\.value).max()
        mean = observations.isEmpty ? nil : observations.reduce(0) { $0 + $1.value / Double(observations.count) }
    }

    var bounds: ClosedRange<Double> {
        guard let low = minimum, let high = maximum else { return 0...1 }
        let spread = high - low
        let padding = spread > 0 ? max(spread * 0.14, max(abs(high) * 0.000_000_001, 0.000_000_001)) : max(abs(high) * 0.01, 0.001)
        return (low - padding)...(high + padding)
    }

    func sample(at date: Date) -> PlotSample? {
        guard date >= start, date <= end else { return nil }
        var low = 0
        var high = points.count
        while low < high {
            let middle = low + (high - low) / 2
            if points[middle].timestamp < date { low = middle + 1 } else { high = middle }
        }
        if low > 0, low < indexed.count, indexed[low - 1].segment != indexed[low].segment,
           date > indexed[low - 1].sample.timestamp, date < indexed[low].sample.timestamp { return nil }
        let tolerance = min(gap / 2, (cadence ?? 0.5) / 2 + 0.000_001)
        return [low - 1, low].filter(points.indices.contains).map { points[$0] }
            .min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
            .flatMap { abs($0.timestamp.timeIntervalSince(date)) <= tolerance ? $0 : nil }
    }

    func delta(from reference: Date, to cursor: Date) -> ChartMeasuredDelta? {
        guard let first = sample(at: reference), let second = sample(at: cursor) else { return nil }
        return ChartMeasuredDelta(first: first, second: second)
    }

    func rendered(maximumPoints: Int) -> [IndexedTracePoint] {
        Self.downsample(indexed, maximumPoints: maximumPoints)
    }

    private static func downsample(_ indexed: [IndexedTracePoint], maximumPoints: Int) -> [IndexedTracePoint] {
        guard indexed.count > maximumPoints, maximumPoints >= 4 else { return indexed }
        // Keep both sides of every interruption before allocating the remaining
        // vertices to extrema. A brief segment can otherwise disappear entirely
        // inside a bucket whose neighbouring segments have larger values.
        var boundaries = [0]
        for index in 1..<indexed.count where indexed[index].segment != indexed[index - 1].segment {
            if boundaries.last != index - 1 { boundaries.append(index - 1) }
            boundaries.append(index)
        }
        if boundaries.last != indexed.count - 1 { boundaries.append(indexed.count - 1) }
        if boundaries.count >= maximumPoints {
            // Highly fragmented captures can have more boundaries than pixels.
            // Retain original segment IDs so omitted observations never join
            // two disconnected segments into a continuous trace.
            return (0..<maximumPoints).map { offset in
                let boundary = offset * (boundaries.count - 1) / (maximumPoints - 1)
                return indexed[boundaries[boundary]]
            }
        }
        var retained = Set(boundaries)
        let buckets = (maximumPoints - retained.count) / 2
        guard buckets > 0 else { return boundaries.map { indexed[$0] } }
        let width = Double(indexed.count - 2) / Double(buckets)
        for bucket in 0..<buckets {
            let lower = 1 + Int(Double(bucket) * width)
            let upper = min(indexed.count - 1, 1 + Int(Double(bucket + 1) * width))
            guard lower < upper else { continue }
            var minimum = lower
            var maximum = lower
            for index in lower..<upper {
                if indexed[index].sample.value < indexed[minimum].sample.value { minimum = index }
                if indexed[index].sample.value > indexed[maximum].sample.value { maximum = index }
            }
            retained.insert(minimum)
            retained.insert(maximum)
        }
        return retained.sorted().map { indexed[$0] }
    }
}

struct ChartMeasuredDelta: Equatable {
    let first: PlotSample
    let second: PlotSample
    var value: Double { second.value - first.value }
    var duration: TimeInterval { second.timestamp.timeIntervalSince(first.timestamp) }
}

enum ChartFreshness: Equatable {
    case receiving, delayed, paused, waiting, disconnected

    init(connected: Bool, paused: Bool, latest: Date?, hasCurrentMeasurement: Bool, now: Date, cadence: TimeInterval?) {
        guard connected else { self = .disconnected; return }
        guard !paused else { self = .paused; return }
        guard let latest else { self = .waiting; return }
        let age = now.timeIntervalSince(latest)
        let allowance = max(1.5, min(10, (cadence ?? 1) * 3))
        self = hasCurrentMeasurement && age >= -0.001 && age <= allowance ? .receiving : .delayed
    }
    var title: String {
        switch self {
        case .receiving: ChartStudio.text("state.receiving")
        case .delayed: ChartStudio.text("state.delayed")
        case .paused: ChartStudio.text("state.paused")
        case .waiting: ChartStudio.text("state.waiting")
        case .disconnected: ChartStudio.text("state.disconnected")
        }
    }
}

/// Source revisions are append/trim revisions from Workbench. Hover updates reuse both the index and its viewport.
@MainActor
final class ChartSeriesCache {
    private struct Signature: Equatable {
        var count: Int
        var firstID: UUID?
        var lastID: UUID?
        var firstTime: Date?
        var lastTime: Date?
        var lastValue: Double?
        var unitRevision: Int
        var metricUnits: Bool
    }
    private struct Entry {
        var signature: Signature
        var index: ChartSampleIndex
        var series: TraceSeries?
        var breaks: [Date] = []
    }
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private(set) var indexBuildCount = 0
    private(set) var windowBuildCount = 0

    func series(key: String, samples: [TelemetrySample], start: Date, end: Date, metricUnits: Bool, unitRevision: Int = 0, frozen: Bool = false,
                breaks: [Date] = [], transform: (Double) -> Double) -> TraceSeries {
        let visibleBreaks = breaks.filter { $0 >= start && $0 <= end }.sorted()
        if frozen, var entry = entries[key], entry.signature.unitRevision == unitRevision, entry.signature.metricUnits == metricUnits,
           let cached = entry.series, cached.start == start, cached.end == end {
            if entry.breaks == visibleBreaks { return cached }
            let updated = entry.index.series(start: start, end: end, breaks: visibleBreaks)
            entry.series = updated
            entry.breaks = visibleBreaks
            entries[key] = entry
            windowBuildCount += 1
            return updated
        }
        let signature = Signature(count: samples.count, firstID: samples.first?.id, lastID: samples.last?.id,
                                  firstTime: samples.first?.timestamp, lastTime: samples.last?.timestamp,
                                  lastValue: samples.last?.value.isFinite == true ? samples.last?.value : nil, unitRevision: unitRevision, metricUnits: metricUnits)
        if entries[key]?.signature != signature {
            if entries[key] == nil { order.append(key) }
            entries[key] = Entry(signature: signature, index: ChartSampleIndex(samples: samples, transform: transform))
            indexBuildCount += 1
            if order.count > 16 { entries[order.removeFirst()] = nil }
        }
        guard var entry = entries[key] else { return TraceSeries(samples: [], start: start, end: end, transform: transform) }
        if let cached = entry.series, cached.start == start, cached.end == end, entry.breaks == visibleBreaks { return cached }
        let series = entry.index.series(start: start, end: end, breaks: visibleBreaks)
        entry.series = series
        entry.breaks = visibleBreaks
        entries[key] = entry
        windowBuildCount += 1
        return series
    }
}

struct ChartInspection: Equatable {
    var cursor: Date?
    var reference: Date?
    var frozenEnd: Date?
    private var retained = false
    init() {}

    mutating func inspect(_ date: Date, end: Date? = nil) {
        cursor = date
        frozenEnd = frozenEnd ?? end
    }
    mutating func leave() { if !retained { clear() } }
    mutating func setReference(at date: Date, end: Date) {
        reference = date
        cursor = date
        frozenEnd = end
        retained = true
    }
    mutating func clear() { self = ChartInspection() }
    mutating func jump(to date: Date?, end: Date) {
        guard let date else { return }
        cursor = date
        frozenEnd = frozenEnd ?? end
        retained = true
    }

    mutating func step(_ direction: Int, timestamps: [Date], end: Date) {
        guard !timestamps.isEmpty else { return }
        frozenEnd = frozenEnd ?? end
        retained = true
        guard let cursor else { self.cursor = direction < 0 ? timestamps.last : timestamps.first; return }
        if direction < 0 { self.cursor = timestamps.last { $0 < cursor } ?? timestamps.first }
        else { self.cursor = timestamps.first { $0 > cursor } ?? timestamps.last }
    }
}

enum ChartStudio {
    static func text(_ key: String) -> String { L10n.text(key, table: "ChartStudio") }
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: L10n.locale, arguments: arguments)
    }
    static func time(_ date: Date, precision: Bool = false) -> String {
        if precision { return date.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)).locale(L10n.locale)) }
        return date.formatted(.dateTime.hour().minute().second().locale(L10n.locale))
    }
    static func age(_ timestamp: Date?, now: Date) -> String {
        guard let timestamp else { return text("age.none") }
        let age = max(0, now.timeIntervalSince(timestamp))
        if age < 60 { return format("age.seconds", L10n.number(age, decimals: 1)) }
        return format("age.minutes", L10n.number(age / 60, decimals: 1))
    }
}
