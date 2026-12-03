import ApexCore
import Foundation

/// Guides for generic powertrain codes. Every threshold is a conventional rule of thumb, not vehicle data.
enum CaseGuideLibrary {
    static let all: [CaseGuide] = [
        lean(bank: 1), lean(bank: 2), rich(bank: 1), rich(bank: 2), misfire,
        catalyst(bank: 1), catalyst(bank: 2), airMass, intakeAirTemperature, coolantSensor, thermostat,
        oxygenSensor(sensor: 1), oxygenSensor(sensor: 2), exhaustGasRecirculation, evaporativeSystem,
        vehicleSpeed, idleControl, systemVoltage, crankCamSensor
    ]

    /// Kept in the case trace so a later guide run finds what was polled.
    static let evidencePIDs: Set<UInt8> = all.reduce(into: []) { $0.formUnion($1.evidencePIDs) }

    static func guide(id: String) -> CaseGuide? { all.first { $0.id == id } }

    static func guides(forCode code: String) -> [CaseGuide] { all.filter { $0.matches(code) } }

    static func guides(forCodes codes: some Sequence<String>) -> [CaseGuide] {
        let reported = Array(codes)
        return all.filter { guide in reported.contains(where: guide.matches) }
    }

    /// Stored, pending and permanent codes and freeze-frame triggers all offer their guide.
    static func guides(for visit: DiagnosticCaseVisit) -> [CaseGuide] {
        guides(forCodes: visit.snapshot.codes.map(\.code) + (visit.freezeFrame?.frames.map(\.triggerCode) ?? []))
    }

    // MARK: Shared building blocks

    static func trimTotal(bank: Int, _ condition: GuideCondition = .any) -> GuideValue {
        let short: UInt8 = bank == 1 ? 0x06 : 0x08, long: UInt8 = bank == 1 ? 0x07 : 0x09
        return .sum(GuideMeasure.live(short, .mean, condition), GuideMeasure.live(long, .mean, condition))
    }

    static func frozenTrimTotal(bank: Int) -> GuideValue {
        .sum(GuideMeasure.frozen(bank == 1 ? 0x06 : 0x08), GuideMeasure.frozen(bank == 1 ? 0x07 : 0x09))
    }

    /// Idle air mass per litre, scaled to 750 rpm. Deliberately coarse; see the rule text.
    static let idleAirPerLitre: GuideValue = .ratio(
        .ratio(GuideMeasure.live(0x10, .mean, .warmStandstill), .displacement),
        .ratio(GuideMeasure.live(0x0C, .mean, .warmStandstill), .constant(750)))

    static let idleAirRule = GuideText("Very rough rule of thumb: a warm naturally aspirated petrol engine draws about 1 g/s of air per litre of displacement at idle (scaled here to 750 rpm). Only values far outside 0.5–2.0 g/s per litre count as conspicuous; 0.7–1.5 is unremarkable. Diesel, turbocharged and throttle-free engines deviate, so this never replaces the manufacturer's value.")

    static let misfireCodes = GuideCodeRange.p(300...312)

    // MARK: Mixture

