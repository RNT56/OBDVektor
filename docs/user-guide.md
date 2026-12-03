# OBDVektor user guide

OBDVektor is a native macOS workbench for vehicle diagnostics. It reads by default; clearing fault memory is an opt-in access level. It opens in German with adapter connection setup. Choose **Einstellungen → Allgemein → English** to switch languages. Choose **Verbindung** to connect a vehicle. Choose **Offline fortfahren** (**Continue offline** in English) to open the workbench and look up a vehicle, find a fault code or review a saved drive.

[Project overview](../README.md) · [Deutsches Benutzerhandbuch](user-guide.de.md)

## Try the replay vehicle

Choose the workshop replay in Connection to load a recorded diagnostic session. Open Faults, select P0301 on ECU 7E8 and retrieve frame zero. The scan records the ECU and memory for each finding. Use the export menu on Faults, Readiness or the VIN result to save its data. Enable automatic fault reports in Settings to keep successive scans.

From Vehicle, open **Portable diagnostics** for the serial dashboard, CLI-backed AI and HTTP agent integrations. The experimental Windows and Linux prototypes are available as source only. To move a recording between workspaces, export a native JSON capture or an OBDium recording from Capture Replay, then use the Portable capture import. Each workspace connects to its own session.

## Run on a Mac

Download the [universal Mac ZIP](https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-macOS.zip), unzip it and drag **OBDVektor.app** to **Applications**. The app runs on Apple Silicon and Intel Macs with macOS 14 or later.

## Focus mode

The viewfinder in the main toolbar and **⇧⌘F** switch between your current workspace and a dedicated bench display. **⌘1**, **⌘2** and **⌘3** select Instruments, Trend and Diagnostics. The Mac remembers Focus mode at the next launch. When the vehicle is connected, Focus keeps the display awake.

- **Instruments** fills the available window with up to four large readings per group. Each instrument includes its unit, source, short history and acquisition state. Pinned supported metrics come first, followed by the other visible channels. Configured custom decoders and measurements from additional ECUs are available when the vehicle advertises them. The arrows move between groups.
- **Trend** opens when you click an instrument. The channel selector, time window and cursor operate on the same display. Click to pin a sample or use the arrow keys to step between readings. The range shows the measured minimum, mean and maximum. The delta compares adjacent measurements in one uninterrupted acquisition segment. Time gaps, missing readings and the first sample in a segment have no delta.
- **Diagnostics** shows the last fault-memory read, readiness completion and service-response coverage. Select a summary to inspect the codes, monitors or per-ECU responses. The first read starts with the OBD-II connection. On a live, unpaused vehicle connection, Focus requests a fresh read about once a minute. You can also use **Read fault memory**.
- **Cycle** (the repeat icon) switches groups and displays every 12 seconds. Selecting a display or an instrument ends cycling. A pinned trend holds the view until released. The pause control freezes acquisition. An intentional disconnect suspends automatic reconnection for this Focus session.

Focus waits for a saved ELM-compatible serial, Wi-Fi or Bluetooth adapter and retries while the bench is open. Without a saved endpoint it can select one explicitly named OBDLink, ELM327 or vLinker serial port. For generic USB identifiers, multiple matches or a new wireless adapter, choose the device in **Connection**. A DoIP connection provides module diagnostics through its own workspace. [Bench instruments](media/focus-en.png) · [Full-window trend](media/focus-trend.png)

In a saved recording, the viewfinder in the recording header expands the plot and moves channel selection above it. Playback position, ECU selection and export remain available.

## Connect and inspect

1. Plug an ELM327-compatible adapter into the vehicle and switch the ignition on.
2. Select **Verbindung** and choose the adapter. USB and paired Bluetooth Classic serial ports support automatic baud detection or a manual speed. Bluetooth LE discovery recognizes compatible FFF0, FFE0 and Nordic UART bridges. For Wi-Fi, join the adapter network and enter its numeric address and TCP port.
3. Leave protocol selection on automatic or choose the vehicle's J1850, ISO 9141, ISO 14230 or ISO 15765 variant. OBDVektor discovers the advertised parameters per ECU. The adapter, vehicle and active bus determine which services respond and the achievable sample rate.
4. Open **Live signals** to compare signals. Click a signal to add or remove a trace, drag a signal onto an existing plot to replace it, and choose the reporting ECU from the source menu. Hover to inspect the synchronized timeline or click to pin it. Change units, pause a signal or configure an advertised parameter's byte decoder in the workbench.

