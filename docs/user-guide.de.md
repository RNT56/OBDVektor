# OBDVektor Benutzerhandbuch

[Zur Projektübersicht](../README.de.md) · [English user guide](user-guide.md)

OBDVektor liest Fahrzeugdaten über einen OBD-II-Adapter aus und zeigt sie auf dem Mac an. Das Löschen des Fehlerspeichers ist eine eigens zu aktivierende Zugriffsstufe. Beim ersten Start ist Deutsch eingestellt. Die Verbindungsauswahl öffnet sich beim Start. Mit **Offline fortfahren** gelangst du zur Fahrzeugbibliothek, zur Fehlercode-Referenz und zu gespeicherten Aufzeichnungen. Unter **Einstellungen → Allgemein** lassen sich Sprache, Maßeinheiten und FIN-Anzeige ändern.

## Diagnose mit dem Wiedergabefahrzeug ausprobieren

Wähle im Verbindungsdialog die Werkstatt-Wiedergabe. Öffne in der Fehlerdiagnose P0301 vom Steuergerät 7E8 und rufe den Freeze-Frame ab. Über das Exportmenü der Fehlerdiagnose, der Prüfbereitschaft oder des FIN-Ergebnisses speicherst du die jeweiligen Daten. Automatische Fehlerberichte lassen sich unter Einstellungen aktivieren.

Im Menü Fahrzeug öffnet **Portable Diagnose** die serielle Diagnoseoberfläche mit KI über die installierte CLI und HTTP-Anbindung für Agenten. Die experimentellen Prototypen für Windows und Linux sind ausschließlich als Quellcode verfügbar. Exportiere eine Adapteraufzeichnung als OBDVektor-JSON oder im OBDium-Format und importiere sie in Portable, um dieselbe Aufzeichnung anzusehen. Beide Oberflächen verwalten ihre Verbindungen getrennt.

## Starten und verbinden