    static func lean(bank: Int) -> CaseGuide {
        let b = String(bank)
        return CaseGuide(
            id: "fuel.lean.b\(bank)",
            title: GuideText("System too lean, bank %@", b),
            triggers: [.p(bank == 1 ? 171 : 174)],
            introduction: GuideText("The control unit is adding fuel and has reached its correction limit. The guide compares fuel trims at idle and under load: unmetered air shows mostly at idle, a fuel delivery or air-mass problem mostly under load."),
            sparkIgnitionOnly: true,
            checks: [
                GuideCheck(id: "lean.total", title: GuideText("Fuel trims show a lean correction (bank %@)", b),
                    rule: .value(trimTotal(bank: bank), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                    ruleOfThumb: GuideText("Rule of thumb: short-term plus long-term fuel trim within about ±5 % is unremarkable. A sum of +10 % or more means the control unit is clearly adding fuel. Manufacturer limits differ.")),
                GuideCheck(id: "lean.idleVsLoad", title: GuideText("The lean correction is clearly larger at idle than under load (bank %@)", b),
                    rule: .value(.difference(trimTotal(bank: bank, .idle), trimTotal(bank: bank, .load)), unit: "%", decimals: 1,
                                 supports: .above(8), contradicts: .below(3)),
                    ruleOfThumb: GuideText("Rule of thumb: if the total trim at idle is at least 8 percentage points higher than under load, unmetered air (vacuum leak) is the classic cause, because a leak matters less as air flow rises. A difference under 3 points speaks against it."),
                    whenSupported: ["vacuumLeak": 3, "pcv": 1.5], whenContradicted: ["vacuumLeak": -1]),
                GuideCheck(id: "lean.load", title: GuideText("The lean correction persists under load (bank %@)", b),
                    rule: .value(trimTotal(bank: bank, .load), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                    ruleOfThumb: GuideText("Rule of thumb: a total trim of +10 % or more while driving under load points to fuel delivery (pressure, volume) or an under-reading air-mass sensor rather than a small vacuum leak. Below +5 % under load is unremarkable."),
                    whenSupported: ["fuelDelivery": 3, "maf": 2], whenContradicted: ["fuelDelivery": -1]),
                GuideCheck(id: "lean.freeze", title: GuideText("The freeze frame shows the lean correction when the code set (bank %@)", b),
                    rule: .value(frozenTrimTotal(bank: bank), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                    ruleOfThumb: GuideText("Rule of thumb: the freeze frame holds the values at the moment the code set. A trim sum of +10 % or more confirms the lean correction; engine speed and load in the same frame show whether it happened at idle or while driving.")),
                GuideCheck(id: "lean.bothBanks", title: GuideText("Both banks report a lean mixture"),
                    rule: .codes(allOf: [[.p(171)], [.p(174)]], absent: .inconclusive),
                    ruleOfThumb: GuideText("Rule of thumb: when both banks are lean, look for a cause they share (air-mass sensor, fuel pressure, a leak in the common intake) before suspecting bank-specific parts. Engines with a single bank only ever report bank 1."),
                    whenSupported: ["maf": 2, "fuelDelivery": 2, "injectors": -0.5, "exhaustLeak": -0.5]),
                GuideCheck(id: "lean.idleAir", title: GuideText("Idle air mass is implausibly low for the displacement (rough check)"),
                    rule: .value(idleAirPerLitre, unit: "g/s/L", decimals: 2, supports: .below(0.5), contradicts: .within(0.7...1.5)),
                    ruleOfThumb: idleAirRule, whenSupported: ["maf": 2.5])
            ],
            manualChecks: [
                GuideManualCheck(id: "lean.m.hoses", title: GuideText("Inspect intake ducting, vacuum hoses and the crankcase ventilation for cracks, loose clamps and perished rubber."), rulesOut: ["vacuumLeak", "pcv"]),
                GuideManualCheck(id: "lean.m.smoke", title: GuideText("Smoke-test the intake system, or listen for hissing at idle and watch whether the trims react when a suspect hose is pinched."), rulesOut: ["vacuumLeak"]),
                GuideManualCheck(id: "lean.m.maf", title: GuideText("Check the air filter and the air-mass sensor for dirt and oil film; compare the idle reading with the manufacturer's value."), rulesOut: ["maf"]),
                GuideManualCheck(id: "lean.m.pressure", title: GuideText("Measure fuel pressure and delivery volume against the manufacturer's specification, including under load."), rulesOut: ["fuelDelivery"]),
                GuideManualCheck(id: "lean.m.exhaust", title: GuideText("Check for exhaust leaks ahead of the upstream oxygen sensor (soot traces, ticking noise when cold)."), rulesOut: ["exhaustLeak"]),
                GuideManualCheck(id: "lean.m.injectors", title: GuideText("Check the injectors of this bank for restriction (balance or flow test)."), rulesOut: ["injectors"])
            ],
            causes: [
                GuideCause(id: "vacuumLeak", title: GuideText("Unmetered air: intake or vacuum leak"), prior: 3),
                GuideCause(id: "maf", title: GuideText("Air-mass sensor dirty or under-reading"), prior: 2.5),
                GuideCause(id: "fuelDelivery", title: GuideText("Fuel pressure or delivery too low (pump, filter, regulator)"), prior: 2),
                GuideCause(id: "pcv", title: GuideText("Crankcase ventilation valve or hose leaking"), prior: 1.5),
                GuideCause(id: "exhaustLeak", title: GuideText("Exhaust leak ahead of the upstream oxygen sensor"), prior: 1),
                GuideCause(id: "injectors", title: GuideText("Restricted injectors on this bank"), prior: 1),
                GuideCause(id: "oxygenSensor", title: GuideText("Upstream oxygen sensor reading falsely lean"), prior: 0.5)
            ])
    }

    static func rich(bank: Int) -> CaseGuide {
        let b = String(bank)
        return CaseGuide(
            id: "fuel.rich.b\(bank)",
            title: GuideText("System too rich, bank %@", b),
            triggers: [.p(bank == 1 ? 172 : 175)],
            introduction: GuideText("The control unit is removing fuel and has reached its correction limit. Too much fuel reaches the cylinders, or less air than measured. The guide looks at where the correction is largest and at a coolant sensor that keeps the engine in cold-running enrichment."),
            sparkIgnitionOnly: true,
            checks: [
                GuideCheck(id: "rich.total", title: GuideText("Fuel trims show a rich correction (bank %@)", b),
                    rule: .value(trimTotal(bank: bank), unit: "%", decimals: 1, supports: .below(-10), contradicts: .above(-5)),
                    ruleOfThumb: GuideText("Rule of thumb: short-term plus long-term fuel trim within about ±5 % is unremarkable. A sum of −10 % or less means the control unit is clearly removing fuel. Manufacturer limits differ.")),
                GuideCheck(id: "rich.idleVsLoad", title: GuideText("The rich correction is clearly larger at idle than under load (bank %@)", b),
                    rule: .value(.difference(trimTotal(bank: bank, .load), trimTotal(bank: bank, .idle)), unit: "%", decimals: 1,
                                 supports: .above(8), contradicts: .below(3)),
                    ruleOfThumb: GuideText("Rule of thumb: extra fuel that does not scale with air flow (dripping injector, purge valve stuck open, fuel in the oil) shows mostly at idle. If the total trim at idle is at least 8 percentage points lower than under load, look there first."),
                    whenSupported: ["purge": 2, "injectors": 2, "oilDilution": 1]),
                GuideCheck(id: "rich.load", title: GuideText("The rich correction persists under load (bank %@)", b),
                    rule: .value(trimTotal(bank: bank, .load), unit: "%", decimals: 1, supports: .below(-10), contradicts: .above(-5)),
                    ruleOfThumb: GuideText("Rule of thumb: a total trim of −10 % or less while driving under load points to excessive fuel pressure or an over-reading air-mass sensor. Above −5 % under load is unremarkable."),
                    whenSupported: ["fuelPressure": 2.5, "maf": 2]),
                GuideCheck(id: "rich.freeze", title: GuideText("The freeze frame shows the rich correction when the code set (bank %@)", b),
                    rule: .value(frozenTrimTotal(bank: bank), unit: "%", decimals: 1, supports: .below(-10), contradicts: .above(-5)),
                    ruleOfThumb: GuideText("Rule of thumb: the freeze frame holds the values at the moment the code set. A trim sum of −10 % or less confirms the rich correction; coolant temperature in the same frame shows whether the engine was still cold.")),
                GuideCheck(id: "rich.coolant", title: GuideText("Coolant temperature stays low although the engine has run for a long time"),
                    rule: .value(GuideMeasure.live(0x05, .maximum), unit: "°C", decimals: 0, supports: .below(60), contradicts: .above(75),
                                 requires: [GuideRequirement(value: GuideMeasure.live(0x1F, .maximum), band: .above(600),
                                     unmet: GuideText("The engine had run for less than 10 minutes in the recording, so a low coolant temperature means nothing yet."))]),
                    ruleOfThumb: GuideText("Rule of thumb: after 10 minutes of running a healthy engine shows at least about 75 °C. If the reading stays below 60 °C, the control unit keeps enriching for a cold engine; the sensor or the thermostat is then the first suspect."),
                    whenSupported: ["coolantSensor": 3]),
                GuideCheck(id: "rich.bothBanks", title: GuideText("Both banks report a rich mixture"),
                    rule: .codes(allOf: [[.p(172)], [.p(175)]], absent: .inconclusive),
                    ruleOfThumb: GuideText("Rule of thumb: when both banks are rich, look for a cause they share (fuel pressure, air-mass sensor, purge valve, coolant sensor) before suspecting bank-specific parts. Engines with a single bank only ever report bank 1."),
                    whenSupported: ["fuelPressure": 2, "maf": 2, "purge": 1, "injectors": -0.5])
            ],
            manualChecks: [
                GuideManualCheck(id: "rich.m.pressure", title: GuideText("Measure fuel pressure against the specification; check the pressure regulator, its vacuum hose (fuel inside means a torn diaphragm) and the return line."), rulesOut: ["fuelPressure"]),
                GuideManualCheck(id: "rich.m.injectors", title: GuideText("Check the injectors for leakage: pressure-holding test with the engine off, wet spark plugs, fuel smell."), rulesOut: ["injectors"]),
                GuideManualCheck(id: "rich.m.purge", title: GuideText("Pinch off or disconnect the purge line at idle: if the trims recover, the purge valve is not closing."), rulesOut: ["purge"]),
                GuideManualCheck(id: "rich.m.maf", title: GuideText("Check the air-mass sensor for contamination and compare the idle reading with the manufacturer's value."), rulesOut: ["maf"]),
                GuideManualCheck(id: "rich.m.air", title: GuideText("Check the air filter and intake path for heavy restriction."), rulesOut: ["airFilter"]),
                GuideManualCheck(id: "rich.m.oil", title: GuideText("Check the engine oil for fuel smell and a rising level (many short trips, leaking injectors)."), rulesOut: ["oilDilution"]),
                GuideManualCheck(id: "rich.m.coolant", title: GuideText("Compare the coolant temperature reading with the real engine temperature (infrared thermometer at the thermostat housing)."), rulesOut: ["coolantSensor"])
            ],
            causes: [
                GuideCause(id: "injectors", title: GuideText("Leaking or dripping injectors"), prior: 2.5),
                GuideCause(id: "fuelPressure", title: GuideText("Fuel pressure too high (regulator, blocked return)"), prior: 2.5),
                GuideCause(id: "purge", title: GuideText("Purge valve of the tank ventilation stuck open"), prior: 2),
                GuideCause(id: "maf", title: GuideText("Air-mass sensor over-reading"), prior: 2),
                GuideCause(id: "coolantSensor", title: GuideText("Coolant temperature reads too cold (sensor or thermostat)"), prior: 1.5),
                GuideCause(id: "oilDilution", title: GuideText("Fuel in the engine oil drawn in through the crankcase ventilation"), prior: 1),
                GuideCause(id: "airFilter", title: GuideText("Heavily restricted air filter or intake"), prior: 1),
                GuideCause(id: "oxygenSensor", title: GuideText("Upstream oxygen sensor reading falsely rich (contaminated)"), prior: 0.5)
            ])
    }

    // MARK: Misfire

    static let misfire = CaseGuide(
        id: "ignition.misfire",
        title: GuideText("Misfire detected"),
        triggers: [misfireCodes],
        introduction: GuideText("The control unit sees uneven crankshaft speed. A misfire needs spark, fuel or compression to be missing. A flashing warning lamp means misfiring that can damage the catalytic converter: do not drive under load. The guide separates a single affected cylinder from a mixture problem that affects several."),
        sparkIgnitionOnly: true,
        checks: [
            GuideCheck(id: "misfire.cylinder", title: GuideText("A specific cylinder is named"),
                rule: .codes(allOf: [[.p(301...312)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: a code for one cylinder (P0301 and up) points to something that belongs to that cylinder: spark plug, coil, injector or compression. Swapping parts between cylinders shows whether the fault moves."),
                whenSupported: ["plug": 2, "coil": 2, "injector": 1, "mechanical": 0.5]),
            GuideCheck(id: "misfire.random", title: GuideText("Random or multiple-cylinder misfire is reported"),
                rule: .codes(allOf: [[.p(300)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: P0300 without a clear single cylinder points to something all cylinders share: a lean mixture from unmetered air, low fuel pressure, poor fuel or a shared ignition supply."),
                whenSupported: ["vacuumLeak": 1.5, "fuel": 1.5]),
            GuideCheck(id: "misfire.leanCodes", title: GuideText("Lean codes are reported together with the misfire"),
                rule: .codes(allOf: [[.p(171), .p(174)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: P0171 or P0174 together with misfire codes makes a lean misfire likely. Work through the lean guide first; the misfire usually disappears with its cause."),
                whenSupported: ["vacuumLeak": 2.5, "fuel": 2]),
            GuideCheck(id: "misfire.trim", title: GuideText("Fuel trims show a lean mixture (bank 1)"),
                rule: .value(trimTotal(bank: 1), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                ruleOfThumb: GuideText("Rule of thumb: a trim sum of +10 % or more means the engine runs lean and may misfire for that reason. Note that a misfiring cylinder passes unburnt oxygen to the sensor and can itself push the trims positive."),
                whenSupported: ["vacuumLeak": 1.5, "fuel": 1.5]),
            GuideCheck(id: "misfire.freezeLoad", title: GuideText("The misfire set under high engine load (freeze frame)"),
                rule: .value(GuideMeasure.frozen(0x04), unit: "%", decimals: 0, supports: .above(60), contradicts: .below(30)),
                ruleOfThumb: GuideText("Rule of thumb: misfire under high load (calculated load of about 60 % or more) is typical of ignition breakdown: worn plugs, a weak coil, damaged leads. Misfire at low load (under about 30 %) fits unmetered air, an injector or low compression better."),
                whenSupported: ["coil": 1.5, "plug": 1.5], whenContradicted: ["vacuumLeak": 1, "injector": 0.5, "mechanical": 1]),
            GuideCheck(id: "misfire.freezeCold", title: GuideText("The misfire set on a cold engine (freeze frame)"),
                rule: .value(GuideMeasure.frozen(0x05), unit: "°C", decimals: 0, supports: .below(50), contradicts: .above(70)),
                ruleOfThumb: GuideText("Rule of thumb: misfire only during warm-up (coolant under about 50 °C) fits leaking injectors, carbon on the valves or coolant entering a cylinder; it disappears once the engine is warm."),
                whenSupported: ["injector": 1, "mechanical": 1])
        ],
        manualChecks: [
            GuideManualCheck(id: "misfire.m.swap", title: GuideText("Swap the coil (and then the spark plug) of the named cylinder with a neighbour, clear the codes and see whether the misfire moves with the part."), appliesTo: [.p(301...312)], rulesOut: ["coil", "plug"]),
            GuideManualCheck(id: "misfire.m.plugs", title: GuideText("Remove and compare the spark plugs: electrode gap and wear, cracks in the insulator, oil, fuel or coolant deposits."), rulesOut: ["plug"]),
            GuideManualCheck(id: "misfire.m.leads", title: GuideText("Inspect coil connectors, ignition leads and plug wells for arcing marks, moisture and oil."), rulesOut: ["coil"]),
            GuideManualCheck(id: "misfire.m.injector", title: GuideText("Check the injector of the affected cylinder: resistance, clicking, spray; swap it with a neighbour if accessible."), rulesOut: ["injector"]),
            GuideManualCheck(id: "misfire.m.leak", title: GuideText("Check the intake for leaks (hoses, manifold gaskets, injector seals), preferably with a smoke tester."), rulesOut: ["vacuumLeak"]),
            GuideManualCheck(id: "misfire.m.pressure", title: GuideText("Measure fuel pressure under load and consider fuel quality (long storage, wrong fuel)."), rulesOut: ["fuel"]),
            GuideManualCheck(id: "misfire.m.compression", title: GuideText("Run a compression test and, if a cylinder is low, a leak-down test; check the coolant level for unexplained loss."), rulesOut: ["mechanical"])
        ],
        causes: [
            GuideCause(id: "plug", title: GuideText("Worn or fouled spark plug"), prior: 3),
            GuideCause(id: "coil", title: GuideText("Ignition coil, plug connector or ignition lead"), prior: 3),
            GuideCause(id: "injector", title: GuideText("Injector of the affected cylinder (blocked, leaking, wiring)"), prior: 2),
            GuideCause(id: "vacuumLeak", title: GuideText("Unmetered air: lean misfire"), prior: 2),
            GuideCause(id: "fuel", title: GuideText("Low fuel pressure or poor fuel"), prior: 1.5),
            GuideCause(id: "mechanical", title: GuideText("Mechanical: compression, valves, head gasket"), prior: 1)
        ])

    // MARK: Catalyst

    static func catalyst(bank: Int) -> CaseGuide {
        let b = String(bank)
        let upstream = GuideMeasure.oxygen(bank: bank, sensor: 1, .span, .warm)
        let downstream = GuideMeasure.oxygen(bank: bank, sensor: 2, .span, .warm)
        return CaseGuide(
            id: "catalyst.b\(bank)",
            title: GuideText("Catalyst efficiency below threshold, bank %@", b),
            triggers: [.p(bank == 1 ? 420 : 430)],
            introduction: GuideText("The control unit compares the oxygen sensor behind the catalytic converter with the one in front. A working converter stores oxygen, so the rear sensor stays calm while the front one switches. Mixture faults, misfire and exhaust leaks falsify this test and are fixed first; a converter is expensive and rarely fails without a reason."),
            sparkIgnitionOnly: true,
            checks: [
                GuideCheck(id: "catalyst.mirror", title: GuideText("The downstream oxygen sensor follows the upstream sensor (bank %@)", b),
                    rule: .value(.ratio(downstream, upstream), unit: "", decimals: 2, supports: .above(0.7), contradicts: .below(0.3),
                                 requires: [GuideRequirement(value: upstream, band: .above(0.4),
                                     unmet: GuideText("The upstream sensor does not switch in the recording (wideband sensor, open loop or too short a recording), so the comparison is not possible."))]),
                    ruleOfThumb: GuideText("Rule of thumb for narrowband sensors on a warm engine, best at a steady 2000–2500 rpm: if the voltage swing of the rear sensor reaches about 70 % of the front sensor's swing, the converter no longer stores oxygen. Under about 30 % the converter is working. Slow OBD sampling blurs this, so treat it as an indication only."),
                    whenSupported: ["catalyst": 3], whenContradicted: ["catalyst": -1.5, "rearSensor": 1, "exhaustLeak": 1]),
                GuideCheck(id: "catalyst.trim", title: GuideText("Fuel trims point to a mixture fault that must be fixed first (bank %@)", b),
                    rule: .value(.magnitude(trimTotal(bank: bank)), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                    ruleOfThumb: GuideText("Rule of thumb: with a trim sum beyond ±10 % the mixture is not under control and the catalyst test is not meaningful. Repair the mixture fault, then judge the converter again."),
                    whenSupported: ["upstreamFault": 3]),
                GuideCheck(id: "catalyst.misfire", title: GuideText("Misfire codes are reported as well"),
                    rule: .codes(allOf: [[misfireCodes]], absent: .contradicts),
                    ruleOfThumb: GuideText("Rule of thumb: misfire sends unburnt fuel into the converter, overheats it and falsifies the efficiency test. Repair the misfire first; a converter damaged by misfire fails again if the cause stays."),
                    whenSupported: ["upstreamFault": 3]),
                GuideCheck(id: "catalyst.monitor", title: GuideText("The catalyst monitor has completed"),
                    rule: .monitor("Catalyst"),
                    ruleOfThumb: GuideText("Rule of thumb: only a completed monitor says something. After a repair or after clearing the fault memory the monitor must run again (warm engine, steady drive) before the result counts."),
                    whenSupported: ["catalyst": 0.5])
            ],
            manualChecks: [
                GuideManualCheck(id: "catalyst.m.leak", title: GuideText("Check the exhaust for leaks between the manifold and the rear sensor (flanges, flex pipe, sensor threads)."), rulesOut: ["exhaustLeak"]),
                GuideManualCheck(id: "catalyst.m.sensor", title: GuideText("Check the rear oxygen sensor and its wiring: connector, chafing on the exhaust, response when the mixture is enriched."), rulesOut: ["rearSensor"]),
                GuideManualCheck(id: "catalyst.m.first", title: GuideText("Repair any mixture, misfire or oxygen sensor codes first and re-test."), rulesOut: ["upstreamFault"]),
                GuideManualCheck(id: "catalyst.m.consumption", title: GuideText("Ask about oil and coolant consumption; both poison the converter."), rulesOut: ["contamination"]),
                GuideManualCheck(id: "catalyst.m.rattle", title: GuideText("Tap the converter when cold and listen for a loose or broken core; check for signs of overheating."), rulesOut: []),
                GuideManualCheck(id: "catalyst.m.bulletin", title: GuideText("Check for a manufacturer software update or service bulletin for this code before replacing the converter."), rulesOut: [])
            ],
            causes: [
                GuideCause(id: "catalyst", title: GuideText("Catalytic converter aged or damaged"), prior: 3),
                GuideCause(id: "exhaustLeak", title: GuideText("Exhaust leak near the sensors"), prior: 2),
                GuideCause(id: "upstreamFault", title: GuideText("Mixture fault or misfire ahead of the converter (repair first)"), prior: 1.5),
                GuideCause(id: "rearSensor", title: GuideText("Downstream oxygen sensor or its wiring"), prior: 1.5),
                GuideCause(id: "contamination", title: GuideText("Converter poisoned by oil or coolant consumption"), prior: 1)
            ])
    }

    // MARK: Oxygen sensors

    static func oxygenSensor(sensor: Int) -> CaseGuide {
        let s = String(sensor)
        let base = sensor == 1 ? 130 : 136
        let low = GuideCodeRange.p(base + 1), high = GuideCodeRange.p(base + 2)
        let activity = [GuideCodeRange.p(base), .p(base + 3), .p(base + 4)]
        let heater = GuideCodeRange.p(base + 5)
        func voltage(_ statistic: GuideStatistic) -> GuideValue { GuideMeasure.oxygen(bank: 1, sensor: sensor, statistic, .warm) }
        var checks: [GuideCheck] = []
        if sensor == 1 {
            checks.append(GuideCheck(id: "oxygen.flat", title: GuideText("The sensor voltage barely moves on a warm engine (sensor %@)", s),
                rule: .value(voltage(.span), unit: "V", decimals: 2, supports: .below(0.2), contradicts: .above(0.5)),
                ruleOfThumb: GuideText("Rule of thumb: a narrowband sensor in front of the converter swings between roughly 0.1 V and 0.9 V in closed loop. A swing under 0.2 V on a warm engine means no activity; 0.5 V or more is a living sensor. Wideband sensors do not report this voltage and cannot be judged this way."),
                appliesTo: activity, whenSupported: ["sensor": 2, "wiring": 1, "heater": 1], whenContradicted: ["sensor": -1]))
        } else {
            checks.append(GuideCheck(id: "oxygen.flat", title: GuideText("The sensor voltage is frozen at one value (sensor %@)", s),
                rule: .value(voltage(.span), unit: "V", decimals: 2, supports: .below(0.03), contradicts: .above(0.1)),
                ruleOfThumb: GuideText("Rule of thumb: the sensor behind the converter is calm, but not motionless: over a drive with throttle changes it still moves by a tenth of a volt or more. A value frozen within 0.03 V points to an open circuit or a dead sensor."),
                appliesTo: activity, whenSupported: ["sensor": 2, "wiring": 1.5]))
        }
        checks += [
            GuideCheck(id: "oxygen.low", title: GuideText("The sensor voltage stays low (sensor %@)", s),
                rule: .value(voltage(.maximum), unit: "V", decimals: 2, supports: .below(0.2), contradicts: .above(0.6)),
                ruleOfThumb: GuideText("Rule of thumb: a narrowband sensor that never rises above 0.2 V on a warm engine reports permanently lean. Either the signal is shorted to ground, or false air reaches the sensor (exhaust leak), or the mixture really is lean. If it reaches 0.6 V the circuit can deliver a rich signal."),
                appliesTo: [low] + activity, whenSupported: ["wiring": 1.5, "exhaustLeak": 1.5, "mixture": 1]),
            GuideCheck(id: "oxygen.high", title: GuideText("The sensor voltage stays high (sensor %@)", s),
                rule: .value(voltage(.minimum), unit: "V", decimals: 2, supports: .above(0.7), contradicts: .below(0.3)),
                ruleOfThumb: GuideText("Rule of thumb: a narrowband sensor that never drops below 0.7 V reports permanently rich; above about 1.1 V the signal is shorted to a supply voltage. Check for a real rich mixture and for a contaminated sensor. If the voltage drops under 0.3 V at times, the circuit can deliver a lean signal."),
                appliesTo: [high], whenSupported: ["mixture": 1.5, "wiring": 1.5, "sensor": 1]),
            GuideCheck(id: "oxygen.trim", title: GuideText("Fuel trims point to a real mixture fault (bank 1)"),
                rule: .value(.magnitude(trimTotal(bank: 1)), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                ruleOfThumb: GuideText("Rule of thumb: with a trim sum beyond ±10 % the sensor may simply be reporting a mixture that really is wrong. Find the mixture fault before condemning the sensor."),
                appliesTo: [low, high] + activity, whenSupported: ["mixture": 2.5]),
            GuideCheck(id: "oxygen.supply", title: GuideText("System voltage is low with the engine running"),
                rule: .value(GuideMeasure.live(0x42, .mean, .running), unit: "V", decimals: 2, supports: .below(13.0), contradicts: .above(13.5)),
                ruleOfThumb: GuideText("Rule of thumb: the sensor heater draws several amps. With less than about 13.0 V at the control unit while the engine runs, the heater may not reach its temperature in time; fix the supply first."),
                appliesTo: [heater], whenSupported: ["supply": 2.5]),
            GuideCheck(id: "oxygen.heaterMonitor", title: GuideText("The oxygen sensor heater monitor has completed"),
                rule: .monitor("Oxygen sensor heater"),
                ruleOfThumb: GuideText("Rule of thumb: only a completed monitor says something. The heater monitor usually runs shortly after a cold start; after a repair it must complete again before the result counts."),
                appliesTo: [heater], whenSupported: ["heater": 1]),
            GuideCheck(id: "oxygen.monitor", title: GuideText("The oxygen sensor monitor has completed"),
                rule: .monitor("Oxygen sensor"),
                ruleOfThumb: GuideText("Rule of thumb: only a completed monitor says something. After a repair or after clearing the fault memory the monitor must run again before the result counts."),
                appliesTo: [low, high] + activity)
        ]
        return CaseGuide(
            id: "oxygen.b1s\(sensor)",
            title: GuideText("Oxygen sensor circuit, bank 1 sensor %@", s),
            triggers: [.p(base...(base + 5))],
            introduction: sensor == 1
                ? GuideText("Codes for the sensor in front of the catalytic converter: circuit, voltage low or high, slow response, no activity and heater circuit. The sensor often reports correctly and something else is wrong, so the guide first separates a real mixture fault and the electrical side from the sensor itself.")
                : GuideText("Codes for the sensor behind the catalytic converter: circuit, voltage low or high, slow response, no activity and heater circuit. This sensor normally sits calmly at a medium voltage; the guide separates wiring, heater and exhaust leaks from the sensor itself."),
            sparkIgnitionOnly: true,
            checks: checks,
            manualChecks: [
                GuideManualCheck(id: "oxygen.m.heater", title: GuideText("Measure the heater resistance at the sensor connector and compare it with the manufacturer's value; an open circuit means a failed heater."), appliesTo: [heater], rulesOut: ["heater"]),
                GuideManualCheck(id: "oxygen.m.fuse", title: GuideText("Check the heater fuse, the supply voltage at the connector with the engine running and the control unit's ground switching."), appliesTo: [heater], rulesOut: ["supply"]),
                GuideManualCheck(id: "oxygen.m.wiring", title: GuideText("Inspect the sensor wiring and connector for chafing, contact with the exhaust, corrosion and moisture."), rulesOut: ["wiring"]),
                GuideManualCheck(id: "oxygen.m.leak", title: GuideText("Check for exhaust leaks ahead of and at the sensor."), rulesOut: ["exhaustLeak"]),
                GuideManualCheck(id: "oxygen.m.response", title: GuideText("Provoke the sensor: enrich briefly (snap throttle) and lean out (pull a vacuum hose); the voltage must follow quickly in both directions."), appliesTo: [low, high] + activity, rulesOut: ["sensor"]),
                GuideManualCheck(id: "oxygen.m.deposits", title: GuideText("Remove the sensor if needed and look for deposits: white (silicone, coolant), oily or sooty."), appliesTo: [low, high] + activity, rulesOut: [])
            ],
            causes: [
                GuideCause(id: "heater", title: GuideText("Sensor heater open circuit (replace sensor)"), prior: 3.5, appliesTo: [heater]),
                GuideCause(id: "supply", title: GuideText("Heater fuse, supply or ground"), prior: 2.5, appliesTo: [heater]),
                GuideCause(id: "sensor", title: GuideText("Oxygen sensor aged, contaminated or failed"), prior: 3, appliesTo: [low, high] + activity),
                GuideCause(id: "wiring", title: GuideText("Wiring or connector: open circuit, short, corrosion"), prior: 2),
                GuideCause(id: "exhaustLeak", title: GuideText("Exhaust leak letting air reach the sensor"), prior: 1.5, appliesTo: [low, high] + activity),
                GuideCause(id: "mixture", title: GuideText("Real mixture fault; the sensor reports correctly"), prior: 1.5, appliesTo: [low, high] + activity)
            ])
    }
}
