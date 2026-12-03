import Foundation

/// One timestamped numeric sample used in validation and candidate-vs-reference overlay plots.
public struct ValidationPoint: Codable, Sendable, Equatable {
  public let timestamp: Date
  public let value: Double

  public init(timestamp: Date, value: Double) {
    self.timestamp = timestamp
    self.value = value
  }
}

/// Time-aligned candidate and reference series for rendering an overlay plot in the Profile Builder.
public struct ValidationOverlaySeries: Codable, Sendable, Equatable {
  public let candidatePoints: [ValidationPoint]
  public let referencePoints: [ValidationPoint]
  public let referenceLabel: String?
  public let referenceUnit: String?
  public let stimulusStart: Date?
  public let stimulusEnd: Date?

  public init(
    candidatePoints: [ValidationPoint], referencePoints: [ValidationPoint] = [],
    referenceLabel: String? = nil, referenceUnit: String? = nil,
    stimulusStart: Date? = nil, stimulusEnd: Date? = nil
  ) {
    self.candidatePoints = candidatePoints
    self.referencePoints = referencePoints
    self.referenceLabel = referenceLabel
    self.referenceUnit = referenceUnit
    self.stimulusStart = stimulusStart
    self.stimulusEnd = stimulusEnd
  }
}

/// Keep the evidence readable after a language switch, without repeating a vehicle measurement.
private struct ValidationText: Codable, Equatable, Sendable {
  let latestValue: String?
  let plausibility: String?
  let reasons: [String]
}

/// Deterministic validation outcome scored by the app against live vehicle reads.
public struct ValidationReport: Codable, Sendable, Equatable {
  public let answered: Bool
  public let sufficientLength: Bool
  public let sampleCount: Int
  public let distinctValues: Int
  public let minObserved: Double?
  public let maxObserved: Double?
  public let meanObserved: Double?
  private let originalValue: String?
  public var latestFormattedValue: String? { L10n.language == .german ? german?.latestValue ?? originalValue : originalValue }
  public let plausible: Bool
  private let originalNote: String?
  public var plausibilityNote: String? { L10n.language == .german ? german?.plausibility ?? originalNote : originalNote }
  /// Pearson r against the reference signal (-1...1), when paired samples exist.
  public let correlation: Double?
  /// Normalized root-mean-square error against the reference signal (0 = exact match).
  public let normalizedRMSE: Double?
  public let stimulusBaselineMean: Double?
  public let stimulusActiveMean: Double?
  public let stimulusDelta: Double?
  public let stimulusMatched: Bool?
  /// Overall deterministic confidence score in 0...1.
  public let confidence: Double
  public let recommendedTrust: DefinitionTrust
  private let originalReasons: [String]
  public var reasons: [String] { L10n.language == .german ? german?.reasons ?? originalReasons : originalReasons }
  private var german: ValidationText?

  private enum CodingKeys: String, CodingKey {
    case answered, sufficientLength, sampleCount, distinctValues, minObserved, maxObserved, meanObserved
    case plausible, correlation, normalizedRMSE, stimulusBaselineMean, stimulusActiveMean, stimulusDelta
    case stimulusMatched, confidence, recommendedTrust, overlay, german
    case originalValue = "latestFormattedValue", originalNote = "plausibilityNote", originalReasons = "reasons"
  }
  public let overlay: ValidationOverlaySeries

