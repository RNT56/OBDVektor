import ApexCore
import Foundation

/// Guide copy lives in its own table. Keys are the English text, so a missing German entry is visible.
enum GuideCopy {
    static let table = "CaseGuides"

    static func text(_ key: String, language: AppLanguage? = nil) -> String {
        L10n.text(key, table: table, language: language)
    }

    static func format(_ key: String, language: AppLanguage? = nil, _ arguments: CVarArg...) -> String {
        String(format: text(key, language: language), locale: locale(language), arguments: arguments)
    }

    static func locale(_ language: AppLanguage?) -> Locale {
        (language ?? L10n.language).locale
    }

    static func number(_ value: Double, decimals: Int, language: AppLanguage? = nil) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).locale(locale(language)))
    }
}

/// Text stays a key until it is shown, so a guide renders in the report language and follows a language switch.
struct GuideText: Hashable, Sendable {
    let key: String
    let arguments: [String]

    init(_ key: String, _ arguments: String...) {
        self.key = key
        self.arguments = arguments
    }

    func resolved(language: AppLanguage? = nil) -> String {
        let template = GuideCopy.text(key, language: language)
        return arguments.isEmpty ? template : String(format: template, arguments: arguments)
    }
}

/// Generic codes are decimal. A code with hex digits is manufacturer-specific and matches no range.
struct GuideCodeRange: Hashable, Sendable {
    let family: String
    let numbers: ClosedRange<Int>

    static func p(_ numbers: ClosedRange<Int>) -> GuideCodeRange { GuideCodeRange(family: "P", numbers: numbers) }
    static func p(_ number: Int) -> GuideCodeRange { GuideCodeRange(family: "P", numbers: number...number) }

    static func parse(_ code: String) -> (family: String, number: Int)? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard text.count == 5, let first = text.first, "PCBU".contains(first) else { return nil }
        let digits = text.dropFirst()
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits) else { return nil }
        return (String(first), number)
    }

    func contains(_ code: String) -> Bool {
        guard let parsed = Self.parse(code) else { return false }
        return parsed.family == family && numbers.contains(parsed.number)
    }

    var label: String {
        let first = family + String(format: "%04d", numbers.lowerBound)
        return numbers.count == 1 ? first : first + "–" + family + String(format: "%04d", numbers.upperBound)
    }
}

enum GuideVerdict: String, Sendable, CaseIterable {
    case supports, contradicts, inconclusive, notEnoughData
}

/// Limits are inclusive. `never` lets a check state only one direction when the other cannot be known.
enum GuideBand: Sendable, Equatable {
    case above(Double)
    case below(Double)
    case within(ClosedRange<Double>)
    case outside(ClosedRange<Double>)
    case never

    func contains(_ value: Double) -> Bool {
        switch self {
        case .above(let limit): value >= limit
        case .below(let limit): value <= limit
        case .within(let range): range.contains(value)
        case .outside(let range): !range.contains(value)
        case .never: false
        }
    }
}

/// Operating conditions are derived from recorded speed, rpm and coolant, never assumed.
enum GuideCondition: String, Sendable, CaseIterable {
    case any, running, idle, load, warm, standstill, warmStandstill, moving

    static let runningRPM = 400.0
    static let idleRPM = 400.0...1200.0
    static let standstillSpeed = 2.0
    static let loadRPM = 1500.0
    static let loadSpeed = 30.0
    static let warmCoolant = 70.0
    static let movingSpeed = 20.0
    /// A context sample further away than this does not describe the measured sample.
    static let contextTolerance: TimeInterval = 3

    var contextPIDs: [UInt8] {
        switch self {
        case .any: []
        case .running: [0x0C]
        case .idle, .load, .standstill: [0x0C, 0x0D]
        case .warm: [0x0C, 0x05]
        case .warmStandstill: [0x0C, 0x0D, 0x05]
        case .moving: [0x0D]
        }
    }

