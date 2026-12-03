import Foundation

struct SessionWindowStatistics: Sendable {
    let count: Int
    let minimum: Double?
    let maximum: Double?
    let mean: Double?
    let first: RecordedMeasurement?
    let last: RecordedMeasurement?

    init(_ samples: ArraySlice<RecordedMeasurement>) {
        count = samples.count
        first = samples.first
        last = samples.last
        var lower: Double?
        var upper: Double?
        var average = 0.0
        for (index, sample) in samples.enumerated() {
            lower = lower.map { min($0, sample.value) } ?? sample.value
            upper = upper.map { max($0, sample.value) } ?? sample.value
            let weight = 1 / Double(index + 1)
            average = average * (1 - weight) + sample.value * weight
        }
        minimum = lower
        maximum = upper
        mean = samples.isEmpty ? nil : average
    }
}

struct SessionDataGap: Identifiable, Sendable {
    let start: Date
    let end: Date
    var id: Date { start }
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

enum SessionCursorState: String, Sendable {
    case beforeFirst, measured, betweenSamples, gap, afterLast
}

struct SessionCursorReading: Sendable {
    let sample: RecordedMeasurement?
    let next: RecordedMeasurement?
    let state: SessionCursorState
    let age: TimeInterval?
}

struct SessionChartPoint: Identifiable, Sendable {
    let index: Int
    let timestamp: Date
    let value: Double
    let segment: Int
    var id: Int { index }
}

/// All inspection, statistics, and chart vertices reference captured measurements directly.
struct SessionSourceAnalysis: Sendable, Identifiable {
    let ecu: String
    let samples: [RecordedMeasurement]
    let gaps: [SessionDataGap]
    let gapThreshold: TimeInterval
    let fullStatistics: SessionWindowStatistics
    private let points: [SessionChartPoint]
    private let overviewPoints: [SessionChartPoint]
    var id: String { ecu }
    var isLegacy: Bool { ecu == "Primary" }

    init(_ stream: RecordingSignalStream) {
        ecu = stream.ecu
        samples = stream.samples
        fullStatistics = SessionWindowStatistics(stream.samples[...])
        let intervals = zip(stream.samples, stream.samples.dropFirst())
            .map { $1.timestamp.timeIntervalSince($0.timestamp) }.filter { $0 > 0 }.sorted()
        let cadence = intervals.count >= 2 ? intervals[(intervals.count - 1) / 2] : 1
        gapThreshold = max(5, cadence * 4)
        var missing: [SessionDataGap] = []
        var vertices: [SessionChartPoint] = []
        vertices.reserveCapacity(stream.samples.count)
        var segment = 0
        var previous: Date?
        for (index, sample) in stream.samples.enumerated() {
            if let previous, sample.timestamp.timeIntervalSince(previous) > gapThreshold {
                missing.append(.init(start: previous, end: sample.timestamp))
                segment += 1
            }
            vertices.append(.init(index: index, timestamp: sample.timestamp, value: sample.value, segment: segment))
            previous = sample.timestamp
        }
        gaps = missing
        points = vertices
        overviewPoints = Self.decimate(vertices[...], maximumPoints: 900)
    }

    func reading(at date: Date) -> SessionCursorReading {
        let index = upperBound(date)
        guard index > 0 else {
            return .init(sample: nil, next: samples.first, state: .beforeFirst, age: nil)
        }
        let sample = samples[index - 1]
        let next = index < samples.count ? samples[index] : nil
        let age = max(0, date.timeIntervalSince(sample.timestamp))
        let state: SessionCursorState
        if age <= 0.000001 { state = .measured }
        else if let next, next.timestamp.timeIntervalSince(sample.timestamp) > gapThreshold { state = .gap }
        else if next == nil { state = .afterLast }
        else { state = .betweenSamples }
        return .init(sample: sample, next: next, state: state, age: age)
    }

    func statistics(in domain: ClosedRange<Date>) -> SessionWindowStatistics {
        guard let first = samples.first, let last = samples.last else { return fullStatistics }
        if domain.lowerBound <= first.timestamp && domain.upperBound >= last.timestamp { return fullStatistics }
        let lower = lowerBound(domain.lowerBound)
        let upper = upperBound(domain.upperBound)
        return SessionWindowStatistics(samples[lower..<max(lower, upper)])
    }

    func chartPoints(in domain: ClosedRange<Date>, maximumPoints: Int = 900) -> [SessionChartPoint] {
        guard let first = points.first, let last = points.last else { return [] }
        if maximumPoints == 900, domain.lowerBound <= first.timestamp, domain.upperBound >= last.timestamp { return overviewPoints }
        let lower = lowerBound(domain.lowerBound)
        let upper = upperBound(domain.upperBound)
        guard lower < upper else { return [] }
        return Self.decimate(points[lower..<upper], maximumPoints: maximumPoints)
    }

