#!/usr/bin/env python3
"""Prepare the included GPL diagnostic workspace and build its shared reference data."""
import argparse
from pathlib import Path
import shutil
import sqlite3
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def prepare(output):
    if output.exists():
        raise SystemExit(f"Select a new output directory. {output} exists.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        tree = Path(stage, "source")
        bundled = ROOT / "vendor/obdium-workspace"
        shutil.copytree(bundled, tree, ignore=shutil.ignore_patterns(
            "target", "gen", ".git", "__pycache__", ".DS_Store"))
        backend = tree / "backend"
        # Populate exactly the identifiers used by the native fault lookup.
        with sqlite3.connect(backend / "data/code-descriptions.sqlite") as db:
            db.execute("ATTACH DATABASE ? AS native", (str(ROOT / "Sources/ApexCore/Resources/fault-reference.sqlite"),))
            same_count = db.execute("SELECT (SELECT COUNT(*) FROM codes) = (SELECT COUNT(*) FROM native.fault)").fetchone()[0]
            missing = db.execute("SELECT 1 FROM native.fault n LEFT JOIN codes c ON c.id=n.code AND c.desc=n.en WHERE c.id IS NULL LIMIT 1").fetchone()
            if not same_count or missing:
                db.execute("DELETE FROM codes")
                db.execute("INSERT INTO codes(id,desc) SELECT code,en FROM native.fault ORDER BY code")
            db.commit()
            if db.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                raise ValueError("Invalid portable reference database")
        shutil.copyfile(ROOT / "Sources/ApexCore/Resources/WorkshopDemo.json", backend / "data/requests.json")
        legal = backend / "data/Legal"
        legal.mkdir(exist_ok=True)
        shutil.copyfile(ROOT / "LICENSE", legal / "GPL-3.0.txt")
        shutil.copyfile(ROOT / "LICENSES/OBDex-CC0.txt", legal / "OBDex-CC0.txt")
        shutil.copyfile(ROOT / "portable/NOTICE.md", legal / "NOTICE.md")
        shutil.copyfile(ROOT / "LICENSES/evalexpr-AGPL-3.0.txt", legal / "evalexpr-AGPL-3.0.txt")
        tree.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / "build/portable-source")
    args = parser.parse_args()
    prepare(args.output.resolve())