    func holds(rpm: Double?, speed: Double?, coolant: Double?) -> Bool {
        switch self {
        case .any: return true
        case .running: return (rpm ?? 0) >= Self.runningRPM
        case .idle:
            guard let rpm, let speed else { return false }
            return Self.idleRPM.contains(rpm) && speed <= Self.standstillSpeed
        case .standstill:
            guard let rpm, let speed else { return false }
            return rpm >= Self.runningRPM && speed <= Self.standstillSpeed
        case .load:
            guard let rpm, let speed else { return false }
            return rpm >= Self.loadRPM && speed >= Self.loadSpeed
        case .warm:
            guard let rpm, let coolant else { return false }
            return rpm >= Self.runningRPM && coolant >= Self.warmCoolant
        case .warmStandstill:
            guard let coolant else { return false }
            return GuideCondition.standstill.holds(rpm: rpm, speed: speed, coolant: coolant) && coolant >= Self.warmCoolant
        case .moving: return (speed ?? 0) >= Self.movingSpeed
        }
    }
}

enum GuideStatistic: String, Sendable {
    case mean, minimum, maximum, span
    /// Largest decrease per second between neighbouring samples; exposes dropouts no vehicle can produce.
    case steepestFall

    func minimumSamples(conditioned: Bool) -> Int {
        switch self {
        case .mean, .minimum, .maximum: conditioned ? 3 : 1
        case .span: 8
        case .steepestFall: 5
        }
    }
}

enum GuideSource: String, Sendable { case live, freezeFrame }

/// Oxygen sensor PIDs depend on the sensor layout the ECU reports, so they are resolved against the evidence.
enum GuideSignal: Hashable, Sendable {
    case pid(UInt8)
    case oxygen(bank: Int, sensor: Int)
}

struct GuideMeasure: Hashable, Sendable {
    var signal: GuideSignal
    var statistic: GuideStatistic = .mean
    var condition: GuideCondition = .any
    var source: GuideSource = .live

    static func live(_ pid: UInt8, _ statistic: GuideStatistic = .mean, _ condition: GuideCondition = .any) -> GuideValue {
        .measure(GuideMeasure(signal: .pid(pid), statistic: statistic, condition: condition))
    }

    static func frozen(_ pid: UInt8) -> GuideValue {
        .measure(GuideMeasure(signal: .pid(pid), source: .freezeFrame))
    }

    static func oxygen(bank: Int, sensor: Int, _ statistic: GuideStatistic, _ condition: GuideCondition) -> GuideValue {
        .measure(GuideMeasure(signal: .oxygen(bank: bank, sensor: sensor), statistic: statistic, condition: condition))
    }
}

/// A small expression tree keeps every guide declarative while still quoting each measured leaf.
indirect enum GuideValue: Sendable {
    case measure(GuideMeasure)
    case constant(Double)
    /// Entered by the technician. Generic OBD-II does not report displacement.
    case displacement
    case sum(GuideValue, GuideValue)
    case difference(GuideValue, GuideValue)
    case ratio(GuideValue, GuideValue)
    case magnitude(GuideValue)

    var measures: [GuideMeasure] {
        switch self {
        case .measure(let measure): [measure]
        case .constant, .displacement: []
        case .sum(let a, let b), .difference(let a, let b), .ratio(let a, let b): a.measures + b.measures
        case .magnitude(let value): value.measures
        }
    }

    var needsDisplacement: Bool {
        switch self {
        case .displacement: true
        case .measure, .constant: false
        case .sum(let a, let b), .difference(let a, let b), .ratio(let a, let b): a.needsDisplacement || b.needsDisplacement
        case .magnitude(let value): value.needsDisplacement
        }
    }
}

/// A requirement that is measured but not met yields "not enough data" with its own explanation.
struct GuideRequirement: Sendable {
    let value: GuideValue
    let band: GuideBand
    let unmet: GuideText
}

enum GuideRule: Sendable {
    case value(GuideValue, unit: String, decimals: Int, supports: GuideBand, contradicts: GuideBand,
               requires: [GuideRequirement] = [])
    /// A completed readiness monitor confirms a present code, or clears the suspicion when the code is gone.
    case monitor(String)
    /// Every group must be reported in the visit; one code from any range of a group satisfies it.
    case codes(allOf: [[GuideCodeRange]], absent: GuideVerdict)
}