Press **⌘J** from the workbench to find a page, signal, advertised PID, responding ECU, trouble code, saved recording or diagnostic case. The result identifies the source. A reported DTC opens the matching ECU/status finding, and a reference hit opens the offline code guide. Arrow keys move the selection and Return opens it. **⌘[** and **⌘]** move back and forward. In Live signals and Diagnostics, **⌘F** focuses the local filter.

The app’s dropdowns use the same height as its buttons. Longer lists have a search field. Use the arrow keys to move through choices, Return to select and Escape to dismiss.

In the overview, choose **Control modules** or click the bus card to see what each controller advertised and when each displayed value was measured. Click a measurement to graph that ECU. The bus activity strip counts time-stamped standard values per ECU over the last ten seconds. The acquisition rate uses newly received, distinct ECU/PID measurements on a rolling three-second clock. A scan timestamp belongs to the scan independently of newer telemetry.

| Workspace | What it provides |
| --- | --- |
| Overview | Vehicle identity and its source, configurable instruments, live history, scan results, readiness and connection state |
| Signals | 83 standard measurements, raw bytes for other advertised Mode 01 PIDs, 1–4 simultaneous plots, source selection, latest/min/max and fixed-byte custom decoders |
| Diagnostics | Stored, pending and permanent trouble codes by ECU, MIL and readiness, freeze frame 00, supported CAN Mode 06 monitors and their reported limits, and a 12,122-entry offline code reference with English and German records |
| Diagnostic cases | Symptoms, durable baseline and follow-up visits, ECU-aware comparisons, 19 guided repair paths, notes, outcomes and an offline mechanic report |
| Vehicle | Offline VIN decoding, responding ECUs, individual module signals, ECU names, calibration IDs and verification numbers when advertised |
| Library | Offline vehicle configurations and representative images with source information, plus manual profile selection when a VIN leaves several possible variants |
| Recordings | Local drive sessions, journal recovery, per-ECU playback and CSV, including custom channel IDs and units. Import or export compatible OBDium request/response JSON for offline adapter replay |
| Diagnostic chat | A question and the current diagnostic snapshot sent to the provider and model selected by the user |
| Local agents | Optional stdio MCP access to a short-lived diagnostic snapshot, client configuration examples and an activity view |

A family or trim selection changes the interpretation and presentation of the vehicle. The live signal list comes from the responding ECUs. Emissions OBD-II does not offer a universal readout of every module, high-voltage battery, body controller or manufacturer-specific service. Older vehicles, gateways, regional variants and adapter clones vary. An empty field or an unavailable service retains its own state.

The diagnostic view separates confirmed responses, explicit unsupported services, earlier reads and missing replies for each ECU. A saved freeze frame is linked to a fault only when the trigger code and ECU both match. In recording review, choose the channel and ECU, scrub or play the recording, and step between actual samples. The statistics reflect the selected time window and source.

A successful physical connection can be reopened from **Connection** using the stored adapter endpoint. Reconnect is user-initiated. Access to the vehicle remains limited to the hardware command policy.

## Scan every module

**Diagnostics → All modules** asks each of the 247 diagnostic addresses on an 11-bit CAN bus (0x700–0x7FF) a UDS read. From every module that answers, OBDVektor reads the VIN, part, hardware and serial numbers, software version and system name where reported, then the fault memory with its status byte. The scan takes about a minute. Live values pause while it runs, and **Stop** reads the modules found so far.

The scan sends two read services only: 0x22 for identification records F180–F19F, and 0x19 02. The scan itself never clears, codes or actuates; those requests need the access levels described below. OBDVektor then restores the adapter's default addressing, and closes the connection if that fails. On a 29-bit vehicle it asks the 255 module addresses one by one. It does not reach J1850 or buses behind a gateway that blocks the request; K-line, VW TP 2.0, BMW and Toyota addressing are scanned from **Workshop tools**, and DoIP through the Ethernet connection. Code numbers follow SAE J2012; manufacturer-specific meanings are absent from the reference. The scan has not yet been run against a real vehicle.

**Map** shows the result as a topology: the diagnostic connector in the centre, one node per module, coloured by whether its fault memory is clean, holds codes or could not be read. **Keep as pre-scan** holds a scan while you work; the next scan of the same vehicle is compared with it, and **Export pre/post report** writes a self-contained HTML pre/post report listing cleared, remaining and new codes per module and modules that appeared or stopped answering. The report leaves out VIN and serial numbers.

## Access levels and clearing fault memory

Every request OBDVektor can send belongs to one access level, checked where the request leaves for the adapter:

