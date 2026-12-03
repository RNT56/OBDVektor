#!/bin/bash
# Builds and runs only the ApexCore tests. Useful while the app target is mid-change.
#   scripts/core-tests.sh                 # all core tests
#   scripts/core-tests.sh OBDbImportTests # one class
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
swift build --target ApexCoreTests
bundle="$(swift build --show-bin-path)/ApexCoreTests.xctest"
if [[ $# -gt 0 ]]; then
    xcrun xctest -XCTest "ApexCoreTests.$1" "$bundle"
else
    xcrun xctest "$bundle"
fi