    private static func decimate(_ selected: ArraySlice<SessionChartPoint>, maximumPoints: Int) -> [SessionChartPoint] {
        let limit = max(4, maximumPoints)
        guard selected.count > limit else { return Array(selected) }
        let buckets = max(1, (limit - 2) / 2)
        let width = Double(selected.count - 2) / Double(buckets)
        var result: [SessionChartPoint] = [selected.first!]
        result.reserveCapacity(limit)
        for bucket in 0..<buckets {
            let start = selected.startIndex + 1 + Int(Double(bucket) * width)
            let end = min(selected.endIndex - 1, selected.startIndex + 1 + Int(Double(bucket + 1) * width))
            guard start < end else { continue }
            var minimum = start
            var maximum = start
            for index in start..<end {
                if selected[index].value < selected[minimum].value { minimum = index }
                if selected[index].value > selected[maximum].value { maximum = index }
            }
            result.append(selected[min(minimum, maximum)])
            if minimum != maximum { result.append(selected[max(minimum, maximum)]) }
        }
        result.append(selected.last!)
        return result
    }

    func nextSample(after date: Date) -> Date? {
        let index = upperBound(date)
        return index < samples.count ? samples[index].timestamp : nil
    }
    func previousSample(before date: Date) -> Date? {
        let index = lowerBound(date)
        return index > 0 ? samples[index - 1].timestamp : nil
    }
    private func lowerBound(_ date: Date) -> Int { bound(date, includeEqual: false) }
    private func upperBound(_ date: Date) -> Int { bound(date, includeEqual: true) }
    private func bound(_ date: Date, includeEqual: Bool) -> Int {
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].timestamp < date || (includeEqual && samples[middle].timestamp == date) {
                lower = middle + 1
            } else { upper = middle }
        }
        return lower
    }
}

struct SessionChannelAnalysis: Sendable, Identifiable {
    let signal: RecordingSignal
    let sources: [SessionSourceAnalysis]
    var id: RecordingSignalID { signal.id }
    init(_ signal: RecordingSignal) {
        self.signal = signal
        sources = signal.streams.map(SessionSourceAnalysis.init)
    }
    func sampleTime(relativeTo date: Date, forward: Bool, ecu: String?) -> Date? {
        let visible = sources.filter { ecu == nil || $0.ecu == ecu }
        let dates = visible.compactMap { forward ? $0.nextSample(after: date) : $0.previousSample(before: date) }
        return forward ? dates.min() : dates.max()
    }
}

struct SessionRecordingAnalysis: Sendable {
    let review: RecordingReviewData
    let channels: [SessionChannelAnalysis]
    let start: Date
    let end: Date
    let includesEarlierMeasurements: Bool
    var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    init(_ review: RecordingReviewData) {
        self.review = review
        channels = review.signals.map(SessionChannelAnalysis.init)
        let first = review.signals.flatMap(\.streams).compactMap { $0.samples.first?.timestamp }.min()
        let last = review.signals.flatMap(\.streams).compactMap { $0.samples.last?.timestamp }.max()
        start = min(review.recording.session.startedAt, first ?? review.recording.session.startedAt)
        end = max(start, max(review.recording.session.endedAt, last ?? review.recording.session.endedAt))
        includesEarlierMeasurements = (first ?? start) < review.recording.session.startedAt
    }

    func window(at position: TimeInterval, span: TimeInterval?) -> ClosedRange<Date> {
        guard duration > 0 else { return start.addingTimeInterval(-0.5)...end.addingTimeInterval(0.5) }
        guard let span, span.isFinite, span > 0, span < duration else { return start...end }
        let cursor = start.addingTimeInterval(min(max(position.isFinite ? position : 0, 0), duration))
        let lower = max(start, min(cursor.addingTimeInterval(-span / 2), end.addingTimeInterval(-span)))
        return lower...lower.addingTimeInterval(span)
    }
}

/// Elapsed time is supplied by a monotonic clock in the view. Seeking never invents measurements.
struct SessionPlaybackState: Sendable, Equatable {
    private(set) var position: TimeInterval = 0
    let duration: TimeInterval
    private(set) var isPlaying = false
    var speed = 1.0
    init(duration: TimeInterval) { self.duration = duration.isFinite ? max(0, duration) : 0 }
    mutating func play() {
        guard duration > 0 else { return }
        if position >= duration { position = 0 }
        isPlaying = true
    }
    mutating func pause() { isPlaying = false }
    mutating func seek(to position: TimeInterval) {
        guard position.isFinite else { return }
        self.position = min(max(position, 0), duration)
    }
    mutating func advance(elapsed: TimeInterval) {
        guard isPlaying, elapsed.isFinite, elapsed >= 0, speed.isFinite, speed > 0 else { return }
        position = min(duration, position + elapsed * speed)
        if position >= duration { isPlaying = false }
    }
}
