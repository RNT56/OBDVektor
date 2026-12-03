import ApexCore
import Foundation

struct GuideSample: Sendable, Equatable {
    let time: Date
    let value: Double
}

/// A mean the technician captured in a marked period; preferred over a condition derived from the trace.
struct GuideMarkedMean: Sendable, Equatable {
    let value: Double
    let sampleCount: Int
}

struct GuideFreezeFrame: Sendable, Equatable {
    let trigger: String
    let values: [UInt8: Double]
}

/// Everything a guide may read, for one ECU of one visit. Absent fields stay absent.
struct GuideEvidence: Sendable {
    var ecu = ""
    /// Codes of every ECU in the visit, so combinations across modules are visible.
    var codes: Set<String> = []
    /// True once a fault-memory service answered; an absent code means nothing before that.
    var codesRead = false
    var series: [UInt8: [GuideSample]] = [:]
    var current: [UInt8: Double] = [:]
    var freezeFrame: GuideFreezeFrame? = nil
    var monitors: [String: Bool] = [:]
    var supportedPIDs: Set<UInt8> = []
    var ignition: OBDIgnitionType? = nil
    var markedIdle: [UInt8: GuideMarkedMean] = [:]
    var markedLoad: [UInt8: GuideMarkedMean] = [:]
    var displacementLitres: Double? = nil

    init() {}

    init(visit: DiagnosticCaseVisit, ecu: String, displacementLitres: Double? = nil) {
        let address = ecu.uppercased()
        self.ecu = address
        self.displacementLitres = displacementLitres
        let snapshot = visit.snapshot
        let triggers = visit.freezeFrame?.frames.map(\.triggerCode).filter { !$0.isEmpty } ?? []
        codes = Set((snapshot.codes.map(\.code) + triggers).map { $0.uppercased() })
        codesRead = snapshot.diagnosticCoverage.contains { $0.service.status != nil && $0.state == .success }
        supportedPIDs = snapshot.supportedPIDs

        let units = Dictionary(MetricDefinition.catalog.map { ($0.id, $0.unit) }, uniquingKeysWith: { first, _ in first })
        var grouped: [UInt8: [GuideSample]] = [:]
        for sample in visit.trace where sample.customSensorID == nil && sample.value.isFinite
            && sample.ecu.uppercased() == address && units[sample.pid] == sample.unit {
            grouped[sample.pid, default: []].append(GuideSample(time: sample.timestamp, value: sample.value))
        }
        for (pid, samples) in grouped {
            var seen = Set<Date>()
            series[pid] = samples.sorted { $0.time < $1.time }.filter { seen.insert($0.time).inserted }
        }
        for reading in snapshot.readings where reading.ecu.uppercased() == address && reading.value.isFinite {
            current[reading.definition.id] = reading.value
        }
        if let frame = visit.freezeFrame?.frames.first(where: { $0.ecu.uppercased() == address && !$0.triggerCode.isEmpty }) {
            var values: [UInt8: Double] = [:]
            for reading in frame.readings where reading.value.isFinite { values[reading.definition.id] = reading.value }
            freezeFrame = GuideFreezeFrame(trigger: frame.triggerCode.uppercased(), values: values)
        }
        let readiness = snapshot.readinessCoverage.filter { $0.ecu.uppercased() == address && $0.state == .success }
        for monitor in readiness.flatMap(\.monitors) { monitors[monitor.name] = monitor.complete }
        ignition = snapshot.readinessCoverage.first { $0.ecu.uppercased() == address && $0.ignitionType != nil }?.ignitionType

        // Only a comparison the P0171 guide itself accepts counts as marked evidence.
        let windows = visit.leanWindows.filter { $0.ecu.uppercased() == address }.sorted { $0.capturedAt > $1.capturedAt }
        if let idle = windows.first(where: { $0.condition == .idle }),
           let load = windows.first(where: { $0.condition == .steadyLoad }),
           let comparison = CaseLeanGuideComparison(idle: idle, load: load, visit: visit) {
            for pid in CaseLeanGuideWindow.supportedPIDs {
                let before = comparison.idle.summary(pid: pid)
                let after = comparison.load.summary(pid: pid)
                if let mean = before.mean { markedIdle[pid] = GuideMarkedMean(value: mean, sampleCount: before.count) }
                if let mean = after.mean { markedLoad[pid] = GuideMarkedMean(value: mean, sampleCount: after.count) }
            }
        }
    }