| Level | Requests | Status |
| --- | --- | --- |
| Read only | OBD services 01, 02, 03, 06, 07, 09 and 0A, UDS identification and fault memory reads, adapter setup | Default |
| Clear fault memory | OBD service 04 and UDS `14 FF FF FF` | Enable under **Settings → General → Vehicle access** |
| Actuator tests | UDS 0x2F, 0x31, extended session, tester present | Opt-in; needs a definition |
| Coding | UDS 0x2E, 0x27, ECU reset | Opt-in; needs a definition |

Flashing, memory access, the programming session, communication control and DTC-setting control belong to no level and are always refused.

With clearing enabled (or a higher level), **Diagnostics → Clear fault memory** sends OBD service 04, and each module card in the module scan offers **Clear this module**. Each of these manual actions asks for confirmation, opens a 30-second grant for that one action and closes it afterwards. Service 04 erases emission codes, freeze frames and monitor results and resets readiness, so an emissions inspection can fail until the monitors have run again. Permanent codes stay until the vehicle clears them itself. OBDVektor reads the fault memory again after an emission clear.

For a local agent, connect the vehicle, choose the **Clear fault memory** access level, enable local agent access and switch on **Settings → Local agents → Allow direct emissions clears for this vehicle**. The agent reads `diagnostic_session` and `emissions_clear.ticket` from `vector_status` and passes both to `vector_clear_emissions` as `session` and `ticket`. Each call returns the outcome by ECU and rescans the stored, pending and permanent emissions memories and available readiness monitors. If a call times out, retry with its original ticket. The last ticket can retrieve its receipt without sending a second clear. A new ticket permits a new clear. Switching off direct access, lowering the access level, stopping agent access or disconnecting ends permission.

In **OBDVektor Portable for macOS**, start the local server from **Agent** and enable **Allow direct emissions clears for this vehicle**. A local agent reads the ticket from `connection_status` and passes it to `clear_trouble_codes`. An empty request uses the separate operator-confirmation setting. The receipt includes ECU replies and a rescan. Portable records the client and result in `agent-emissions.jsonl` in its application support directory.

Each native clear action is appended to `~/Library/Application Support/Vector/Audit/write-actions.jsonl` with its time, target, request, VIN when known, and outcome. The last entries appear under **Settings → General**. Captures record reads only. Clearing is disabled during replay. Clearing has not yet been run against a real vehicle.

## Interfaces

| Interface | How to connect | What it reaches |
| --- | --- | --- |
| ELM327 adapter | USB, Bluetooth or Wi-Fi, as before | OBD-II plus UDS modules on 11-bit CAN. Requests are limited to seven bytes, so long coding values cannot be written. |
| CAN interface (SLCAN) | **Connection → USB / serial → CAN interface (SLCAN)**, 250 or 500 kbit/s | Everything the ELM327 path does, with OBDVektor's own ISO-TP: requests up to 4,095 bytes and a five-second wait after a module asks for more time. For CANable-style interfaces running SLCAN firmware. |
| Vehicle Ethernet (DoIP) | **Connection → Wi-Fi → Vehicle Ethernet (DoIP)**, gateway IP address, port 13400 | Control modules by logical address. Overview links to the module scan. Live OBD-II signals and emissions diagnostics require an OBD-II session. Enter the logical addresses to scan. **Find gateway** broadcasts a vehicle identification request (UDP 13400) on the local networks and fills in the address of the gateway that answers. |
| USB CAN interface (gs_usb, PCAN) | **Connection → USB / serial → CAN interface**, then pick the device under **CAN interface** | The same as SLCAN. gs_usb covers candleLight, CANable and CANtact firmware. PCAN needs the MacCAN PCBUSB library installed in `/usr/local/lib`; OBDVektor loads it at run time and says so when it is missing. |
| OBDLink (STN) adapter | Connect like an ELM327 | Detected when a request is longer than one frame: OBDVektor then sends it with the adapter's own segmentation, and waits for the final answer after a module asks for more time on a read. |

**CAN FD** can be switched on for a CAN interface (2 or 5 Mbit/s data phase). Module requests then travel in FD frames of up to 64 bytes; OBD-II polling stays on classic frames.

**29-bit CAN** is used automatically. An ELM327 on a 29-bit vehicle scans the 255 module addresses one by one, and a CAN interface finds out with the first OBD request whether the vehicle answers on 11-bit or 29-bit identifiers.

