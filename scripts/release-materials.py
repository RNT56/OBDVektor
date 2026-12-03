"""Generate offline credits, verify data rights inventory, and package corresponding source."""
import argparse
import csv
import hashlib
import html
import json
import tarfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "Sources/ApexCore/Resources"
ART = ROOT / "Sources/ApexApp/Resources"
LEGAL = ROOT / "LICENSES"
PHOTO_MANIFEST = ART / "VehicleFamilyPhotos.json"
SOURCE_ROOTS = ["Package.swift", "LICENSE", "LICENSES", "THIRD_PARTY_NOTICES.md", "README.md",
                "README.de.md", ".gitignore", "Sources", "Tests", "portable", "packaging", "scripts", "docs", "data", "vendor"]
IGNORED = {".DS_Store", "__pycache__", ".git", ".swiftpm", ".build", "build", "target", "node_modules"}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def link(url, label):
    return '<a href="' + html.escape(url, quote=True) + '">' + html.escape(label) + '</a>'


CREDITS_FILES = {"en": "credits.html", "de": "credits.de.html"}


def photograph_credits(language="en"):
    rows = json.loads(PHOTO_MANIFEST.read_bytes())["photographs"]
    sections = []
    for row in sorted(rows, key=lambda x: x["commonsTitle"].casefold()):
        require(row["artist"] and row["sourceURL"] and row["licenseURL"] and row["modifications"],
                "Incomplete photo attribution: " + row["resource"])
        require(row["licenseURL"].startswith("https://creativecommons.org/"), "Unreviewed photo license")
        credits = list(dict.fromkeys(filter(None, (row["artist"], row["attribution"], row["credit"]))))
        urls = list(dict.fromkeys(row["artistURLs"] + row["attributionURLs"]))
        modification = html.escape(row["modifications"])
        if language == "de" and row["modifications"] == ("Original surroundings removed. Vehicle placed on a studio background, "
                                    "registration details masked where present, resized and exported as JPEG."):
            modification = ('Originalhintergrund entfernt und das Fahrzeug vor einen Studiohintergrund gesetzt. '
                            'Sichtbare Kennzeichen unkenntlich gemacht, Bildgröße angepasst und als JPEG exportiert.')
        parts = [html.escape(" · ".join(credits)), link(row["licenseURL"], row["license"]),
                 modification]
        parts.extend(link(url, url) for url in urls if url.startswith(("https://", "http://")))
        if row["restrictions"]:
            parts.append(html.escape(row["restrictions"]))
        sections.append("<li><strong>" + link(row["sourceURL"], row["commonsTitle"]) + "</strong><br>" +
                        " · ".join(parts) + "</li>")
    if language == "de":
        title = "OBDVektor · Lizenzen und Urhebernachweise"
        introduction = """<h1>OBDVektor · Lizenzen und Urhebernachweise</h1>
<p>Copyright © 2026 bei den Mitwirkenden von OBDVektor. Die ursprüngliche Anwendung darf unter der
<a href="../LICENSE">GNU GPL, ausschließlich Version 3</a>, kopiert, verändert und weitergegeben werden.
Das Programm wird ohne Gewährleistung bereitgestellt. Für den optionalen Treiber gilt eine
<a href="PCAN-permission.txt">zusätzliche Erlaubnis</a>.</p>
<h2>Fahrzeugdefinitionen</h2>
<p>Die Signaldefinitionen beruhen auf den Beiträgen der <a href="https://github.com/OBDb">OBDb</a>-Community und
stehen unter <a href="https://creativecommons.org/licenses/by-sa/4.0/">CC BY-SA 4.0</a>. Bei der Übernahme werden
Befehle gefiltert und Signale in das Leseformat der Anwendung übertragen.
<a href="OBDb-sources.tsv">Quellen und Lizenzen der einzelnen Fahrzeugpakete</a>.</p>
<p>Definitionen für Elektrofahrzeuge und Teile der Decoder stammen aus dem
<a href="https://github.com/openvehicles/Open-Vehicle-Monitoring-System-3">Open Vehicle Monitoring System</a>.
<a href="OVMS.txt">MIT-Lizenz</a> · <a href="OVMS-decoder-notices.txt">Hinweise zu den einzelnen Quelldateien</a>.</p>
<h2>Fahrzeugkatalog und Abbildungen</h2>
<p>Fahrzeugdaten stammen von FuelEconomy.gov (US DOE/EPA) und NHTSA vPIC. Die Daten für den französischen Markt
(März 2015 und November 2026) stammen von ADEME und UTAC und stehen unter der
<a href="Etalab-Open-Licence.md">Open Licence</a>. Die technischen Angaben zum Phaeton stammen aus dem Volkswagen Newsroom.
Das Fehlercodelexikon beruht auf OBDex (<a href="OBDex-CC0.txt">CC0</a>). Zusätzliche englische Fehlertexte und die Werkstatt-Wiedergabe stammen von <a href="https://github.com/provrb/obdium/tree/v1.6.0">OBDium 1.6.0 (GPLv3)</a>. Generierte Modell- und Karosserieansichten
sind im Fahrzeugkatalog gekennzeichnet. <a href="../THIRD_PARTY_NOTICES.md">Alle Quellen und Lizenzhinweise</a>.</p>
<h2>Fotos aus Wikimedia Commons</h2>
<p>Für jede bearbeitete Aufnahme gilt die angegebene Lizenz. Die Bildtitel führen zur jeweiligen Originaldatei.</p>"""
    else:
        title = "OBDVektor · Licenses and credits"
        introduction = """<h1>OBDVektor licenses and credits</h1>
<p>Copyright © 2026 the OBDVektor contributors. You may copy, modify and distribute the original application under the <a href="../LICENSE">GNU GPL, version 3 only</a>.
The program comes without warranty. See the <a href="PCAN-permission.txt">optional driver permission</a>.</p>
<h2>Vehicle definitions</h2>
<p>Vehicle signal definitions adapted from the <a href="https://github.com/OBDb">OBDb</a>, by OBDb contributors,
licensed under <a href="https://creativecommons.org/licenses/by-sa/4.0/">CC BY-SA 4.0</a>.
The conversion filters commands and translates signals into the application's read format.
<a href="OBDb-sources.tsv">Source and license for each vehicle pack</a>.</p>
<p>EV definitions and decoder excerpts draw on the <a href="https://github.com/openvehicles/Open-Vehicle-Monitoring-System-3">
Open Vehicle Monitoring System</a>. <a href="OVMS.txt">MIT license</a> ·
<a href="OVMS-decoder-notices.txt">Individual source file notices</a>.</p>
<h2>Catalog and artwork</h2>
<p>US DOE/EPA FuelEconomy.gov and NHTSA vPIC supply vehicle facts. ADEME and UTAC supply French-market data
(March 2015 and November 2026) under the <a href="Etalab-Open-Licence.md">Open Licence</a>.
Volkswagen Newsroom supplies cited Phaeton specifications. The fault reference is adapted from OBDex under
<a href="OBDex-CC0.txt">CC0</a>. Supplemental English descriptions and the workshop replay come from <a href="https://github.com/provrb/obdium/tree/v1.6.0">OBDium 1.6.0 (GPLv3)</a>. Generated model and body illustrations are identified in the vehicle library.
<a href="../THIRD_PARTY_NOTICES.md">Full notices and provenance</a>.</p>
<h2>Wikimedia Commons photographs</h2>
<p>The optimized copies retain each file's listed terms. The titles below link to the original file pages.</p>"""
    return (f'<!doctype html>\n<html lang="{language}"><meta charset="utf-8"><meta name="viewport" content="width=device-width">\n'
            f'<title>{title}</title>\n'
            '<style>html{color-scheme:light dark}body{max-width:62rem;margin:3rem auto;padding:0 1.5rem;font:1rem/1.55 system-ui}\n'
            'li{margin:0 0 1.2rem}a{overflow-wrap:anywhere}h2{margin-top:2rem}</style>\n'
            + introduction + "\n<ol>" + "\n".join(sections) + "</ol></html>\n")