    /// ECUs worth offering: those reporting one of the guide's codes first, otherwise every ECU with evidence.
    static func ecus(visit: DiagnosticCaseVisit, guide: CaseGuide) -> [String] {
        let frames = visit.freezeFrame?.frames ?? []
        let reporting = visit.snapshot.codes.filter { guide.matches($0.code) }.map(\.ecu)
            + frames.filter { guide.matches($0.triggerCode) }.map(\.ecu)
        if !reporting.isEmpty { return Array(Set(reporting.map { $0.uppercased() })).sorted() }
        let present = visit.snapshot.readings.map(\.ecu) + visit.trace.map(\.ecu) + frames.map(\.ecu)
            + visit.snapshot.readinessCoverage.map(\.ecu) + visit.snapshot.identity.ecuAddresses
        return Array(Set(present.map { $0.uppercased() })).sorted()
    }

    /// PID 13 numbers sensors 1–4 per bank; PID 1D numbers two per bank. Bank 1 sensors 1 and 2 agree in both.
    func pid(for signal: GuideSignal) -> UInt8? {
        switch signal {
        case .pid(let pid): return pid
        case .oxygen(let bank, let sensor):
            guard sensor >= 1 else { return nil }
            if bank == 1, sensor <= 2 { return UInt8(0x13 + sensor) }
            let fourPerBank = supportedPIDs.contains(0x13), twoPerBank = supportedPIDs.contains(0x1D)
            guard fourPerBank != twoPerBank else { return nil }
            if fourPerBank, (1...2).contains(bank), sensor <= 4 { return UInt8(0x13 + (bank - 1) * 4 + sensor) }
            if twoPerBank, (1...4).contains(bank), sensor <= 2 { return UInt8(0x13 + (bank - 1) * 2 + sensor) }
            return nil
        }
    }

    func reading(_ measure: GuideMeasure, triggers: [GuideCodeRange]) -> Result<GuideReading, GuideGap> {
        guard let pid = pid(for: measure.signal) else { return .failure(.sensorLayoutUnknown) }
        if measure.source == .freezeFrame {
            guard let frame = freezeFrame else { return .failure(.freezeFrameMissing) }
            guard triggers.contains(where: { $0.contains(frame.trigger) }) else {
                return .failure(.freezeFrameOtherCode(frame.trigger))
            }
            guard let value = frame.values[pid] else { return .failure(.freezeValueMissing(pid)) }
            return .success(GuideReading(measure: measure, pid: pid, value: value, sampleCount: 1, basis: .freezeFrame))
        }
        if measure.statistic == .mean {
            let marked = measure.condition == .idle ? markedIdle[pid] : (measure.condition == .load ? markedLoad[pid] : nil)
            if let marked {
                return .success(GuideReading(measure: measure, pid: pid, value: marked.value,
                                             sampleCount: marked.sampleCount, basis: .markedPeriod))
            }
        }
        let recorded = series[pid] ?? []
        let conditioned = measure.condition != .any
        let need = measure.statistic.minimumSamples(conditioned: conditioned)
        if recorded.isEmpty {
            guard !conditioned, need == 1, let value = current[pid] else { return .failure(.signalMissing(pid)) }
            return .success(GuideReading(measure: measure, pid: pid, value: value, sampleCount: 1, basis: .currentValue))
        }
        var samples = recorded
        if conditioned {
            for context in measure.condition.contextPIDs where (series[context] ?? []).isEmpty {
                return .failure(.contextMissing(measure.condition, context))
            }
            samples = recorded.filter { sample in
                measure.condition.holds(rpm: nearest(0x0C, at: sample.time), speed: nearest(0x0D, at: sample.time),
                                        coolant: nearest(0x05, at: sample.time))
            }
            guard !samples.isEmpty else { return .failure(.conditionNotCaptured(measure.condition, pid)) }
        }
        guard samples.count >= need, let value = Self.statistic(measure.statistic, samples) else {
            return .failure(.tooFewSamples(pid, have: samples.count, need: need))
        }
        return .success(GuideReading(measure: measure, pid: pid, value: value, sampleCount: samples.count, basis: .trace))
    }

