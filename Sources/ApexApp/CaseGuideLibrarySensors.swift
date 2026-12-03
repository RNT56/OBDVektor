import ApexCore
import Foundation

/// Sensor, emission-control and electrical guides. Same rule as the rest of the library: generic signals only.
extension CaseGuideLibrary {
    static let unplugTest = GuideText("Unplug the sensor with the ignition on: the reading must fall to about −40 °C. Bridge the two connector pins: it must rise to the maximum. If both happen, wiring and control unit are fine and the sensor is the suspect.")

    // MARK: Air mass

    static let airMass = CaseGuide(
        id: "air.maf",
        title: GuideText("Air-mass sensor range or performance"),
        triggers: [.p(101...103)],
        introduction: GuideText("The measured air mass does not fit what the control unit expects from engine speed and throttle position (P0101), or the signal is electrically too low (P0102) or too high (P0103). Air leaks behind the sensor and a dirty sensor element are more common than a failed sensor."),
        checks: [
            GuideCheck(id: "maf.idleAir", title: GuideText("Idle air mass is implausible for the displacement (rough check)"),
                rule: .value(idleAirPerLitre, unit: "g/s/L", decimals: 2, supports: .outside(0.5...2.0), contradicts: .within(0.7...1.5)),
                ruleOfThumb: idleAirRule, whenSupported: ["sensor": 2, "intakeLeak": 1]),
            GuideCheck(id: "maf.none", title: GuideText("The sensor reports almost no air flow with the engine running"),
                rule: .value(GuideMeasure.live(0x10, .mean, .running), unit: "g/s", decimals: 2, supports: .below(1.0), contradicts: .above(2.0)),
                ruleOfThumb: GuideText("Rule of thumb: any running car engine draws clearly more than 1 g/s. A reading below that with the engine running means the signal is missing: open circuit, no supply or a dead sensor."),
                appliesTo: [.p(101...102)], whenSupported: ["wiring": 2.5, "sensor": 1.5]),
            GuideCheck(id: "maf.high", title: GuideText("The sensor reports implausibly high air flow at idle"),
                rule: .value(GuideMeasure.live(0x10, .mean, .idle), unit: "g/s", decimals: 2, supports: .above(25), contradicts: .below(15)),
                ruleOfThumb: GuideText("Rule of thumb: even large car engines idle well under 15 g/s. A reading above 25 g/s at idle is an electrical fault (signal shorted to supply, bad sensor ground) or a failed sensor."),
                appliesTo: [.p(103), .p(101)], whenSupported: ["wiring": 2.5, "sensor": 1.5]),
            GuideCheck(id: "maf.response", title: GuideText("Air mass barely rises from idle to driving under load"),
                rule: .value(.ratio(GuideMeasure.live(0x10, .mean, .load), GuideMeasure.live(0x10, .mean, .idle)), unit: "×", decimals: 1,
                             supports: .below(1.5), contradicts: .above(2.5)),
                ruleOfThumb: GuideText("Rule of thumb: from idle to driving under load the air mass rises severalfold. A factor under 1.5 means the signal does not follow the engine; 2.5 or more is a responding sensor."),
                whenSupported: ["sensor": 2.5], whenContradicted: ["sensor": -0.5]),
            GuideCheck(id: "maf.trim", title: GuideText("Fuel trims deviate strongly (bank 1)"),
                rule: .value(.magnitude(trimTotal(bank: 1)), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                ruleOfThumb: GuideText("Rule of thumb: a mis-reading air-mass sensor or false air behind it shows up as a trim sum beyond ±10 %. Trims within ±5 % mean the measured air matches the fuel actually needed."),
                whenSupported: ["sensor": 1, "intakeLeak": 1.5], whenContradicted: ["intakeLeak": -1])
        ],
        manualChecks: [
            GuideManualCheck(id: "maf.m.duct", title: GuideText("Inspect the intake duct between the sensor and the throttle body for cracks, loose clamps and disconnected breather hoses."), rulesOut: ["intakeLeak"]),
            GuideManualCheck(id: "maf.m.wiring", title: GuideText("Check the connector and wiring: supply voltage, ground and signal at the sensor; wiggle the harness while watching the reading."), rulesOut: ["wiring"]),
            GuideManualCheck(id: "maf.m.element", title: GuideText("Inspect the sensor element for dirt and oil film (oiled sport air filters); clean only with a suitable sensor cleaner and never touch the element."), rulesOut: ["sensor"]),
            GuideManualCheck(id: "maf.m.filter", title: GuideText("Check the air filter and airbox: correct filter, seated properly, intake not blocked."), rulesOut: ["airFilter"]),
            GuideManualCheck(id: "maf.m.compare", title: GuideText("Compare the reading at idle and at a fixed higher engine speed with the manufacturer's values."), rulesOut: [])
        ],
        causes: [
            GuideCause(id: "sensor", title: GuideText("Air-mass sensor dirty or faulty"), prior: 3),
            GuideCause(id: "intakeLeak", title: GuideText("Air leak between the sensor and the throttle body"), prior: 2.5, appliesTo: [.p(101)]),
            GuideCause(id: "wiring", title: GuideText("Wiring, connector, supply or ground of the sensor"), prior: 2),
            GuideCause(id: "airFilter", title: GuideText("Blocked or wrong air filter, restricted intake"), prior: 1, appliesTo: [.p(101)])
        ])

    // MARK: Temperatures

    static let intakeAirTemperature = CaseGuide(
        id: "temperature.iat",
        title: GuideText("Intake air temperature sensor circuit"),
        triggers: [.p(112...113)],
        introduction: GuideText("The sensor is a resistor that falls in resistance as it warms. P0113 (input high) means the control unit sees an open circuit and reads extreme cold; P0112 (input low) means a short to ground and an extreme hot reading. The sensor is often built into the air-mass sensor."),
        checks: [
            GuideCheck(id: "iat.cold", title: GuideText("Intake air temperature reads extremely cold"),
                rule: .value(GuideMeasure.live(0x0F, .minimum), unit: "°C", decimals: 0, supports: .below(-35), contradicts: .above(-20)),
                ruleOfThumb: GuideText("Rule of thumb: a reading at or near −40 °C is the substitute for an open circuit, not a temperature. Anything above −20 °C shows that the circuit is closed at that moment; the fault may then be intermittent."),
                appliesTo: [.p(113)], whenSupported: ["open": 3, "sensor": 1], whenContradicted: ["intermittent": 2]),
            GuideCheck(id: "iat.hot", title: GuideText("Intake air temperature reads extremely hot"),
                rule: .value(GuideMeasure.live(0x0F, .maximum), unit: "°C", decimals: 0, supports: .above(120), contradicts: .below(80)),
                ruleOfThumb: GuideText("Rule of thumb: intake air does not reach 120 °C in a car engine. Such a reading means a short to ground in the signal wire or a shorted sensor. Below 80 °C the circuit is plausible at that moment; the fault may then be intermittent."),
                appliesTo: [.p(112)], whenSupported: ["short": 3, "sensor": 1], whenContradicted: ["intermittent": 2]),
            GuideCheck(id: "iat.ambient", title: GuideText("Intake air temperature is far from ambient temperature"),
                rule: .value(.magnitude(.difference(GuideMeasure.live(0x0F, .mean), GuideMeasure.live(0x46, .mean))), unit: "°C", decimals: 0,
                             supports: .above(40), contradicts: .below(20)),
                ruleOfThumb: GuideText("Rule of thumb: intake air sits somewhat above ambient, and after a hot stop 20–30 °C above is normal. A difference of 40 °C or more is implausible. Not every vehicle reports ambient temperature."),
                whenSupported: ["sensor": 1.5])
        ],
        manualChecks: [
            GuideManualCheck(id: "iat.m.unplug", title: unplugTest, rulesOut: ["open", "short", "control"]),
            GuideManualCheck(id: "iat.m.connector", title: GuideText("Inspect the connector and harness for corrosion, pushed-back pins and chafing; wiggle the harness while watching the reading."), rulesOut: ["intermittent"]),
            GuideManualCheck(id: "iat.m.resistance", title: GuideText("Measure the sensor resistance at a known temperature and compare it with the manufacturer's table."), rulesOut: ["sensor"])
        ],
        causes: [
            GuideCause(id: "open", title: GuideText("Open circuit: connector unplugged, broken wire, corroded pins"), prior: 3, appliesTo: [.p(113)]),
            GuideCause(id: "short", title: GuideText("Signal wire shorted to ground"), prior: 3, appliesTo: [.p(112)]),
            GuideCause(id: "sensor", title: GuideText("Temperature sensor faulty (often part of the air-mass sensor)"), prior: 2),
            GuideCause(id: "intermittent", title: GuideText("Intermittent contact in the connector or harness"), prior: 1.5),
            GuideCause(id: "control", title: GuideText("Control unit input (rare; only after everything else is proven)"), prior: 0.3)
        ])

    static let coolantSensor = CaseGuide(
        id: "temperature.ect",
        title: GuideText("Coolant temperature sensor circuit"),
        triggers: [.p(117...118)],
        introduction: GuideText("The sensor is a resistor that falls in resistance as it warms. P0118 (input high) means the control unit sees an open circuit and reads extreme cold; P0117 (input low) means a short to ground and an extreme hot reading. A wrong coolant reading affects mixture, idle speed and the radiator fan."),
        checks: [
            GuideCheck(id: "ect.cold", title: GuideText("Coolant temperature reads extremely cold"),
                rule: .value(GuideMeasure.live(0x05, .minimum), unit: "°C", decimals: 0, supports: .below(-35), contradicts: .above(-20)),
                ruleOfThumb: GuideText("Rule of thumb: a reading at or near −40 °C is the substitute for an open circuit, not a temperature. Anything above −20 °C shows that the circuit is closed at that moment; the fault may then be intermittent."),
                appliesTo: [.p(118)], whenSupported: ["open": 3, "sensor": 1], whenContradicted: ["intermittent": 2]),
            GuideCheck(id: "ect.hot", title: GuideText("Coolant temperature reads extremely hot"),
                rule: .value(GuideMeasure.live(0x05, .maximum), unit: "°C", decimals: 0, supports: .above(135), contradicts: .below(115)),
                ruleOfThumb: GuideText("Rule of thumb: a reading of 135 °C or more without any sign of overheating means a short to ground in the signal wire or a shorted sensor. Rule out real overheating first (coolant level, fan, temperature gauge). Below 115 °C the circuit is plausible at that moment."),
                appliesTo: [.p(117)], whenSupported: ["short": 3, "sensor": 1], whenContradicted: ["intermittent": 2]),
            GuideCheck(id: "ect.freeze", title: GuideText("The freeze frame holds an impossible coolant temperature"),
                rule: .value(GuideMeasure.frozen(0x05), unit: "°C", decimals: 0, supports: .outside(-35...135), contradicts: .within(-20...115)),
                ruleOfThumb: GuideText("Rule of thumb: the freeze frame shows what the control unit saw when the code set. A value at −40 °C or far above 135 °C confirms the circuit fault at that moment."))
        ],
        manualChecks: [
            GuideManualCheck(id: "ect.m.unplug", title: unplugTest, rulesOut: ["open", "short", "control"]),
            GuideManualCheck(id: "ect.m.connector", title: GuideText("Inspect the connector for coolant inside, green corrosion and pushed-back pins; wiggle the harness while watching the reading."), rulesOut: ["intermittent"]),
            GuideManualCheck(id: "ect.m.resistance", title: GuideText("Measure the sensor resistance cold and warm and compare it with the manufacturer's table."), rulesOut: ["sensor"]),
            GuideManualCheck(id: "ect.m.level", title: GuideText("Check the coolant level and bleed the system; a sensor sitting in an air pocket reads wrong."), rulesOut: ["level"])
        ],
        causes: [
            GuideCause(id: "open", title: GuideText("Open circuit: connector unplugged, broken wire, corroded pins"), prior: 3, appliesTo: [.p(118)]),
            GuideCause(id: "short", title: GuideText("Signal wire shorted to ground"), prior: 3, appliesTo: [.p(117)]),
            GuideCause(id: "sensor", title: GuideText("Coolant temperature sensor faulty"), prior: 2.5),
            GuideCause(id: "intermittent", title: GuideText("Intermittent contact in the connector or harness"), prior: 1.5),
            GuideCause(id: "level", title: GuideText("Low coolant level or air at the sensor"), prior: 1),
            GuideCause(id: "control", title: GuideText("Control unit input (rare; only after everything else is proven)"), prior: 0.3)
        ])

    static let thermostat = CaseGuide(
        id: "temperature.thermostat",
        title: GuideText("Coolant temperature below thermostat regulating temperature"),
        triggers: [.p(128)],
        introduction: GuideText("The engine does not reach its operating temperature in the time the control unit expects. In most cases the thermostat is stuck open or opens too early; the heater then stays lukewarm and consumption rises. Very cold weather and short trips can set the code without a fault."),
        checks: [
            GuideCheck(id: "thermostat.warm", title: GuideText("The engine does not reach operating temperature"),
                rule: .value(GuideMeasure.live(0x05, .maximum), unit: "°C", decimals: 0, supports: .below(70), contradicts: .above(80),
                             requires: [GuideRequirement(value: GuideMeasure.live(0x1F, .maximum), band: .above(600),
                                 unmet: GuideText("The engine had run for less than 10 minutes in the recording, so the warm-up cannot be judged yet."))]),
                ruleOfThumb: GuideText("Rule of thumb: after 10 minutes of running, most engines show 80 °C or more; thermostats typically open between 80 °C and 95 °C. If the highest reading stays under 70 °C, the engine is being over-cooled. In hard frost with the heater on full, allow more time."),
                whenSupported: ["thermostat": 3], whenContradicted: ["thermostat": -1.5, "sensor": 1, "conditions": 1]),
            GuideCheck(id: "thermostat.freeze", title: GuideText("The freeze frame shows a cool engine after a long run"),
                rule: .value(GuideMeasure.frozen(0x05), unit: "°C", decimals: 0, supports: .below(70), contradicts: .above(80),
                             requires: [GuideRequirement(value: GuideMeasure.frozen(0x1F), band: .above(600),
                                 unmet: GuideText("The freeze frame was stored less than 10 minutes after engine start, so its coolant temperature does not show the warm-up result."))]),
                ruleOfThumb: GuideText("Rule of thumb: if the freeze frame shows less than 70 °C more than 10 minutes after engine start, the engine was over-cooled when the code set."),
                whenSupported: ["thermostat": 2]),
            GuideCheck(id: "thermostat.ambient", title: GuideText("Ambient temperature is very low"),
                rule: .value(GuideMeasure.live(0x46, .mean), unit: "°C", decimals: 0, supports: .below(-10), contradicts: .above(0)),
                ruleOfThumb: GuideText("Rule of thumb: below about −10 °C, short trips with the heater on full can keep a healthy engine from warming up in time. Above freezing, weather does not explain the code. Not every vehicle reports ambient temperature."),
                whenSupported: ["conditions": 2], whenContradicted: ["conditions": -0.5])
        ],
        manualChecks: [
            GuideManualCheck(id: "thermostat.m.hose", title: GuideText("Feel the upper radiator hose during warm-up from cold: it must stay cool until the thermostat opens and then become hot quickly. A hose that warms gradually from the start means the thermostat is open."), rulesOut: ["thermostat"]),
            GuideManualCheck(id: "thermostat.m.compare", title: GuideText("Compare the coolant temperature reading with an infrared thermometer at the thermostat housing."), rulesOut: ["sensor"]),
            GuideManualCheck(id: "thermostat.m.fan", title: GuideText("Check whether the radiator fan runs permanently, even with a cold engine."), rulesOut: ["fan"]),
            GuideManualCheck(id: "thermostat.m.level", title: GuideText("Check the coolant level and bleed the system."), rulesOut: ["level"])
        ],
        causes: [
            GuideCause(id: "thermostat", title: GuideText("Thermostat stuck open or opening too early"), prior: 4),
            GuideCause(id: "sensor", title: GuideText("Coolant temperature sensor reading too low"), prior: 1.5),
            GuideCause(id: "fan", title: GuideText("Radiator fan running permanently"), prior: 1),
            GuideCause(id: "level", title: GuideText("Low coolant level or air at the sensor"), prior: 1),
            GuideCause(id: "conditions", title: GuideText("Hard frost and short trips, no fault"), prior: 0.5)
        ])

    // MARK: Emission control

    static let exhaustGasRecirculation = CaseGuide(
        id: "emissions.egr",
        title: GuideText("Exhaust gas recirculation flow insufficient"),
        triggers: [.p(401)],
        introduction: GuideText("The control unit opens the recirculation valve and expects a reaction (pressure, temperature, valve position or mixture). The reaction is too small. Carbon in the valve and in the passages is the usual cause; the valve itself is often fine."),
        checks: [
            GuideCheck(id: "egr.error", title: GuideText("Actual recirculation falls clearly short of the commanded value"),
                rule: .value(GuideMeasure.live(0x2D, .minimum), unit: "%", decimals: 0, supports: .below(-30), contradicts: .above(-10),
                             requires: [GuideRequirement(value: GuideMeasure.live(0x2C, .maximum), band: .above(5),
                                 unmet: GuideText("Recirculation was not commanded in the recording (idle, cold engine or full load), so the deviation cannot be judged."))]),
                ruleOfThumb: GuideText("Rule of thumb: the EGR error is the deviation of actual from commanded recirculation. If it falls to −30 % or lower while recirculation is commanded, too little exhaust gas is flowing. Staying within −10 % is unremarkable. Not every vehicle reports these two values."),
                whenSupported: ["passages": 1.5, "valve": 1.5], whenContradicted: ["feedback": 1]),
            GuideCheck(id: "egr.monitor", title: GuideText("The EGR monitor has completed"),
                rule: .monitor("EGR / VVT"),
                ruleOfThumb: GuideText("Rule of thumb: only a completed monitor says something. After cleaning or repair the monitor must run again (warm engine, steady part-load drive) before the result counts."))
        ],
        manualChecks: [
            GuideManualCheck(id: "egr.m.open", title: GuideText("Open the valve at warm idle (actuator test, vacuum pump or by hand): the engine must run rough or stall. No reaction means blocked passages or a valve that does not open."), rulesOut: ["passages", "valve"]),
            GuideManualCheck(id: "egr.m.carbon", title: GuideText("Remove the valve and inspect the valve seat, the pipe and the intake manifold ports for carbon build-up."), rulesOut: ["passages"]),
            GuideManualCheck(id: "egr.m.control", title: GuideText("Check the valve control: vacuum supply and solenoid on vacuum systems; supply, ground and drive signal on electric valves."), rulesOut: ["control"]),
            GuideManualCheck(id: "egr.m.feedback", title: GuideText("Check the feedback sensor (valve position, differential pressure) and its hoses for blockage, cracks and water."), rulesOut: ["feedback"])
        ],
        causes: [
            GuideCause(id: "passages", title: GuideText("Recirculation passages or pipe blocked with carbon"), prior: 3),
            GuideCause(id: "valve", title: GuideText("Recirculation valve sticking or not opening"), prior: 2.5),
            GuideCause(id: "control", title: GuideText("Valve control: vacuum supply, solenoid or electrical drive"), prior: 2),
            GuideCause(id: "feedback", title: GuideText("Feedback sensor or its hoses"), prior: 1.5)
        ])

    static let evaporativeSystem = CaseGuide(
        id: "emissions.evap",
        title: GuideText("Evaporative emission system leak"),
        triggers: [.p(440), .p(442), .p(455...456)],
        introduction: GuideText("The control unit seals the tank ventilation system and watches the pressure. P0455 is a large leak, P0442 a small one, P0456 a very small one, P0440 a general fault. Live data helps little here; the work is visual inspection and a smoke test. Start with the filler cap."),
        checks: [
            GuideCheck(id: "evap.large", title: GuideText("A large leak is reported"),
                rule: .codes(allOf: [[.p(455)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: a large leak is usually something obvious: a missing or loose filler cap, a hose that has come off, a vent valve stuck open."),
                whenSupported: ["cap": 2, "hoses": 1.5, "vent": 1]),
            GuideCheck(id: "evap.small", title: GuideText("A small or very small leak is reported"),
                rule: .codes(allOf: [[.p(442), .p(456)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: small leaks come from hardened seals: filler cap seal, vent or purge valve not sealing fully, porous hoses, the tank seal at the pump flange. They are hard to find without a smoke tester."),
                whenSupported: ["cap": 1, "vent": 1, "purge": 1, "tank": 0.5]),
            GuideCheck(id: "evap.level", title: GuideText("The fuel level is outside the range in which the leak test usually runs"),
                rule: .value(GuideMeasure.live(0x2F, .mean), unit: "%", decimals: 0, supports: .outside(15...85), contradicts: .within(15...85)),
                ruleOfThumb: GuideText("Rule of thumb: many systems only run the leak test between roughly 15 % and 85 % fuel level. Outside that range the monitor may not run, and a repair cannot be confirmed until the level fits. The exact window is manufacturer-specific.")),
            GuideCheck(id: "evap.monitor", title: GuideText("The evaporative system monitor has completed"),
                rule: .monitor("Evaporative system"),
                ruleOfThumb: GuideText("Rule of thumb: only a completed monitor says something. The leak test often needs a cold start after a long rest and a suitable fuel level, so confirming a repair can take several days of normal use."))
        ],
        manualChecks: [
            GuideManualCheck(id: "evap.m.cap", title: GuideText("Check the filler cap: correct part, seal undamaged and supple, clicks shut; check the filler neck sealing surface for rust and dirt."), rulesOut: ["cap"]),
            GuideManualCheck(id: "evap.m.hoses", title: GuideText("Inspect the hoses and connectors from the tank to the charcoal canister and on to the purge valve for cracks and loose joints."), rulesOut: ["hoses"]),
            GuideManualCheck(id: "evap.m.smoke", title: GuideText("Smoke-test the system with a tester approved for tank ventilation systems (low pressure only) with the vent valve closed."), rulesOut: ["hoses", "tank"]),
            GuideManualCheck(id: "evap.m.purge", title: GuideText("Check the purge valve: closed without power it must hold vacuum."), rulesOut: ["purge"]),
            GuideManualCheck(id: "evap.m.vent", title: GuideText("Check the canister vent valve: it must close when driven (actuator test) and its filter must not be blocked with dirt."), rulesOut: ["vent"])
        ],
        causes: [
            GuideCause(id: "cap", title: GuideText("Filler cap loose, wrong or with a damaged seal"), prior: 3),
            GuideCause(id: "hoses", title: GuideText("Cracked or disconnected hoses, leaking filler neck"), prior: 2.5),
            GuideCause(id: "vent", title: GuideText("Canister vent valve not sealing"), prior: 2),
            GuideCause(id: "purge", title: GuideText("Purge valve not sealing"), prior: 2),
            GuideCause(id: "tank", title: GuideText("Charcoal canister cracked or tank seal at the pump flange leaking"), prior: 1)
        ])

    // MARK: Speed, idle, voltage, position sensors

    static let vehicleSpeed = CaseGuide(
        id: "sensor.vss",
        title: GuideText("Vehicle speed sensor"),
        triggers: [.p(500)],
        introduction: GuideText("The engine control unit receives no plausible road speed although the engine is under driving load. On modern vehicles the speed comes from the ABS wheel-speed sensors over the data bus, on older ones from a sensor on the gearbox. The app cannot see whether the car was actually moving, so a reading of zero alone proves nothing."),
        checks: [
            GuideCheck(id: "vss.present", title: GuideText("No speed signal reaches the engine control unit"),
                rule: .value(GuideMeasure.live(0x0D, .maximum), unit: "km/h", decimals: 0, supports: .never, contradicts: .above(10)),
                ruleOfThumb: GuideText("Rule of thumb: if the recording contains a speed of 10 km/h or more, the signal path works at least at times and the fault is intermittent. A recording that only shows 0 km/h says nothing, because the vehicle may simply have been standing."),
                whenContradicted: ["wiring": 1.5, "sensor": -0.5]),
            GuideCheck(id: "vss.dropout", title: GuideText("The speed signal drops out while driving"),
                rule: .value(GuideMeasure.live(0x0D, .steepestFall), unit: "km/h/s", decimals: 0, supports: .above(40), contradicts: .below(15),
                             requires: [GuideRequirement(value: GuideMeasure.live(0x0D, .maximum), band: .above(30),
                                 unmet: GuideText("The recording contains no driving above 30 km/h, so dropouts cannot be judged."))]),
                ruleOfThumb: GuideText("Rule of thumb: full braking slows a car by about 35 km/h per second. A fall of 40 km/h per second or more between neighbouring samples is a signal dropout, not braking. Under 15 km/h per second is ordinary driving."),
                whenSupported: ["wiring": 2, "sensor": 1.5, "toneRing": 1])
        ],
        manualChecks: [
            GuideManualCheck(id: "vss.m.cluster", title: GuideText("Check whether the speedometer works and whether ABS/ESP warning lamps are on; read the ABS control unit's fault memory."), rulesOut: ["abs"]),
            GuideManualCheck(id: "vss.m.wheels", title: GuideText("Compare the individual wheel speeds in the ABS live data on a short drive; one that drops out or deviates identifies the sensor."), rulesOut: ["sensor", "toneRing"]),
            GuideManualCheck(id: "vss.m.sensor", title: GuideText("Inspect the sensor and connector (gearbox or wheel hub) for damage, corrosion and metal swarf."), rulesOut: ["sensor"]),
            GuideManualCheck(id: "vss.m.wiring", title: GuideText("Check the wiring from the sensor: supply, ground, signal; wiggle the harness, especially near suspension and steering."), rulesOut: ["wiring"]),
            GuideManualCheck(id: "vss.m.ring", title: GuideText("Inspect the tone ring or drive gear for cracks, rust lifting, missing teeth and dirt."), rulesOut: ["toneRing"])
        ],
        causes: [
            GuideCause(id: "sensor", title: GuideText("Speed sensor or wheel-speed sensor faulty"), prior: 3),
            GuideCause(id: "wiring", title: GuideText("Wiring or connector to the sensor"), prior: 2.5),
            GuideCause(id: "abs", title: GuideText("ABS/ESP control unit or missing speed message on the data bus"), prior: 2),
            GuideCause(id: "toneRing", title: GuideText("Tone ring or sensor drive gear damaged"), prior: 1.5),
            GuideCause(id: "clusterPath", title: GuideText("Instrument cluster in the signal path (older vehicles)"), prior: 0.5)
        ])

    static let idleControl = CaseGuide(
        id: "idle.control",
        title: GuideText("Idle speed control"),
        triggers: [.p(505...507)],
        introduction: GuideText("The control unit cannot hold the idle speed it wants: too low (P0506), too high (P0507) or a fault in the idle control itself (P0505). Too high almost always means air the control unit does not control; too low usually a dirty throttle body. Judge only with the foot off the accelerator and the engine warm."),
        checks: [
            GuideCheck(id: "idle.high", title: GuideText("Warm idle speed is higher than usual"),
                rule: .value(GuideMeasure.live(0x0C, .mean, .warmStandstill), unit: "rpm", decimals: 0, supports: .above(1000), contradicts: .below(900)),
                ruleOfThumb: GuideText("Rule of thumb: warm petrol engines idle at about 600–900 rpm. An average of 1000 rpm or more at standstill with a warm engine and no accelerator input is too high. Revving the engine during the recording falsifies this; the target speed is manufacturer-specific."),
                appliesTo: [.p(507), .p(505)], whenSupported: ["vacuumLeak": 1.5, "throttle": 1]),
            GuideCheck(id: "idle.low", title: GuideText("Warm idle speed is lower than usual"),
                rule: .value(GuideMeasure.live(0x0C, .mean, .warmStandstill), unit: "rpm", decimals: 0, supports: .below(550), contradicts: .above(650)),
                ruleOfThumb: GuideText("Rule of thumb: warm petrol engines idle at about 600–900 rpm. An average under 550 rpm at standstill with a warm engine is too low; the engine then tends to stall when loads switch on. The target speed is manufacturer-specific."),
                appliesTo: [.p(506), .p(505)], whenSupported: ["throttle": 2, "actuator": 1.5, "load": 1]),
            GuideCheck(id: "idle.hunting", title: GuideText("The idle speed hunts up and down"),
                rule: .value(GuideMeasure.live(0x0C, .span, .warmStandstill), unit: "rpm", decimals: 0, supports: .above(300), contradicts: .below(100)),
                ruleOfThumb: GuideText("Rule of thumb: a warm engine holds its idle within about 100 rpm. A swing of 300 rpm or more at standstill means the control is fighting something: false air, a sticking actuator or a dirty throttle body. Revving the engine during the recording falsifies this."),
                whenSupported: ["vacuumLeak": 1, "actuator": 1.5, "throttle": 1]),
            GuideCheck(id: "idle.trim", title: GuideText("Fuel trims at idle show unmetered air (bank 1)"),
                rule: .value(trimTotal(bank: 1, .idle), unit: "%", decimals: 1, supports: .above(10), contradicts: .below(5)),
                ruleOfThumb: GuideText("Rule of thumb: a trim sum of +10 % or more at idle means air is entering that was not measured. That air also raises the idle speed. Below +5 % a vacuum leak of any size is unlikely."),
                appliesTo: [.p(507), .p(505)], whenSupported: ["vacuumLeak": 3], whenContradicted: ["vacuumLeak": -1.5])
        ],
        manualChecks: [
            GuideManualCheck(id: "idle.m.leak", title: GuideText("Check for false air: intake hoses, crankcase ventilation, brake servo hose (pinch it briefly at idle), manifold gaskets; smoke test if in doubt."), appliesTo: [.p(507), .p(505)], rulesOut: ["vacuumLeak"]),
            GuideManualCheck(id: "idle.m.throttle", title: GuideText("Inspect the throttle body for carbon and a sticking plate; clean it and carry out the adaptation (basic setting) the manufacturer specifies."), rulesOut: ["throttle"]),
            GuideManualCheck(id: "idle.m.actuator", title: GuideText("Check the idle air control valve or throttle actuator: connector, supply, actuator test, free movement."), rulesOut: ["actuator"]),
            GuideManualCheck(id: "idle.m.cable", title: GuideText("Check that nothing holds the throttle open: accelerator cable play, floor mat, cruise control linkage."), appliesTo: [.p(507), .p(505)], rulesOut: ["mechanical"]),
            GuideManualCheck(id: "idle.m.load", title: GuideText("Watch the idle while switching loads (air conditioning, rear window heating, steering to full lock): the speed must be held."), appliesTo: [.p(506), .p(505)], rulesOut: ["load"])
        ],
        causes: [
            GuideCause(id: "vacuumLeak", title: GuideText("Unmetered air: intake or vacuum leak"), prior: 3, appliesTo: [.p(507), .p(505)]),
            GuideCause(id: "throttle", title: GuideText("Throttle body dirty or sticking, adaptation lost"), prior: 2.5),
            GuideCause(id: "actuator", title: GuideText("Idle air control valve or throttle actuator"), prior: 2),
            GuideCause(id: "mechanical", title: GuideText("Throttle held open mechanically (cable, floor mat)"), prior: 1, appliesTo: [.p(507), .p(505)]),
            GuideCause(id: "load", title: GuideText("Unusual engine load at idle (air conditioning, alternator, power steering)"), prior: 1, appliesTo: [.p(506), .p(505)])
        ])

    static let systemVoltage = CaseGuide(
        id: "electrical.voltage",
        title: GuideText("System voltage"),
        triggers: [.p(562...563)],
        introduction: GuideText("The control unit measures its own supply voltage and finds it too low (P0562) or too high (P0563) for some time. The value comes from the control unit's supply pin, so it also includes losses in fuses, relays and ground connections. Low voltage causes many follow-on codes; fix it first."),
        checks: [
            GuideCheck(id: "voltage.charging", title: GuideText("Charging voltage is too low with the engine running"),
                rule: .value(GuideMeasure.live(0x42, .mean, .running), unit: "V", decimals: 2, supports: .below(13.0), contradicts: .above(13.5)),
                ruleOfThumb: GuideText("Rule of thumb: with the engine running a 12 V system shows about 13.5–14.8 V. An average under 13.0 V means the battery is not being charged properly. Vehicles with intelligent charge control lower the voltage on purpose at times, so compare with a measurement at the battery."),
                appliesTo: [.p(562)], whenSupported: ["alternator": 3, "belt": 1, "connections": 1], whenContradicted: ["alternator": -1.5, "battery": 1]),
            GuideCheck(id: "voltage.sag", title: GuideText("The voltage sags deeply with the engine running"),
                rule: .value(GuideMeasure.live(0x42, .minimum, .running), unit: "V", decimals: 2, supports: .below(11.5), contradicts: .above(12.5)),
                ruleOfThumb: GuideText("Rule of thumb: with the engine running the voltage should not fall under about 12.5 V even when loads switch on. Dips below 11.5 V point to poor connections, a slipping belt or an alternator that cannot keep up."),
                appliesTo: [.p(562)], whenSupported: ["connections": 2, "alternator": 1, "belt": 1]),
            GuideCheck(id: "voltage.over", title: GuideText("The voltage is too high with the engine running"),
                rule: .value(GuideMeasure.live(0x42, .maximum, .running), unit: "V", decimals: 2, supports: .above(15.2), contradicts: .below(14.9)),
                ruleOfThumb: GuideText("Rule of thumb: a 12 V system should not exceed about 14.8–15.0 V. Readings of 15.2 V or more mean the regulator is overcharging, which damages the battery and electronics. Some vehicles briefly charge higher in frost or after a battery change."),
                appliesTo: [.p(563)], whenSupported: ["regulator": 3], whenContradicted: ["external": 1.5, "regulator": -1]),
            GuideCheck(id: "voltage.unstable", title: GuideText("The voltage is unstable with the engine running"),
                rule: .value(GuideMeasure.live(0x42, .span, .running), unit: "V", decimals: 2, supports: .above(1.5), contradicts: .below(0.6)),
                ruleOfThumb: GuideText("Rule of thumb: with the engine running the voltage moves within a few tenths of a volt. A swing of 1.5 V or more points to loose or corroded connections or a failing regulator. Intelligent charge control can also change the voltage in steps."),
                whenSupported: ["connections": 2, "regulator": 1, "alternator": 1]),
            GuideCheck(id: "voltage.freezeLow", title: GuideText("The freeze frame shows low voltage when the code set"),
                rule: .value(GuideMeasure.frozen(0x42), unit: "V", decimals: 2, supports: .below(12.0), contradicts: .above(13.2)),
                ruleOfThumb: GuideText("Rule of thumb: under 12.0 V in the freeze frame confirms the undervoltage at that moment. The engine speed in the same frame shows whether it happened while cranking, at idle or while driving."),
                appliesTo: [.p(562)]),
            GuideCheck(id: "voltage.freezeHigh", title: GuideText("The freeze frame shows high voltage when the code set"),
                rule: .value(GuideMeasure.frozen(0x42), unit: "V", decimals: 2, supports: .above(15.2), contradicts: .below(14.9)),
                ruleOfThumb: GuideText("Rule of thumb: 15.2 V or more in the freeze frame confirms the overvoltage at that moment."),
                appliesTo: [.p(563)])
        ],
        manualChecks: [
            GuideManualCheck(id: "voltage.m.battery", title: GuideText("Test the battery: rest voltage after standing (about 12.4 V or more for a charged battery) and a load or conductance test."), appliesTo: [.p(562)], rulesOut: ["battery"]),
            GuideManualCheck(id: "voltage.m.drop", title: GuideText("Measure directly at the battery with the engine running and compare with the control unit reading; more than about 0.5 V difference means losses in supply or ground."), rulesOut: ["connections"]),
            GuideManualCheck(id: "voltage.m.terminals", title: GuideText("Check the battery terminals, the engine and body ground straps and the control unit's supply fuses and relay for corrosion and looseness."), rulesOut: ["connections"]),
            GuideManualCheck(id: "voltage.m.belt", title: GuideText("Check the alternator belt, tensioner and freewheel pulley."), appliesTo: [.p(562)], rulesOut: ["belt"]),
            GuideManualCheck(id: "voltage.m.output", title: GuideText("Load the alternator (lights, blower, rear window heating) at about 2000 rpm and measure the voltage and, if possible, the charging current."), rulesOut: ["alternator", "regulator"]),
            GuideManualCheck(id: "voltage.m.external", title: GuideText("Ask about jump starting, an external charger or a recently fitted battery of a different type or without registration."), appliesTo: [.p(563)], rulesOut: ["external"])
        ],
        causes: [
            GuideCause(id: "alternator", title: GuideText("Alternator not charging enough"), prior: 3, appliesTo: [.p(562)]),
            GuideCause(id: "battery", title: GuideText("Battery weak, deeply discharged or with a failed cell"), prior: 2.5, appliesTo: [.p(562)]),
            GuideCause(id: "connections", title: GuideText("Terminals, ground straps or the control unit's supply (voltage drop)"), prior: 2.5),
            GuideCause(id: "belt", title: GuideText("Alternator belt slipping, tensioner or freewheel pulley"), prior: 1.5, appliesTo: [.p(562)]),
            GuideCause(id: "regulator", title: GuideText("Voltage regulator overcharging"), prior: 4, appliesTo: [.p(563)]),
            GuideCause(id: "external", title: GuideText("External charger, jump start or unsuitable battery"), prior: 1.5, appliesTo: [.p(563)])
        ])

    static let crankCamSensor = CaseGuide(
        id: "sensor.crankcam",
        title: GuideText("Crankshaft or camshaft position sensor circuit"),
        triggers: [.p(335), .p(340)],
        introduction: GuideText("The control unit is missing the crankshaft signal (P0335) or the camshaft signal (P0340), or the signal is implausible. Without the crankshaft signal the engine does not start or cuts out; without the camshaft signal it usually starts late and runs in a substitute mode. The proof is a measurement at the sensor, ideally with an oscilloscope; live data only narrows it down."),
        checks: [
            GuideCheck(id: "position.rpm", title: GuideText("The engine speed signal is missing altogether"),
                rule: .value(GuideMeasure.live(0x0C, .maximum), unit: "rpm", decimals: 0, supports: .never, contradicts: .above(300)),
                ruleOfThumb: GuideText("Rule of thumb: engine speed is calculated from the crankshaft sensor. If the recording shows a running engine, the crankshaft signal is there at least at times and the fault is intermittent. Zero rpm while cranking would confirm a missing signal, but the app cannot see whether the starter was turning."),
                appliesTo: [.p(335)], whenContradicted: ["wiring": 1.5, "sensor": 0.5]),
            GuideCheck(id: "position.dropout", title: GuideText("The engine speed signal drops out while the vehicle is moving"),
                rule: .value(GuideMeasure.live(0x0C, .minimum, .moving), unit: "rpm", decimals: 0, supports: .below(200), contradicts: .above(500)),
                ruleOfThumb: GuideText("Rule of thumb: with the vehicle moving in gear the engine does not fall under idle speed. Readings under 200 rpm while moving are signal dropouts or a stalling engine, both typical of a failing crankshaft sensor or its wiring."),
                appliesTo: [.p(335)], whenSupported: ["sensor": 2, "wiring": 2]),
            GuideCheck(id: "position.both", title: GuideText("Crankshaft and camshaft sensor codes are reported together"),
                rule: .codes(allOf: [[.p(335)], [.p(340)]], absent: .inconclusive),
                ruleOfThumb: GuideText("Rule of thumb: both codes together point to something the sensors share: a common supply or ground, or valve timing that no longer matches (chain, belt)."),
                whenSupported: ["supply": 2, "timing": 2]),
            GuideCheck(id: "position.voltage", title: GuideText("The supply voltage sags deeply in the recording"),
                rule: .value(GuideMeasure.live(0x42, .minimum), unit: "V", decimals: 2, supports: .below(9.5), contradicts: .above(11.0)),
                ruleOfThumb: GuideText("Rule of thumb: while cranking, a healthy battery keeps the voltage above about 9.5–10 V. Below that, sensors and the control unit can drop out and set position sensor codes although the sensors are fine."),
                whenSupported: ["supply": 2.5]),
            GuideCheck(id: "position.freeze", title: GuideText("The code set with the engine running (freeze frame)"),
                rule: .value(GuideMeasure.frozen(0x0C), unit: "rpm", decimals: 0, supports: .above(400), contradicts: .below(100)),
                ruleOfThumb: GuideText("Rule of thumb: a freeze frame with the engine running means the signal was lost during operation, which is typical of heat-related sensor failure or a loose contact. A frame at near zero rpm means it was missing while cranking."),
                whenSupported: ["sensor": 1, "wiring": 1])
        ],
        manualChecks: [
            GuideManualCheck(id: "position.m.wiring", title: GuideText("Inspect the sensor connector and harness for oil inside, chafing on belts and pulleys, heat damage and corrosion; wiggle the harness with the engine idling."), rulesOut: ["wiring"]),
            GuideManualCheck(id: "position.m.supply", title: GuideText("Measure supply voltage and ground at the sensor connector (Hall sensors) or the coil resistance (inductive sensors) against the manufacturer's values."), rulesOut: ["supply"]),
            GuideManualCheck(id: "position.m.signal", title: GuideText("Record the sensor signal while cranking and running, ideally with an oscilloscope; repeat with the engine hot if the fault is heat-related."), rulesOut: ["sensor"]),
            GuideManualCheck(id: "position.m.wheel", title: GuideText("Inspect the tone wheel and the sensor tip: damaged teeth, metal swarf on the magnet, wrong air gap, loose sensor."), rulesOut: ["toneWheel"]),
            GuideManualCheck(id: "position.m.timing", title: GuideText("Check the valve timing: timing marks, chain stretch or belt condition, camshaft adjuster."), rulesOut: ["timing"])
        ],
        causes: [
            GuideCause(id: "sensor", title: GuideText("Position sensor faulty (often heat-related)"), prior: 3),
            GuideCause(id: "wiring", title: GuideText("Wiring or connector to the sensor"), prior: 3),
            GuideCause(id: "toneWheel", title: GuideText("Tone wheel, air gap or swarf on the sensor"), prior: 1.5),
            GuideCause(id: "timing", title: GuideText("Valve timing off: chain stretched, belt jumped, adjuster"), prior: 1.5, appliesTo: [.p(340)]),
            GuideCause(id: "supply", title: GuideText("Sensor supply or ground, weak battery while cranking"), prior: 1),
            GuideCause(id: "control", title: GuideText("Control unit input (rare; only after everything else is proven)"), prior: 0.3)
        ])
}
