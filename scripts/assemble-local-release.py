#!/usr/bin/env python3
"""Assemble and verify the macOS downloads and corresponding sources in a new directory."""
import argparse
import hashlib
from pathlib import Path, PurePosixPath
import re
import shutil
import tarfile
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_source(path, version):
    root = "OBDVektor-" + version
    forbidden = {".git", ".github", ".build", "build", "target", "node_modules", ".swiftpm",
                 ".DS_Store", "__pycache__", ".env", ".ssh", ".codex"}
    names = set()
    with tarfile.open(path, "r|gz") as archive:
        for member in archive:
            parts = PurePosixPath(member.name).parts
            require(parts and parts[0] == root and ".." not in parts, "Unexpected archive root")
            require(not (forbidden & set(parts)), "Private or generated path in source: " + member.name)
            require(member.isfile() and member.uid == member.gid == 0, "Invalid source entry: " + member.name)
            require(member.name not in names, "Duplicate entry: " + member.name)
            names.add(member.name)
    needed = ["Package.swift", "LICENSE", "scripts/build-app.sh", "portable/prepare.py", "README.md",
              "vendor/obdium-workspace/LICENSE", "vendor/obdium-workspace/backend/Cargo.lock",
              "vendor/obdium-workspace/backend/src/main.rs", "vendor/obdium-workspace/backend/data/code-descriptions.sqlite",
              "vendor/obdium-workspace/frontend/index.html"]
    require(all(root + "/" + item in names for item in needed), "Missing corresponding source")
    return len(names)


def validate_binary(path):
    if path.suffix == ".zip":
        with zipfile.ZipFile(path) as archive:
            require(archive.testzip() is None, "Damaged ZIP: " + path.name)
    elif path.suffix == ".dmg":
        with path.open("rb") as stream:
            stream.seek(-512, 2)
            require(stream.read(4) == b"koly", "Invalid UDIF disk image")
    elif path.name.endswith(".app.tar.gz"):
        with tarfile.open(path, "r|gz") as archive:
            require(any(m.name == "OBDVektor Portable.app/Contents/MacOS/obdium" for m in archive), "Missing Mac program")
    else:
        raise ValueError(f"Unknown Mac package format: {path.name}")


def digest(path):
    with path.open("rb") as stream:
        result = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
        return result.hexdigest()


def assemble(version, native, portable, output):
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Expected a three-part release version")
    require(not output.exists(), f"Choose a new destination. {output} exists.")
    output.parent.mkdir(parents=True, exist_ok=True)
    label = "OBDVektor-" + version
    portable_label = "OBDVektor-Portable-" + version
    sources = [(native / (label + "-macOS.dmg"), "macOS"), (native / (label + "-macOS.zip"), "macOS"), (native / (label + "-source.tar.gz"), "source"),
               (portable / (label + "-portable-dependencies.tar.gz"), "dependencies"),
               (portable / (portable_label + "-macOS-universal.zip"), "macOS"),
               (portable / (portable_label + "-macOS-universal.dmg"), "macOS"),
               (portable / (portable_label + "-macOS-universal.app.tar.gz"), "macOS")]
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        finished = Path(stage) / "release"
        finished.mkdir()
        hashes = []
        for source, platform in sources:
            asset = finished / source.name
            shutil.copy2(source, asset)
            if platform == "source":
                print(f"Verified {verify_source(asset, version)} clean source entries")
            elif platform == "dependencies":
                with tarfile.open(asset, "r|gz") as archive:
                    manifests = sum(m.name.endswith("/.cargo-checksum.json") for m in archive)
                require(manifests > 0, "Cargo dependency archive is empty")
                print(f"Verified {manifests} vendored Cargo manifests")
            else:
                validate_binary(asset)
            hashes.append(f"{digest(asset)}  {asset.name}\n")
        (finished / "SHA256SUMS").write_text("".join(sorted(hashes, key=lambda row: row.split("  ", 1)[1])))
        finished.rename(output)
    print(f"Verified {len(sources)} assets in {output}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True)
    for name in ("native", "portable", "output"):
        parser.add_argument("--" + name, required=True, type=Path)
    args = parser.parse_args()
    assemble(args.version, args.native, args.portable, args.output)
