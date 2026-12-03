#!/usr/bin/env python3
"""Check that the DEB, RPM and AppImage carry the target program and offline data."""
import argparse
import hashlib
from pathlib import Path
import re
import sqlite3
import struct
import subprocess
import tempfile


def check(ok, message):
    if not ok:
        raise ValueError(message)


def checksum(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.digest()


def run(args):
    machine, deb_arch, rpm_arch = (183, "arm64", "aarch64") if args.arch == "arm64" else (62, "amd64", "x86_64")
    check(subprocess.check_output(["dpkg-deb", "-f", args.deb, "Architecture"], text=True).strip() == deb_arch, "DEB architecture")
    check(subprocess.check_output(["rpm", "-qp", "--qf", "%{ARCH}", args.rpm], text=True).strip() == rpm_arch, "RPM architecture")
    offset = int(subprocess.check_output([args.appimage.resolve(), "--appimage-offset"]))
    reference = args.workspace / "backend/data"
    with tempfile.TemporaryDirectory() as work:
        deb, rpm, image = (Path(work) / name for name in ("deb", "rpm", "appimage"))
        rpm.mkdir()
        subprocess.run(["dpkg-deb", "-x", args.deb, deb], check=True)
        with subprocess.Popen(["rpm2cpio", args.rpm], stdout=subprocess.PIPE) as pipe:
            subprocess.run(["cpio", "-id", "--quiet"], stdin=pipe.stdout, cwd=rpm, check=True)
            check(pipe.wait() == 0, "Invalid RPM payload")
        subprocess.run(["unsquashfs", "-no-progress", "-d", image, "-o", str(offset), args.appimage],
                       stdout=subprocess.DEVNULL, check=True)
        glibc_ceiling = tuple(int(v) for v in args.glibc.split("."))
        for root in (deb, rpm, image):
            exe = root / "usr/bin/obdvektor-portable"
            check(exe.is_file(), f"Missing executable in {root.name}")
            versions = subprocess.check_output(["readelf", "--version-info", exe], text=True)
            required = max(tuple(map(int, x.split("."))) for x in re.findall(r"GLIBC_(\d+\.\d+(?:\.\d+)?)", versions))
            check(required <= glibc_ceiling, f"{root.name} requires glibc {required}")
            for item in root.rglob("*"):
                if item.is_symlink() or not item.is_file():
                    continue
                with item.open("rb") as stream:
                    head = stream.read(20)
                if head[:4] == b"\x7fELF":
                    check(struct.unpack_from("<H", head, 18)[0] == machine, f"Foreign architecture in {item}")
            data = root / "usr/lib/OBDVektor Portable Prototype/data"
            for item in reference.rglob("*"):
                if item.is_file():
                    item_path = item.relative_to(reference)
                    check(checksum(data / item_path) == checksum(item), f"{root.name} has stale {item_path}")
            with sqlite3.connect((data / "code-descriptions.sqlite").as_uri() + "?immutable=1", uri=True) as db:
                check(db.execute("PRAGMA quick_check").fetchone() == ("ok",), "Fault database integrity")
            print(f"{root.name} {args.arch} verified, executable glibc {'.'.join(map(str, required))}")
        for name in ("libgtk-3.so.0", "libwebkit2gtk-4.1.so.0"):
            check((image / "usr/lib" / name).is_file(), f"Missing AppImage library {name}")
        check((image / "AppRun.wrapped").stat().st_mode & 0o005 == 0o005, "AppImage launcher permissions")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=["arm64", "x64"], required=True)
    parser.add_argument("--glibc", default="2.35")
    for option in ("deb", "rpm", "appimage", "workspace"):
        parser.add_argument("--" + option, type=Path, required=True)
    run(parser.parse_args())
