#!/usr/bin/env python3
"""Archive the exact Cargo dependency sources, their checksums and license inventory."""
import argparse
import csv
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile


def package(workspace, output, offline):
    if output.exists():
        raise FileExistsError(f"Choose a new archive destination. {output} exists.")
    output.parent.mkdir(parents=True, exist_ok=True)
    backend = workspace.resolve() / "backend"
    cargo_flags = ["--locked", *(["--offline"] if offline else [])]
    metadata = subprocess.check_output(["cargo", "metadata", "--format-version", "1", *cargo_flags], cwd=backend)
    crates = sorted((p for p in json.loads(metadata)["packages"] if p["source"]), key=lambda p: (p["name"], p["version"]))
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        tree = Path(stage).resolve() / "portable-dependencies"
        tree.mkdir()
        vendor = tree / "vendor"
        subprocess.run(["cargo", "vendor", "--versioned-dirs", *cargo_flags, str(vendor)], cwd=backend,
                       stdout=subprocess.DEVNULL, check=True)
        with (tree / "licenses.tsv").open("w", newline="") as stream:
            rows = csv.writer(stream, delimiter="\t", lineterminator="\n")
            rows.writerow(["crate", "version", "license", "registry SHA-256", "source"])
            for p in crates:
                name, version = p["name"], p["version"]
                sums = json.loads((vendor / f"{name}-{version}/.cargo-checksum.json").read_bytes())
                rows.writerow([name, version, p["license"] or p.get("license_file") or "", sums["package"],
                               f"https://crates.io/crates/{name}/{version}"])
        (tree / "README.txt").write_text(
            "These are the versioned sources used by the Portable Cargo lockfile. Each crate retains its licenses.\n"
            "From the prepared backend directory, provide the absolute extracted vendor path to Cargo.\n\n"
            "cargo --config 'source.crates-io.replace-with=\"vendored-sources\"' "
            "--config 'source.vendored-sources.directory=\"/absolute/path/to/portable-dependencies/vendor\"' "
            "build --locked --offline\n")
        archive = Path(stage) / "dependencies.tar.gz"
        def metadata_only(info):
            info.uname = info.gname = ""
            info.uid = info.gid = 0
            return info
        with tarfile.open(archive, "w:gz", compresslevel=4, format=tarfile.GNU_FORMAT) as tar:
            tar.add(tree, arcname=tree.name, filter=metadata_only)
        archive.rename(output)
    print(f"Archived {len(crates)} locked dependencies in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--offline", action="store_true", help="Require every dependency to exist in the Cargo cache")
    args = parser.parse_args()
    package(args.workspace, args.output, args.offline)
