<div align="center">

<img src="Sources/ApexApp/Resources/OBDVektorIcon.png" width="96" height="96" alt="OBDVektor app icon">

# OBDVektor

**Open-source OBD-II (OBD2) diagnostics for macOS**<br>Read fault codes, graph live data and check what changed after a repair.

[![Latest release][badge-release]](https://github.com/RNT56/OBDVektor/releases/latest) [![macOS 14 or later][badge-macos]](#install-on-macos) [![OBD-II and ELM327][badge-obd]](https://github.com/topics/elm327) [![CAN bus and UDS][badge-can]](https://github.com/topics/can-bus) [![Local agents over MCP][badge-mcp]](https://github.com/topics/model-context-protocol) [![GPL-3.0-only][badge-gpl]](LICENSE)

**[Download v1.2 for Mac][mac-dmg]** · [ZIP][mac]<br>macOS 14+ · Apple Silicon and Intel

[Quick start](#install-on-macos) · [User guide][guide] · [Deutsch](README.de.md)

</div>

https://github.com/user-attachments/assets/30a8ba17-8586-4c1a-bfc3-f9481dc564aa

**Workshop film · 1:52.** Follow a simulated repair from the first fault code to the follow-up, then see road data recorded in Ann Arbor. [1080p film (MP4)][film] · [13 chapters and subtitles][film-guide]

macOS is the focus of OBDVektor. The Mac app includes the native workbench, a replay vehicle and the Portable serial diagnostics workspace. Windows and Linux are experimental, source-only prototypes. [Prototype source](vendor/obdium-workspace)

## Install on macOS

1. Open the [Mac disk image][mac-dmg] and drag **OBDVektor.app** to **Applications**. You can also unzip the [universal ZIP][mac].
2. Open the app and choose **Offline fortfahren**. To switch from German to English, press <kbd>⌘,</kbd> and choose **English** under **Allgemein**.
3. Press <kbd>⌘J</kbd>, type `P0420` and open the **Code reference** result. It explains how the engine controller monitors the catalytic converter on bank 1. [Preview the entry](docs/media/fault-reference.png)

The code reference, vehicle catalog and saved recordings all work offline without an account or adapter.

<details>
<summary>App signing and download verification</summary>

This release uses an ad-hoc signature and lacks Apple notarization. If Gatekeeper asks for confirmation, follow Apple’s instructions for opening a trusted download. [Apple’s opening instructions][apple-open]

In the download folder, run `shasum -a 256 OBDVektor-1.2.0-macOS.zip` and compare the result with the ZIP’s entry in `SHA256SUMS`. [Checksums][checksums] · [Release notes and files][release]

</details>

## Replay a sample drive

Explore four minutes of driving in Ann Arbor, Michigan, from the University of Michigan’s Vehicle Energy Dataset. The recording includes engine speed, road speed, mass air flow and engine load. [Dataset credits][drive-credits]

1. Download and unzip the [sample drive][sample]. In Finder, press <kbd>⇧⌘G</kbd> and open `~/Library/Application Support/`. Open `Vector/Sessions` there, creating the folders if needed, and copy in the `.vectorlog` file with its original name.
2. Open **Recordings**, choose **Refresh recordings**, select **Ann Arbor drive** and click **Explore measurements**.
3. Select **Engine speed**, drag the cursor close to **01:15** and use the sample arrows to reach **01:15.400**. The engine is turning at **2,601 rpm**. Switch to **Vehicle speed** to see **47 km/h** at the same instant.

Use **Export CSV** to save the readings from a recording. [View the selected sample](docs/media/drive-review-en.png) · [All 279 sample times (CSV)][readings] · [Drive and workshop reports (ZIP)][examples]

## Connect a vehicle

Park the vehicle, plug in the adapter and switch on the ignition. Choose the interface in **Connection**. For Wi-Fi, join the adapter’s network and enter the address and port from its manual.

| Interface | Connection |
| :--- | :--- |
| ELM327 / OBDLink (STN) | USB serial, paired Bluetooth Classic, supported Bluetooth LE bridges, or Wi-Fi. |
| USB CAN | SLCAN serial or gs_usb (candleLight), depending on firmware. PCAN requires the separate MacCAN PCBUSB library. |
| DoIP | Module diagnostics over vehicle Ethernet. Live emissions data and readiness require an OBD-II session. |

With an ELM-compatible adapter, leave the OBD-II protocol on automatic and choose an available reading in **Live signals**. Vehicle access starts **read-only**. For a direct emissions clear, set the vehicle access level to **Clear fault memory** and enable **Allow direct emissions clears for this vehicle** under **Settings → Local agents**. The permission ends when the connection closes. [Connection guide][connect] · [Interfaces][interfaces] · [Access levels][access]

**Hardware validation.** The interface tests use simulated devices and buses. On-vehicle validation is pending. In an adapter report, include the model and firmware, vehicle model and year, and a reading or the step that failed. Omit VINs and credentials. [Browse adapter reports][adapter-reports] · [Report an adapter][adapter-report]

## Inside the workbench

- **Diagnostics** groups stored, pending and permanent fault codes by control unit. Inspect available freeze-frame readings and emissions readiness, or search the offline reference for any of its 12,122 codes.
- **Live signals** plots up to four readings on a shared timeline. Choose the reporting control unit for each trace and pin a point to compare values at the same instant.
- **Vehicle catalog** lets you compare 56,089 factory configurations and browse 382 model-family photographs.
- Use **Workshop tools** to inspect J1939 truck data and measure oscilloscope traces. [Workshop tools guide][workshop]
- **Diagnostic chat** uses your own provider key. Review the messages and vehicle data in the preview before sending. [Chat and privacy][chat]

### Focus mode

Press <kbd>⇧⌘F</kbd> or click the viewfinder in the toolbar to read the instruments from across the workshop. Up to four signals fill the window, with pinned signals first. Each shows its unit, source and time since the last sample.

![Focus mode showing engine speed, road speed, coolant temperature and control module voltage in a simulated Golf session](docs/media/focus-en.png)

Click an instrument to inspect its **Trend**, or select **Diagnostics** to see fault memory and readiness. The repeat button cycles through the displays every 12 seconds. Focus reconnects to a saved ELM-compatible adapter and keeps the display awake while connected. [Focus mode guide][focus] · [Vehicle overview](docs/media/workbench-en.png) · [72 screenshots (ZIP)][gallery]

### Compare repair visits

In **Diagnostic cases**, capture a baseline, add a follow-up visit after the repair and export the comparison. The printable report includes your notes and measurements. VIN and calibration identifiers are omitted by default.

In the simulated rough-idle case, the engine controller reported a lean mixture (`P0171`). At follow-up, only the permanent code remained. The controller that had reported low voltage (`P0562`) did not respond, so the report marks that finding **Could not recheck**. [One-page report (PDF)][report] · [Full HTML reports][html-reports] · [Case walkthrough][cases]

## Contribute

Bug reports, translations and vehicle definitions with documented sources are welcome. [Open an issue][issues] · [Manufacturer-specific signals][definitions]

## License and credits

Original code and documentation are licensed under GPL-3.0-only. Imported definitions, reference data, photos and sample measurements retain their respective licenses. [License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Media credits](docs/media/README.md)

[guide]: docs/user-guide.md
[connect]: docs/user-guide.md#connect-and-inspect
[interfaces]: docs/user-guide.md#interfaces
[access]: docs/user-guide.md#access-levels-and-clearing-fault-memory
[chat]: docs/user-guide.md#diagnostic-chat-and-privacy
[focus]: docs/user-guide.md#focus-mode
[cases]: docs/user-guide.md#save-an-investigation-and-return-to-it
[definitions]: docs/user-guide.md#definitions
[workshop]: docs/user-guide.md#workshop-tools
[film-guide]: docs/media/README.md#product-film
[drive-credits]: docs/media/README.md#recording-review
[mac-dmg]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/OBDVektor-1.2.0-macOS.dmg
[mac]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/OBDVektor-1.2.0-macOS.zip
[film]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-film.mp4
[gallery]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-previews.zip
[examples]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-examples.zip
[checksums]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/SHA256SUMS
[release]: https://github.com/RNT56/OBDVektor/releases/tag/v1.2
[report]: docs/media/sample-report-en.pdf
[html-reports]: docs/media/sample-reports.zip?raw=true
[sample]: docs/media/ann-arbor-drive.zip?raw=true
[readings]: docs/media/ann-arbor-samples.csv
[apple-open]: https://support.apple.com/en-us/102445
[issues]: https://github.com/RNT56/OBDVektor/issues/new
[adapter-reports]: https://github.com/RNT56/OBDVektor/issues?q=is%3Aissue%20in%3Atitle%20adapter
[adapter-report]: https://github.com/RNT56/OBDVektor/issues/new?title=Adapter%20%E2%80%93%20&body=Adapter%20model%20and%20firmware%3A%20%0AConnection%20method%3A%20%0AVehicle%20year%2C%20make%20and%20model%3A%20%0AMac%20chip%20and%20macOS%20version%3A%20%0AOBDVektor%20version%3A%20%0AWhat%20I%20tried%20and%20what%20I%20could%20read%3A%20

[badge-release]: https://img.shields.io/github/v/release/RNT56/OBDVektor?display_name=tag&label=release&color=187367
[badge-macos]: https://img.shields.io/badge/macOS-14%2B-343d49?logo=apple&logoColor=white
[badge-obd]: https://img.shields.io/badge/OBD--II-ELM327-226857
[badge-can]: https://img.shields.io/badge/CAN%20bus-UDS-345a7a
[badge-mcp]: https://img.shields.io/badge/MCP-local%20agents-654681
[badge-gpl]: https://img.shields.io/badge/license-GPL--3.0--only-4e6250