def verify():
    packs = {p.name for p in CORE.glob("pack-obdb-*.json")}
    with (LEGAL / "OBDb-sources.tsv").open() as handle:
        inventory = list(csv.DictReader(handle, delimiter="\t"))
    require(len(inventory) == len(packs) and {r["pack"] for r in inventory} == packs,
            "OBDb license inventory does not match the shipped packs")
    digest = hashlib.sha256((LEGAL / "CC-BY-SA-4.0.txt").read_bytes()).hexdigest()
    require(all(r["license_sha256"] == digest for r in inventory), "Unreviewed OBDb license")
    for row in inventory:
        blob = (CORE / row["pack"]).read_bytes()
        require(hashlib.sha256(blob).hexdigest() == row["pack_sha256"], "Review the changed OBDb pack: " + row["pack"])
    require(not (CORE / "pack-vag.json").exists(), "Unlicensed ODIS-derived data in source tree")
    require("vag-uds" not in (CORE / "knowledge-diagnostics.json").read_text(), "Stale ODIS reference")
    notices = (LEGAL / "OVMS-decoder-notices.txt").read_text()
    ovms = json.loads((CORE / "knowledge-ovms.json").read_bytes())["vehicles"]
    for vehicle in ovms.values():
        for record in vehicle["records"]:
            if record.get("decode"):
                url = record.get("sourceURL")
                require(url and url in notices, "Decoder excerpt missing its reviewed source notice")
    photos = json.loads(PHOTO_MANIFEST.read_bytes())["photographs"]
    require(len({p["sha256"] for p in photos}) == len(photos), "Duplicate family photograph")
    illustrations = json.loads((ART / "vehicle-artwork-provenance.json").read_bytes())["entries"]
    names = {p["resource"] + ".jpg" for p in photos} | {i["file"] for i in illustrations}
    require({p.name for p in ART.glob("*.jpg")} == names, "Uncredited or missing image")
    recipe = json.loads((ROOT / "scripts/data/vehicle-studio.json").read_bytes())["images"]
    require(set(recipe) == names, "Studio review inventory differs from the bundled vehicle images")
    published = {p["resource"] + ".jpg": p["sha256"] for p in photos} | {i["file"]: i["sha256"] for i in illustrations}
    with zipfile.ZipFile(ROOT / "scripts/data/vehicle-mattes.zip") as mattes:
        require(set(mattes.namelist()) == {Path(name).stem + ".png" for name in names}, "Unexpected matte inventory")
        for name, entry in recipe.items():
            digest = hashlib.sha256((ART / name).read_bytes()).hexdigest()
            require(digest == entry["outputSHA256"] == published[name] and digest != entry["originalSHA256"],
                    "Vehicle image differs from the reviewed studio derivative: " + name)
            matte = mattes.read(Path(name).stem + ".png")
            require(hashlib.sha256(matte).hexdigest() == entry["matteSHA256"], "Unexpected foreground matte: " + name)
    for language, filename in CREDITS_FILES.items():
        require((LEGAL / filename).read_bytes() == photograph_credits(language).encode(), f"Outdated photograph credits: {filename}")


def package_source(path, version):
    verify()
    prefix = Path("OBDVektor-" + version)
    with tarfile.open(path, "w:gz", compresslevel=6, format=tarfile.GNU_FORMAT) as archive:
        for name in SOURCE_ROOTS:
            entry = ROOT / name
            for item in ([entry] if entry.is_file() else sorted(entry.rglob("*"))):
                relative = item.relative_to(ROOT)
                if any(part in IGNORED for part in relative.parts) or relative.is_relative_to("vendor/obdium-workspace/backend/gen"):
                    continue
                require(not item.is_symlink(), f"Unexpected source symlink: {relative}")
                if item.is_file():
                    archive.add(item, arcname=str(prefix / relative), recursive=False, filter=public_metadata)


def public_metadata(info):
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    return info


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-credits", action="store_true")
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--version")
    args = parser.parse_args()
    if args.write_credits:
        for language, filename in CREDITS_FILES.items():
            (LEGAL / filename).write_text(photograph_credits(language))
    verify()
    if args.archive:
        require(args.version, "A release version is required")
        package_source(args.archive, args.version)