    private func nearest(_ pid: UInt8, at time: Date) -> Double? {
        guard let samples = series[pid], !samples.isEmpty else { return nil }
        var low = 0, high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time < time { low = middle + 1 } else { high = middle }
        }
        let candidates = [low - 1, low].filter { samples.indices.contains($0) }
        guard let best = candidates.min(by: {
            abs(samples[$0].time.timeIntervalSince(time)) < abs(samples[$1].time.timeIntervalSince(time))
        }), abs(samples[best].time.timeIntervalSince(time)) <= GuideCondition.contextTolerance else { return nil }
        return samples[best].value
    }

    private static func statistic(_ statistic: GuideStatistic, _ samples: [GuideSample]) -> Double? {
        let values = samples.map(\.value)
        guard let lowest = values.min(), let highest = values.max() else { return nil }
        switch statistic {
        case .mean: return values.reduce(0, +) / Double(values.count)
        case .minimum: return lowest
        case .maximum: return highest
        case .span: return highest - lowest
        case .steepestFall:
            // Neighbours further apart than this belong to different moments, not to one dropout.
            var steepest: Double?
            for (before, after) in zip(samples, samples.dropFirst()) {
                let interval = after.time.timeIntervalSince(before.time)
                guard interval >= 0.2, interval <= 3 else { continue }
                steepest = max(steepest ?? 0, (before.value - after.value) / interval)
            }
            return steepest
        }
    }
}

/// Turns results into sentences; shared by the workspace and the offline report so both quote the same numbers.
enum GuidePresentation {
    static func metricName(_ pid: UInt8, language: AppLanguage? = nil) -> String {
        guard let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else {
            return String(format: "PID %02X", pid)
        }
        return L10n.text(definition.name, language: language)
    }

    static func unit(_ pid: UInt8, statistic: GuideStatistic) -> String {
        let unit = MetricDefinition.catalog.first { $0.id == pid }?.unit ?? ""
        return statistic == .steepestFall && !unit.isEmpty ? unit + "/s" : unit
    }

    static func verdict(_ verdict: GuideVerdict, language: AppLanguage? = nil) -> String {
        switch verdict {
        case .supports: GuideCopy.text("Supports", language: language)
        case .contradicts: GuideCopy.text("Contradicts", language: language)
        case .inconclusive: GuideCopy.text("Inconclusive", language: language)
        case .notEnoughData: GuideCopy.text("Not enough data", language: language)
        }
    }

    static func statistic(_ statistic: GuideStatistic, language: AppLanguage? = nil) -> String {
        switch statistic {
        case .mean: GuideCopy.text("mean", language: language)
        case .minimum: GuideCopy.text("minimum", language: language)
        case .maximum: GuideCopy.text("maximum", language: language)
        case .span: GuideCopy.text("span", language: language)
        case .steepestFall: GuideCopy.text("steepest fall", language: language)
        }
    }

    static func condition(_ condition: GuideCondition, language: AppLanguage? = nil) -> String {
        switch condition {
        case .any: GuideCopy.text("whole recording", language: language)
        case .running: GuideCopy.text("engine running", language: language)
        case .idle: GuideCopy.text("idle", language: language)
        case .load: GuideCopy.text("driving under load", language: language)
        case .warm: GuideCopy.text("engine warm", language: language)
        case .standstill: GuideCopy.text("engine running at standstill", language: language)
        case .warmStandstill: GuideCopy.text("warm engine at standstill", language: language)
        case .moving: GuideCopy.text("vehicle moving", language: language)
        }
    }