  public init(
    answered: Bool, sufficientLength: Bool, sampleCount: Int, distinctValues: Int,
    minObserved: Double?, maxObserved: Double?, meanObserved: Double?, latestFormattedValue: String?,
    plausible: Bool, plausibilityNote: String?, correlation: Double?, normalizedRMSE: Double?,
    stimulusBaselineMean: Double?, stimulusActiveMean: Double?, stimulusDelta: Double?,
    stimulusMatched: Bool?, confidence: Double, recommendedTrust: DefinitionTrust,
    reasons: [String], overlay: ValidationOverlaySeries
  ) {
    self.answered = answered
    self.sufficientLength = sufficientLength
    self.sampleCount = sampleCount
    self.distinctValues = distinctValues
    self.minObserved = minObserved
    self.maxObserved = maxObserved
    self.meanObserved = meanObserved
    self.originalValue = latestFormattedValue
    self.plausible = plausible
    self.originalNote = plausibilityNote
    self.correlation = correlation
    self.normalizedRMSE = normalizedRMSE
    self.stimulusBaselineMean = stimulusBaselineMean
    self.stimulusActiveMean = stimulusActiveMean
    self.stimulusDelta = stimulusDelta
    self.stimulusMatched = stimulusMatched
    self.confidence = confidence
    self.recommendedTrust = recommendedTrust
    self.originalReasons = reasons
    self.overlay = overlay
  }

  fileprivate init(
    answered: Bool, sufficientLength: Bool, sampleCount: Int, distinctValues: Int,
    minObserved: Double?, maxObserved: Double?, meanObserved: Double?, latestValue: LocalizedName?,
    plausible: Bool, note: LocalizedName?, correlation: Double?, normalizedRMSE: Double?,
    stimulusBaselineMean: Double?, stimulusActiveMean: Double?, stimulusDelta: Double?, stimulusMatched: Bool?,
    confidence: Double, recommendedTrust: DefinitionTrust, reasons: [LocalizedName], overlay: ValidationOverlaySeries
  ) {
    self.init(answered: answered, sufficientLength: sufficientLength, sampleCount: sampleCount, distinctValues: distinctValues,
              minObserved: minObserved, maxObserved: maxObserved, meanObserved: meanObserved, latestFormattedValue: latestValue?.en,
              plausible: plausible, plausibilityNote: note?.en, correlation: correlation, normalizedRMSE: normalizedRMSE,
              stimulusBaselineMean: stimulusBaselineMean, stimulusActiveMean: stimulusActiveMean, stimulusDelta: stimulusDelta,
              stimulusMatched: stimulusMatched, confidence: confidence, recommendedTrust: recommendedTrust,
              reasons: reasons.map(\.en), overlay: overlay)
    german = ValidationText(latestValue: latestValue?.de, plausibility: note?.de, reasons: reasons.map { $0.de ?? $0.en })
  }
}

