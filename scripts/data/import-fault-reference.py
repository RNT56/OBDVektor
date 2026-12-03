"""Build the offline bilingual fault reference from OBDex (CC0) and the bundled OBDium 1.6.0 supplement (GPLv3)."""
import argparse
import hashlib
import json
import re
import sqlite3
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("input", type=Path, help="https://foerbsnavi.github.io/OBDex/generic.min.json")
parser.add_argument("output", type=Path)
parser.add_argument("--supplement", type=Path, default=Path(__file__).resolve().parents[2] / "data/obdium/code-descriptions.sqlite")
args = parser.parse_args()
raw = args.input.read_bytes()
records = json.loads(raw)
# Always build a new file, leaving the last complete database intact on failure.
scratch = args.output.with_suffix(".building")
if scratch.exists():
    raise SystemExit(f"Remove the previous unfinished import at {scratch} before rebuilding.")
with sqlite3.connect(scratch) as db:
    db.execute("PRAGMA page_size=8192")
    db.execute("CREATE TABLE fault(code TEXT PRIMARY KEY, en TEXT NOT NULL, de TEXT NOT NULL, explanation_en TEXT NOT NULL, explanation_de TEXT NOT NULL, sources TEXT NOT NULL)")
    for record in records:
        code = record["code"]
        if not re.fullmatch(r"[BCPU][0-3][0-9A-F]{3}", code):
            raise ValueError(f"Invalid DTC: {code}")
        text = record["description"]
        urls = [url for url in record.get("sources", []) if url.startswith("https://")]
        db.execute("INSERT INTO fault VALUES (?,?,?,?,?,?)", (code, record["title"]["en"], record["title"]["de"], text["en"], text["de"], json.dumps(urls, ensure_ascii=False)))
    supplemental_source = "https://github.com/provrb/obdium/blob/v1.6.0/backend/data/code-descriptions.sqlite"
    with sqlite3.connect(args.supplement.resolve().as_uri() + "?mode=ro", uri=True) as supplement:
        for code, title in supplement.execute("SELECT id, desc FROM codes ORDER BY id"):
            code = code.strip().upper()
            if not re.fullmatch(r"[BCPU][0-3][0-9A-F]{3}", code) or not title.strip():
                raise ValueError(f"Invalid supplemental record: {code}")
            # Preserve the upstream English title in both locales. Never manufacture a translation.
            db.execute("INSERT OR IGNORE INTO fault VALUES (?,?,?,?,?,?)", (code, title.strip(), title.strip(),
                       "OBDium reference. Verify applicability for the reporting vehicle and module.",
                       "Englischer OBDium-Eintrag. Bedeutung für dieses Fahrzeug und Steuergerät prüfen.",
                       json.dumps([supplemental_source])))
    count = db.execute("SELECT count(*) FROM fault").fetchone()[0]
    db.execute("CREATE TABLE metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.executemany("INSERT INTO metadata VALUES (?,?)", [
        ("source", "https://foerbsnavi.github.io/OBDex/generic.min.json"),
        ("license", "OBDex: CC0-1.0; OBDium supplement: GPL-3.0"), ("supplement", supplemental_source),
        ("obdex_sha256", hashlib.sha256(raw).hexdigest()), ("supplement_sha256", hashlib.sha256(args.supplement.read_bytes()).hexdigest()),
        ("sha256", hashlib.sha256(raw + args.supplement.read_bytes()).hexdigest()), ("count", str(count))])
    db.commit()
    assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
scratch.replace(args.output)
print(f"{count} entries including {count-len(records)} supplemental entries, {args.output.stat().st_size:,} bytes")
