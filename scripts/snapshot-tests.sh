#!/bin/bash
# Copies the tree to a scratch folder and runs tests there, so a run is not disturbed by edits
# another session makes meanwhile. Test files named after --without are left out of the copy.
#   scripts/snapshot-tests.sh /tmp/vector-snapshot [--without CANInterfaceTests.swift] [swift test arguments…]
set -euo pipefail
destination="${1:?usage: snapshot-tests.sh <scratch folder> [--without <test file>]… [swift test arguments…]}"
shift
project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$destination"
rsync -a --delete --exclude ".build" --exclude "build" --exclude "data" --exclude "__pycache__" "$project_dir/" "$destination/"
while [[ "${1:-}" == "--without" ]]; do
    find "$destination/Tests" -name "$2" -delete
    shift 2
done
cd "$destination"
swift test "$@"