struct GuideCheck: Identifiable, Sendable {
    let id: String
    let title: GuideText
    let rule: GuideRule
    /// States the threshold and its limits in plain words; shown with every result.
    let ruleOfThumb: GuideText
    var appliesTo: [GuideCodeRange]? = nil
    /// Weight added to a cause when the check supports / contradicts its statement.
    var whenSupported: [String: Double] = [:]
    var whenContradicted: [String: Double] = [:]
}

struct GuideManualCheck: Identifiable, Sendable {
    let id: String
    let title: GuideText
    var appliesTo: [GuideCodeRange]? = nil
    /// Causes that become less likely once the technician has done this check without a finding.
    var rulesOut: [String] = []
}

struct GuideCause: Identifiable, Sendable {
    let id: String
    let title: GuideText
    /// Typical order without evidence; higher is more common.
    let prior: Double
    var appliesTo: [GuideCodeRange]? = nil
}

struct CaseGuide: Identifiable, Sendable {
    let id: String
    let title: GuideText
    let triggers: [GuideCodeRange]
    let introduction: GuideText
    var sparkIgnitionOnly = false
    let checks: [GuideCheck]
    let manualChecks: [GuideManualCheck]
    let causes: [GuideCause]
    var closing = GuideText("Confirm the suspected cause with a direct measurement or test before replacing any part. The thresholds here are conservative rules of thumb, not manufacturer limits; the vehicle-specific data decides.")

    func matches(_ code: String) -> Bool { triggers.contains { $0.contains(code) } }
    var triggerLabel: String { triggers.map(\.label).joined(separator: ", ") }

    var needsDisplacement: Bool {
        checks.contains { check in
            if case .value(let value, _, _, _, _, let requires) = check.rule {
                return value.needsDisplacement || requires.contains { $0.value.needsDisplacement }
            }
            return false
        }
    }

    /// Mode 01 PIDs the guide can use; the case trace keeps these when they were polled.
    var evidencePIDs: Set<UInt8> {
        var result = Set<UInt8>()
        for check in checks {
            guard case .value(let value, _, _, _, _, let requires) = check.rule else { continue }
            for measure in value.measures + requires.flatMap(\.value.measures) {
                switch measure.signal {
                case .pid(let pid): result.insert(pid)
                case .oxygen: result.formUnion(0x14...0x1B)
                }
                result.formUnion(measure.condition.contextPIDs)
            }
        }
        return result
    }

    var texts: [GuideText] {
        var result = [title, introduction, closing]
        for check in checks {
            result += [check.title, check.ruleOfThumb]
            if case .value(_, _, _, _, _, let requires) = check.rule { result += requires.map(\.unmet) }
        }
        return result + manualChecks.map(\.title) + causes.map(\.title)
    }
}

enum GuideBasis: String, Sendable {
    case trace, currentValue, markedPeriod, freezeFrame
}

struct GuideReading: Sendable {
    let measure: GuideMeasure
    let pid: UInt8
    let value: Double
    let sampleCount: Int
    let basis: GuideBasis
}

/// Why a number could not be produced. Every gap ends in "not enough data".
enum GuideGap: Hashable, Sendable, Error {
    case signalMissing(UInt8)
    case contextMissing(GuideCondition, UInt8)
    case conditionNotCaptured(GuideCondition, UInt8)
    case tooFewSamples(UInt8, have: Int, need: Int)
    case freezeFrameMissing
    case freezeFrameOtherCode(String)
    case freezeValueMissing(UInt8)
    case sensorLayoutUnknown
    case displacementMissing
    case undefinedRatio
    case monitorNotReported(String)
    case codesNotRead
    case compressionIgnition
}

struct GuideCheckResult: Identifiable, Sendable {
    var id: String { check.id }
    let check: GuideCheck
    let verdict: GuideVerdict
    let value: Double?
    let readings: [GuideReading]
    let gaps: [GuideGap]
    /// An unmet requirement or the state of a monitor / code check.
    let note: GuideText?
}

