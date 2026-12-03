"""Verify an assembled OBDVektor bundle without connecting to a vehicle or provider."""
import argparse
import hashlib
import json
import plistlib
import sqlite3
import subprocess
import tempfile
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def verify_database(path, query):
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True) as db:
        require(db.execute("PRAGMA quick_check").fetchone() == ("ok",), f"Invalid database: {path.name}")
        require(db.execute(query).fetchone()[0] > 0, f"Empty catalog: {path.name}")


def localized_entries(path):
    data = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", path])
    entries = plistlib.loads(data)
    require(isinstance(entries, dict) and entries, f"Empty localization: {path}")
    require(all(isinstance(value, str) and value.strip() for value in entries.values()),
            f"Missing localized text: {path}")
    return entries


def verify_helper(helper):
    requests = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {},
                                                     "clientInfo": {"name": "OBDVektor release check", "version": "1"}}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list"},
        {"id": 3, "method": "tools/call", "params": {"name": "vector_status", "arguments": {}}},
    ]
    messages = "".join(json.dumps({"jsonrpc": "2.0", **request}) + "\n" for request in requests)
    with tempfile.TemporaryDirectory() as test_dir:
        # A non-existent private test directory never touches the user's shared snapshot.
        result = subprocess.run([helper, "--snapshot-directory", str(Path(test_dir) / "off")], input=messages,
                                capture_output=True, text=True, timeout=10, check=True)
    replies = {reply["id"]: reply for reply in map(json.loads, result.stdout.splitlines())}
    tools = replies[2]["result"]["tools"]
    passive_tools = {"vector_status", "vector_signals", "vector_diagnostics", "vector_capabilities",
                     "vector_vehicle_profile", "vector_context"}
    analyst_tools = {"vector_profile_fingerprint", "vector_discovery_results", "vector_request_sweep",
                     "vector_request_stimulus", "vector_submit_draft", "vector_knowledge_lookup",
                     "vector_list_candidates"}
    diagnostic_tools = {"vector_read_sensors", "vector_scan_faults", "vector_show_code_explanation"}
    clear_tool = "vector_clear_emissions"
    expected_tools = passive_tools | analyst_tools | diagnostic_tools | {clear_tool}
    require({tool["name"] for tool in tools} == expected_tools, "Unexpected MCP tool list.")
    require({tool["name"] for tool in tools if tool["annotations"]["destructiveHint"]} == {clear_tool},
            "Unexpected destructive MCP tool permissions.")
    require({tool["name"] for tool in tools if not tool["annotations"]["readOnlyHint"]} == {"vector_submit_draft", "vector_show_code_explanation", clear_tool},
            "Unexpected MCP read-only tool permissions.")
    require(replies[3]["result"]["isError"], "A disabled snapshot should be unavailable.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--universal", action="store_true")
    args = parser.parse_args()
    contents = args.app.resolve() / "Contents"
    resources = contents / "Resources"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info["CFBundleDevelopmentRegion"] == "de", "Unexpected default language.")
    require(set(info["CFBundleLocalizations"]) == {"de", "en"}, "Missing supported language.")
    helper = contents / "Helpers/OBDVektorAgentBridge"
    for executable in [contents / "MacOS" / info["CFBundleExecutable"], helper]:
        arches = set(subprocess.check_output(["lipo", "-archs", executable], text=True).split())
        require(arches and (not args.universal or {"arm64", "x86_64"} <= arches), f"Missing architecture: {executable.name}")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", args.app], check=True)

    core = resources / "OBDVektor_ApexCore.bundle/Contents/Resources"
    art = resources / "OBDVektor_ApexApp.bundle/Contents/Resources"
    tables = [{f.name for f in (core / f"{language}.lproj").glob("*.strings")} for language in ("de", "en")]
    require(tables[0] and tables[0] == tables[1], "Different language resources in the release.")
    case_tables = {"CaseWorkspace.strings", "CaseHandoff.strings", "LeanGuide.strings"}
    require("CaseExample.strings" not in tables[0], "Test case data in the production bundle.")
    require(case_tables <= tables[0], "Missing diagnostic case resources in the release.")
    source_resources = Path(__file__).resolve().parents[1] / "Sources/ApexCore/Resources"
    for language, packaged in zip(("de", "en"), tables):
        expected = {f.name for f in (source_resources / f"{language}.lproj").glob("*.strings")}
        require(packaged == expected, f"Unexpected translation tables for {language}: {packaged ^ expected}")
    root = Path(__file__).resolve().parents[1]
    require(info["CFBundleIdentifier"] == "app.obdvektor.workbench" and info["CFBundleDisplayName"] == "OBDVektor",
            "Incorrect application identity")
    require({p.name for p in resources.glob("*.bundle")} == {"OBDVektor_ApexCore.bundle", "OBDVektor_ApexApp.bundle"},
            "Unexpected SwiftPM bundle")
    require(not any(p.suffix.lower() in {".dylib", ".kext", ".pkg"} for p in contents.rglob("*")),
            "An unexpected driver or library was bundled")
    for folder, source in ((core, source_resources), (art, root / "Sources/ApexApp/Resources")):
        actual = {f.name for f in folder.iterdir() if f.is_file() and not f.name.startswith(".")}
        expected = {f.name for f in source.iterdir() if f.is_file() and not f.name.startswith(".")}
        require(actual == expected, f"Unexpected resource inventory in {folder}: {actual ^ expected}")
        for name in expected:
            require((folder / name).read_bytes() == (source / name).read_bytes(), f"Stale resource: {name}")
    legal = resources / "Legal"
    for policy in [root / "LICENSE", root / "THIRD_PARTY_NOTICES.md", *(root / "LICENSES").glob("*")]:
        require((legal / policy.relative_to(root)).read_bytes() == policy.read_bytes(), f"Missing or stale {policy.name}")
    for table in sorted(tables[0]):
        localized = {language: localized_entries(core / f"{language}.lproj" / table) for language in ("de", "en")}
        require(localized["de"].keys() == localized["en"].keys(), f"Different German and English keys in {table}.")
        for language, entries in localized.items():
            require(entries == localized_entries(source_resources / f"{language}.lproj" / table),
                    f"Stale packaged translation: {language}/{table}")
    for language in ("de", "en"):
        require((resources / f"{language}.lproj/InfoPlist.strings").is_file(), "Missing macOS permission strings.")
    verify_database(core / "VehicleCatalog.sqlite", "SELECT COUNT(*) FROM vehicle")
    verify_database(core / "fault-reference.sqlite", "SELECT COUNT(*) FROM fault")
    if args.universal:
        portable = contents / "Helpers/OBDVektor Portable.app/Contents"
        portable_info = plistlib.loads((portable / "Info.plist").read_bytes())
        require(portable_info["CFBundleIdentifier"] == "org.obdvektor.portable" and
                portable_info["CFBundleShortVersionString"] == info["CFBundleShortVersionString"], "Portable bundle identity mismatch")
        binary = portable / "MacOS" / portable_info["CFBundleExecutable"]
        require(set(subprocess.check_output(["lipo", "-archs", binary], text=True).split()) == {"arm64", "x86_64"},
                "Portable workspace is missing a Mac architecture")
        data = portable / "Resources/data"
        for item in ["vpic.sqlite.xz", "model-pids.sqlite", "Legal/NOTICE.md", "Legal/GPL-3.0.txt", "Legal/OBDex-CC0.txt", "Legal/evalexpr-AGPL-3.0.txt"]:
            require((data / item).is_file() and (data / item).stat().st_size > 0, f"Missing portable resource: {item}")
        require((data / "requests.json").read_bytes() == (core / "WorkshopDemo.json").read_bytes(), "Replay data mismatch")
        with sqlite3.connect((data / "code-descriptions.sqlite").as_uri() + "?mode=ro&immutable=1", uri=True) as db:
            db.execute("ATTACH DATABASE ? AS native", ((core / "fault-reference.sqlite").as_uri() + "?mode=ro&immutable=1",))
            count, matches = db.execute("SELECT COUNT(*), COUNT(n.code) FROM codes c LEFT JOIN native.fault n ON n.code=c.id AND n.en=c.desc").fetchone()
            require(count == matches == db.execute("SELECT COUNT(*) FROM native.fault").fetchone()[0], "Fault references differ")
    photos = json.loads((art / "VehicleFamilyPhotos.json").read_bytes())["photographs"]
    require(photos, "Missing family photographs.")
    for photo in photos:
        filename = photo["resource"] + ".jpg"
        require(Path(filename).name == filename, "Invalid photograph name.")
        digest = hashlib.sha256((art / filename).read_bytes()).hexdigest()
        require(digest == photo["sha256"], f"Image mismatch: {filename}")
    verify_helper(helper)
    print(f"Verified OBDVektor {info['CFBundleShortVersionString']}, {len(photos)} photographs and {len(tables[0])} bilingual tables.")


if __name__ == "__main__":
    main()
