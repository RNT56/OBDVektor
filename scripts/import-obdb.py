#!/usr/bin/env python3
"""Download OBDb signal sets (https://github.com/OBDb, CC BY-SA 4.0) for use as OBDVektor definitions.

OBDVektor converts a signal set when it loads it, so this script only downloads. Nothing is bundled
into the app: the files go to a folder you choose, by default the user definitions folder.

  scripts/import-obdb.py                         # every vehicle, into ~/Library/Application Support/Vector/Definitions
  scripts/import-obdb.py --output data/obdb      # somewhere else
  scripts/import-obdb.py Toyota-RAV4 Ford-F-150  # only these repositories

The OBDb asks anyone shipping a product with its data to get in touch first
(support@clutch.engineering) and to credit it:

  Vehicle signal definitions from the OBDb (https://github.com/OBDb), by OBDb contributors,
  licensed under CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/).
"""
import argparse, json, os, subprocess, sys, time
from pathlib import Path

API = "https://api.github.com/orgs/OBDb/repos?per_page=100&page={}"
RAW = "https://raw.githubusercontent.com/OBDb/{}/main/signalsets/v3/default.json"
CREDIT = ("Vehicle signal definitions from the OBDb (https://github.com/OBDb), by OBDb contributors, "
          "licensed under CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/).")


def fetch(url, token=None):
    # curl uses the macOS trust store; python.org builds of Python often have no certificates.
    command = ["curl", "-fsSL", "--max-time", "40", "-A", "definition-importer"]
    if token:
        command += ["-H", "Authorization: Bearer " + token]
    result = subprocess.run(command + [url], capture_output=True)
    if result.returncode != 0:
        raise OSError(result.stderr.decode(errors="replace").strip() or "download failed")
    return result.stdout


def repositories(token):
    names, page = [], 1
    while True:
        batch = json.loads(fetch(API.format(page), token))
        names += [r["name"] for r in batch if not r["name"].startswith(".") and r["name"] != "meta"]
        if len(batch) < 100:
            return sorted(names)
        page += 1


def convertible(signal_set):
    """Counts signals OBDVektor can take over: values within four adjacent bytes read with service 22 or 21 on 0x700-0x7FF."""
    usable = total = 0
    for command in signal_set.get("commands", []):
        signals = command.get("signals", [])
        total += len(signals)
        header, cmd = command.get("hdr", ""), command.get("cmd", {})
        try:
            request = int(header, 16)
        except ValueError:
            continue
        if len(header) != 3 or not 0x700 <= request <= 0x7FF or request == 0x7DF or "eax" in command or len(cmd) != 1:
            continue
        service, identifier = next(iter(cmd.items()))
        if (service, len(identifier)) not in (("22", 4), ("21", 2)):
            continue
        for signal in signals:
            fmt = signal.get("fmt", {})
            bit, bits = fmt.get("bix", 0), fmt.get("len", 0)
            if bits < 1:
                continue
            byte_count = (bit + bits - 1) // 8 - bit // 8 + 1
            aligned = bit % 8 == 0 and bits % 8 == 0
            if byte_count <= 4 and not (fmt.get("blsb") and bits > 8 and not aligned):
                usable += 1
    return usable, total


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("repositories", nargs="*", help="OBDb repository names such as Toyota-RAV4; default is all")
    parser.add_argument("--output", default=os.path.expanduser("~/Library/Application Support/Vector/Definitions"))
    parser.add_argument("--keep-empty", action="store_true", help="also keep vehicles with nothing OBDVektor can read")
    arguments = parser.parse_args()
    token = os.environ.get("GITHUB_TOKEN")
    names = arguments.repositories or repositories(token)
    os.makedirs(arguments.output, exist_ok=True)
    saved = empty = missing = usable_total = signal_total = 0
    reference_license = (Path(__file__).resolve().parents[1] / "LICENSES/CC-BY-SA-4.0.txt").read_bytes()
    for index, name in enumerate(names, 1):
        if not all(c.isalnum() or c in "-_." for c in name) or name.startswith("."):
            print("skipping unexpected name", repr(name), file=sys.stderr)
            continue
        try:
            license_text = fetch(f"https://raw.githubusercontent.com/OBDb/{name}/main/LICENSE")
            if license_text.strip() != reference_license.strip():
                print(f"Skipping {name}: its license needs review.", file=sys.stderr)
                continue
            data = fetch(RAW.format(name))
            signal_set = json.loads(data)
        except (OSError, ValueError):
            missing += 1
            continue
        usable, total = convertible(signal_set)
        usable_total += usable
        signal_total += total
        if usable == 0 and not arguments.keep_empty:
            empty += 1
            continue
        with open(os.path.join(arguments.output, name + ".json"), "wb") as handle:
            handle.write(data)
        saved += 1
        if index % 50 == 0:
            print(f"{index}/{len(names)} checked, {saved} saved", file=sys.stderr)
        time.sleep(0.02)
    with open(os.path.join(arguments.output, "OBDb-CREDIT.txt"), "w") as handle:
        handle.write(CREDIT + "\nDownloaded " + time.strftime("%Y-%m-%d") + f". {saved} vehicles.\n")
    print(f"{saved} vehicles saved to {arguments.output}")
    print(f"{empty} vehicles had nothing OBDVektor can read yet, {missing} had no default signal set")
    print(f"{usable_total} of {signal_total} signals are reads OBDVektor takes over")


if __name__ == "__main__":
    main()
