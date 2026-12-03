#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
configuration="${1:-release}"
if [[ "$configuration" != "release" && "$configuration" != "debug" ]]; then
    printf 'Usage: %s [release|debug]\n' "$0" >&2
    exit 2
fi

cd "$project_dir"
scratch_path="${OBDVEKTOR_BUILD_DIRECTORY:-${VECTOR_BUILD_DIRECTORY:-$project_dir/.build}}"
mkdir -p "$scratch_path/module-cache" build
export CLANG_MODULE_CACHE_PATH="$scratch_path/module-cache"
build_options=(--jobs 2 --configuration "$configuration" --scratch-path "$scratch_path")
if [[ "$configuration" == "release" ]]; then
    build_options+=(--arch arm64 --arch x86_64)
fi
python3 "$project_dir/scripts/release-materials.py"
swift build "${build_options[@]}"
# SwiftPM publishes the selected product directory after a successful build.
# Resolving it locally keeps packaging independent of other SwiftPM invocations.
binary_dir="$scratch_path/$configuration"
if [[ ! -x "$binary_dir/OBDVektor" || ! -x "$binary_dir/OBDVektorAgentBridge" ]]; then
    binary_dir="$(swift build "${build_options[@]}" --show-bin-path)"
fi
binary_dir="$(cd "$binary_dir" && pwd -P)"
stage="$(mktemp -d "$project_dir/build/.obdvektor-package.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app_dir="$stage/OBDVektor.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Helpers"
cp "$binary_dir/OBDVektor" "$app_dir/Contents/MacOS/OBDVektor"
cp "$binary_dir/OBDVektorAgentBridge" "$app_dir/Contents/Helpers/OBDVektorAgentBridge"
if [[ "$configuration" == "release" ]]; then
    # Source-level debug symbols carry local checkout paths and belong in developer builds.
    xcrun strip -S -x "$app_dir/Contents/MacOS/OBDVektor" "$app_dir/Contents/Helpers/OBDVektorAgentBridge"
    portable_app="${OBDVEKTOR_PORTABLE_APP:-}"
    if [[ -z "$portable_app" ]]; then
        "$project_dir/scripts/build-portable-mac.sh"
        portable_app="$project_dir/build/OBDVektor Portable.app"
    fi
    ditto "$portable_app" "$app_dir/Contents/Helpers/OBDVektor Portable.app"
fi
lipo -archs "$app_dir/Contents/MacOS/OBDVektor"
cp "$project_dir/packaging/Info.plist" "$app_dir/Contents/Info.plist"
for language in de en; do
    mkdir -p "$app_dir/Contents/Resources/$language.lproj"
    cp "$project_dir/packaging/$language.lproj/InfoPlist.strings" "$app_dir/Contents/Resources/$language.lproj/InfoPlist.strings"
done
printf 'APPL????' > "$app_dir/Contents/PkgInfo"

# SwiftPM resolves executable resources beside the executable, then via Bundle.main.
# Carry its resource bundles into Resources for a self-contained macOS application.
for bundle in OBDVektor_ApexCore.bundle OBDVektor_ApexApp.bundle; do
    ditto "$binary_dir/$bundle" "$app_dir/Contents/Resources/$bundle"
done

legal_dir="$app_dir/Contents/Resources/Legal"
mkdir -p "$legal_dir/LICENSES"
cp LICENSE THIRD_PARTY_NOTICES.md "$legal_dir/"
cp LICENSES/*.txt LICENSES/*.md LICENSES/*.tsv LICENSES/credits*.html "$legal_dir/LICENSES/"
for notice in Sources/ApexCore/Resources/OBDb-NOTICE.txt Sources/ApexCore/Resources/VehicleCatalog.sources.json \
              Sources/ApexApp/Resources/VehicleFamilyPhotos.json Sources/ApexApp/Resources/vehicle-artwork-provenance.json \
              data/vehicle-catalog/README.md; do
    mkdir -p "$legal_dir/$(dirname "$notice")"
    cp "$notice" "$legal_dir/$notice"
done
swift "$project_dir/scripts/make-icon.swift" "$project_dir/build/OBDVektor.iconset"
iconutil --convert icns "$project_dir/build/OBDVektor.iconset" --output "$app_dir/Contents/Resources/OBDVektor.icns"
plutil -lint "$app_dir/Contents/Info.plist"
if command -v codesign >/dev/null 2>&1; then
    if [[ -d "$app_dir/Contents/Helpers/OBDVektor Portable.app" ]]; then
        codesign --force --options runtime --timestamp=none --sign - "$app_dir/Contents/Helpers/OBDVektor Portable.app"
    fi
    codesign --force --options runtime --timestamp=none --sign - "$app_dir/Contents/Helpers/OBDVektorAgentBridge"
    codesign --force --options runtime --timestamp=none --sign - "$app_dir"
    codesign --verify --deep --strict "$app_dir"
fi
if [[ "$configuration" == "release" ]]; then
    python3 "$project_dir/scripts/verify-app.py" "$app_dir" --universal
    version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
    archive_name="OBDVektor-$version-macOS.zip"
    ditto -c -k --norsrc --noextattr --noqtn --keepParent "$app_dir" "$stage/$archive_name"
    unzip -tq "$stage/$archive_name" >/dev/null
    disk_name="OBDVektor-$version-macOS.dmg"
    mkdir "$stage/disk"
    ditto --norsrc --noextattr --noqtn "$app_dir" "$stage/disk/OBDVektor.app"
    ln -s /Applications "$stage/disk/Applications"
    hdiutil create -quiet -volname OBDVektor -srcfolder "$stage/disk" -fs HFS+ -format UDZO "$stage/$disk_name"
    hdiutil verify -quiet "$stage/$disk_name"
    source_name="OBDVektor-$version-source.tar.gz"
    python3 scripts/release-materials.py --archive "$stage/$source_name" --version "$version"
    (cd "$stage" && shasum -a 256 "$archive_name" "$disk_name" "$source_name" > SHA256SUMS)

else
    python3 "$project_dir/scripts/verify-app.py" "$app_dir"
fi

publish_directory() {
    if [[ ! -e "$2" ]]; then
        mv "$1" "$2"
        return
    fi
    # Darwin can atomically exchange complete directories on the same filesystem.
    python3 - "$1" "$2" <<'PYTHON'
import ctypes
import os
import sys
libc = ctypes.CDLL(None, use_errno=True)
exchange = libc.renamex_np
exchange.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
exchange.restype = ctypes.c_int
if exchange(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 0x00000002) != 0:
    code = ctypes.get_errno()
    raise OSError(code, os.strerror(code))
PYTHON
}

destination="$project_dir/build/OBDVektor.app"
publish_directory "$app_dir" "$destination"
if [[ "$configuration" == "release" ]]; then
    mkdir -p "$stage/release" "$project_dir/build/release"
    mv "$stage/$archive_name" "$stage/$disk_name" "$stage/$source_name" "$stage/SHA256SUMS" "$stage/release/"
    publish_directory "$stage/release" "$project_dir/build/release/$version"
fi
printf '\nBuilt %s\n' "$destination"