/// Decodes draft definitions against observed vehicle samples and computes objective
/// correlation, stimulus-reaction, and plausibility scores.
public enum DefinitionValidator {
  /// Validates a draft `ParameterDefinition` against live raw samples, optional reference
  /// telemetry (OBD-II or F4xx mirrors), and an optional marked stimulus window.
  public static func validate(
    parameter: ParameterDefinition,
    samples: [RecordSample],
    reference: [ValidationPoint] = [],
    referenceLabel: String? = nil,
    referenceUnit: String? = nil,
    stimulus: StimulusWindow? = nil
  ) -> ValidationReport {
    let orderedSamples = samples.sorted { $0.timestamp < $1.timestamp }
    let requiredBytes = (parameter.offset ?? 0) + (parameter.length ?? 1)
    let answered = !orderedSamples.isEmpty

    guard answered else {
      return ValidationReport(
        answered: false, sufficientLength: false, sampleCount: 0, distinctValues: 0,
        minObserved: nil, maxObserved: nil, meanObserved: nil, latestValue: nil,
        plausible: false, note: message("validation.noResponse"),
        correlation: nil, normalizedRMSE: nil,
        stimulusBaselineMean: nil, stimulusActiveMean: nil, stimulusDelta: nil, stimulusMatched: nil,
        confidence: 0.05, recommendedTrust: .hypothesis,
        reasons: [message("validation.unanswered")],
        overlay: ValidationOverlaySeries(candidatePoints: [], referencePoints: reference, referenceLabel: referenceLabel, referenceUnit: referenceUnit)
      )
    }

    let validLengthSamples = orderedSamples.filter { $0.bytes.count >= requiredBytes }
    let sufficientLength = !validLengthSamples.isEmpty

    guard sufficientLength else {
      let actual = orderedSamples.last?.bytes.count ?? 0
      return ValidationReport(
        answered: true, sufficientLength: false, sampleCount: orderedSamples.count, distinctValues: 0,
        minObserved: nil, maxObserved: nil, meanObserved: nil, latestValue: nil,
        plausible: false, note: message("validation.length", actual, requiredBytes),
        correlation: nil, normalizedRMSE: nil,
        stimulusBaselineMean: nil, stimulusActiveMean: nil, stimulusDelta: nil, stimulusMatched: nil,
        confidence: 0.1, recommendedTrust: .hypothesis,
        reasons: [message("validation.short", actual, requiredBytes)],
        overlay: ValidationOverlaySeries(candidatePoints: [], referencePoints: reference, referenceLabel: referenceLabel, referenceUnit: referenceUnit)
      )
    }

    // Text-only records cannot be numerically correlated; they answer cleanly and await confirmation.
    if parameter.text == true {
      let decoded = validLengthSamples.compactMap { parameter.string(in: $0.bytes) }
      let plausible = !decoded.isEmpty
      return ValidationReport(
        answered: true, sufficientLength: true, sampleCount: validLengthSamples.count,
        distinctValues: Set(decoded).count,
        minObserved: nil, maxObserved: nil, meanObserved: nil, latestValue: decoded.last.map { LocalizedName(en: $0) },
        plausible: plausible, note: plausible ? message("validation.ascii") : message("validation.nonPrintable"),
        correlation: nil, normalizedRMSE: nil,
        stimulusBaselineMean: nil, stimulusActiveMean: nil, stimulusDelta: nil, stimulusMatched: nil,
        confidence: plausible ? 0.55 : 0.25, recommendedTrust: .answered,
        reasons: [plausible ? message("validation.text", decoded.last ?? "") : message("validation.notASCII")],
        overlay: ValidationOverlaySeries(candidatePoints: [], referencePoints: reference, referenceLabel: referenceLabel, referenceUnit: referenceUnit)
      )
    }

    let candidatePoints: [ValidationPoint] = validLengthSamples.compactMap { sample in
      guard let decoded = parameter.value(in: sample.bytes), decoded.isFinite else { return nil }
      return ValidationPoint(timestamp: sample.timestamp, value: decoded)
    }

    guard !candidatePoints.isEmpty else {
      return ValidationReport(
        answered: true, sufficientLength: true, sampleCount: validLengthSamples.count, distinctValues: 0,
        minObserved: nil, maxObserved: nil, meanObserved: nil, latestValue: nil,
        plausible: false, note: message("validation.invalid"),
        correlation: nil, normalizedRMSE: nil,
        stimulusBaselineMean: nil, stimulusActiveMean: nil, stimulusDelta: nil, stimulusMatched: nil,
        confidence: 0.15, recommendedTrust: .hypothesis,
        reasons: [message("validation.noValues")],
        overlay: ValidationOverlaySeries(candidatePoints: [], referencePoints: reference, referenceLabel: referenceLabel, referenceUnit: referenceUnit)
      )
    }

    let values = candidatePoints.map(\.value)
    let minVal = values.min()!
    let maxVal = values.max()!
    let meanVal = values.reduce(0, +) / Double(values.count)
    let distinctCount = Set(values.map { ($0 * 10_000).rounded() }).count

    let latestFormatted: LocalizedName
    if let lastBytes = validLengthSamples.last?.bytes, let enumText = parameter.enumeration(in: lastBytes) {
      latestFormatted = enumText
    } else {
      func display(_ language: AppLanguage) -> String {
        let num = values.last!.formatted(.number.precision(.fractionLength(parameter.decimals ?? 1)).locale(language.locale))
        return parameter.unit.map { num + " " + L10n.text($0, language: language) } ?? num
      }
      latestFormatted = LocalizedName(en: display(.english), de: display(.german))
    }

    // 1. Plausible physical range check
    let (plausible, plausibilityNote) = evaluatePlausibility(
      parameter: parameter, minVal: minVal, maxVal: maxVal, rawSamples: validLengthSamples
    )

    // 2. Reference signal correlation
    let sortedRef = reference.filter { $0.value.isFinite }.sorted { $0.timestamp < $1.timestamp }
    let corrResult = evaluateCorrelation(candidate: candidatePoints, reference: sortedRef)

    // 3. Stimulus window reaction
    let stimResult = evaluateStimulus(candidate: candidatePoints, stimulus: stimulus, isEnum: parameter.values != nil || parameter.bitLength == 1)

    // 4. Score & trust promotion
    var score = 0.25
    var reasons: [LocalizedName] = [message("validation.positive", validLengthSamples.count, orderedSamples.last?.bytes.count ?? 0)]

    if plausible {
      score += 0.15
      if let note = plausibilityNote { reasons.append(note) }
    } else {
      score -= 0.12
      if let note = plausibilityNote { reasons.append(note) }
    }

    var validatedByReference = false
    if let corr = corrResult {
      if let r = corr.pearson {
        let absR = abs(r)
        if absR >= 0.85, corr.pairedCount >= 4 {
          let magnitudeBonus: Double
          if let nrmse = corr.nrmse, nrmse <= 0.12 {
            magnitudeBonus = 0.55
            reasons.append(message("validation.strong", r, nrmse * 100))
          } else if let nrmse = corr.nrmse, nrmse <= 0.30 {
            magnitudeBonus = 0.45
            reasons.append(message("validation.high", r, nrmse * 100))
          } else {
            magnitudeBonus = 0.34
            reasons.append(message("validation.shape", r))
          }
          score += magnitudeBonus
          if r >= 0.85, (corr.nrmse ?? 1) <= 0.30 { validatedByReference = true }
        } else if absR >= 0.60, corr.pairedCount >= 4 {
          score += 0.18
          reasons.append(message("validation.moderate", r))
        } else {
          reasons.append(message("validation.weak", r))
        }
      } else if let nrmse = corr.nrmse, nrmse <= 0.05, corr.pairedCount >= 2 {
        // Both signals are steady and match closely in value (e.g. steady coolant temp or battery voltage).
        score += 0.38
        validatedByReference = true
        reasons.append(message("validation.steady", nrmse * 100))
      }
    }

    var validatedByStimulus = false
    if let stim = stimResult {
      if stim.matched {
        score += 0.48
        validatedByStimulus = true
        reasons.append(message("validation.responded", stim.delta))
      } else {
        score -= 0.08
        reasons.append(message("validation.unexpected", stim.delta))
      }
    }

    // Bonus for non-constant live dynamics when no reference/stimulus was provided yet
    if corrResult == nil && stimResult == nil && distinctCount >= 3 && plausible {
      score += 0.10
      reasons.append(message("validation.dynamic", distinctCount))
    }

    let clampedConfidence = min(max(score, 0.05), 0.99)
    let trust: DefinitionTrust
    if plausible && clampedConfidence >= 0.72 && (validatedByReference || validatedByStimulus) {
      trust = .validated
    } else {
      trust = .answered
    }

    let overlay = ValidationOverlaySeries(
      candidatePoints: candidatePoints,
      referencePoints: sortedRef,
      referenceLabel: referenceLabel,
      referenceUnit: referenceUnit,
      stimulusStart: stimulus?.stimulusStartedAt,
      stimulusEnd: stimulus?.stimulusEndedAt
    )

    return ValidationReport(
      answered: true,
      sufficientLength: true,
      sampleCount: candidatePoints.count,
      distinctValues: distinctCount,
      minObserved: minVal,
      maxObserved: maxVal,
      meanObserved: meanVal,
      latestValue: latestFormatted,
      plausible: plausible,
      note: plausibilityNote,
      correlation: corrResult?.pearson,
      normalizedRMSE: corrResult?.nrmse,
      stimulusBaselineMean: stimResult?.baselineMean,
      stimulusActiveMean: stimResult?.activeMean,
      stimulusDelta: stimResult?.delta,
      stimulusMatched: stimResult?.matched,
      confidence: clampedConfidence,
      recommendedTrust: trust,
      reasons: reasons,
      overlay: overlay
    )
  }