Not supported: J1850 beyond what an ELM327 provides, and J2534 pass-through. None of these interfaces has been run against a real vehicle or, for gs_usb and PCAN, against a real device. They are tested against simulated adapters, simulated CAN buses, a simulated USB device, a simulated PCBUSB library and a simulated DoIP gateway.

## Workshop tools

The **Workshop tools** page holds what needs its own interface or instrument. Each tool opens the interface itself, so disconnect the main connection first if it uses the same device.

| Tool | What it does | What it needs |
| --- | --- | --- |
| Older and extended buses | Module scan (identification and fault memory, read requests only) on VW TP 2.0, the K-line with KWP2000 or KWP1281, BMW extended addressing, Toyota body modules behind 0x750, and 29-bit CAN | A CAN interface, or for the K-line a KKL serial cable |
| Trucks (J1939) | Listens to a J1939 bus: control units, 14 standard parameter groups as live values, lamps and active faults (DM1). On request: stored faults (DM2), VIN, component and software identification. Clearing faults needs the Clear access level and names one control unit | A CAN interface at 250 or 500 kbit/s |
| Oscilloscope | Imports PicoScope, Rigol, Siglent and generic CSV exports, or fetches the screen of a Rigol DS/MSO or Siglent SDS scope over the network. Zoom, two cursors, and min, max, RMS, frequency, duty cycle, pulse width and rise time per channel. Captures are kept on this Mac | A CSV export, or a scope with LXI (ports 5555 or 5025) |
| Share session | A second person opens a link in any browser and watches status, live values, fault codes and the module scan. Viewers cannot change anything. The page is served by this Mac as plain HTTP on the local network, behind an unguessable link that changes on every start, to at most eight viewers | A viewer on the same network; for anyone outside it, your own VPN or tunnel |

Modules found on TP 2.0, K-line, BMW and Toyota addressing are listed in the tool only. They do not open in the module workspace, and definition packs cannot address them yet.

Limits to know: a K-line sweep takes minutes because each address is woken at 5 baud; VW modules that answer only inside session `10 89` show a refused fault memory, because starting a session is not a read; the J1939 tester goes silent if another unit claims its address; the scope view reads the Rigol screen buffer (about 1,200 points), not deep memory. None of it has been run against a real vehicle, cable, truck or oscilloscope.

### TPMS relearn

A module definition can describe the tyre-pressure system: per wheel the record holding the sensor ID, optional pressure, temperature and battery values, whether IDs can be written, and an optional relearn routine. The module workspace then shows the four wheels, lets you enter IDs as printed on the sensors (hex or decimal), rotate them, write them with backup, read-back and restore, and start the relearn. Writes need the Code access level and a confirmation, and are logged. Without a definition the panel explains the three procedure types (drive to learn, trigger tool, write by tool) and says that none is loaded. TPMS requires a compatible vehicle-specific definition.

`ModuleDefinition.tpms`: `type` (`automatic`, `stationary`, `obdWrite`), `wheels[]` with `position` (FL, FR, RL, RR, SP), `did`, `length` (1–8) and optional `write`, `pressure`, `temperature`, `battery`; `writable`, `security`, `relearn` (a routine), `relearnComplete` and `relearnFailed` (result prefixes), `relearnTimeout` (1–100 s), `steps[]`, `note`, and the usual `trust`, `confidence`, `evidence`.

## Module workspace, actuator tests, service functions and coding

**Open module** on a module-scan card shows what the loaded definitions describe for that module:

- **Live values** are read with UDS service 0x22 and decoded by the definition. This needs no access level.
- **Actuator tests** drive one output with service 0x2F for at most 30 seconds, keep the extended session alive, then return control and the default session, including after an error or Stop.
- **Service functions** start a module routine with service 0x31.
- **Coding** reads a record, saves it under `~/Library/Application Support/Vector/CodingBackups`, writes the new value with service 0x2E and reads it back. The length cannot change. Below the hex field every byte is shown as eight bits that can be toggled, and the changed bits are listed against the value read from the module before you confirm. **Restore** writes a backup back only to a module with the same address, part number and software version.

Actuator tests and service functions need the *Actuator tests* level, coding and anything using security access needs *Coding*. Each action asks for confirmation showing the exact request, runs under a grant for that action alone, and is written to the action log. The confirmation says when the definition was drafted by AI, whether it cites a source, and when the action sends a security key, where repeated wrong keys can lock the module. A cited source must be an http(s) link; any other text counts as unsourced.

### Definitions