    static func reading(_ reading: GuideReading, language: AppLanguage? = nil) -> String {
        let decimals = MetricDefinition.catalog.first { $0.id == reading.pid }?.decimals ?? 1
        let digits = reading.measure.statistic == .mean || reading.measure.statistic == .steepestFall ? max(decimals, 1) : decimals
        let number = GuideCopy.number(reading.value, decimals: digits, language: language)
        let unit = unit(reading.pid, statistic: reading.measure.statistic)
        let value = unit.isEmpty ? number : number + " " + unit
        let name = metricName(reading.pid, language: language)
        switch reading.basis {
        case .freezeFrame:
            return GuideCopy.format("%@: %@ (freeze frame)", language: language, name, value)
        case .currentValue:
            return GuideCopy.format("%@: %@ (single current value, no trace)", language: language, name, value)
        case .markedPeriod:
            return GuideCopy.format("%@, %@, %@: %@ (%d samples, period marked by the technician)", language: language,
                                    name, statistic(reading.measure.statistic, language: language),
                                    condition(reading.measure.condition, language: language), value, reading.sampleCount)
        case .trace:
            return GuideCopy.format("%@, %@, %@: %@ (%d samples)", language: language,
                                    name, statistic(reading.measure.statistic, language: language),
                                    condition(reading.measure.condition, language: language), value, reading.sampleCount)
        }
    }

    static func gap(_ gap: GuideGap, language: AppLanguage? = nil) -> String {
        switch gap {
        case .signalMissing(let pid):
            return GuideCopy.format("%@ was not recorded for this control unit.", language: language, metricName(pid, language: language))
        case .contextMissing(let condition, let pid):
            return GuideCopy.format("The condition “%@” cannot be determined: %@ was not recorded.", language: language,
                                    self.condition(condition, language: language), metricName(pid, language: language))
        case .conditionNotCaptured(let condition, let pid):
            return GuideCopy.format("No samples of %@ were recorded in the condition “%@”.", language: language,
                                    metricName(pid, language: language), self.condition(condition, language: language))
        case .tooFewSamples(let pid, let have, let need):
            return GuideCopy.format("%@: only %d of at least %d samples needed.", language: language,
                                    metricName(pid, language: language), have, need)
        case .freezeFrameMissing:
            return GuideCopy.text("No freeze frame was captured for this control unit.", language: language)
        case .freezeFrameOtherCode(let code):
            return GuideCopy.format("The freeze frame belongs to %@, not to a code of this guide.", language: language, code)
        case .freezeValueMissing(let pid):
            return GuideCopy.format("The freeze frame does not contain %@.", language: language, metricName(pid, language: language))
        case .sensorLayoutUnknown:
            return GuideCopy.text("The oxygen sensor layout reported by the control unit is unknown, so the sensor cannot be assigned.", language: language)
        case .displacementMissing:
            return GuideCopy.text("Engine displacement has not been entered.", language: language)
        case .undefinedRatio:
            return GuideCopy.text("The reference value is zero, so no ratio can be formed.", language: language)
        case .monitorNotReported(let name):
            return GuideCopy.format("The control unit did not report the readiness monitor “%@”.", language: language,
                                    L10n.text(name, language: language))
        case .codesNotRead:
            return GuideCopy.text("The fault memory was not read successfully in this visit.", language: language)
        case .compressionIgnition:
            return GuideCopy.text("The control unit reports compression ignition (diesel); this guide only covers spark-ignition engines.", language: language)
        }
    }

    /// The computed figure a threshold was applied to, when it is more than a single quoted reading.
    static func value(_ result: GuideCheckResult, language: AppLanguage? = nil) -> String? {
        guard let value = result.value, case .value(_, let unit, let decimals, _, _, _) = result.check.rule else { return nil }
        let number = GuideCopy.number(value, decimals: decimals, language: language)
        return GuideCopy.format("Assessed value: %@", language: language, unit.isEmpty ? number : number + " " + unit)
    }

    /// The definitions behind every derived condition, so the technician can see what "idle" meant.
    static func conditionsNote(language: AppLanguage? = nil) -> String {
        GuideCopy.format("Operating conditions are derived from the recording as rules of thumb: engine running from %d rpm; idle %d–%d rpm at no more than %d km/h; under load from %d rpm at %d km/h or more; warm from %d °C coolant; moving from %d km/h. Samples that cannot be assigned are left out.",
                         language: language, Int(GuideCondition.runningRPM), Int(GuideCondition.idleRPM.lowerBound),
                         Int(GuideCondition.idleRPM.upperBound), Int(GuideCondition.standstillSpeed),
                         Int(GuideCondition.loadRPM), Int(GuideCondition.loadSpeed), Int(GuideCondition.warmCoolant),
                         Int(GuideCondition.movingSpeed))
    }
}