  /// Convenience helper that produces an updated `DefinitionEvidence` from a `ValidationReport`.
  public static func attachEvidence(
    to existing: DefinitionEvidence?, report: ValidationReport,
    referencePID: String? = nil, stimulus: StimulusWindow? = nil,
    aiDrafted: Bool? = nil, now: Date = Date()
  ) -> DefinitionEvidence {
    var ev = existing ?? DefinitionEvidence()
    ev.correlation = report.correlation
    ev.stimulusPrompt = stimulus?.prompt ?? ev.stimulusPrompt
    ev.stimulusDelta = report.stimulusDelta ?? ev.stimulusDelta
    ev.referencePID = referencePID ?? ev.referencePID
    ev.sampleCount = report.sampleCount
    ev.minObserved = report.minObserved
    ev.maxObserved = report.maxObserved
    if let aiDrafted { ev.aiDrafted = aiDrafted }
    ev.recordedAt = now
    return ev
  }

  // MARK: - Helpers

  private static func message(_ key: String, _ arguments: CVarArg...) -> LocalizedName {
    func render(_ language: AppLanguage) -> String {
      let template = L10n.text(key, table: "ProfileBuilder", language: language)
      return String(format: template, locale: language.locale, arguments: arguments)
    }
    return LocalizedName(en: render(.english), de: render(.german))
  }

