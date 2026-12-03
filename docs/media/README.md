# OBDVektor media and credits

The project pages show OBDVektor’s native macOS interface in English and German. The app icon and original interface artwork are part of OBDVektor. The driving measurements, fault reference and vehicle photographs have the sources and terms below. [Project license](../../LICENSE) · [Third-party notices](../../THIRD_PARTY_NOTICES.md)

## Product film

The 1 minute 52 second film shows OBDVektor running on macOS. The moving gauges, signal plots and trend were recorded from the native app and composited onto an original 3D notebook. The vehicle connection, repair case, truck bus and chat use simulated examples. From 1:12 to 1:20, the graph and recording reviewer use measured data from the University of Michigan’s Vehicle Energy Dataset. The electronic score was composed and synthesized for this film. [Download the 1080p film](https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-film.mp4) · [Editable film project and original footage](https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-film-source.zip)

The English and German READMEs play the full 720p film inline. The 1080p MP4 has stereo sound, 13 named chapters and selectable English and German subtitles. The captions are also available as WebVTT. [English captions](film-en.vtt) · [Deutsche Untertitel](film-de.vtt)

| Time | Chapter |
| --- | --- |
| 0:00 | OBDVektor for Mac |
| 0:05 | Adapter connection and vehicle overview |
| 0:14 | Focus instruments, trends and hands-free diagnostics |
| 0:30 | Live signal comparison, raw bytes and custom decoders |
| 0:39 | Module topology, fault memory, readiness and monitor tests |
| 0:49 | Offline fault-code reference |
| 0:53 | Repair cases, follow-up visits and the workshop report |
| 1:02 | Vehicle catalog, VIN lookup and factory variants |
| 1:12 | Ann Arbor road data and recording playback |
| 1:20 | Vehicle profiles, service functions, coding and TPMS |
| 1:29 | Oscilloscope, J1939 and older vehicle buses |
| 1:37 | Diagnostic chat, read-only sharing and local MCP tools |
| 1:46 | Mac compatibility and download |

