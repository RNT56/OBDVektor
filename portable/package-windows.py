#!/usr/bin/env python3
"""Build a per-user EXE or per-machine MSI for Windows x64 from a compiled Portable workspace."""
import argparse
import hashlib
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
LOADER_SHA256 = "8427b1fc58ec707813e5c0a51eb5d69397bb333250a7b891be4d3b123f1e0f1c"
NAME = "OBDVektor-Portable-1.0.0-Windows-Prototype-x64-Setup.exe"


def require_x64(path):
    with path.open("rb") as stream:
        header = stream.read(64)
        if len(header) == 64 and header[:2] == b"MZ":
            stream.seek(struct.unpack_from("<I", header, 60)[0])
            if stream.read(6) == b"PE\x00\x00\x64\x86":
                return
    raise ValueError(f"Expected a Windows x64 executable or DLL: {path}")


def build_msi(tree, payload):
    namespace = "http://schemas.microsoft.com/wix/2006/wi"
    ET.register_namespace("", namespace)
    def tag(name):
        return "{" + namespace + "}" + name
    template = ET.parse(ROOT / "portable/windows.wxs")
    directories = {d.get("Id"): d for d in template.iter(tag("Directory"))}
    feature = template.find(".//" + tag("Feature"))
    locations = {".": "INSTALLDIR", "data": "DATADIR", "data/Legal": "LEGALDIR"}
    for index, file in enumerate(sorted(f for f in payload.rglob("*") if f.is_file())):
        path = file.relative_to(payload)
        destination = "OBDVektorPortable.exe" if path.name == "obdium.exe" else path.name
        identity = str(uuid.uuid5(uuid.NAMESPACE_URL, "org.obdvektor.portable/windows/" + str(path)))
        component_id = "Component_" + str(index)
        directory = directories[locations[path.parent.as_posix()]]
        component = ET.SubElement(directory, tag("Component"), Id=component_id, Guid=identity, Win64="yes")
        entry = ET.SubElement(component, tag("File"), Id="File_" + str(index), Name=destination,
                              Source="payload/" + path.as_posix(), KeyPath="yes")
        if path.name == "obdium.exe":
            ET.SubElement(entry, tag("Shortcut"), Id="PortableShortcut", Directory="ProgramMenuFolder",
                          Name="OBDVektor Portable Prototype", Advertise="yes", WorkingDirectory="INSTALLDIR")
        ET.SubElement(feature, tag("ComponentRef"), Id=component_id)
    template.write(tree / "installer.wxs", encoding="utf-8", xml_declaration=True)
    subprocess.run(["wixl", "-a", "x64", "-o", "portable.msi", "installer.wxs"], cwd=tree, check=True)
    return tree / "portable.msi"


def package(executable, loader, workspace, output):
    if output.exists():
        raise FileExistsError(f"Choose a new installer destination. {output} exists.")
    require_x64(executable)
    require_x64(loader)
    if hashlib.sha256(loader.read_bytes()).hexdigest() != LOADER_SHA256:
        raise ValueError("The loader differs from the Microsoft WebView2 SDK version paired with these notices.")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        tree = Path(stage)
        payload = tree / "payload"
        data = payload / "data"
        source = workspace / "backend/data"
        data.mkdir(parents=True)
        shutil.copyfile(executable, payload / "obdium.exe")
        shutil.copyfile(loader, payload / "WebView2Loader.dll")
        for name in ("code-descriptions.sqlite", "model-pids.sqlite", "requests.json", "vpic.sqlite.xz"):
            shutil.copyfile(source / name, data / name)
        shutil.copytree(source / "Legal", data / "Legal")
        for name in ("WebView2-SDK.txt", "WebView2-NOTICE.txt"):
            shutil.copyfile(ROOT / "LICENSES" / name, data / "Legal" / name)
        if output.suffix.lower() == ".msi":
            result = build_msi(tree, payload)
        elif output.suffix.lower() == ".exe":
            shutil.copyfile(ROOT / "portable/windows.nsi", tree / "windows.nsi")
            subprocess.run(["makensis", "-V2", "windows.nsi"], cwd=tree, check=True)
            result = tree / NAME
        else:
            raise ValueError("Choose a .msi or .exe installer filename.")
        result.rename(output)
    print(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--executable", type=Path, required=True)
    parser.add_argument("--loader", type=Path, help="Defaults to WebView2Loader.dll beside the executable")
    parser.add_argument("--workspace", type=Path, required=True, help="Directory created by prepare.py")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    package(args.executable, args.loader or args.executable.with_name("WebView2Loader.dll"),
            args.workspace, args.output)