OBDVektor does what definition files describe. 557 packs are bundled, and all contain reads only. **Settings → General → Definitions** lists the packs that are switched on; search there for your vehicle to switch on more. After a module scan OBDVektor also offers the packs that match the connected vehicle's make and model, with one click to switch them on:

| Pack | Content | Source | Default |
| --- | --- | --- | --- |
| `iso-standard` | Standardized records for any module, including OBD values mirrored at F400–F4FF | ISO 14229-1, ISO 27145-2, SAE J1979 | On |
| 23 `ovms-…` and related packs | Every record the [Open Vehicle Monitoring System](https://github.com/openvehicles/Open-Vehicle-Monitoring-System-3) polls on these cars | OVMS vehicle modules (MIT) | Off |
| 533 `obdb-…` packs | About 198,000 values across 533 make and model lines | [OBDb](https://github.com/OBDb) signal sets (CC BY-SA 4.0) | Off, loaded only when switched on |

Vehicle signal definitions from the OBDb (https://github.com/OBDb), by OBDb contributors, licensed under CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/). The `pack-obdb-*.json` files are an adaptation offered under the same licence; `OBDb-NOTICE.txt` in the app bundle states the changes. The OBDb maintainers ask anyone shipping a product with their data to contact support@clutch.engineering first. Do that before distributing a build of OBDVektor.

From each OBDb signal set OBDVektor keeps values read with service 22 or 21 on identifiers 0x700–0x7FF that fit within four adjacent bytes: numbers, bit fields, on/off states and enumerations, about four fifths of the database. Extended addressing, 29-bit identifiers and model-year filters are left out, so a pack can list values a particular model year does not answer. The bit conversion is tested against the OBDb's own reference decoder rules.

The OVMS packs cover: VW e-up! / Citigo-e / Mii electric, Hyundai Kona Electric / Kia e-Niro, Hyundai Ioniq 5 / Kia EV6, Hyundai Ioniq Electric (2016–2019), Kia Soul EV, Chevrolet Bolt EV / Opel Ampera-e, Chevrolet Volt / Opel Ampera, Jaguar I-Pace, MG ZS EV / MG5 / MG4, Maxus eDeliver 3, Euniq 5/6 and T90, Nissan Leaf / e-NV200, Renault Zoe (Ph1 and the reachable part of Ph2), Renault Twizy, Smart ED and EQ, Mitsubishi i-MiEV / C-Zero / iOn, Toyota bZ4X / Solterra / Lexus RZ, BYD Atto 3 and Think City.

- **Decoded values** (about 120, with units) were transcribed from the OVMS decode code for the e-up!, Kona/e-Niro, Ioniq 5, Bolt, Volt, I-Pace, MG, Zoe and eDeliver 3. Three independent sources agree on the Hyundai/Kia battery page.
- **Raw records** (about 480) are identified by OVMS and shown as bytes until someone decodes them. The bundled knowledge base carries the OVMS code that decodes each one.
- **Older cars** such as the Leaf, Soul EV, i-MiEV and Zoe Ph1 are read with KWP2000 service 0x21, which OBDVektor now sends for one-byte identifiers.
- **Not reachable:** BMW i3 and Mini SE (addressing through 0x6F1), most of the Zoe Ph2 and the Fiat 500e (29-bit identifiers), Tesla and other broadcast-only cars.

Every pack is marked *unverified*: the numbers come from the named sources and none has been confirmed on a vehicle by this project.

### Importing community lists

Two widely used community formats load directly from `~/Library/Application Support/Vector/Definitions`:

- **OBDb signal sets** (`.json`): a newer `signalsets/v3/default.json` from an [OBDb](https://github.com/OBDb) repository replaces the bundled pack for the same vehicle. `scripts/import-obdb.py` downloads them, and the comment in `Tests/ApexCoreTests/OBDbBundleGenerator.swift` shows how to regenerate the bundled packs.
- **Torque Pro extended PID lists** (`.csv`): rows using service 22 or 21 whose equation is one scaled number from adjacent bytes, or a single bit such as `{A:3}`, are converted. Other rows are skipped.

Imported files are always unverified, and OBDb packs start switched off.

### Knowledge base for building new definitions

`DiagnosticKnowledge` in ApexCore bundles what is needed to draft read definitions for a car without a pack: addressing conventions for 15 manufacturer groups with the basis of each fact, the standard records, what each negative response means, the definition format with conversion rules from Torque and OVMS notation, OVMS records with individually attributed decoder excerpts where available, and pointers to open sources. It contains no write identifiers.

Both AI paths receive it. The diagnostic chat context gains `module_diagnostics` (the module scan, the open module's decoded and raw values, enabled and suggested packs) and a compact `definition_reference` for the vehicle's manufacturer. Local agents additionally receive `definition_briefing` in the OBDVektor context: the complete reference, the authoring guide and the OVMS decode code for matching vehicles. Module serial numbers are never included and the VIN follows the sharing switch.

**No actuator test or service function for any real vehicle is bundled.** A search of open sources in December 2026 found module addresses and live-value records, but no trustworthy public source for actuator-test records, routine numbers or adaptation writes. Those exist in manufacturer databases and commercial tools, differ by model and software version, and a wrong one can drive the wrong output.

To add your own, put a `.json` file in `~/Library/Application Support/Vector/Definitions` (**Settings → General → Definitions → Open folder**). Files you add are always marked *unverified* and run only after you switch on **Allow unverified definitions**:

```json
{ "id": "my-car", "name": "My car", "version": 1, "verified": false, "modules": [
  { "id": "cluster", "name": { "en": "Instrument cluster" }, "request": "0714", "response": "077E",
    "parameters": [ { "id": "fuel", "name": { "en": "Fuel level" }, "did": "2206", "length": 1, "unit": "l" } ],
    "actuators":  [ { "id": "needles", "name": { "en": "Needle sweep" }, "did": "1234", "state": "01", "seconds": 5 } ],
    "routines":   [ { "id": "service", "name": { "en": "Service reset" }, "rid": "0203", "results": true } ],
    "codings":    [ { "id": "coding", "name": { "en": "Coding" }, "did": "0600" } ],
    "security":   { "level": 3, "algorithm": "add", "constant": "0000" } } ] }
```

Security access supports two key calculations, seed plus constant and seed XOR constant. Manufacturer algorithms beyond those, online authorization such as VW SFD or the FCA secure gateway, ECU programming, key and immobiliser functions and ADAS calibration are outside this software.

## Save an investigation and return to it

**Guided repair.** A case offers the guides that match its fault codes, and any guide can be opened by hand. There are 19, for lean and rich mixture, misfire, catalyst efficiency, air mass, intake and coolant temperature, thermostat, oxygen sensors and their heaters, EGR flow, EVAP leaks, vehicle speed, idle control, system voltage, and crank and cam sensors. Each check reads what the visit recorded and answers supports, contradicts, inconclusive or not enough data, quoting the measured numbers; a missing signal is never guessed. Manual checks can be ticked off, and the likely causes are ranked by the evidence. Thresholds are generic rules of thumb and are labelled as such. Ticks are not saved with the case.

Open **Diagnostic cases** in the sidebar, or choose **Investigate a vehicle issue** in the overview.

1. Choose **New case** and describe the symptom, when it occurs and recent work.
2. Connect the vehicle and choose **Capture baseline**. OBDVektor saves the fault and readiness responses, attempts to retrieve freeze-frame evidence and retains recent selected measurements with ECU identities and timestamps. Available monitor results are included, and so is the all-module scan when one is on screen. Each visit shows incomplete reads and missing evidence.
3. Disconnect and reopen the saved case at any time. Add observations, checks or repair notes.
4. Reconnect and choose **Capture follow-up**. The comparison tracks each fault by ECU and memory status. A controller that does not answer stays marked **Memory not rechecked**. A different VIN or evidence source prevents combining visits. When VIN evidence is missing, OBDVektor asks you to confirm the same vehicle.
5. Record the follow-up outcome and choose **Export report**. The self-contained HTML includes a printable summary, supporting scans and plots, and downloadable JSON evidence. It opens offline in a browser.

For a supported P0171 investigation, the case offers a guide for marking separate idle and steady-load periods from the reporting ECU. Each mark retains the preceding 20 seconds of available measurements. Confirm the engine applicability and test prerequisites, then compare the captured bank 1 fuel trims alongside engine speed, load and coolant. The guide preserves missing signals and reports observed changes. Applicable vehicle service information supplies the test conditions and fault limits.

Cases remain locally in `~/Library/Application Support/Vector/Cases`, including vehicle identity used to match visits. Report export omits VIN and calibration identifiers by default, including the VIN and serial-number records of a saved module scan. The report's identifier toggle includes them explicitly. Notes and symptoms are included in the exported report. Saved freeze frames retain their retrieval time, with the original fault-event time shown as unknown when the ECU did not supply it.

## Capture an adapter session for replay

Open **Recordings** to refresh the list of saved drives. If a journal cannot be read, **Open recordings folder** reveals the local files. After restoring a backup, choose **Refresh recordings** to reload the library.

In **Recordings → Adapter capture & replay**, start capture before connecting to preserve connection setup. OBDVektor JSON version 2 records command order, elapsed exchange time and supported timeout or disconnection outcomes. **Recorded session with timing** replays that sequence to a finite end. Its requested command sequence must match the capture. A capture started after connection setup can be explored with **Loop values per request**.

Legacy OBDVektor version 1 and OBDium `requests.json` files use per-request looping by default. OBDium export contains successful replies in its compatible three-field format. OBDVektor JSON preserves recorded failures and timing. Captures remain in memory until exported, and identifier replies are omitted by default.

**Ask about this saved visit** opens diagnostic chat with the archived evidence for the selected visit. The preview identifies the visit, its original source and timestamps, and exactly what will be shared. Returning to the current vehicle starts a separate conversation. The local guide, case comparison and report work offline.

## Vehicle and reference data

The offline catalog contains 56,089 configurations across 160 makes. The gallery groups 6,211 source make/model names into 3,491 browsable families. Choose a make and open a model family. Each named variant shows its year range. Choose a variant, year or fuel to narrow the configuration list. Search also finds source names such as BMW 3er. It combines 50,744 US EPA records, 5,280 French-market reference configurations and 65 Volkswagen archive entries. The Volkswagen Phaeton family has 76 entries across the sources and spans production from 2002 to 2016. Its 65 factory engine/year records cover ten engine and power variants, with published displacement, peak power and torque, the associated RPM ranges, and two family wheelbase options. The detail view includes source links, artwork for two exterior eras and notes on regional availability and conflicting W12 dates. Open two configurations in the library to compare engine, fuel, year basis, source and available factory figures side by side. An undated petrol variant is documented without assigning it an invented year. VIN decoding uses public WMI mappings and identity patterns. Uncertain matches retain their candidate years and variants. [US DOE/EPA vehicle data](https://www.fueleconomy.gov/feg/download.shtml) · [NHTSA vPIC](https://vpic.nhtsa.dot.gov/Downloads) · [Volkswagen Phaeton archive](https://www.volkswagen-newsroom.com/en/phaeton-20022016-19707)

The European supplement includes Škoda Octavia, SEAT Leon, Renault Clio, Peugeot 208 and diesel Golf and Passat variants. It derives from ADEME/UTAC’s March 2015 edition and a November 15, 2026 market snapshot, under France’s Open Licence. A market listing date is labeled separately and excluded from VIN model-year matching. The catalog source manifest and reproducible importer preserve publication dates, hashes and deduplication details. [ADEME vehicle dataset](https://www.data.gouv.fr/datasets/emissions-de-co2-et-de-polluants-des-vehicules-commercialises-en-france) · [Open Licence](https://www.etalab.gouv.fr/licence-ouverte-open-licence)

The app bundles 382 family photographs across 46 makes, with 2,412 explicit photo aliases. Exact normalized make/model names and curated aliases select a representative family photograph. The photographs use a consistent studio backdrop and opaque registration masks. The image credit identifies the creator, edits, original source and license. Families without model-specific imagery appear in a compact index. Original studio illustrations in detail views are labeled by model era or body style. The manifests are `VehicleFamilyPhotos.json` and `vehicle-artwork-provenance.json` under `Sources/ApexApp/Resources`. [Wikimedia Commons](https://commons.wikimedia.org/)

The offline bilingual fault reference comes from OBDex under CC0. Each detailed entry preserves its source links. Only faults received in a diagnostic response appear in the vehicle's fault list. [OBDex dataset](https://github.com/foerbsnavi/OBDex)

In **Signals → Add custom sensor**, an equation can use A–E, parentheses, addition, subtraction, multiplication, division, remainder (`%`) and power (`^`). Letters are case-insensitive. An unavailable byte or undefined result produces a gap. Enter a complete diagnostic read to decode a freeze-frame, monitor or manufacturer response. The first byte after the echoed identifiers is A. Oil temperature, pressure and remaining life have selectable Mode 22 presets. Check the identifier and scaling against the vehicle’s service information.

After choosing a capture in **Adapter capture & replay**, use **Recorded exchange lookup** to inspect a request. Enter the complete command or select a prefix match. Step through repeated occurrences to see the original replies, durations, timestamps and failures where recorded. The inspector reads the file even when it contains no live-data PIDs.

## Diagnostic chat and privacy

From a diagnostic finding, **Use installed AI** runs Claude Code or Codex CLI with the account already signed in on this Mac. The request includes the code, current related codes, MIL state and available vehicle specifications. The answer stays with the finding and appears in exports with its provider. The API-key action opens the configured diagnostic chat.

Under **Settings → Local agents**, choose a configuration for Claude Code, Claude Desktop, Cursor, VS Code, Codex or Gemini CLI. An enabled client can request fresh readings for up to eight advertised PIDs using `vector_read_sensors` or refresh fault memories and readiness using `vector_scan_faults`. A replay is labeled in the result. The `explain_code` prompt selects observed findings. Returning an explanation through `vector_show_code_explanation` attaches it to the matching ECU in the same diagnostic session.

The conversation stays above the composer. Choose the provider and model beside Send. Open the vehicle source control to attach a detailed signal or change VIN sharing. The preview shows the recipient, vehicle data and messages. Press **⌘L** to focus the draft and **⌘Return** to send. Replies appear as the provider sends them. The dots show when the assistant is waiting, thinking, using diagnostic tools or writing. Scroll up to read an earlier message and choose **View answer** to follow the reply again. **Stop response** keeps the visible text. **Try again** replaces that partial reply and preserves any separate unsent draft.

Open **Settings → AI providers**, choose OpenAI, Anthropic or Google Gemini and save your API key. Saving or replacing a key requests the account’s live model directory. **Refresh** checks again. The API key goes to the provider’s API. A separate request reads that provider’s public model guide without credentials, chat messages or vehicle data.

Settings and chat show only the text and reasoning models in both the provider’s current guide and your account directory. The picker excludes models marked for retirement or deprecation. **Auto** selects the first eligible model in the guide’s recommendation order. If your key has no match, check model access with the provider and choose **Refresh**. If the guide is unavailable, chat waits until a refresh can verify the lineup. [OpenAI’s current model guide](https://developers.openai.com/api/docs/guides/latest-model) · [Anthropic’s latest models](https://platform.claude.com/docs/en/models/overview#latest-models) · [Google’s current model recommendations](https://aistudio.google.com/docs/latest-model)

Choose a specific current model to keep that preference across launches. Saving a new key, losing access to the model, or a guide that replaces it returns the picker to Auto on successful discovery. The list is checked again when you return to chat or start typing after 24 hours. Use **Refresh** at any time to pick up newly recommended models without an app update.

Keys live in macOS Keychain. In **Diagnosechat**, the preview shows the provider, model, conversation and diagnostic context. A send includes current measurements and ages, ECU sources and units, retained history summaries and bounded recent samples, plus available fault, readiness, calibration, freeze-frame, custom and monitor data. History sampling reports omissions. Select a detailed signal in the chat to include every retained timestamp and value for that ECU and channel. The preview shows the attached series. Oversized selections return a size error. Chat uses the selected provider's HTTPS endpoint. VIN sharing defaults off, can be revoked, and is separate from local agent sharing. Each answer retains its original model, capture time and inspectable evidence. Contextual question suggestions fill the composer for review. The chat is session-bound. Recordings stay in `~/Library/Application Support/Vector/Sessions` until a user exports them.

The hardware transports classify each outbound request into an access level and refuse anything above read without a confirmed, unexpired grant. Custom sensors support byte extraction with scale and offset, or an arithmetic equation over response bytes A–E. The bundled MCP helper is a separate executable with seventeen tools, no network listener, and no dependency on vehicle or adapter code. Enabling local access publishes an expiring owner-only snapshot. Disabling access revokes it.

In the chat and through the MCP helper, a model can ask the **Profile builder** for a bounded sweep of read requests (UDS 0x22 or KWP 0x21) on one module of the connected vehicle, ask you to perform a stimulus while values are captured, look up the bundled knowledge base, and submit definition drafts. Drafts for live values are validated against the vehicle's own answers. Drafts for actuator tests, routines and coding are refused unless **Allow AI write drafts** is on, stay marked as AI drafts, and run only through the same access level, confirmation and action log as any other definition; without a cited source they also need **Allow experimental write discovery**. The operator controls access levels and the separate local permission for direct emissions clears.

## License and redistribution

You may copy, modify and distribute the original OBDVektor work under the GNU General Public License, version 3 only. It comes without warranty. Imported data and photographs retain the licenses listed in the [third-party notices](../THIRD_PARTY_NOTICES.md). See the [full GPL text](../LICENSE) and [optional driver permission](../LICENSES/PCAN-permission.txt).
