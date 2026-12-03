# OBDVektor licensing and credits

Copyright © 2026 the OBDVektor contributors.

The original OBDVektor software, build scripts, documentation and project-created assets are licensed under the GNU General Public License, version 3 only (GPL-3.0-only), to the extent the contributors hold rights in them. The program comes without warranty. The complete terms are in [LICENSE](LICENSE). The copyright holders grant the [section 7 permission for the optional MacCAN PCBUSB library](LICENSES/PCAN-permission.txt).

## Vehicle signal definitions

The vehicle signal definitions in `pack-obdb-*.json` and their index are adapted from the OBDb by OBDb editors and contributors. The adapted data is distributed under CC BY-SA 4.0. The converter selects supported reads, translates their representations and abbreviates units. Every included repository and its license are listed in [the vehicle pack inventory](LICENSES/OBDb-sources.tsv). Further details are in the [conversion notice](Sources/ApexCore/Resources/OBDb-NOTICE.txt). OBDb requests contact at support@clutch.engineering before product launch. [OBDb](https://github.com/OBDb) · [License](https://creativecommons.org/licenses/by-sa/4.0/)

The Open Vehicle Monitoring System provides the source for EV pack signal facts and the decoder excerpts in `knowledge-ovms.json`. The app transcribes record identifiers, units and scaling. Each included decoder excerpt links to the upstream file at the reviewed revision. Retain the [Open Vehicles MIT license](LICENSES/OVMS.txt) and the [individual decoder copyright and permission notices](LICENSES/OVMS-decoder-notices.txt) with redistributed copies. [Open Vehicle Monitoring System](https://github.com/openvehicles/Open-Vehicle-Monitoring-System-3)

## Vehicle catalog and fault reference

| Material | Credit and terms |
| --- | --- |
| US fuel economy and vehicle identification records | US Department of Energy and Environmental Protection Agency, FuelEconomy.gov, and National Highway Traffic Safety Administration, vPIC. The application extracts and normalizes factual fields. Download links, retrieval dates, record coverage and source hashes are in the [catalog manifest](Sources/ApexCore/Resources/VehicleCatalog.sources.json). |
| French-market catalog and source data | ADEME and UTAC. March 2015 and November 2026 editions. Display names and matching configurations are normalized. The source snapshots retain their publication dates and original fields. [Source information](data/vehicle-catalog/README.md) · [Licence Ouverte](LICENSES/Etalab-Open-Licence.md) |
| Supplementary Phaeton specifications | Volkswagen Newsroom. The project transcribes technical facts and attributes their sources in the vehicle view and catalog manifest. [Volkswagen archive](https://www.volkswagen-newsroom.com/en/phaeton-20022016-19707) |
| Fault reference | OBDex contributors. The generic bilingual fault dataset was converted to SQLite with per-record source links. [OBDex data dedication](LICENSES/OBDex-CC0.txt) · [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) |
| Supplemental fault descriptions, PID index, manufacturer oil sensor formulas and workshop replay | OBDium contributors, release 1.6.0, GNU GPLv3. OBDVektor retains the original replay and adds English descriptions for identifiers missing from OBDex. [Upstream source and license](https://github.com/provrb/obdium/tree/v1.6.0) · [License text](LICENSE) |

OBDVektor Portable includes evalexpr 12.0.3 under AGPL-3.0-only. The dependency source archive contains the locked Rust crate sources, their original notices and a license inventory. [License text](LICENSES/evalexpr-AGPL-3.0.txt) · [Portable project credits](portable/NOTICE.md)

## Photographs and illustrations

Each Wikimedia Commons photograph retains the license specified on its own file page. Studio derivatives retain those terms. The vehicles were isolated from their original surroundings, placed on a common background and resized. Opaque masks cover registration details where present. The [photograph credits](LICENSES/credits.html) identify each author, requested attribution, original work, changes, and license. The [photo manifest](Sources/ApexApp/Resources/VehicleFamilyPhotos.json) also records source titles, author links and hashes. When reusing an image in a screenshot or other publication, carry the credit and license for that image. Model-family mappings use Wikidata structured data under [CC0](https://www.wikidata.org/wiki/Wikidata:Licensing).

The 13 generated illustrations are identified in the [artwork manifest](Sources/ApexApp/Resources/vehicle-artwork-provenance.json), with generation method and prompts. The two Phaeton illustrations cite Volkswagen model references. Manufacturer and vehicle names identify compatible equipment or models. Brand names and emblems remain the property of their respective owners.

The README screenshots, downloadable sample recording and companion CSV use four measured channels from the Vehicle Energy Dataset by Geunseob (GS) Oh, David J. LeBlanc and Huei Peng, licensed under Apache 2.0. The sample ZIP includes the dataset license and the source of the excerpt. The documentation credits identify the measurements and each photograph featured on the project pages. [README media credits](docs/media/README.md) · [Dataset license](https://github.com/gsoh/VED/blob/6baa4963782d515a67d32a5490bd5d11f5d9bf0d/LICENSE)

## Optional software and system components

The Swift package has no external package dependencies. It uses Apple system frameworks and the system SQLite library. The source distribution supplies a module map and a header including the platform's sqlite3.h. The optional PCBUSB driver is separately supplied under [UV Software's terms](https://github.com/mac-can/PCBUSB-Library/blob/master/LICENSE). The source and binary distributions contain the project's interface to that driver.
