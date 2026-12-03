#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/build"
stage="$(mktemp -d "$root/build/.portable-source.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
python3 "$root/portable/prepare.py" --output "$stage/workspace"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/build/portable-target}"
(
    cd "$stage/workspace/backend"
    for architecture in aarch64-apple-darwin x86_64-apple-darwin; do
        if [[ ! -d "$(rustc --print target-libdir --target "$architecture")" ]]; then
            echo "Install the Mac target with rustup target add $architecture" >&2
            exit 1
        fi
    done
    cargo test --locked
    if [[ -z "${CARGO_ENCODED_RUSTFLAGS:-}${RUSTFLAGS:-}" ]]; then
        # Keep local paths out of diagnostic strings compiled into the published binary.
        export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=/builder"$'\x1f'"--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"$'\x1f'"--remap-path-prefix=$root=/src/OBDVektor"$'\x1f'"--remap-path-prefix=$CARGO_TARGET_DIR=/target"
    fi
    cargo tauri build --target universal-apple-darwin --bundles app -- --locked
)
portable="$CARGO_TARGET_DIR/universal-apple-darwin/release/bundle/macos/OBDVektor Portable.app"
codesign --force --options runtime --timestamp=none --sign - "$portable"
codesign --verify --deep --strict "$portable"
ditto "$portable" "$root/build/OBDVektor Portable.app"
codesign --verify --deep --strict "$root/build/OBDVektor Portable.app"
