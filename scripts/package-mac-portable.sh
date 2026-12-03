#!/bin/bash
set -euo pipefail
app="${1:?Pass the signed OBDVektor Portable.app}"
output="${2:?Pass a staging directory}"
short_version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
name="OBDVektor-Portable-$short_version-macOS-universal"
mkdir -p "$output"
stage="$(mktemp -d "$output/.portable-mac.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/disk"
ditto --norsrc --noextattr --noqtn "$app" "$stage/disk/OBDVektor Portable.app"
codesign --verify --deep --strict "$stage/disk/OBDVektor Portable.app"
architectures="$(lipo -archs "$stage/disk/OBDVektor Portable.app/Contents/MacOS/obdium")"
for required in arm64 x86_64; do
    [[ " $architectures " == *" $required "* ]] || { echo "Missing Mac architecture $required" >&2; exit 1; }
done
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$stage/disk/OBDVektor Portable.app" "$stage/$name.zip"
COPYFILE_DISABLE=1 tar --no-xattrs --no-acls --no-fflags -czf "$stage/$name.app.tar.gz" -C "$stage/disk" "OBDVektor Portable.app"
ln -s /Applications "$stage/disk/Applications"
hdiutil create -quiet -volname 'OBDVektor Portable' -srcfolder "$stage/disk" -fs HFS+ -format UDZO "$stage/$name.dmg"
hdiutil verify -quiet "$stage/$name.dmg"
unzip -tq "$stage/$name.zip" >/dev/null
tar -tzf "$stage/$name.app.tar.gz" >/dev/null
mv "$stage/$name.zip" "$stage/$name.app.tar.gz" "$stage/$name.dmg" "$output/"
