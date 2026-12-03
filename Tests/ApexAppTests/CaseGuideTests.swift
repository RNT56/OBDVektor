import ApexCore
import Foundation
import XCTest
@testable import ApexApp

final class CaseGuideTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 10_000)

    // MARK: Engine

    func testThresholdsProduceSupportsContradictsAndInconclusive() throws {
        let guide = try XCTUnwrap(CaseGuideLibrary.guide(id: "fuel.lean.b1"))
        func total(_ short: Double, _ long: Double) -> GuideCheckResult? {
            var evidence = GuideEvidence()
            evidence.series = [0x06: flat(short), 0x07: flat(long)]
            return GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "lean.total" }
        }
        let lean = try XCTUnwrap(total(8, 14))
        XCTAssertEqual(lean.verdict, .supports)
        XCTAssertEqual(try XCTUnwrap(lean.value), 22, accuracy: 0.001)
        XCTAssertEqual(lean.readings.map(\.pid), [0x06, 0x07])
        XCTAssertEqual(lean.readings.map(\.sampleCount), [20, 20])
        XCTAssertEqual(total(1, 1)?.verdict, .contradicts)
        XCTAssertEqual(total(3, 4)?.verdict, .inconclusive)
        XCTAssertEqual(total(-8, -9)?.verdict, .contradicts, "A rich correction contradicts a lean one.")
    }

    func testMissingSignalIsNeverAGuess() throws {
        let guide = try XCTUnwrap(CaseGuideLibrary.guide(id: "fuel.lean.b1"))
        var evidence = GuideEvidence()
        evidence.series = [0x06: flat(25)]
        let partial = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "lean.total" })
        XCTAssertEqual(partial.verdict, .notEnoughData)
        XCTAssertNil(partial.value)
        XCTAssertEqual(partial.gaps, [.signalMissing(0x07)])
        XCTAssertEqual(partial.readings.map(\.pid), [0x06], "The half that was measured is still quoted.")

        // Trims exist, but without speed the idle condition cannot be established.
        evidence.series = [0x06: flat(25), 0x07: flat(10), 0x0C: flat(750)]
        let idle = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "lean.idleVsLoad" })
        XCTAssertEqual(idle.verdict, .notEnoughData)
        XCTAssertTrue(idle.gaps.contains(.contextMissing(.idle, 0x0D)))

        // Idle was recorded, load never was.
        evidence.series[0x0D] = flat(0)
        let load = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "lean.load" })
        XCTAssertEqual(load.verdict, .notEnoughData)
        XCTAssertEqual(load.gaps.first, .conditionNotCaptured(.load, 0x06))

        let displacement = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "lean.idleAir" })
        XCTAssertEqual(displacement.verdict, .notEnoughData)
        XCTAssertTrue(displacement.gaps.contains(.displacementMissing))
    }

    func testEveryGuideOnEmptyEvidenceReportsOnlyMissingData() {
        for guide in CaseGuideLibrary.all {
            let evaluation = GuideEngine.evaluate(guide, evidence: GuideEvidence())
            XCTAssertFalse(evaluation.checks.isEmpty, guide.id)
            for check in evaluation.checks {
                XCTAssertEqual(check.verdict, .notEnoughData, "\(guide.id) \(check.id) must not judge without evidence.")
                XCTAssertFalse(check.gaps.isEmpty, "\(guide.id) \(check.id) must say what is missing.")
                for gap in check.gaps { XCTAssertFalse(GuidePresentation.gap(gap).isEmpty) }
            }
            XCTAssertFalse(evaluation.evidenceWeighted, guide.id)
            XCTAssertEqual(evaluation.causes.map(\.id), guide.causes.sorted { $0.prior > $1.prior }.map(\.id).stableOrder(as: guide.causes, by: evaluation),
                           "\(guide.id): without evidence the list is the typical order.")
        }
    }

    func testEveryGuideEvaluatesOnRichDemoEvidence() {
        let demo = demoVisit()
        for guide in CaseGuideLibrary.all {
            let evidence = GuideEvidence(visit: demo, ecu: "7E8", displacementLitres: 2.0)
            let evaluation = GuideEngine.evaluate(guide, evidence: evidence)
            let judged = evaluation.checks.filter { $0.verdict != .notEnoughData }
            XCTAssertFalse(judged.isEmpty, "\(guide.id) should find usable evidence in the demo visit.")
            for check in evaluation.checks {
                for reading in check.readings {
                    XCTAssertTrue(reading.value.isFinite)
                    for language in AppLanguage.allCases {
                        let line = GuidePresentation.reading(reading, language: language)
                        XCTAssertFalse(line.contains("%@") || line.contains("%d"), "\(guide.id) \(check.id)")
                    }
                }
                if check.verdict == .notEnoughData { XCTAssertTrue(!check.gaps.isEmpty || check.note != nil, "\(guide.id) \(check.id)") }
            }
            XCTAssertEqual(Set(evaluation.causes.map(\.id)).count, evaluation.causes.count)
            XCTAssertTrue(evaluation.causes.allSatisfy { $0.score >= 0 && $0.score.isFinite })
        }
    }

    func testEvidenceWeightsTheRankingOfCauses() throws {
        let guide = try XCTUnwrap(CaseGuideLibrary.guide(id: "fuel.lean.b1"))
        // Lean at idle, normal under load: unmetered air.
        var leak = GuideEvidence()
        leak.series = drive(idleTrim: (18, 6), loadTrim: (2, 3))
        let leakRanking = GuideEngine.evaluate(guide, evidence: leak)
        XCTAssertEqual(leakRanking.checks.first { $0.id == "lean.idleVsLoad" }?.verdict, .supports)
        XCTAssertEqual(leakRanking.checks.first { $0.id == "lean.load" }?.verdict, .contradicts)
        XCTAssertEqual(leakRanking.causes.first?.id, "vacuumLeak")
        XCTAssertEqual(leakRanking.causes.first?.strengthenedBy, ["lean.idleVsLoad"])
        XCTAssertTrue(leakRanking.evidenceWeighted)

        // Lean under load as well: fuel delivery moves ahead of the vacuum leak.
        var starved = GuideEvidence()
        starved.series = drive(idleTrim: (8, 6), loadTrim: (12, 8))
        let starvedRanking = GuideEngine.evaluate(guide, evidence: starved)
        XCTAssertEqual(starvedRanking.checks.first { $0.id == "lean.idleVsLoad" }?.verdict, .contradicts)
        XCTAssertEqual(starvedRanking.causes.first?.id, "fuelDelivery")
        XCTAssertTrue(try XCTUnwrap(starvedRanking.causes.first { $0.id == "vacuumLeak" }).weakenedBy.contains("lean.idleVsLoad"))

        // A manual check without a finding keeps the cause but moves it down.
        let checked = GuideEngine.evaluate(guide, evidence: leak, completedManualChecks: ["lean.m.hoses", "lean.m.smoke"])
        XCTAssertNotEqual(checked.causes.first?.id, "vacuumLeak")
        let demoted = try XCTUnwrap(checked.causes.first { $0.id == "vacuumLeak" })
        XCTAssertTrue(demoted.ruledOutManually)
        XCTAssertEqual(demoted.score, try XCTUnwrap(leakRanking.causes.first).score * GuideEngine.ruledOutFactor, accuracy: 0.0001)
    }

    func testRequirementFreezeFrameAndApplicabilityRules() throws {
        let thermostat = try XCTUnwrap(CaseGuideLibrary.guide(id: "temperature.thermostat"))
        var evidence = GuideEvidence()
        evidence.series = [0x05: flat(55), 0x1F: flat(120)]
        let early = try XCTUnwrap(GuideEngine.evaluate(thermostat, evidence: evidence).checks.first { $0.id == "thermostat.warm" })
        XCTAssertEqual(early.verdict, .notEnoughData, "Two minutes of running say nothing about the thermostat.")
        XCTAssertNotNil(early.note)
        evidence.series[0x1F] = flat(900)
        XCTAssertEqual(GuideEngine.evaluate(thermostat, evidence: evidence).checks.first { $0.id == "thermostat.warm" }?.verdict, .supports)
        XCTAssertEqual(GuideEngine.evaluate(thermostat, evidence: evidence).causes.first?.id, "thermostat")

        // A freeze frame of another code must not be read as evidence for this guide.
        evidence.freezeFrame = GuideFreezeFrame(trigger: "P0300", values: [0x05: 40, 0x1F: 900])
        let foreign = try XCTUnwrap(GuideEngine.evaluate(thermostat, evidence: evidence).checks.first { $0.id == "thermostat.freeze" })
        XCTAssertEqual(foreign.verdict, .notEnoughData)
        XCTAssertEqual(foreign.gaps.first, .freezeFrameOtherCode("P0300"))
        evidence.freezeFrame = GuideFreezeFrame(trigger: "P0128", values: [0x05: 40, 0x1F: 900])
        XCTAssertEqual(GuideEngine.evaluate(thermostat, evidence: evidence).checks.first { $0.id == "thermostat.freeze" }?.verdict, .supports)

        // Checks and causes follow the code that is actually reported.
        let voltage = try XCTUnwrap(CaseGuideLibrary.guide(id: "electrical.voltage"))
        var low = GuideEvidence()
        low.codes = ["P0562"]
        low.series = [0x42: flat(12.4), 0x0C: flat(800)]
        let lowResult = GuideEngine.evaluate(voltage, evidence: low)
        XCTAssertEqual(lowResult.activeCodes, ["P0562"])
        XCTAssertNil(lowResult.checks.first { $0.id == "voltage.over" })
        XCTAssertNil(lowResult.causes.first { $0.id == "regulator" })
        XCTAssertEqual(lowResult.checks.first { $0.id == "voltage.charging" }?.verdict, .supports)
        XCTAssertEqual(lowResult.causes.first?.id, "alternator")
        XCTAssertNotNil(GuideEngine.evaluate(voltage, evidence: GuideEvidence()).checks.first { $0.id == "voltage.over" },
                        "A manual run shows every check.")

        // Diesel: spark-ignition guides refuse to judge.
        let lean = try XCTUnwrap(CaseGuideLibrary.guide(id: "fuel.lean.b1"))
        var diesel = GuideEvidence()
        diesel.ignition = .compression
        diesel.series = [0x06: flat(20), 0x07: flat(10)]
        XCTAssertTrue(GuideEngine.evaluate(lean, evidence: diesel).checks.allSatisfy {
            $0.verdict == .notEnoughData && $0.gaps == [.compressionIgnition]
        })
    }

    func testCodeAndMonitorRules() throws {
        let catalyst = try XCTUnwrap(CaseGuideLibrary.guide(id: "catalyst.b1"))
        var evidence = GuideEvidence()
        evidence.codes = ["P0420"]
        XCTAssertEqual(GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.misfire" }?.verdict,
                       .notEnoughData, "An absent code means nothing before the fault memory was read.")
        evidence.codesRead = true
        XCTAssertEqual(GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.misfire" }?.verdict, .contradicts)
        evidence.codes.insert("P0302")
        let withMisfire = GuideEngine.evaluate(catalyst, evidence: evidence)
        XCTAssertEqual(withMisfire.checks.first { $0.id == "catalyst.misfire" }?.verdict, .supports)
        XCTAssertEqual(withMisfire.causes.first?.id, "upstreamFault")

        XCTAssertEqual(withMisfire.checks.first { $0.id == "catalyst.monitor" }?.gaps, [.monitorNotReported("Catalyst")])
        evidence.monitors = ["Catalyst": false]
        XCTAssertEqual(GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.monitor" }?.verdict, .inconclusive)
        evidence.monitors = ["Catalyst": true]
        XCTAssertEqual(GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.monitor" }?.verdict, .supports)
        evidence.codes = []
        XCTAssertEqual(GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.monitor" }?.verdict, .contradicts)
    }

    func testCatalystComparesDownstreamWithUpstreamSensor() throws {
        let catalyst = try XCTUnwrap(CaseGuideLibrary.guide(id: "catalyst.b1"))
        func verdict(downstream: [Double]) -> GuideCheckResult? {
            var evidence = GuideEvidence()
            evidence.series = [0x0C: flat(2200, count: 40), 0x05: flat(90, count: 40),
                               0x14: series((0..<40).map { $0 % 2 == 0 ? 0.1 : 0.85 }), 0x15: series(downstream)]
            return GuideEngine.evaluate(catalyst, evidence: evidence).checks.first { $0.id == "catalyst.mirror" }
        }
        XCTAssertEqual(verdict(downstream: (0..<40).map { $0 % 2 == 0 ? 0.15 : 0.8 })?.verdict, .supports)
        XCTAssertEqual(verdict(downstream: (0..<40).map { 0.62 + Double($0 % 3) * 0.02 })?.verdict, .contradicts)

        // An upstream sensor that does not switch (wideband) makes the comparison impossible.
        var wideband = GuideEvidence()
        wideband.series = [0x0C: flat(2200, count: 40), 0x05: flat(90, count: 40), 0x14: flat(0.45, count: 40), 0x15: flat(0.6, count: 40)]
        let result = try XCTUnwrap(GuideEngine.evaluate(catalyst, evidence: wideband).checks.first { $0.id == "catalyst.mirror" })
        XCTAssertEqual(result.verdict, .notEnoughData)
        XCTAssertNotNil(result.note)

        // Bank 2 sensors can only be assigned when the ECU states its sensor layout.
        var evidence = GuideEvidence()
        XCTAssertNil(evidence.pid(for: .oxygen(bank: 2, sensor: 1)))
        XCTAssertEqual(evidence.pid(for: .oxygen(bank: 1, sensor: 2)), 0x15)
        evidence.supportedPIDs = [0x13]
        XCTAssertEqual(evidence.pid(for: .oxygen(bank: 2, sensor: 1)), 0x18)
        XCTAssertEqual(evidence.pid(for: .oxygen(bank: 2, sensor: 2)), 0x19)
        evidence.supportedPIDs = [0x1D]
        XCTAssertEqual(evidence.pid(for: .oxygen(bank: 2, sensor: 1)), 0x16)
        XCTAssertEqual(evidence.pid(for: .oxygen(bank: 2, sensor: 2)), 0x17)
        let bank2 = try XCTUnwrap(CaseGuideLibrary.guide(id: "catalyst.b2"))
        XCTAssertEqual(GuideEngine.evaluate(bank2, evidence: GuideEvidence()).checks.first { $0.id == "catalyst.mirror" }?.gaps,
                       [.sensorLayoutUnknown])
    }

    func testRoughAirMassCheckNeedsDisplacementAndStaysCoarse() throws {
        let guide = try XCTUnwrap(CaseGuideLibrary.guide(id: "air.maf"))
        XCTAssertTrue(guide.needsDisplacement)
        var evidence = GuideEvidence()
        evidence.series = [0x10: flat(2.1), 0x0C: flat(750), 0x0D: flat(0), 0x05: flat(90)]
        XCTAssertEqual(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "maf.idleAir" }?.verdict, .notEnoughData)
        evidence.displacementLitres = 2.0
        let plausible = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "maf.idleAir" })
        XCTAssertEqual(plausible.verdict, .contradicts)
        XCTAssertEqual(try XCTUnwrap(plausible.value), 1.05, accuracy: 0.001)
        evidence.series[0x10] = flat(0.6)
        XCTAssertEqual(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "maf.idleAir" }?.verdict, .supports)
        evidence.series[0x10] = flat(1.2)
        XCTAssertEqual(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "maf.idleAir" }?.verdict, .inconclusive)
        XCTAssertTrue(guide.checks.first { $0.id == "maf.idleAir" }?.ruleOfThumb.resolved(language: .english).contains("Very rough") == true)
    }

    func testSpeedDropoutUsesTheSteepestFall() throws {
        let guide = try XCTUnwrap(CaseGuideLibrary.guide(id: "sensor.vss"))
        var evidence = GuideEvidence()
        evidence.series = [0x0D: series([50, 52, 51, 0, 50, 51, 52, 50])]
        let dropout = try XCTUnwrap(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "vss.dropout" })
        XCTAssertEqual(dropout.verdict, .supports)
        XCTAssertEqual(try XCTUnwrap(dropout.value), 51, accuracy: 0.001)
        evidence.series = [0x0D: series([50, 52, 51, 47, 44, 40, 38, 36])]
        XCTAssertEqual(GuideEngine.evaluate(guide, evidence: evidence).checks.first { $0.id == "vss.dropout" }?.verdict, .contradicts)
        evidence.series = [0x0D: flat(0)]
        let standing = GuideEngine.evaluate(guide, evidence: evidence)
        XCTAssertEqual(standing.checks.first { $0.id == "vss.present" }?.verdict, .inconclusive, "Zero speed may just be a parked car.")
        XCTAssertEqual(standing.checks.first { $0.id == "vss.dropout" }?.verdict, .notEnoughData)
    }

    // MARK: Lookup

    func testCodeLookupIncludingRanges() {
        let expected: [String: String] = [
            "P0171": "fuel.lean.b1", "P0174": "fuel.lean.b2", "P0172": "fuel.rich.b1", "P0175": "fuel.rich.b2",
            "P0300": "ignition.misfire", "P0301": "ignition.misfire", "P0304": "ignition.misfire", "P0312": "ignition.misfire",
            "P0420": "catalyst.b1", "P0430": "catalyst.b2", "P0101": "air.maf", "P0102": "air.maf", "P0103": "air.maf",
            "P0112": "temperature.iat", "P0113": "temperature.iat", "P0117": "temperature.ect", "P0118": "temperature.ect",
            "P0128": "temperature.thermostat", "P0130": "oxygen.b1s1", "P0135": "oxygen.b1s1", "P0136": "oxygen.b1s2",
            "P0141": "oxygen.b1s2", "P0401": "emissions.egr", "P0440": "emissions.evap", "P0442": "emissions.evap",
            "P0455": "emissions.evap", "P0456": "emissions.evap", "P0500": "sensor.vss", "P0505": "idle.control",
            "P0506": "idle.control", "P0507": "idle.control", "P0562": "electrical.voltage", "P0563": "electrical.voltage",
            "P0335": "sensor.crankcam", "P0340": "sensor.crankcam"
        ]
        for (code, id) in expected {
            XCTAssertEqual(CaseGuideLibrary.guides(forCode: code).map(\.id), [id], code)
        }
        for number in 300...312 {
            XCTAssertEqual(CaseGuideLibrary.guides(forCode: String(format: "P%04d", number)).map(\.id), ["ignition.misfire"])
        }
        XCTAssertEqual(CaseGuideLibrary.guides(forCode: " p0306 ").map(\.id), ["ignition.misfire"])
        for unknown in ["P0313", "P0299", "P030A", "P0173", "P0441", "C0300", "U0100", "P300", "P03001", "", "P0171X"] {
            XCTAssertTrue(CaseGuideLibrary.guides(forCode: unknown).isEmpty, unknown)
        }
        XCTAssertEqual(CaseGuideLibrary.guides(forCodes: ["P0420", "P0171", "P0303", "P0171"]).map(\.id),
                       ["fuel.lean.b1", "ignition.misfire", "catalyst.b1"], "Library order, each guide once.")
        XCTAssertEqual(GuideCodeRange.p(301...312).label, "P0301–P0312")
        XCTAssertEqual(GuideCodeRange.p(171).label, "P0171")
        XCTAssertEqual(Set(CaseGuideLibrary.all.map(\.id)).count, CaseGuideLibrary.all.count)
    }

    func testVisitOffersGuidesForCodesAndFreezeFrameTriggers() {
        var visit = demoVisit()
        XCTAssertEqual(CaseGuideLibrary.guides(for: visit).map(\.id), ["fuel.lean.b1", "electrical.voltage"])
        visit.snapshot.codes = []
        XCTAssertEqual(CaseGuideLibrary.guides(for: visit).map(\.id), ["fuel.lean.b1"], "The freeze-frame trigger still offers its guide.")
        visit.freezeFrame = nil
        XCTAssertTrue(CaseGuideLibrary.guides(for: visit).isEmpty)
        XCTAssertEqual(GuideEvidence.ecus(visit: demoVisit(), guide: CaseGuideLibrary.all[0]), ["7E8"])
        XCTAssertTrue(CaseGuideLibrary.evidencePIDs.isSuperset(of: CaseLeanGuideWindow.supportedPIDs))
        let known = Set(MetricDefinition.catalog.map(\.id))
        XCTAssertTrue(CaseGuideLibrary.evidencePIDs.isSubset(of: known), "Guides may only read signals the app records.")
    }

    // MARK: Structure and language

    func testGuideDefinitionsAreConsistent() {
        for guide in CaseGuideLibrary.all {
            XCTAssertFalse(guide.triggers.isEmpty, guide.id)
            XCTAssertGreaterThanOrEqual(guide.manualChecks.count, 3, guide.id)
            XCTAssertGreaterThanOrEqual(guide.causes.count, 3, guide.id)
            XCTAssertTrue(guide.closing.resolved(language: .english).contains("before replacing any part"), guide.id)
            XCTAssertTrue(guide.closing.resolved(language: .german).contains("vor jedem Teiletausch"), guide.id)
            let causes = Set(guide.causes.map(\.id))
            XCTAssertEqual(causes.count, guide.causes.count, guide.id)
            XCTAssertEqual(Set(guide.checks.map(\.id)).count, guide.checks.count, guide.id)
            XCTAssertEqual(Set(guide.manualChecks.map(\.id)).count, guide.manualChecks.count, guide.id)
            for check in guide.checks {
                XCTAssertTrue(Set(check.whenSupported.keys).union(check.whenContradicted.keys).isSubset(of: causes), "\(guide.id) \(check.id)")
                let rule = check.ruleOfThumb.resolved(language: .english).lowercased()
                XCTAssertTrue(rule.contains("rule of thumb"), "\(guide.id) \(check.id) must label its threshold as a rule of thumb.")
                XCTAssertTrue(check.ruleOfThumb.resolved(language: .german).contains("Faustregel"), "\(guide.id) \(check.id)")
            }
            for manual in guide.manualChecks {
                XCTAssertTrue(Set(manual.rulesOut).isSubset(of: causes), "\(guide.id) \(manual.id)")
            }
        }
    }

    func testEveryGuideStringResolvesInBothLanguages() throws {
        let german = try table(.german), english = try table(.english)
        XCTAssertEqual(Set(german.keys), Set(english.keys))
        var keys = Set(CaseGuideLibrary.all.flatMap(\.texts).map(\.key))
        keys.formUnion(try sourceKeys())
        XCTAssertGreaterThan(keys.count, 300)
        for key in keys {
            let translation = try XCTUnwrap(german[key], "No German text for: \(key)")
            XCTAssertFalse(translation.isEmpty)
            // A percent sign is followed by a no-break space in the tables, so no reader takes "% o" for a format specifier.
            XCTAssertEqual(english[key]?.replacingOccurrences(of: "%\u{00A0}", with: "% "), key, "English keys are the English text: \(key)")
            XCTAssertEqual(placeholders(key), placeholders(translation), key)
            // Only a few international words may legitimately read the same in both languages.
            if translation == key { XCTAssertTrue(["Minimum", "Maximum"].contains(key), "Untranslated in German: \(key)") }
            XCTAssertEqual(GuideCopy.text(key, language: .german), translation)
        }
        XCTAssertTrue(Set(german.keys).isSubset(of: keys), "Unused entries: \(Set(german.keys).subtracting(keys).sorted())")
        for text in CaseGuideLibrary.all.flatMap(\.texts) {
            for language in AppLanguage.allCases {
                XCTAssertFalse(text.resolved(language: language).contains("%@"), text.key)
            }
        }
        for language in AppLanguage.allCases {
            XCTAssertFalse(GuidePresentation.conditionsNote(language: language).contains("%d"))
            for verdict in GuideVerdict.allCases { XCTAssertFalse(GuidePresentation.verdict(verdict, language: language).isEmpty) }
            for condition in GuideCondition.allCases { XCTAssertFalse(GuidePresentation.condition(condition, language: language).isEmpty) }
        }
        XCTAssertEqual(GuidePresentation.verdict(.notEnoughData, language: .german), "Zu wenig Daten")
    }

    // MARK: The original P0171 guide on the engine

    func testLeanGuideUsesTheTechniciansMarkedPeriods() throws {
        var visit = demoVisit()
        visit.trace = []
        visit.snapshot.readings = []
        let idle = window(.idle, start: 0, [(0x06, 12, 5), (0x06, 16, 15), (0x07, 20, 5)])
        let load = window(.steadyLoad, start: 30, [(0x06, 5, 35), (0x07, 19, 35)])
        visit.leanWindows = [idle, load]
        let comparison = try XCTUnwrap(CaseLeanGuideComparison(idle: idle, load: load, visit: visit))
        let evidence = GuideEvidence(visit: visit, ecu: "7e8")
        XCTAssertEqual(evidence.markedIdle[0x06]?.value, 14)
        XCTAssertEqual(evidence.markedLoad[0x06]?.value, 5)
        XCTAssertEqual(try XCTUnwrap(evidence.markedLoad[0x06]).value - (try XCTUnwrap(evidence.markedIdle[0x06])).value,
                       comparison.meanChange(pid: 0x06))

        let guide = try XCTUnwrap(CaseGuideLibrary.guides(forCode: "P0171").first)
        let evaluation = GuideEngine.evaluate(guide, evidence: evidence)
        XCTAssertEqual(evaluation.activeCodes, ["P0171"])
        let result = try XCTUnwrap(evaluation.checks.first { $0.id == "lean.idleVsLoad" })
        XCTAssertEqual(result.verdict, .supports)
        XCTAssertEqual(try XCTUnwrap(result.value), 10, accuracy: 0.001)
        XCTAssertTrue(result.readings.allSatisfy { $0.basis == .markedPeriod })
        XCTAssertTrue(GuidePresentation.reading(result.readings[0], language: .english).contains("marked by the technician"))
        XCTAssertEqual(evaluation.causes.first?.id, "vacuumLeak")

        // The guide accepts exactly what the comparison accepts: an unconfirmed period is not evidence.
        visit.leanWindows[1].prerequisitesConfirmed = false
        let unconfirmed = GuideEvidence(visit: visit, ecu: "7E8")
        XCTAssertTrue(unconfirmed.markedIdle.isEmpty && unconfirmed.markedLoad.isEmpty)
        XCTAssertEqual(GuideEngine.evaluate(guide, evidence: unconfirmed).checks.first { $0.id == "lean.idleVsLoad" }?.verdict, .notEnoughData)
    }

    func testEvidenceKeepsOnlyValidSamplesOfTheSelectedControlUnit() {
        var visit = demoVisit()
        var wrongUnit = RecordedMeasurement(pid: 0x06, name: "x", value: 40, unit: "kPa", ecu: "7E8", timestamp: origin)
        wrongUnit.unit = "kPa"
        visit.trace = [
            RecordedMeasurement(pid: 0x06, name: "x", value: 10, unit: "%", ecu: "7E8", timestamp: origin),
            RecordedMeasurement(pid: 0x06, name: "x", value: 10, unit: "%", ecu: "7E8", timestamp: origin),
            RecordedMeasurement(pid: 0x06, name: "x", value: 90, unit: "%", ecu: "7E9", timestamp: origin),
            RecordedMeasurement(pid: 0x06, name: "x", value: .nan, unit: "%", ecu: "7E8", timestamp: origin.addingTimeInterval(1)),
            RecordedMeasurement(pid: 0x06, name: "x", value: 50, unit: "%", ecu: "7E8", timestamp: origin.addingTimeInterval(2), customSensorID: UUID()),
            wrongUnit
        ]
        let evidence = GuideEvidence(visit: visit, ecu: "7E8")
        XCTAssertEqual(evidence.series[0x06], [GuideSample(time: origin, value: 10)])
        XCTAssertEqual(evidence.freezeFrame?.trigger, "P0171")
        XCTAssertEqual(evidence.monitors["Catalyst"], true)
        XCTAssertEqual(evidence.ignition, .spark)
        XCTAssertTrue(evidence.codesRead)
        XCTAssertEqual(evidence.codes, ["P0171", "P0562"])
    }

    // MARK: Report

    @MainActor
    func testHandoffReportIncludesGuideResultsInTheReportLanguage() throws {
        var diagnosticCase = DiagnosticCase(title: "Lean", symptom: "Warning lamp")
        diagnosticCase.visits = [demoVisit()]
        let english = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english)
        XCTAssertTrue(english.contains("Guided checks"))
        XCTAssertTrue(english.contains("System too lean, bank 1"))
        XCTAssertTrue(english.contains("before replacing any part"))
        XCTAssertTrue(english.contains("Supports"))
        let german = try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .german)
        XCTAssertTrue(german.contains("Geführte Prüfungen"))
        XCTAssertTrue(german.contains("Gemisch zu mager, Bank 1"))
        XCTAssertTrue(german.contains("Bordspannung"))
        XCTAssertTrue(german.contains("Faustregel"))
        XCTAssertFalse(german.contains("Rule of thumb"))

        diagnosticCase.visits[0].snapshot.codes = []
        diagnosticCase.visits[0].freezeFrame = nil
        XCTAssertFalse(try DiagnosticCaseHandoff.html(for: diagnosticCase, language: .english).contains("Guided checks"))
    }

    // MARK: Fixtures

    private func series(_ values: [Double], step: TimeInterval = 1) -> [GuideSample] {
        values.enumerated().map { GuideSample(time: origin.addingTimeInterval(Double($0.offset) * step), value: $0.element) }
    }

    private func flat(_ value: Double, count: Int = 20) -> [GuideSample] { series(Array(repeating: value, count: count)) }

    /// Twenty seconds of warm idle followed by twenty seconds of steady driving.
    private func drive(idleTrim: (Double, Double), loadTrim: (Double, Double)) -> [UInt8: [GuideSample]] {
        func phases(_ idle: Double, _ load: Double) -> [GuideSample] {
            series(Array(repeating: idle, count: 20) + Array(repeating: load, count: 20))
        }
        return [0x06: phases(idleTrim.0, loadTrim.0), 0x07: phases(idleTrim.1, loadTrim.1),
                0x0C: phases(760, 2200), 0x0D: phases(0, 60), 0x05: phases(90, 90)]
    }

    private func window(_ condition: CaseLeanCondition, start: TimeInterval,
                        _ samples: [(UInt8, Double, TimeInterval)]) -> CaseLeanGuideWindow {
        CaseLeanGuideWindow(condition: condition, ecu: "7E8", startedAt: origin.addingTimeInterval(start),
            endedAt: origin.addingTimeInterval(start + 20),
            measurements: samples.map { RecordedMeasurement(pid: $0.0, name: "Captured", value: $0.1, unit: "%", ecu: "7E8",
                                                           timestamp: origin.addingTimeInterval($0.2)) },
            prerequisitesConfirmed: true)
    }

    /// A simulated visit with every signal the guides read: warm idle, then a steady drive. Not a real vehicle.
    private func demoVisit() -> DiagnosticCaseVisit {
        var trace: [RecordedMeasurement] = []
        func value(_ pid: UInt8, second: Int) -> Double {
            let driving = second >= 30
            let swing = second % 2 == 0 ? 1.0 : 0.0
            switch pid {
            case 0x04: return driving ? 45 : 22
            case 0x05: return 90
            case 0x06: return driving ? 3 : 19
            case 0x07: return driving ? 4 : 9
            case 0x08: return 1
            case 0x09: return 2
            case 0x0C: return driving ? 2200 + swing * 20 : 760 + swing * 20
            case 0x0D: return driving ? 60 : 0
            case 0x0F: return 28
            case 0x10: return driving ? 14 : 2.2
            case 0x14: return 0.1 + swing * 0.75
            case 0x15: return 0.62 + swing * 0.04
            case 0x18: return 0.15 + swing * 0.7
            case 0x19: return 0.6 + swing * 0.05
            case 0x1F: return 900 + Double(second)
            case 0x2C: return driving ? 20 : 0
            case 0x2D: return driving ? -4 : 0
            case 0x2F: return 55
            case 0x42: return 14.1 + swing * 0.1
            case 0x46: return 18
            default: return 0
            }
        }
        let pids: [UInt8] = [0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0C, 0x0D, 0x0F, 0x10, 0x14, 0x15, 0x18, 0x19,
                             0x1F, 0x2C, 0x2D, 0x2F, 0x42, 0x46]
        var latest: [MetricReading] = []
        for pid in pids {
            guard let definition = MetricDefinition.catalog.first(where: { $0.id == pid }) else { continue }
            for second in 0..<60 {
                trace.append(RecordedMeasurement(pid: pid, name: definition.name, value: value(pid, second: second),
                    unit: definition.unit, ecu: "7E8", timestamp: origin.addingTimeInterval(Double(second))))
            }
            latest.append(MetricReading(definition: definition, value: value(pid, second: 59),
                                        timestamp: origin.addingTimeInterval(59), ecu: "7E8"))
        }
        let monitors = ["Misfire", "Fuel system", "Catalyst", "Evaporative system", "Oxygen sensor", "Oxygen sensor heater", "EGR / VVT"]
            .map { ReadinessMonitor(name: $0, complete: true, ecu: "7E8") }
        let readiness = ECUReadinessStatus(ecu: "7E8", state: .success, lastAttemptAt: origin, lastSuccessAt: origin,
                                           milOn: true, reportedDTCCount: 2, monitors: monitors, ignitionType: .spark)
        let coverage = DiagnosticService.allCases.map {
            ECUDiagnosticCoverage(ecu: "7E8", service: $0, state: .success, lastAttemptAt: origin, lastSuccessAt: origin)
        }
        let snapshot = VehicleSnapshot(supportedPIDs: Set(pids).union([0x13]), readings: latest,
            codes: [DiagnosticCode(code: "P0171", status: .stored, ecu: "7E8"), DiagnosticCode(code: "P0562", status: .pending, ecu: "7E8")],
            monitors: monitors, timestamp: origin, diagnosticCoverage: coverage, readinessCoverage: [readiness])
        var visit = DiagnosticCaseVisit(capturedAt: origin, origin: .simulation, vehicleName: "Simulated vehicle",
                                        identityOrigin: "test", snapshot: snapshot)
        visit.trace = trace
        let frozen = [(UInt8(0x04), 24.0), (0x05, 88), (0x06, 21), (0x07, 12), (0x0C, 780), (0x0D, 0), (0x1F, 840), (0x42, 13.9)]
            .compactMap { pid, value in
                MetricDefinition.catalog.first { $0.id == pid }.map { MetricReading(definition: $0, value: value, timestamp: origin, ecu: "7E8") }
            }
        visit.freezeFrame = FreezeFrameResult(state: .captured, frames: [
            FreezeFrameSnapshot(ecu: "7E8", triggerCode: "P0171", readings: frozen, supportedPIDs: Set(frozen.map(\.definition.id)))
        ], timestamp: origin)
        return visit
    }

    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func table(_ language: AppLanguage) throws -> [String: String] {
        let url = root.appendingPathComponent("Sources/ApexCore/Resources/\(language.rawValue).lproj/CaseGuides.strings")
        let list = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(list as? [String: String])
    }

    /// Interface and engine copy is found in the sources, so a new string cannot ship without both languages.
    private func sourceKeys() throws -> Set<String> {
        let directory = root.appendingPathComponent("Sources/ApexApp")
        let regex = try NSRegularExpression(pattern: #"(?:GuideCopy\.(?:text|format)|GuideText)\(\s*"((?:[^"\\]|\\.)*)""#)
        var keys = Set<String>()
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where name.hasPrefix("CaseGuide") && name.hasSuffix(".swift") {
            let source = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                if let range = Range(match.range(at: 1), in: source) { keys.insert(String(source[range])) }
            }
        }
        return keys
    }

    private func placeholders(_ text: String) -> [String] {
        let regex = try? NSRegularExpression(pattern: #"%(?:\d+\$)?[@d]"#)
        return (regex?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }.sorted()
    }
}

private extension Array where Element == String {
    /// Sorting by prior is only stable in definition order; mirror the engine's tie-break for the comparison.
    func stableOrder(as causes: [GuideCause], by evaluation: GuideEvaluation) -> [String] {
        let active = Set(evaluation.causes.map(\.id))
        let index = Dictionary(causes.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let prior = Dictionary(causes.map { ($0.id, $0.prior) }, uniquingKeysWith: { first, _ in first })
        return filter(active.contains).sorted {
            (prior[$0] ?? 0) == (prior[$1] ?? 0) ? (index[$0] ?? 0) < (index[$1] ?? 0) : (prior[$0] ?? 0) > (prior[$1] ?? 0)
        }
    }
}