Lade das [universelle Mac-ZIP](https://github.com/RNT56/OBDVektor/releases/download/v1.0/OBDVektor-1.0.0-macOS.zip) herunter, entpacke es und ziehe **OBDVektor.app** in den Ordner **Programme**. Die App läuft auf Apple Silicon und Intel ab macOS 14.

1. Stecke den ELM327-kompatiblen Adapter in die OBD-II-Buchse des Fahrzeugs und schalte die Zündung ein.
2. Öffne **Verbindung**. Wähle bei USB und gekoppeltem Bluetooth Classic den seriellen Anschluss. Für Bluetooth LE starte die Gerätesuche. Bei einem WLAN-Adapter verbinde den Mac zuerst mit dessen Netzwerk und trage IP-Adresse und TCP-Port ein.
3. Belasse Protokoll und serielle Baudrate zunächst auf Automatik. Bei bekannten Adapterdaten sind beide manuell einstellbar. Nach dem Verbindungsaufbau ermittelt OBDVektor die gemeldeten Steuergeräte, Diagnosefunktionen und Parameter.
4. Wähle unter **Live-Messwerte** ein Signal, um dessen Verlauf zu prüfen. Bis zu vier Diagramme teilen sich eine Zeitachse. Ziehe einen Messwert auf ein Diagramm, um es neu zu belegen. Ein Klick in die Kurve fixiert die Zeitmarke. Im Quellenmenü wählst du das meldende Steuergerät.

Mit **⌘J** öffnest du die Schnellsuche. Messgrößen, gemeldete PIDs, Steuergeräte, Fehlercodes, gespeicherte Aufzeichnungen und Diagnosefälle lassen sich direkt aufrufen. Ein gemeldeter Fehler führt zum Befund desselben Steuergeräts und Status. Ein Lexikontreffer öffnet die Offline-Referenz. Pfeiltasten und Eingabetaste bedienen die Trefferliste. **⌘[** und **⌘]** blättern im Arbeitsbereich zurück und vor. **⌘F** fokussiert die lokale Suche in den Live-Messwerten und in der Diagnose.

Die Auswahllisten sind genauso hoch wie die Schaltflächen der App. Längere Listen haben ein Suchfeld. Mit den Pfeiltasten wechselst du zwischen Einträgen, mit der Eingabetaste wählst du einen aus und mit Escape schließt du die Liste.

Unter **Steuergeräte** in der Übersicht siehst du die gemeldeten Parameter und den Messzeitpunkt jedes Werts. Ein Klick öffnet den Verlauf genau dieser Quelle. Die Aktivitätsanzeige zählt die zeitgestempelten Standardmessungen der letzten zehn Sekunden. Die Messrate berechnet sich aus neu empfangenen, eindeutigen ECU/PID-Werten über ein gleitendes Drei-Sekunden-Fenster. Eine erfolgreiche Adapterverbindung lässt sich später gezielt wiederherstellen.

## Fokusmodus

Der Sucherrahmen in der Hauptsymbolleiste und **⇧⌘F** wechseln zwischen dem aktuellen Arbeitsbereich und der Werkstattanzeige. Über **⌘1**, **⌘2** und **⌘3** öffnest du Instrumente, Verlauf und Diagnose. Beim nächsten Start merkt sich der Mac den Fokusmodus. Während der Fahrzeugverbindung bleibt der Bildschirm wach.

- **Instrumente** füllt das Fenster mit bis zu vier großen Messwerten je Gruppe. Du siehst Einheit, Quelle, Kurzverlauf und Erfassungszustand. Angeheftete verfügbare Signale stehen vorn, weitere sichtbare Kanäle folgen. Auch konfigurierte eigene Decoder und Messungen mehrerer Steuergeräte stehen zur Auswahl, wenn das Fahrzeug sie meldet. Mit den Pfeilen blätterst du zwischen Gruppen.
- **Verlauf** öffnet sich beim Klick auf ein Instrument. Kanal, Zeitfenster und Cursor lassen sich direkt im Diagramm einstellen. Klicke, um einen Messpunkt zu fixieren. Die Pfeiltasten wechseln zwischen Messungen. Die Bereichsanzeige zeigt Minimum, Mittelwert und Maximum. Die Änderung vergleicht benachbarte Messwerte eines zusammenhängenden Abschnitts. Bei Lücken, fehlenden Werten oder am ersten Messpunkt eines Abschnitts bleibt sie leer.
- **Diagnose** zeigt Fehlerspeicher, Prüfbereitschaft und die Antworten auf die Diagnosedienste. Wähle eine Kennzahl, um Codes, Monitore oder Antworten je Steuergerät zu sehen. Die erste Abfrage startet mit der OBD-II-Verbindung. Bei laufender Erfassung am Fahrzeug fordert die Werkstattanzeige etwa einmal pro Minute einen neuen Stand an. Die manuelle Abfrage ist ebenfalls erreichbar.
- Über das **Wiederholen-Symbol** wechseln Gruppen und Ansichten alle zwölf Sekunden. Ein Klick auf eine Ansicht oder ein Instrument beendet den Wechsel. Eine fixierte Kurve bleibt bis zur Freigabe stehen. Die Pausentaste hält die Messwerterfassung an. Wenn du die Verbindung bewusst trennst, pausiert die automatische Wiederverbindung für diese Fokussitzung.

Die Werkstattanzeige sucht den gespeicherten ELM-kompatiblen Adapter über den seriellen Anschluss, WLAN oder Bluetooth und versucht die Verbindung erneut. Ohne gespeichertes Gerät kann sie einen eindeutig benannten seriellen OBDLink-, ELM327- oder vLinker-Anschluss auswählen. Bei generischen USB-Kennungen, mehreren Treffern oder einem neuen Funkadapter wählst du das Gerät unter **Verbindung**. Über DoIP öffnest du die Steuergerätediagnose im zugehörigen Arbeitsbereich. [Werkstattinstrumente](media/focus-de.png)

In einer gespeicherten Aufzeichnung vergrößert der Sucherrahmen im Kopf der Ansicht die Kurve und verlegt die Kanalauswahl über das Diagramm. Wiedergabeposition, ECU-Auswahl und Export bleiben zugänglich.

## Diagnose und Aufzeichnung


Die Übersicht zeigt aktuelle Instrumente, Messrate und Prüfbereitschaft. Die Diagnose unterscheidet gespeicherte, anstehende und permanente Fehler. Sie zeigt die Motorkontrollleuchte, vorhandene Standbilddaten und unterstützte Ergebnisse der Mode-06-Prüfungen samt gemeldeten Grenzwerten. Das Offline-Codelexikon enthält 12.122 Einträge. Ergänzende Fehlertexte sind auf Englisch verfügbar. [OBDex](https://github.com/foerbsnavi/OBDex)

Für 83 standardisierte Messgrößen sind Decoder integriert. Weitere vom Steuergerät angekündigte Mode-01-Parameter lassen sich als Rohbytes ansehen. Eigene Decoder verwenden Position, Bytebreite, Vorzeichen, Reihenfolge, Faktor und Offset. Im Fahrzeugprofil stehen FIN, Protokoll, Steuergeräte und, soweit vom Fahrzeug gemeldet, Kalibrierungskennungen, Prüfsummen und Steuergerätenamen.

Unter **Aufzeichnungen** lassen sich Fahrten speichern, je Signal und Steuergerät wiedergeben und als CSV exportieren. Eigene Messgrößen behalten ihre Kennung und Einheit. Adapterprotokolle im kompatiblen OBDium-JSON-Format ermöglichen die Wiedergabe einer aufgezeichneten Sitzung ohne Fahrzeug. Fahrten liegen lokal unter `~/Library/Application Support/Vector/Sessions`. Falls eine Datei nicht lesbar ist, führt **Aufzeichnungsordner öffnen** zu den Dateien. Nach dem Wiederherstellen einer Sicherung lädt **Aufzeichnungen aktualisieren** die Liste neu. [OBDium](https://github.com/provrb/obdium)

Die Diagnose unterscheidet pro Steuergerät bestätigte Antworten, ausdrücklich fehlende Unterstützung, frühere Befunde und ausgebliebene Antworten. Ein Standbild wird einem Fehler nur bei übereinstimmendem Auslösecode und Steuergerät zugeordnet. In einer Aufzeichnung kannst du den Kanal wählen, die Zeitmarke verschieben, die Wiedergabegeschwindigkeit ändern und zwischen tatsächlich erfassten Messpunkten springen. Die Statistik gilt für das gewählte Zeitfenster und die gewählte Quelle.

### Alle Steuergeräte scannen

**Diagnose → Alle Steuergeräte** fragt die 247 Diagnoseadressen eines 11-Bit-CAN-Busses (0x700–0x7FF) einzeln per UDS ab. Von jedem antwortenden Steuergerät liest OBDVektor FIN, Teile-, Hardware- und Seriennummer, Softwareversion und Systemname, soweit gemeldet, sowie den Fehlerspeicher mit Statusbyte. Der Scan dauert etwa eine Minute. Live-Messwerte pausieren währenddessen, und **Stoppen** wertet die bis dahin gefundenen Steuergeräte aus.

Der Scan sendet ausschließlich die Lesedienste 0x22 (Identifikation F180–F19F) und 0x19 02. Der Scan selbst löscht, codiert und steuert nichts an; solche Anfragen benötigen die unten beschriebenen Zugriffsstufen. Anschließend stellt OBDVektor die Standardadressierung des Adapters wieder her. Gelingt das nicht, wird die Verbindung getrennt. An einem 29-Bit-Fahrzeug werden die 255 Steuergeräteadressen einzeln abgefragt. Nicht erreicht werden J1850 sowie Busse hinter einem sperrenden Gateway; K-Leitung, VW TP 2.0, BMW- und Toyota-Adressierung werden über die **Werkstatt-Werkzeuge** gescannt, DoIP über die Ethernet-Verbindung. Die Codenummern folgen SAE J2012. Herstellerspezifische Bedeutungen fehlen im Lexikon. An einem realen Fahrzeug ist der Scan bislang ungeprüft.

**Karte** zeigt das Ergebnis als Topologie: der Diagnoseanschluss in der Mitte, ein Knoten je Steuergerät, eingefärbt nach fehlerfreiem, belegtem oder nicht lesbarem Fehlerspeicher. **Als Eingangsscan behalten** hält einen Scan fest. Der nächste Scan desselben Fahrzeugs wird damit verglichen, und **Eingangs-/Ausgangsbericht exportieren** schreibt einen eigenständigen HTML-Bericht mit gelöschten, verbliebenen und neuen Codes je Steuergerät sowie hinzugekommenen und verstummten Steuergeräten. FIN und Seriennummern fehlen im Bericht.

### Zugriffsstufen und Fehlerspeicher löschen

Jede Anfrage, die OBDVektor senden kann, gehört zu einer Zugriffsstufe. Geprüft wird dort, wo die Anfrage an den Adapter geht:

| Stufe | Anfragen | Status |
| --- | --- | --- |
| Nur lesen | OBD-Dienste 01, 02, 03, 06, 07, 09 und 0A, UDS-Identifikation und Fehlerspeicher lesen, Adaptereinstellungen | Standard |
| Fehlerspeicher löschen | OBD-Dienst 04 und UDS `14 FF FF FF` | Unter **Einstellungen → Allgemein → Fahrzeugzugriff** aktivieren |
| Stellgliedtests | UDS 0x2F, 0x31, erweiterte Sitzung, Tester Present | Aktivierbar; benötigt eine Definition |
| Codierung | UDS 0x2E, 0x27, Steuergeräte-Reset | Aktivierbar; benötigt eine Definition |

Flashen, Speicherzugriff, Programmiersitzung, Kommunikationssteuerung und das Abschalten der Fehlerspeicherung gehören zu keiner Stufe und werden immer abgelehnt.

Ist das Löschen aktiviert, sendet **Diagnose → Fehlerspeicher löschen** den OBD-Dienst 04, und jede Steuergerätekarte im Steuergeräte-Scan bietet **Dieses Steuergerät löschen**. Jede dieser manuellen Aktionen verlangt eine Bestätigung, öffnet eine 30-Sekunden-Freigabe für genau diese Aktion und schließt sie danach. Dienst 04 löscht abgasrelevante Codes, Standbilder und Überwachungsergebnisse und setzt die Prüfbereitschaft zurück. Eine Abgasuntersuchung kann scheitern, bis die Überwachungen erneut gelaufen sind. Permanente Codes bleiben, bis das Fahrzeug sie selbst löscht. Nach dem Löschen liest OBDVektor den Fehlerspeicher erneut.

Für einen lokalen Agenten verbindest du das Fahrzeug, wählst **Fehlerspeicher löschen** als Zugriffsstufe und aktivierst den Agentenzugriff. Schalte unter **Einstellungen → Lokale Agenten** die Option **Direktes Löschen der Abgasfehler für dieses Fahrzeug erlauben** ein. Der Agent liest `diagnostic_session` und `emissions_clear.ticket` aus `vector_status` und übergibt beide als `session` und `ticket` an `vector_clear_emissions`. Die Antwort enthält das Ergebnis je Steuergerät und eine erneute Abfrage der gespeicherten, ausstehenden und permanenten Abgasfehler sowie der unterstützten Bereitschaftsmonitore. Bei einer Zeitüberschreitung ruft der Agent das Ergebnis mit demselben Ticket erneut ab. Das letzte verwendete Ticket löst keinen weiteren Löschvorgang aus. Ein neues Ticket erlaubt eine neue Löschung. Die Freigabe endet beim Ausschalten, beim Senken der Zugriffsstufe oder beim Trennen der Verbindung.

In **OBDVektor Portable für macOS** startest du unter **Agent** den lokalen Server und aktivierst **Allow direct emissions clears for this vehicle**. Der Agent übergibt das Ticket aus `connection_status` an `clear_trouble_codes`. Ohne Ticket gilt die separate Einstellung zur Einzelbestätigung. Portable speichert Client und Ergebnis in `agent-emissions.jsonl` im eigenen Application-Support-Ordner.

Jede bestätigte Aktion wird mit Zeit, Ziel, Anfrage, FIN (falls bekannt) und Ergebnis an `~/Library/Application Support/Vector/Audit/write-actions.jsonl` angehängt. Die letzten Einträge stehen unter **Einstellungen → Allgemein**. Adapterprotokolle enthalten nur Leseanfragen. Während einer Wiedergabe ist das Löschen gesperrt. An einem realen Fahrzeug ist das Löschen bislang ungeprüft.

### Interfaces

| Interface | Verbindung | Reichweite |
| --- | --- | --- |
| ELM327-Adapter | USB, Bluetooth oder WLAN wie bisher | OBD-II sowie UDS-Steuergeräte auf 11-Bit-CAN. Anfragen sind auf sieben Bytes begrenzt, lange Codierungen lassen sich nicht schreiben. |
| CAN-Interface (SLCAN) | **Verbindung → USB / seriell → CAN-Interface (SLCAN)**, 250 oder 500 kbit/s | Alles wie über ELM327, jedoch mit eigenem ISO-TP: Anfragen bis 4.095 Bytes und fünf Sekunden Wartezeit, wenn ein Steuergerät mehr Zeit anfordert. Für CANable-artige Interfaces mit SLCAN-Firmware. |
| Fahrzeug-Ethernet (DoIP) | **Verbindung → WLAN → Fahrzeug-Ethernet (DoIP)**, IP-Adresse des Gateways, Port 13400 | Steuergeräte über logische Adressen. Die Übersicht führt zum Modulscan. Live-Messwerte und Abgasdiagnose setzen eine OBD-II-Sitzung voraus. Die zu scannenden logischen Adressen sind anzugeben. **Gateway suchen** sendet eine Fahrzeugidentifikationsanfrage (UDP 13400) in die lokalen Netze und trägt die Adresse des antwortenden Gateways ein. |
| USB-CAN-Interface (gs_usb, PCAN) | **Verbindung → USB / seriell → CAN-Interface**, dann das Gerät unter **CAN-Interface** wählen | Wie SLCAN. gs_usb deckt candleLight-, CANable- und CANtact-Firmware ab. PCAN benötigt die MacCAN-Bibliothek PCBUSB in `/usr/local/lib`; OBDVektor lädt sie zur Laufzeit und meldet, wenn sie fehlt. |
| OBDLink-Adapter (STN) | Verbinden wie ein ELM327 | Wird erkannt, sobald eine Anfrage länger als ein Frame ist: OBDVektor sendet sie dann mit der Segmentierung des Adapters und wartet bei Leseanfragen auf die endgültige Antwort, wenn ein Steuergerät mehr Zeit anfordert. |

**CAN FD** lässt sich für ein CAN-Interface einschalten (Datenphase 2 oder 5 Mbit/s). Steuergeräte-Anfragen laufen dann in FD-Frames mit bis zu 64 Bytes; die OBD-II-Abfrage bleibt bei klassischen Frames.

**29-Bit-CAN** wird automatisch verwendet. Ein ELM327 fragt an einem 29-Bit-Fahrzeug die 255 Steuergeräteadressen einzeln ab, und ein CAN-Interface stellt mit der ersten OBD-Anfrage fest, ob das Fahrzeug mit 11-Bit- oder 29-Bit-Kennungen antwortet.

Nicht unterstützt: J1850 über den ELM327 hinaus sowie J2534-PassThru. Keines dieser Interfaces wurde bislang an einem realen Fahrzeug betrieben, gs_usb und PCAN auch nicht an einem realen Gerät. Getestet wird gegen simulierte Adapter, simulierte CAN-Busse, ein simuliertes USB-Gerät, eine simulierte PCBUSB-Bibliothek und ein simuliertes DoIP-Gateway.

## Werkstatt-Werkzeuge

Die Seite **Werkstatt-Werkzeuge** enthält alles, was ein eigenes Interface oder Messgerät braucht. Jedes Werkzeug öffnet das Interface selbst; nutzt die Hauptverbindung dasselbe Gerät, ist sie zuerst zu trennen.

| Werkzeug | Funktion | Voraussetzung |
| --- | --- | --- |
| Ältere und erweiterte Busse | Steuergeräte-Scan (Identifikation und Fehlerspeicher, nur Leseanfragen) über VW TP 2.0, die K-Leitung mit KWP2000 oder KWP1281, die erweiterte BMW-Adressierung, Toyota-Karosseriesteuergeräte hinter 0x750 und 29-Bit-CAN | Ein CAN-Interface, für die K-Leitung ein serielles KKL-Kabel |
| Lkw (J1939) | Hört einen J1939-Bus mit: Steuergeräte, 14 Standard-Parametergruppen als Live-Werte, Leuchten und aktive Fehler (DM1). Auf Anforderung: gespeicherte Fehler (DM2), FIN, Komponenten- und Softwarekennung. Das Löschen von Fehlern erfordert die Zugriffsstufe „Löschen“ und richtet sich an genau ein Steuergerät | Ein CAN-Interface mit 250 oder 500 kbit/s |
| Oszilloskop | Importiert CSV-Exporte von PicoScope, Rigol, Siglent und allgemeine CSV-Dateien oder ruft das Schirmbild eines Rigol DS/MSO oder Siglent SDS über das Netzwerk ab. Zoom, zwei Cursor sowie Minimum, Maximum, Effektivwert, Frequenz, Tastgrad, Pulsbreite und Anstiegszeit je Kanal. Aufnahmen bleiben auf diesem Mac | Ein CSV-Export oder ein Oszilloskop mit LXI (Port 5555 oder 5025) |
| Sitzung teilen | Eine zweite Person öffnet einen Link in einem beliebigen Browser und verfolgt Status, Live-Werte, Fehlercodes und den Steuergeräte-Scan. Zuschauer können nichts verändern. Die Seite wird von diesem Mac per einfachem HTTP im lokalen Netzwerk bereitgestellt, hinter einem nicht erratbaren Link, der sich bei jedem Start ändert, für höchstens acht Zuschauer | Ein Zuschauer im selben Netzwerk; für alle außerhalb ein eigenes VPN oder ein eigener Tunnel |

Steuergeräte, die über TP 2.0, K-Leitung, BMW- oder Toyota-Adressierung gefunden werden, erscheinen nur im Werkzeug. Sie lassen sich nicht im Steuergeräte-Arbeitsbereich öffnen, und Definitionspakete können sie noch nicht adressieren.

Bekannte Grenzen: Ein Durchlauf der K-Leitung dauert Minuten, weil jede Adresse mit 5 Baud geweckt wird. VW-Steuergeräte, die nur innerhalb der Sitzung `10 89` antworten, zeigen einen verweigerten Fehlerspeicher, denn das Starten einer Sitzung ist keine Leseanfrage. Der J1939-Tester verstummt, wenn ein anderes Gerät seine Adresse beansprucht. Die Oszilloskop-Ansicht liest bei Rigol den Bildschirmpuffer (rund 1.200 Punkte), nicht den Tiefenspeicher. Nichts davon wurde an einem realen Fahrzeug, Kabel, Lkw oder Oszilloskop betrieben.

### RDKS anlernen

Eine Steuergeräte-Definition kann das Reifendruckkontrollsystem beschreiben: je Rad den Datensatz mit der Sensor-ID, optional Druck, Temperatur und Batterie, ob IDs geschrieben werden können, sowie eine optionale Anlernroutine. Der Steuergeräte-Arbeitsbereich zeigt dann die vier Räder, nimmt IDs so an, wie sie auf den Sensoren stehen (hexadezimal oder dezimal), tauscht sie bei einem Radwechsel, schreibt sie mit Sicherung, Rücklesen und Wiederherstellung und startet das Anlernen. Schreiben erfordert die Zugriffsstufe „Codieren“ und eine Bestätigung und wird protokolliert. Ohne Definition erklärt die Ansicht die drei Verfahrensarten (Anlernen durch Fahren, Anregungsgerät, Schreiben per Tester) und weist darauf hin, dass keine geladen ist. RDKS erfordert eine passende fahrzeugspezifische Definition.

`ModuleDefinition.tpms`: `type` (`automatic`, `stationary`, `obdWrite`), `wheels[]` mit `position` (FL, FR, RL, RR, SP), `did`, `length` (1–8) und optional `write`, `pressure`, `temperature`, `battery`; `writable`, `security`, `relearn` (eine Routine), `relearnComplete` und `relearnFailed` (Ergebnispräfixe), `relearnTimeout` (1–100 s), `steps[]`, `note` sowie wie üblich `trust`, `confidence`, `evidence`.

### Steuergerät öffnen: Messwerte, Stellgliedtests, Servicefunktionen, Codierung

**Steuergerät öffnen** auf einer Karte des Steuergeräte-Scans zeigt, was die geladenen Definitionen für dieses Steuergerät beschreiben:

- **Messwerte** werden mit UDS-Dienst 0x22 gelesen und laut Definition umgerechnet. Dafür ist keine Zugriffsstufe nötig.
- **Stellgliedtests** steuern einen Ausgang mit Dienst 0x2F höchstens 30 Sekunden an, halten die erweiterte Sitzung offen und geben danach Kontrolle und Standardsitzung zurück, auch nach einem Fehler oder nach **Stoppen**.
- **Servicefunktionen** starten eine Routine im Steuergerät mit Dienst 0x31.
- **Codierung** liest einen Datensatz, sichert ihn unter `~/Library/Application Support/Vector/CodingBackups`, schreibt den neuen Wert mit Dienst 0x2E und liest ihn zurück. Die Länge darf sich nicht ändern. Unter dem Hex-Feld erscheint jedes Byte als acht umschaltbare Bits, und die geänderten Bits werden vor der Bestätigung gegenüber dem gelesenen Wert aufgelistet. **Wiederherstellen** schreibt eine Sicherung nur in ein Steuergerät mit gleicher Adresse, Teilenummer und Softwareversion zurück.

Stellgliedtests und Servicefunktionen benötigen die Stufe *Stellgliedtests*, Codierung und alles mit Sicherheitszugriff die Stufe *Codierung*. Jede Aktion verlangt eine Bestätigung mit der genauen Anfrage, läuft unter einer Freigabe nur für diese Aktion und wird im Aktionsprotokoll festgehalten. Die Bestätigung nennt, ob die Definition von einer KI entworfen wurde, ob sie eine Quelle angibt und ob die Aktion einen Sicherheitsschlüssel sendet; wiederholt falsche Schlüssel können das Steuergerät sperren. Als Quelle zählt nur ein http(s)-Link, jeder andere Text gilt als nicht belegt.

#### Definitionen

OBDVektor führt aus, was Definitionsdateien beschreiben. 557 Pakete sind enthalten, alle ausschließlich lesend. **Einstellungen → Allgemein → Definitionen** zeigt die eingeschalteten Pakete; über die Suche dort lassen sich weitere für das eigene Fahrzeug einschalten. Nach einem Steuergeräte-Scan bietet OBDVektor außerdem die Pakete an, die zu Marke und Modell des verbundenen Fahrzeugs passen, mit einem Klick zum Einschalten:

| Paket | Inhalt | Quelle | Standard |
| --- | --- | --- | --- |
| `iso-standard` | Genormte Datensätze für jedes Steuergerät, darunter die unter F400–F4FF gespiegelten OBD-Werte | ISO 14229-1, ISO 27145-2, SAE J1979 | Ein |
| 23 Pakete `ovms-…` und verwandte | Alle Datensätze, die das [Open Vehicle Monitoring System](https://github.com/openvehicles/Open-Vehicle-Monitoring-System-3) bei diesen Fahrzeugen abfragt | OVMS-Fahrzeugmodule (MIT) | Aus |
| 533 Pakete `obdb-…` | Rund 198.000 Werte für 533 Modellreihen | Signalsätze der [OBDb](https://github.com/OBDb) (CC BY-SA 4.0) | Aus, erst beim Einschalten geladen |

Vehicle signal definitions from the OBDb (https://github.com/OBDb), by OBDb contributors, licensed under CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/). Die Dateien `pack-obdb-*.json` sind eine Bearbeitung unter derselben Lizenz; `OBDb-NOTICE.txt` im App-Bundle nennt die Änderungen. Die Betreuer der OBDb bitten jeden, der ein Produkt mit ihren Daten ausliefert, vorher support@clutch.engineering zu kontaktieren. Das sollte vor der Weitergabe eines OBDVektor-Builds geschehen.

Aus jedem OBDb-Signalsatz übernimmt OBDVektor Werte, die mit Dienst 22 oder 21 auf den Kennungen 0x700–0x7FF gelesen werden und in vier benachbarte Bytes passen: Zahlen, Bitfelder, Ein/Aus-Zustände und Aufzählungen, rund vier Fünftel der Datenbank. Erweiterte Adressierung, 29-Bit-Kennungen und Modelljahrfilter bleiben außen vor; ein Paket kann daher Werte aufführen, die ein bestimmtes Modelljahr nicht beantwortet. Die Bit-Umrechnung ist gegen die Regeln des OBDb-Referenzdecoders getestet.

Die OVMS-Pakete decken ab: Die Fahrzeugpakete decken ab: VW e-up! / Citigo-e / Mii electric, Hyundai Kona Elektro / Kia e-Niro, Hyundai Ioniq 5 / Kia EV6, Hyundai Ioniq Elektro (2016–2019), Kia Soul EV, Chevrolet Bolt EV / Opel Ampera-e, Chevrolet Volt / Opel Ampera, Jaguar I-Pace, MG ZS EV / MG5 / MG4, Maxus eDeliver 3, Euniq 5/6 und T90, Nissan Leaf / e-NV200, Renault Zoe (Ph1 und der erreichbare Teil von Ph2), Renault Twizy, Smart ED und EQ, Mitsubishi i-MiEV / C-Zero / iOn, Toyota bZ4X / Solterra / Lexus RZ, BYD Atto 3 und Think City.

- **Umgerechnete Werte** (rund 120, mit Einheiten) wurden aus dem OVMS-Quelltext für e-up!, Kona/e-Niro, Ioniq 5, Bolt, Volt, I-Pace, MG, Zoe und eDeliver 3 übertragen. Bei der Batterieseite von Hyundai/Kia stimmen drei unabhängige Quellen überein.
- **Rohdatensätze** (rund 480) sind von OVMS benannt und erscheinen als Bytes, bis sie jemand umrechnet. Die mitgelieferte Wissensbasis enthält den OVMS-Quelltext, der jeden davon auswertet.
- **Ältere Fahrzeuge** wie Leaf, Soul EV, i-MiEV und Zoe Ph1 werden mit dem KWP2000-Dienst 0x21 gelesen, den OBDVektor jetzt für Ein-Byte-Kennungen sendet.
- **Nicht erreichbar:** BMW i3 und Mini SE (Adressierung über 0x6F1), der größte Teil des Zoe Ph2 und der Fiat 500e (29-Bit-Kennungen), Tesla und andere Fahrzeuge, die nur senden.

Jedes Paket ist als *ungeprüft* markiert: Die Zahlen stammen aus den genannten Quellen, keines wurde von diesem Projekt an einem Fahrzeug bestätigt.

#### Gemeinschaftslisten importieren

Zwei verbreitete Formate werden direkt aus `~/Library/Application Support/Vector/Definitions` geladen:

- **OBDb-Signalsätze** (`.json`): Eine neuere `signalsets/v3/default.json` aus einem Repository der [OBDb](https://github.com/OBDb) ersetzt das mitgelieferte Paket desselben Fahrzeugs. `scripts/import-obdb.py` lädt sie herunter; der Kommentar in `Tests/ApexCoreTests/OBDbBundleGenerator.swift` zeigt, wie die mitgelieferten Pakete neu erzeugt werden.
- **Erweiterte PID-Listen im Torque-Format** (`.csv`): Zeilen mit Dienst 22 oder 21, deren Formel eine skalierte Zahl aus benachbarten Bytes oder ein einzelnes Bit wie `{A:3}` ist, werden umgewandelt. Andere Zeilen werden übersprungen.

Importierte Dateien gelten immer als ungeprüft. OBDb-Pakete sind anfangs ausgeschaltet.

#### Wissensbasis für neue Definitionen

`DiagnosticKnowledge` in ApexCore bündelt, was zum Entwerfen lesender Definitionen für ein Fahrzeug ohne Paket nötig ist: Adressierungskonventionen für 15 Herstellergruppen mit der Grundlage jeder Angabe, die genormten Datensätze, die Bedeutung der negativen Antworten, das Definitionsformat mit Umrechnungsregeln aus Torque- und OVMS-Schreibweise, OVMS-Datensätze mit einzeln belegten Codeauszügen, soweit verfügbar sowie Verweise auf offene Quellen. Schreibkennungen sind nicht enthalten.

Beide KI-Wege erhalten sie. Der Kontext des Diagnosechats enthält zusätzlich `module_diagnostics` (Steuergeräte-Scan, umgerechnete und rohe Werte des geöffneten Steuergeräts, eingeschaltete und vorgeschlagene Pakete) und eine kompakte `definition_reference` für den Hersteller des Fahrzeugs. Lokale Agenten erhalten im OBDVektor-Kontext darüber hinaus `definition_briefing`: die vollständige Referenz, die Anleitung zum Format und den OVMS-Auswertungscode passender Fahrzeuge. Seriennummern der Steuergeräte werden nie weitergegeben, die FIN folgt dem Freigabeschalter.

**Für kein reales Fahrzeug ist ein Stellgliedtest oder eine Servicefunktion enthalten.** Eine Recherche in offenen Quellen im Dezember 2026 ergab Steuergeräteadressen und Messwert-Datensätze, aber keine vertrauenswürdige öffentliche Quelle für Stellgliedtests, Routinenummern oder Anpassungswerte. Diese liegen in Herstellerdatenbanken und kommerziellen Werkzeugen, unterscheiden sich je Modell und Softwarestand, und eine falsche Kennung kann den falschen Ausgang ansteuern.

Eigene Definitionen gehören als `.json`-Datei nach `~/Library/Application Support/Vector/Definitions` (**Einstellungen → Allgemein → Definitionen → Ordner öffnen**). Das Format zeigt die englische Anleitung. Selbst hinzugefügte Dateien gelten immer als *ungeprüft* und laufen erst, wenn **Ungeprüfte Definitionen zulassen** eingeschaltet ist.

Der Sicherheitszugriff kennt zwei Schlüsselberechnungen: Seed plus Konstante und Seed XOR Konstante. Darüber hinausgehende Herstelleralgorithmen, Online-Freischaltungen wie VW SFD oder das FCA Secure Gateway, Steuergeräteprogrammierung, Schlüssel- und Wegfahrsperrenfunktionen sowie ADAS-Kalibrierung liegen außerhalb dieser Software.

## Diagnosefälle speichern und nachkontrollieren

**Geführte Fehlersuche.** Ein Fall bietet die Anleitungen an, die zu seinen Fehlercodes passen; jede Anleitung lässt sich auch von Hand öffnen. Es gibt 19: mageres und fettes Gemisch, Zündaussetzer, Katalysatorwirkung, Luftmasse, Ansaugluft- und Kühlmitteltemperatur, Thermostat, Lambdasonden und ihre Heizung, AGR-Durchfluss, Undichtigkeiten der Tankentlüftung, Fahrgeschwindigkeit, Leerlaufregelung, Bordspannung sowie Kurbel- und Nockenwellensensor. Jede Prüfung wertet aus, was der Besuch aufgezeichnet hat, und antwortet mit „stützt“, „widerspricht“, „nicht eindeutig“ oder „zu wenig Daten“ samt den gemessenen Zahlen; ein fehlendes Signal wird nie geschätzt. Manuelle Prüfungen lassen sich abhaken, und die wahrscheinlichen Ursachen werden nach der Beweislage geordnet. Die Schwellenwerte sind allgemeine Faustregeln und als solche gekennzeichnet. Die Häkchen werden nicht mit dem Fall gespeichert.

Öffne **Diagnosefälle** in der Seitenleiste oder **Ein Fahrzeugproblem untersuchen** in der Übersicht.

1. Wähle **Neuer Fall** und beschreibe Symptom, Auftreten und kürzlich durchgeführte Arbeiten.
2. Verbinde das Fahrzeug und wähle **Ausgangsbefund erfassen**. OBDVektor speichert Antworten aus Fehlerspeichern und Prüfbereitschaft, versucht Freeze-Frames abzurufen und behält aktuelle ausgewählte Messverläufe mit Steuergerät und Zeitstempeln. Bereits verfügbare Monitortestergebnisse werden übernommen, ebenso der Steuergeräte-Scan, wenn einer angezeigt wird. Unvollständige Abrufe und fehlende Befunde bleiben sichtbar.
3. Trenne die Verbindung und öffne den gespeicherten Fall später wieder. Ergänze Beobachtungen, Prüfungen und Reparaturnotizen.
4. Verbinde das Fahrzeug erneut und wähle **Nachkontrolle erfassen**. Der Vergleich ordnet Fehler nach Steuergerät und Speicherstatus zu. Ein schweigendes Steuergerät bleibt als **Speicher nicht erneut geprüft** gekennzeichnet. Eine abweichende FIN oder Befundquelle verhindert das Zusammenführen. Bei fehlender FIN musst du dasselbe Fahrzeug bestätigen.
5. Halte das Nachkontrollergebnis fest und wähle **Bericht exportieren**. Der eigenständige HTML-Bericht enthält eine druckbare Zusammenfassung, gespeicherte Befunde und Diagramme sowie herunterladbare JSON-Daten. Er lässt sich offline im Browser öffnen.

Für eine unterstützte P0171-Untersuchung bietet der Fall eine Anleitung zum Markieren getrennter Leerlauf- und Lastphasen des meldenden Steuergeräts. Jede Markierung speichert verfügbare Messwerte der vorangegangenen 20 Sekunden. Nach Bestätigung von Motoreignung und Prüfbedingungen lassen sich Kurzzeit- und Langzeit-Gemischkorrektur der Bank 1 gemeinsam mit Drehzahl, Last und Kühlmittelwerten vergleichen. Fehlende Signale und beobachtete Änderungen bleiben erkennbar. Die für das Fahrzeug gültigen Serviceunterlagen liefern Prüfbedingungen und Fehlergrenzen.

Fälle liegen lokal unter `~/Library/Application Support/Vector/Cases`, einschließlich der Fahrzeugidentität zum Zuordnen weiterer Erfassungen. Der Bericht lässt FIN und Kalibrierungskennungen standardmäßig weg, auch die FIN- und Seriennummern-Datensätze eines gespeicherten Steuergeräte-Scans. Die Kennungsoption nimmt sie ausdrücklich in den Export auf. Symptome und Notizen erscheinen im Bericht. Gespeicherte Freeze-Frames behalten ihren Abrufzeitpunkt. Der ursprüngliche Fehlerzeitpunkt bleibt unbekannt, wenn das Steuergerät ihn nicht liefert.

## Adapterprotokolle wiedergeben

Starte unter **Aufzeichnungen → Adapteraufzeichnung und Wiedergabe** die Erfassung vor dem Verbindungsaufbau, um dessen Einrichtungsschritte zu bewahren. OBDVektor JSON Version 2 speichert Befehlsreihenfolge, Dauer und unterstützte Zeitüberschreitungs- oder Verbindungsfehler. **Aufgezeichnete Sitzung mit Zeitverlauf** spielt diese Reihenfolge bis zum Sitzungsende ab. Die angefragte Befehlsfolge muss zur Aufzeichnung passen. Nach dem Verbindungsaufbau begonnene Protokolle lassen sich über **Werte pro Anfrage wiederholen** erkunden.

OBDVektor-Version-1- und OBDium-`requests.json`-Dateien verwenden standardmäßig eine Wiederholung je Anfrage. Der OBDium-Export enthält erfolgreiche Antworten im kompatiblen Format mit drei Feldern. OBDVektor JSON bewahrt zusätzlich Fehler und Zeitverlauf. Adapterprotokolle bleiben bis zum Export im Arbeitsspeicher. Antworten mit Kennungen werden standardmäßig ausgelassen.

**Zu dieser gespeicherten Erfassung fragen** öffnet den Diagnosechat mit dem archivierten Befund der ausgewählten Erfassung. Die Vorschau zeigt Herkunft, ursprüngliche Zeitpunkte und die zur Übermittlung vorgesehenen Daten. Beim Wechsel zurück zum aktuellen Fahrzeug beginnt ein eigener Gesprächsverlauf. Prüfanleitung, Fallvergleich und Bericht funktionieren offline.

## Fahrzeugkatalog und Bilder

Der Offline-Katalog umfasst 56.089 Konfigurationen von 160 Marken. Die Galerie fasst 6.211 Marke-Modell-Bezeichnungen der Quellen zu 3.491 Modellfamilien zusammen. In einer Modellfamilie zeigt die Variantenauswahl den jeweiligen Jahresbereich. Nach der Wahl von Variante, Jahr oder Kraftstoff lassen sich einzelne Konfigurationen öffnen und vergleichen. So findet die Suche nach BMW 3er auch Einträge unter BMW 3 Series. Er verbindet 50.744 US-Modelljahreinträge, 5.280 französische Marktvarianten und 65 Phaeton-Einträge aus Volkswagen-Quellen. Zum Typ 3D enthält der Katalog insgesamt 76 Einträge für den Zeitraum 2002 bis 2016. Die 65 Werkseinträge decken zehn Motor- und Leistungsvarianten ab. Hubraum, Nennleistung, maximales Drehmoment, Drehzahlbereiche, die beiden Radstände und zwei Außenansichten ergänzen die Referenz. Die französischen Daten enthalten etwa Octavia, Leon, Clio und 208 sowie Golf und Passat mit Dieselmotoren. Für diese Datensätze ist das Jahr der Marktveröffentlichung ausdrücklich gekennzeichnet. Zwei ausgewählte Konfigurationen lassen sich samt Jahresbezug, Herkunft und verfügbaren Werksangaben nebeneinander vergleichen. Die FIN-Auswertung trennt eindeutige Merkmale von möglichen Varianten. [Volkswagen](https://www.volkswagen-newsroom.com/en/phaeton-20022016-19707) · [EPA](https://www.fueleconomy.gov/feg/download.shtml) · [NHTSA](https://vpic.nhtsa.dot.gov/Downloads) · [ADEME](https://www.data.gouv.fr/datasets/emissions-de-co2-et-de-polluants-des-vehicules-commercialises-en-france)

382 Familienfotos decken 46 Marken ab. Die Bildzuordnung berücksichtigt 2.412 zusätzliche Modellbezeichnungen. Familien ohne modellspezifisches Bild erscheinen in einer kompakten Liste. Die Fahrzeuge sind freigestellt und vor einem einheitlichen Studiohintergrund zu sehen. Sichtbare Kennzeichen sind deckend maskiert. Die Bildinfo nennt Urheber, Bearbeitungen, Quelle und Lizenz. Modellillustrationen und allgemeine Karosserieansichten tragen eigene Kennzeichnungen. Welches Signal tatsächlich verfügbar ist, entscheidet die Antwort des Fahrzeugs. Herstellerspezifische Steuergeräte und proprietäre Batteriedaten sind über den Standardzugang nur eingeschränkt erreichbar.

## Diagnosechat und Datenschutz

Anbieter und Modell wählst du unten im Eingabefeld. Über die Datenquelle kannst du ein detailliertes Signal anhängen oder die FIN-Freigabe ändern. In der Anfragevorschau siehst du Empfänger, Fahrzeugdaten und Nachrichten. Mit **⌘L** springst du zum Entwurf, mit **⌘Eingabe** sendest du ihn. Eine gestoppte Antwort lässt sich erneut anfordern, während dein nächster Entwurf erhalten bleibt.

Unter **Signale → Eigenen Sensor hinzufügen** kann eine Formel die Antwortbytes A–E, Klammern und die Operatoren `+ - * / % ^` verwenden. Groß- und Kleinbuchstaben sind gleichwertig. Ein fehlendes Byte oder ein undefiniertes Ergebnis ergibt eine Messlücke. Bei einer vollständigen Diagnoseabfrage bezeichnet A das erste Datenbyte hinter den zurückgemeldeten Kennungen. Für Öltemperatur, Öldruck und verbleibende Öllebensdauer gibt es Modus-22-Vorlagen. Kennung und Skalierung anhand der Serviceunterlagen des Fahrzeugs prüfen.

Nach dem Öffnen einer Aufzeichnung unter **Adapteraufzeichnung und Wiedergabe** lassen sich die tatsächlich aufgezeichneten Abfragen durchsuchen. Die vollständige Abfrage eingeben oder einen Präfixtreffer wählen. Bei mehreren Treffern durch die Antworten, vorhandenen Zeitangaben und Fehler blättern. Dies funktioniert auch bei Dateien ohne Live-Messwerte.

Am Fehlerbefund startet **Installierte KI verwenden** Claude Code oder Codex CLI mit der auf diesem Mac angemeldeten Sitzung. Die Anfrage enthält den Code, weitere aktuelle Fehler, den MIL-Status und verfügbare Fahrzeugdaten. Die Erklärung und ihr Urheber erscheinen am Befund und im Export.

Unter **Einstellungen → Lokale Agenten** stehen Konfigurationen für Claude Code, Claude Desktop, Cursor, VS Code, Codex und Gemini CLI bereit. `vector_read_sensors` fragt bis zu acht gemeldete PIDs frisch ab. `vector_scan_faults` aktualisiert Fehlerspeicher und Prüfbereitschaft. Ergebnisse aus einer Wiedergabe sind gekennzeichnet. Der Prompt `explain_code` wählt beobachtete Fehler aus. Mit `vector_show_code_explanation` wird die Erklärung am passenden Steuergerät derselben Diagnosesitzung gespeichert.

Öffne **Einstellungen → KI-Anbieter**, wähle OpenAI, Anthropic oder Google Gemini und speichere deinen API-Schlüssel. Beim Speichern oder Ersetzen lädt OBDVektor die Modellliste deines Kontos. **Aktualisieren** prüft sie erneut. Der Schlüssel geht an die API des Anbieters. Eine separate Anfrage ruft dessen öffentliche Modellempfehlungen ohne Zugangsdaten, Chatnachrichten oder Fahrzeugdaten ab.

In den Einstellungen und im Chat erscheinen nur Text- und Reasoning-Modelle, die der Anbieter aktuell empfiehlt und für deinen Schlüssel freigibt. Abgekündigte Modelle und Modelle mit angekündigtem Abschaltdatum entfallen. **Auto** übernimmt das erste verfügbare Modell in der Empfehlungsreihenfolge des Anbieters. Ist für deinen Schlüssel keines verfügbar, prüfe deinen Modellzugang beim Anbieter und wähle **Aktualisieren**. Ist der Leitfaden nicht erreichbar, wartet der Chat, bis ein erneuter Abgleich die Auswahl bestätigen kann. [Aktueller Modellleitfaden von OpenAI](https://developers.openai.com/api/docs/guides/latest-model) · [Aktuelle Modelle von Anthropic](https://platform.claude.com/docs/en/models/overview#latest-models) · [Aktuelle Modellempfehlungen von Google](https://aistudio.google.com/docs/latest-model)

Du kannst ein aktuelles Modell fest auswählen. Die Auswahl gilt auch nach einem Neustart. Speicherst du einen neuen Schlüssel, entfällt dein Zugriff oder ersetzt der Anbieter das Modell, wechselt die Auswahl nach erfolgreichem Abgleich zurück auf Auto. Nach 24 Stunden prüft die App die Liste erneut, sobald du zum Chat zurückkehrst oder zu schreiben beginnst. Mit **Aktualisieren** kannst du neue Empfehlungen jederzeit ohne App-Update laden.

Der **Diagnosechat** zeigt vor dem Senden den ausgewählten Anbieter, das Modell, den Gesprächsverlauf und die aktuellen Diagnosedaten. Der Kontext umfasst unter anderem Quellen, Messzeitpunkte, Einheiten, Steuergeräte, Fehler, Monitorwerte und Verlaufsauszüge. Eine Zusammenfassung je Signal sowie die Zahl ausgelassener Punkte machen die zeitliche Abdeckung sichtbar. Über **Detailliertes Signal** lässt sich der vollständige noch vorliegende Zeitverlauf eines bestimmten Kanals und Steuergeräts anhängen. Die Vorschau zeigt die Messpunkte. Bei Überschreitung des Größenlimits fordert der Chat zur Wahl eines anderen Kanals auf. Zu jeder Antwort bleiben Modell, Erfassungszeit und die ausgewertete Momentaufnahme einsehbar. Fragenvorschläge übernehmen Text zur Prüfung ins Eingabefeld. Die Freigabe der vollständigen FIN ist standardmäßig ausgeschaltet und widerrufbar.

Antworten erscheinen beim Schreiben. Drei Punkte zeigen an, ob der Chat auf den Anbieter wartet, nachdenkt, Diagnosewerkzeuge nutzt oder eine Antwort schreibt. Beim Hochscrollen bleibt die Leseposition erhalten. **Zur Antwort** folgt wieder dem laufenden Text. Mit **Antwort stoppen** bleibt der sichtbare Text erhalten. **Erneut versuchen** ersetzt die Teilantwort und behält einen neuen Entwurf im Eingabefeld.

Alle Hardwaretransporte ordnen jede ausgehende Anfrage einer Zugriffsstufe zu und lehnen alles oberhalb von „Nur lesen“ ohne bestätigte, gültige Freigabe ab. Der optionale lokale MCP-Helfer bietet siebzehn Werkzeuge auf Basis einer kurzlebigen Momentaufnahme.

Im Chat und über den MCP-Helfer kann ein Modell beim **Profil-Builder** eine begrenzte Folge von Leseanfragen (UDS 0x22 oder KWP 0x21) an ein Steuergerät des verbundenen Fahrzeugs anfordern, dich um eine Betätigung während der Aufzeichnung bitten, die mitgelieferte Wissensbasis abfragen und Definitionsentwürfe einreichen. Entwürfe für Messwerte werden an den Antworten des Fahrzeugs geprüft. Entwürfe für Stellgliedtests, Routinen und Codierung werden abgelehnt, solange **KI-Schreibentwürfe zulassen** aus ist, bleiben als KI-Entwurf gekennzeichnet und laufen nur über dieselbe Zugriffsstufe, Bestätigung und dasselbe Aktionsprotokoll wie jede andere Definition; ohne belegte Quelle ist zusätzlich **Experimentelle Schreib-Erkennung zulassen** nötig. Die Zugriffsstufen und die gesonderte Freigabe zum direkten Löschen von Abgasfehlern liegen beim Bediener. Freigabe, FIN-Zugriff und Aktivitätsanzeige stehen unter **Einstellungen → Lokale Agenten**.

## Lizenz und Weitergabe

Die eigenen Beiträge zu OBDVektor stehen unter der GNU General Public License, ausschließlich Version 3, ohne Gewährleistung. Für importierte Daten und Fotos gelten die in den [Drittanbieterhinweisen](../THIRD_PARTY_NOTICES.md) genannten Lizenzen. [Vollständiger Lizenztext](../LICENSE) · [Zusatzgenehmigung für den optionalen Treiber](../LICENSES/PCAN-permission.txt)
