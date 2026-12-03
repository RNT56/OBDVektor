<div align="center">

<img src="Sources/ApexApp/Resources/OBDVektorIcon.png" width="96" height="96" alt="App-Symbol von OBDVektor">

# OBDVektor

**Quelloffene OBD-II-Diagnose (OBD2) für macOS**<br>Lies Fehlercodes aus, verfolge Live-Daten und prüfe den Reparaturerfolg.

[![Aktuelle Version][badge-release]](https://github.com/RNT56/OBDVektor/releases/latest) [![macOS 14 oder neuer][badge-macos]](#installation) [![OBD-II und ELM327][badge-obd]](https://github.com/topics/elm327) [![CAN-Bus und UDS][badge-can]](https://github.com/topics/can-bus) [![Lokale Agenten mit MCP][badge-mcp]](https://github.com/topics/model-context-protocol) [![GPL-3.0-only][badge-gpl]](LICENSE)

**[Version 1.2 für den Mac laden][mac-dmg]** · [ZIP][mac]<br>macOS 14+ · Apple Silicon und Intel

[Schnellstart](#installation) · [Handbuch][guide] · [English](README.md)

</div>

https://github.com/user-attachments/assets/30a8ba17-8586-4c1a-bfc3-f9481dc564aa

**Werkstattfilm · 1:52 Min.** Begleite einen simulierten Diagnosefall vom ersten Fehlercode bis zur Nachkontrolle und sieh die Messkurven einer Fahrt durch Ann Arbor. [Film in 1080p (MP4)][film] · [13 Kapitel und Untertitel][film-guide]

OBDVektor wird für macOS entwickelt. Die Mac-App enthält die native Werkstatt, eine Diagnose-Wiedergabe und die serielle Portable-Oberfläche. Die experimentellen Prototypen für Windows und Linux sind ausschließlich als Quellcode verfügbar. [Quellcode der Prototypen](vendor/obdium-workspace)

## Installation

1. Öffne das [Mac-Disk-Image][mac-dmg] und ziehe **OBDVektor.app** in den Ordner **Programme**. Du kannst auch das [universelle ZIP][mac] entpacken.
2. Öffne die App und wähle **Offline fortfahren**. Die App startet auf Deutsch. Über <kbd>⌘,</kbd> kannst du unter **Allgemein** auf Englisch wechseln.
3. Drücke <kbd>⌘J</kbd>, gib `P0420` ein und öffne den Treffer aus dem **Codelexikon**. Der Eintrag erklärt, wie das Motorsteuergerät die Katalysatorwirkung auf Bank 1 überwacht. [Eintrag ansehen](docs/media/fault-reference-de.png)

Codelexikon, Fahrzeugkatalog und gespeicherte Aufzeichnungen kannst du offline ohne Konto oder Adapter nutzen.

<details>
<summary>Signatur und Download prüfen</summary>

Diese Version trägt eine Ad-hoc-Signatur. Die Notarisierung durch Apple steht aus. Falls Gatekeeper beim Öffnen nachfragt, beschreibt Apple die Freigabe eines vertrauenswürdigen Downloads. [Anleitung von Apple][apple-open]

Führe im Downloadordner `shasum -a 256 OBDVektor-1.2.0-macOS.zip` aus und vergleiche die Ausgabe mit dem Eintrag für das ZIP in `SHA256SUMS`. [Prüfsummen][checksums] · [Versionshinweise und Dateien][release]

</details>

## Eine aufgezeichnete Fahrt auswerten

Die vierminütige Fahrt durch Ann Arbor in Michigan stammt aus dem Vehicle Energy Dataset der University of Michigan. Die Aufzeichnung enthält Motordrehzahl, Fahrgeschwindigkeit, Luftmassenstrom und Motorlast. [Datenquelle][drive-credits]

1. Lade die [Beispielfahrt][sample] herunter und entpacke sie. Drücke im Finder <kbd>⇧⌘G</kbd> und öffne `~/Library/Application Support/`. Öffne darin `Vector/Sessions` und lege die Ordner bei Bedarf an. Kopiere die `.vectorlog`-Datei mit ihrem ursprünglichen Namen dorthin.
2. Öffne **Aufzeichnungen**, klicke auf **Aufzeichnungen aktualisieren**, wähle **Ann Arbor drive** und dann **Messwerte erkunden**.
3. Wähle **Motordrehzahl**, ziehe den Cursor in die Nähe von **01:15** und gehe über die Pfeile zum Messpunkt **01:15.400**. Dort dreht der Motor mit **2.601 U/min**. Unter **Fahrgeschwindigkeit** siehst du am selben Messpunkt **47 km/h**.

Mit **CSV exportieren** speicherst du die Messwerte einer Aufzeichnung als Datei. [Messpunkt in der App ansehen](docs/media/drive-review-de.png) · [Alle 279 Messzeitpunkte (CSV)][readings] · [Fahrt und Werkstattberichte (ZIP)][examples]

## Ein Fahrzeug verbinden

Parke das Fahrzeug, stecke den Adapter ein und schalte die Zündung ein. Wähle unter **Verbindung** die Schnittstelle. Verbinde den Mac bei WLAN mit dem Netz des Adapters und gib Adresse und Port aus dessen Handbuch ein.

| Schnittstelle | Verbindung |
| :--- | :--- |
| ELM327 / OBDLink (STN) | Seriell über USB oder gekoppeltes Bluetooth Classic, über unterstützte Bluetooth-LE-Bridges oder per WLAN. |
| USB-CAN | Je nach Firmware SLCAN (seriell) oder gs_usb (candleLight). PCAN benötigt die separate MacCAN-Bibliothek PCBUSB. |
| DoIP | Diagnose einzelner Steuergeräte über Ethernet. Für abgasrelevante Live-Daten und Prüfbereitschaft brauchst du eine OBD-II-Verbindung. |

Bei ELM-kompatiblen Adaptern kannst du die automatische OBD-II-Protokollwahl aktiv lassen und unter **Live-Messwerte** ein verfügbares Signal wählen. Der Fahrzeugzugriff beginnt **im Lesemodus**. Für das direkte Löschen von Abgasfehlern wähle die Zugriffsstufe **Fehlerspeicher löschen** und aktiviere unter **Einstellungen → Lokale Agenten** die Option **Direktes Löschen der Abgasfehler für dieses Fahrzeug erlauben**. Die Freigabe endet beim Trennen der Verbindung. [Verbindungsanleitung][connect] · [Schnittstellen][interfaces] · [Zugriffsstufen][access]

**Stand der Hardwaretests.** Die Schnittstellentests verwenden simulierte Geräte und Fahrzeugbusse. Die Erprobung am Fahrzeug steht aus. Nenne im Erfahrungsbericht Adaptermodell und Firmware, Fahrzeugmodell und Baujahr sowie einen gelesenen Wert oder den Schritt, bei dem es hakte. Lass FIN und Zugangsdaten weg. [Adapterberichte ansehen][adapter-reports] · [Erfahrung melden][adapter-report]

## Arbeiten mit OBDVektor

- **Diagnose** ordnet gespeicherte, vorläufige und permanente Fehlercodes dem jeweiligen Steuergerät zu. Prüfe verfügbare Freeze-Frame-Daten und den Stand der Abgastests oder schlage einen der 12.122 Fehlercodes im Offline-Lexikon nach.
- Unter **Live-Messwerte** vergleichst du bis zu vier Signale auf einer Zeitachse. Wähle je Kurve das meldende Steuergerät und fixiere einen Messpunkt, um die Werte zum selben Zeitpunkt abzulesen.
- Im **Fahrzeugkatalog** kannst du 56.089 Werkskonfigurationen vergleichen. 382 Fotos von Modellfamilien helfen bei der Suche.
- Unter **Werkstatt-Werkzeuge** kannst du J1939-Daten von Nutzfahrzeugen und Messkurven eines Oszilloskops auswerten. [Werkstatt-Werkzeuge im Handbuch][workshop]
- Der **Diagnosechat** verwendet deinen eigenen API-Schlüssel. In der Vorschau siehst du vor dem Senden, welche Nachrichten und Fahrzeugdaten der Anbieter erhält. [Diagnosechat und Datenschutz][chat]

### Fokusmodus

Drücke <kbd>⇧⌘F</kbd> oder klicke auf den Sucherrahmen in der Symbolleiste, um die Instrumente auch aus einigen Metern Entfernung abzulesen. Bis zu vier Messwerte füllen das Fenster. Angeheftete Signale stehen vorn. Jedes Instrument zeigt Einheit, Quelle und Zeit seit der letzten Messung.

![Werkstattanzeige mit Motordrehzahl, Fahrgeschwindigkeit, Kühlmitteltemperatur und Steuergerätespannung bei einer simulierten Golf-Fahrt](docs/media/focus-de.png)

Klicke auf ein Instrument, um seinen **Verlauf** zu öffnen. Unter **Diagnose** siehst du Fehlerspeicher und Prüfbereitschaft. Über das Wiederholen-Symbol wechseln die Ansichten alle zwölf Sekunden. Der Fokusmodus verbindet sich erneut mit einem gespeicherten ELM-kompatiblen Adapter und hält den Bildschirm während der Verbindung wach. [Fokusmodus im Handbuch][focus] · [Fahrzeugübersicht](docs/media/workbench-de.png) · [72 App-Ansichten (ZIP)][gallery]

### Eine Reparatur nachprüfen

Erfasse unter **Diagnosefälle** den Ausgangsbefund, ergänze nach der Reparatur eine Nachkontrolle und exportiere den Vergleich. Der druckbare Bericht enthält deine Notizen und Messwerte. FIN und Kalibrierungskennungen werden standardmäßig ausgeblendet.

Im simulierten Fall mit unruhigem Leerlauf meldete das Motorsteuergerät ein zu mageres Gemisch (`P0171`). Bei der Nachkontrolle war der Code nur noch im permanenten Fehlerspeicher zu sehen. Das Steuergerät, das zuvor Unterspannung (`P0562`) gemeldet hatte, antwortete bei der Nachkontrolle nicht. Im Bericht steht dafür **Nicht erneut prüfbar**. [Einseitiger Bericht (PDF)][report] · [Vollständige HTML-Berichte][html-reports] · [Diagnosefälle im Handbuch][cases]

## Mitwirken

Fehlermeldungen, Übersetzungen und Fahrzeugdefinitionen mit Quellenangabe sind willkommen. [Problem melden][issues] · [Herstellerspezifische Messwerte][definitions]

## Lizenz und Nachweise

Der ursprüngliche Code und die Dokumentation stehen unter GPL-3.0-only. Für importierte Definitionen, Referenzdaten, Fotos und Beispielmesswerte gelten die jeweiligen Lizenzen. [Lizenz](LICENSE) · [Drittanbieterhinweise](THIRD_PARTY_NOTICES.md) · [Bild- und Datennachweise](docs/media/README.md)

[guide]: docs/user-guide.de.md
[connect]: docs/user-guide.de.md#starten-und-verbinden
[interfaces]: docs/user-guide.de.md#interfaces
[access]: docs/user-guide.de.md#zugriffsstufen-und-fehlerspeicher-löschen
[chat]: docs/user-guide.de.md#diagnosechat-und-datenschutz
[focus]: docs/user-guide.de.md#fokusmodus
[cases]: docs/user-guide.de.md#diagnosefälle-speichern-und-nachkontrollieren
[definitions]: docs/user-guide.de.md#definitionen
[workshop]: docs/user-guide.de.md#werkstatt-werkzeuge
[film-guide]: docs/media/README.md#product-film
[drive-credits]: docs/media/README.md#recording-review
[mac-dmg]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/OBDVektor-1.2.0-macOS.dmg
[mac]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/OBDVektor-1.2.0-macOS.zip
[film]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-film.mp4
[gallery]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-previews.zip
[examples]: https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-examples.zip
[checksums]: https://github.com/RNT56/OBDVektor/releases/download/v1.2/SHA256SUMS
[release]: https://github.com/RNT56/OBDVektor/releases/tag/v1.2
[report]: docs/media/sample-report-de.pdf
[html-reports]: docs/media/sample-reports.zip?raw=true
[sample]: docs/media/ann-arbor-drive.zip?raw=true
[readings]: docs/media/ann-arbor-samples.csv
[apple-open]: https://support.apple.com/de-de/102445
[issues]: https://github.com/RNT56/OBDVektor/issues/new
[adapter-reports]: https://github.com/RNT56/OBDVektor/issues?q=is%3Aissue%20in%3Atitle%20adapter
[adapter-report]: https://github.com/RNT56/OBDVektor/issues/new?title=Adapter%20%E2%80%93%20&body=Adaptermodell%20und%20Firmware%3A%20%0AVerbindungsart%3A%20%0ABaujahr%2C%20Marke%20und%20Modell%3A%20%0AMac-Chip%20und%20macOS-Version%3A%20%0AOBDVektor-Version%3A%20%0AWas%20ich%20ausprobiert%20habe%20und%20was%20ich%20auslesen%20konnte%3A%20

[badge-release]: https://img.shields.io/github/v/release/RNT56/OBDVektor?display_name=tag&label=release&color=187367
[badge-macos]: https://img.shields.io/badge/macOS-14%2B-343d49?logo=apple&logoColor=white
[badge-obd]: https://img.shields.io/badge/OBD--II-ELM327-226857
[badge-can]: https://img.shields.io/badge/CAN%20bus-UDS-345a7a
[badge-mcp]: https://img.shields.io/badge/MCP-local%20agents-654681
[badge-gpl]: https://img.shields.io/badge/license-GPL--3.0--only-4e6250