struct GuideCauseResult: Identifiable, Sendable {
    var id: String { cause.id }
    let cause: GuideCause
    let score: Double
    let strengthenedBy: [String]
    let weakenedBy: [String]
    let ruledOutManually: Bool
}

struct GuideEvaluation: Sendable {
    let guide: CaseGuide
    /// Trigger codes of this guide that the visit reports. Empty when the guide is run manually.
    let activeCodes: [String]
    let checks: [GuideCheckResult]
    let manualChecks: [GuideManualCheck]
    let causes: [GuideCauseResult]

    /// False while the list is only the typical order.
    var evidenceWeighted: Bool {
        causes.contains { !$0.strengthenedBy.isEmpty || !$0.weakenedBy.isEmpty || $0.ruledOutManually }
    }
}

enum GuideEngine {
    /// A manual check done without a finding keeps the cause visible but moves it down.
    static let ruledOutFactor = 0.25

    static func evaluate(_ guide: CaseGuide, evidence: GuideEvidence,
                         completedManualChecks: Set<String> = []) -> GuideEvaluation {
        let active = evidence.codes.filter(guide.matches).sorted()
        func applies(_ ranges: [GuideCodeRange]?) -> Bool {
            guard let ranges, !active.isEmpty else { return true }
            return active.contains { code in ranges.contains { $0.contains(code) } }
        }
        let outOfScope = guide.sparkIgnitionOnly && evidence.ignition == .compression
        let results = guide.checks.filter { applies($0.appliesTo) }.map { check in
            outOfScope
                ? GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: [],
                                   gaps: [.compressionIgnition], note: nil)
                : result(check, guide: guide, evidence: evidence, active: active)
        }
        let manual = guide.manualChecks.filter { applies($0.appliesTo) }
        let ruledOut = Set(manual.filter { completedManualChecks.contains($0.id) }.flatMap(\.rulesOut))
        var ranked: [(index: Int, result: GuideCauseResult)] = []
        for (index, cause) in guide.causes.filter({ applies($0.appliesTo) }).enumerated() {
            var score: Double = cause.prior
            var stronger: [String] = []
            var weaker: [String] = []
            for result in results {
                let weight: Double
                switch result.verdict {
                case .supports: weight = result.check.whenSupported[cause.id] ?? 0
                case .contradicts: weight = result.check.whenContradicted[cause.id] ?? 0
                case .inconclusive, .notEnoughData: weight = 0
                }
                guard weight != 0 else { continue }
                score += weight
                if weight > 0 { stronger.append(result.check.id) } else { weaker.append(result.check.id) }
            }
            score = max(0, score)
            let manuallyRuledOut = ruledOut.contains(cause.id)
            if manuallyRuledOut { score *= ruledOutFactor }
            ranked.append((index, GuideCauseResult(cause: cause, score: score, strengthenedBy: stronger,
                                                   weakenedBy: weaker, ruledOutManually: manuallyRuledOut)))
        }
        ranked.sort { $0.result.score == $1.result.score ? $0.index < $1.index : $0.result.score > $1.result.score }
        let causes = ranked.map(\.result)
        return GuideEvaluation(guide: guide, activeCodes: active, checks: results, manualChecks: manual, causes: causes)
    }

    private static func result(_ check: GuideCheck, guide: CaseGuide, evidence: GuideEvidence,
                               active: [String]) -> GuideCheckResult {
        switch check.rule {
        case .value(let value, _, _, let supports, let contradicts, let requires):
            var readings: [GuideReading] = []
            var gaps: [GuideGap] = []
            for requirement in requires {
                let computed = compute(requirement.value, guide: guide, evidence: evidence)
                readings += computed.readings
                gaps += computed.gaps
                if let number = computed.value, !requirement.band.contains(number) {
                    return GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: readings,
                                            gaps: unique(gaps), note: requirement.unmet)
                }
            }
            let computed = compute(value, guide: guide, evidence: evidence)
            readings += computed.readings
            gaps += computed.gaps
            guard gaps.isEmpty, let number = computed.value, number.isFinite else {
                return GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: readings,
                                        gaps: unique(gaps), note: nil)
            }
            let verdict: GuideVerdict = supports.contains(number) ? .supports
                : (contradicts.contains(number) ? .contradicts : .inconclusive)
            return GuideCheckResult(check: check, verdict: verdict, value: number, readings: readings, gaps: [], note: nil)

        case .monitor(let name):
            guard let complete = evidence.monitors[name] else {
                return GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: [],
                                        gaps: [.monitorNotReported(name)], note: nil)
            }
            guard complete else {
                return GuideCheckResult(check: check, verdict: .inconclusive, value: nil, readings: [], gaps: [],
                    note: GuideText("The monitor has not completed since the fault memory was last cleared, so it says nothing yet."))
            }
            if !active.isEmpty {
                return GuideCheckResult(check: check, verdict: .supports, value: nil, readings: [], gaps: [],
                    note: GuideText("The monitor has completed and the code is reported."))
            }
            guard evidence.codesRead else {
                return GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: [],
                                        gaps: [.codesNotRead], note: nil)
            }
            return GuideCheckResult(check: check, verdict: .contradicts, value: nil, readings: [], gaps: [],
                note: GuideText("The monitor has completed and none of the guide's codes is reported in this visit."))

        case .codes(let groups, let absent):
            let matched = groups.map { group in evidence.codes.filter { code in group.contains { $0.contains(code) } } }
            if matched.allSatisfy({ !$0.isEmpty }) {
                return GuideCheckResult(check: check, verdict: .supports, value: nil, readings: [], gaps: [],
                    note: GuideText("Reported in this visit: %@", Array(Set(matched.flatMap { $0 })).sorted().joined(separator: ", ")))
            }
            guard evidence.codesRead else {
                return GuideCheckResult(check: check, verdict: .notEnoughData, value: nil, readings: [],
                                        gaps: [.codesNotRead], note: nil)
            }
            return GuideCheckResult(check: check, verdict: absent, value: nil, readings: [], gaps: [],
                note: GuideText("Not reported in this visit: %@", groups.map { $0.map(\.label).joined(separator: " / ") }.joined(separator: ", ")))
        }
    }

    private static func unique(_ gaps: [GuideGap]) -> [GuideGap] {
        var seen = Set<GuideGap>()
        return gaps.filter { seen.insert($0).inserted }
    }

    private struct Computation {
        var value: Double?
        var readings: [GuideReading] = []
        var gaps: [GuideGap] = []
    }

    private static func compute(_ value: GuideValue, guide: CaseGuide, evidence: GuideEvidence) -> Computation {
        func pair(_ a: GuideValue, _ b: GuideValue, _ combine: (Double, Double) -> Double?) -> Computation {
            let first = compute(a, guide: guide, evidence: evidence)
            let second = compute(b, guide: guide, evidence: evidence)
            var result = Computation(value: nil, readings: first.readings + second.readings, gaps: first.gaps + second.gaps)
            if let x = first.value, let y = second.value {
                if let combined = combine(x, y) { result.value = combined } else { result.gaps.append(.undefinedRatio) }
            }
            return result
        }
        switch value {
        case .measure(let measure):
            switch evidence.reading(measure, triggers: guide.triggers) {
            case .success(let reading): return Computation(value: reading.value, readings: [reading])
            case .failure(let gap): return Computation(value: nil, gaps: [gap])
            }
        case .constant(let number): return Computation(value: number)
        case .displacement:
            guard let litres = evidence.displacementLitres, litres.isFinite, litres > 0 else {
                return Computation(value: nil, gaps: [.displacementMissing])
            }
            return Computation(value: litres)
        case .sum(let a, let b): return pair(a, b) { $0 + $1 }
        case .difference(let a, let b): return pair(a, b) { $0 - $1 }
        case .ratio(let a, let b): return pair(a, b) { abs($1) < 1e-9 ? nil : $0 / $1 }
        case .magnitude(let inner):
            var result = compute(inner, guide: guide, evidence: evidence)
            result.value = result.value.map(abs)
            return result
        }
    }
}