The Golf photograph is by M 93 under CC BY-SA 3.0 DE. The Polestar photographs are by Chelsea Jay, Alexander Migl and Alexander-93 under CC BY-SA 4.0. Their cutouts and the images shown on the rendered screen retain those licenses. The drive data is by Geunseob (GS) Oh, David J. LeBlanc and Huei Peng under Apache-2.0. The sections below link to each original, describe the edits and credit the repair example and code reference. [Golf photograph](#the-mac-workbench) · [Polestar photographs](#vehicle-photographs) · [Drive data and license](#recording-review) · [Workshop report](#sample-workshop-reports) · [Fault-code reference](#fault-code-reference-and-adapter-setup)

## The Mac workbench

The English and German workbench screenshots show the native OBDVektor interface on macOS 26. The cockpit uses a simulated 2019 Golf session with acquisition paused. The overview identifies the photograph as an illustration of the model family. The offline gallery covers all ten workspaces in light, dark and compact appearances, plus ten dedicated bench and recording views and 32 tools and detail windows. Its driving, diagnostic and chat examples use controlled test data. [English workbench](workbench-en.png) · [Deutsche Fahrzeugübersicht](workbench-de.png) · [English bench instruments](focus-en.png) · [Bench trend](focus-trend.png) · [Deutsche Fokusinstrumente](focus-de.png) · [Full offline gallery (ZIP)](https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-previews.zip)

The Golf photograph is © M 93 and is licensed under CC BY-SA 3.0 DE. OBDVektor isolated the vehicle, masked registration details where present, resized it and placed it on a studio backdrop. The adapted photograph retains the same license. Other catalog images in the gallery have individual source and license entries in the bilingual credits and photograph manifest. [Original Golf photograph](https://commons.wikimedia.org/wiki/File:VW_Golf_GOAL_(VIII,_Facelift)_%E2%80%93_f_18042025.jpg) · [Photographer](https://commons.wikimedia.org/wiki/User:M_93) · [CC BY-SA 3.0 DE](https://creativecommons.org/licenses/by-sa/3.0/de/) · [English photo credits](../../LICENSES/credits.html) · [Deutsche Fotonachweise](../../LICENSES/credits.de.html) · [Photograph manifest](../../Sources/ApexApp/Resources/VehicleFamilyPhotos.json)

## Recording review

The four-minute drive in Ann Arbor, Michigan, comes from the **Vehicle Energy Dataset (VED)** by Geunseob (GS) Oh, David J. LeBlanc and Huei Peng. The authors collected the data using in-vehicle OBD-II loggers and released the dataset under the Apache License 2.0. The dataset carries the notice © 2019 Geunseob (GS) Oh. [Authors’ dataset and publication](https://github.com/gsoh/VED/tree/6baa4963782d515a67d32a5490bd5d11f5d9bf0d) · [Dataset license](VED-LICENSE.txt)

The OBDVektor recording-review screenshots use `VED_171101_week.csv` from `Data/VED_DynamicData_Part1.7z`, vehicle 8, trip 707. The excerpt runs from 0 to 239,500 milliseconds and contains 279 distinct sample times. Each row contributes engine speed, vehicle speed, mass air flow and absolute engine load. The graph shows the original engine-speed values. The marked reading is 2,601 rpm at 75.4 seconds. [Source archive at the reviewed revision](https://github.com/gsoh/VED/blob/6baa4963782d515a67d32a5490bd5d11f5d9bf0d/Data/VED_DynamicData_Part1.7z)

The sample ZIP includes the native OBDVektor recording used for both screenshots, instructions in English and German, and the dataset license. The companion CSV puts the four channels side by side at each original sample time, with elapsed seconds measured from the first row. Both files retain the original measured values. Recording timestamps use the dataset’s day number, the sample’s elapsed milliseconds and Ann Arbor local time. The app displays clock times in the Mac’s time zone. The source supplies no ECU address for these rows, so the reviewer labels the source “Unaddressed ECU”. [Sample recording](ann-arbor-drive.zip?raw=true) · [Measured values (CSV)](ann-arbor-samples.csv) · [English recording view](drive-review-en.png) · [Deutsche Aufzeichnungsansicht](drive-review-de.png)

## Sample workshop reports

OBDVektor exported the simulated rough-idle case from the project’s test fixtures in English and German. The HTML reports contain both visits, their plots and downloadable JSON evidence. Each PDF is the one-page print view of its corresponding HTML export. All vehicle observations in this case are simulated. [Case fixture](../../Tests/ApexAppTests/Fixtures/CaseExample.swift) · [English print view](sample-report-en.pdf) · [Deutsche Druckansicht](sample-report-de.pdf) · [Full HTML reports](sample-reports.zip?raw=true)

## Fault-code reference and adapter setup

The P0420 screens show the bilingual record shipped with OBDVektor. OBDex contributors released the underlying fault dataset under CC0 1.0. The connection screens show the Wi-Fi adapter setup before a connection is opened. [OBDex data dedication](../../LICENSES/OBDex-CC0.txt) · [English fault reference](fault-reference.png) · [Deutsche Fehlercode-Referenz](fault-reference-de.png) · [English connection setup](connection.png) · [Deutscher Verbindungsdialog](connection-de.png)

## Vehicle photographs

The vehicle catalog shows the four Polestar families. The variant picker shows the Polestar 2. Each photograph was cut out, resized and placed on the app’s studio background. Opaque masks cover registration details where present. The photographs and these adaptations retain the **Creative Commons Attribution-ShareAlike 4.0 International** license. [License](https://creativecommons.org/licenses/by-sa/4.0/) · [Full photographic credits](../../LICENSES/credits.html)

| Vehicle | Photographer | Original photograph on Wikimedia Commons |
| --- | --- | --- |
| Polestar 1 | Chelsea Jay | [2020 Polestar 1 PHEV AWD Automatic 2.0](https://commons.wikimedia.org/wiki/File:2020_Polestar_1_PHEV_AWD_Automatic_2.0.jpg) |
| Polestar 2 | Alexander Migl | [Polestar 2 1X7A0419](https://commons.wikimedia.org/wiki/File:Polestar_2_1X7A0419.jpg) |
| Polestar 3 | Alexander-93 | [Polestar 3 Auto Zuerich 2024 DSC 6366](https://commons.wikimedia.org/wiki/File:Polestar_3_Auto_Zuerich_2024_DSC_6366.jpg) |
| Polestar 4 | Alexander-93 | [Polestar 4 Auto Zuerich 2024 DSC 6581](https://commons.wikimedia.org/wiki/File:Polestar_4_Auto_Zuerich_2024_DSC_6581.jpg) |

[English catalog](catalog.png) · [Deutscher Katalog](catalog-de.png) · [English variant picker](variants.png) · [Deutsche Variantenauswahl](variants-de.png) · [Photograph manifest](../../Sources/ApexApp/Resources/VehicleFamilyPhotos.json)

## Diagnostic chat

The animations show the native chat waiting, indicating processing, drawing the incoming answer and finishing. The question and answer are an illustrative exchange about saving diagnostic evidence. An isolated test transport supplied both the streamed answer and the localized model label (“Example model” or “Beispielmodell”). In the app, Auto checks the provider’s current recommendation against the model directory returned for your key. The capture used no vehicle connection, provider account or customer conversation. [English animation](assistant-en.gif) · [Deutsche Animation](assistant-de.gif)