  private static func evaluatePlausibility(
    parameter: ParameterDefinition, minVal: Double, maxVal: Double, rawSamples: [RecordSample]
  ) -> (Bool, LocalizedName?) {
    if let values = parameter.values, !values.isEmpty {
      let matched = rawSamples.filter { parameter.enumeration(in: $0.bytes) != nil }.count
      let ratio = Double(matched) / Double(max(rawSamples.count, 1))
      if ratio >= 0.8 {
        return (true, message("validation.states", Int((ratio * 100).rounded())))
      }
      return (false, message("validation.fewStates", Int((ratio * 100).rounded())))
    }

    if let low = parameter.expectedMin, let high = parameter.expectedMax {
      let ok = minVal >= low && maxVal <= high
      return (ok, ok ? message("validation.inRange", low, high) : message("validation.outside", minVal, maxVal, low, high))
    }

    if let unit = parameter.unit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
      let bounds: ClosedRange<Double>?
      switch unit.lowercased() {
      case "rpm": bounds = 0...15_000
      case "km/h": bounds = 0...400
      case "mph": bounds = 0...250
      case "°c", "c": bounds = -60...250
      case "°f", "f": bounds = -76...480
      case "%": bounds = -100...105
      case "v": bounds = 0...1000
      case "mv": bounds = -5000...50_000
      case "a": bounds = -1500...1500
      case "bar": bounds = -1.5...3000
      case "kpa": bounds = -150...300_000
      case "psi": bounds = -20...45_000
      case "°", "deg": bounds = -720...720
      case "g/s": bounds = 0...2000
      case "l/h", "l/100km": bounds = 0...250
      case "nm": bounds = -2000...3000
      case "kw": bounds = -1000...2000
      default: bounds = nil
      }
      if let bounds {
        let ok = bounds.contains(minVal) && bounds.contains(maxVal)
        return (ok, ok ? message("validation.unit", unit) : message("validation.unitOutside", minVal, maxVal, unit))
      }
    }
    return (true, message("validation.finite", minVal, maxVal))
  }

  private struct CorrelationMetrics {
    let pearson: Double?
    let nrmse: Double?
    let pairedCount: Int
  }

  private static func evaluateCorrelation(
    candidate: [ValidationPoint], reference: [ValidationPoint], toleranceSeconds: TimeInterval = 3.0
  ) -> CorrelationMetrics? {
    guard !candidate.isEmpty, !reference.isEmpty else { return nil }
    var xs: [Double] = []
    var ys: [Double] = []

    for point in candidate {
      guard let interpolated = interpolate(at: point.timestamp, in: reference, tolerance: toleranceSeconds) else { continue }
      xs.append(point.value)
      ys.append(interpolated)
    }
    guard xs.count >= 2 else { return nil }

    let n = Double(xs.count)
    let meanX = xs.reduce(0, +) / n
    let meanY = ys.reduce(0, +) / n
    var cov = 0.0, varX = 0.0, varY = 0.0, sqErr = 0.0
    for (x, y) in zip(xs, ys) {
      let dx = x - meanX
      let dy = y - meanY
      cov += dx * dy
      varX += dx * dx
      varY += dy * dy
      let diff = x - y
      sqErr += diff * diff
    }

    let rmse = sqrt(sqErr / n)
    let spanY = max((ys.max() ?? 0) - (ys.min() ?? 0), abs(meanY), 1.0)
    let nrmse = rmse / spanY

    let denom = sqrt(varX * varY)
    let pearson: Double? = denom > 1e-9 ? min(max(cov / denom, -1.0), 1.0) : nil
    return CorrelationMetrics(pearson: pearson, nrmse: nrmse, pairedCount: xs.count)
  }

  private static func interpolate(at time: Date, in sorted: [ValidationPoint], tolerance: TimeInterval) -> Double? {
    guard let first = sorted.first, let last = sorted.last else { return nil }
    if time < first.timestamp {
      return first.timestamp.timeIntervalSince(time) <= tolerance ? first.value : nil
    }
    if time > last.timestamp {
      return time.timeIntervalSince(last.timestamp) <= tolerance ? last.value : nil
    }
    // Binary search for surrounding bracket
    var low = 0
    var high = sorted.count - 1
    while low + 1 < high {
      let mid = (low + high) / 2
      if sorted[mid].timestamp <= time { low = mid } else { high = mid }
    }
    let a = sorted[low]
    let b = sorted[high]
    let dt = b.timestamp.timeIntervalSince(a.timestamp)
    if dt <= 1e-9 { return a.value }
    if min(time.timeIntervalSince(a.timestamp), b.timestamp.timeIntervalSince(time)) > tolerance { return nil }
    let t = time.timeIntervalSince(a.timestamp) / dt
    return a.value + (b.value - a.value) * t
  }

  private struct StimulusMetrics {
    let baselineMean: Double
    let activeMean: Double
    let delta: Double
    let matched: Bool
  }

  private static func evaluateStimulus(
    candidate: [ValidationPoint], stimulus: StimulusWindow?, isEnum: Bool
  ) -> StimulusMetrics? {
    guard let stimulus, let start = stimulus.stimulusStartedAt, let end = stimulus.stimulusEndedAt else { return nil }
    let baseline = candidate.filter { $0.timestamp < start }.map(\.value)
    let active = candidate.filter { $0.timestamp >= start && $0.timestamp <= end }.map(\.value)
    guard baseline.count >= 1, active.count >= 1 else { return nil }

    let baseMean = baseline.reduce(0, +) / Double(baseline.count)
    let activeMean = active.reduce(0, +) / Double(active.count)
    let delta = activeMean - baseMean
    let baseVariance = baseline.map { ($0 - baseMean) * ($0 - baseMean) }.reduce(0, +) / Double(max(baseline.count, 1))
    let baseStd = sqrt(baseVariance)
    let threshold = isEnum ? 0.5 : max(baseStd * 1.5, abs(baseMean) * 0.03, 0.25)

    let matched: Bool
    switch stimulus.expectedDirection {
    case .increase: matched = delta > threshold
    case .decrease: matched = delta < -threshold
    case .toggle:
      let baseSet = Set(baseline.map { $0.rounded() })
      let activeSet = Set(active.map { $0.rounded() })
      matched = baseSet != activeSet && abs(delta) >= 0.5
    case .change: matched = abs(delta) > threshold
    }
    return StimulusMetrics(baselineMean: baseMean, activeMean: activeMean, delta: delta, matched: matched)
  }
}
