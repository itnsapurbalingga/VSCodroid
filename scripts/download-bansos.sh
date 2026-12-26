#!/usr/bin/env bash
set -euo pipefail

# Download bansos-router from its npm package and place it in the
# toolchain_bansos asset pack module for Play Asset Delivery.
#
# Upstream: https://github.com/ihsan-ramadhan/bansos-router
#
# bansos-router is an npm/Node.js package (TypeScript bundled by esbuild), not
# a standalone binary: its GitHub releases carry no downloadable assets, and the
# npm tarball contains the compiled `dist/cli/index.js` entry points. It needs
# Node.js (>= 22.5) at runtime, so it is listed on the manage screen, not the
# first-run picker. See ToolchainRegistry.kt on toolchain_bansos.
#
# Compatible with bash 3.2+ (macOS default).
#
# TODO before a release: pin BANSOS_VERSION and its sha256, and run this script
# once so package-toolchains.sh can accept the measured sizes (the
# estimatedSize/downloadSize in ToolchainRegistry.kt are placeholders).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_bansos/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"

BANSOS_VERSION="${BANSOS_VERSION:-0.6.5}"
BANSOS_TARBALL="bansos-router-${BANSOS_VERSION}.tgz"
BANSOS_URL="https://registry.npmjs.org/bansos-router/-/${BANSOS_TARBALL}"
BANSOS_SHA256="${BANSOS_SHA256:-TODO-sha256-of-the-tarball}"

echo "=== Downloading bansos-router Toolchain ==="
echo ""
echo "  version: $BANSOS_VERSION"

mkdir -p "$WORK_DIR" "$PACK_ASSETS"
cd "$WORK_DIR"

if [ ! -f "$BANSOS_TARBALL" ] || [ "$BANSOS_SHA256" = "TODO-sha256-of-the-tarball" ]; then
    echo "  Downloading $BANSOS_URL ..."
    if command -v curl > /dev/null 2>&1; then
        curl -fsSL -o "$BANSOS_TARBALL.part" "$BANSOS_URL"
    else
        wget -q -O "$BANSOS_TARBALL.part" "$BANSOS_URL"
    fi
    mv "$BANSOS_TARBALL.part" "$BANSOS_TARBALL"
fi

if [ "$BANSOS_SHA256" != "TODO-sha256-of-the-tarball" ]; then
    echo "  Verifying sha256 ..."
    actual="$(sha256sum "$BANSOS_TARBALL" | cut -d' ' -f1)"
    if [ "$actual" != "$BANSOS_SHA256" ]; then
        echo "  ERROR: sha256 mismatch for $BANSOS_TARBALL" >&2
        echo "         expected: $BANSOS_SHA256" >&2
        echo "         got:      $actual" >&2
        exit 1
    fi
else
    echo "  WARNING: BANSOS_SHA256 not set, skipping checksum verification"
fi

echo ""
echo "Placing bansos-router in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr/bin"

# The npm tarball is a gzipped tar; extract to a temp dir and copy the
# compiled CLI entry point into usr/bin/ under a stable name.
TMP_TAR="$(mktemp -d)"
trap 'rm -rf "$TMP_TAR"' EXIT
tar -xzf "$BANSOS_TARBALL" -C "$TMP_TAR"
# package/dist/cli/index.js is the bundled ESM entry point (both `bansos` and
# `bansosd` bins point here).
CLI_SRC="$TMP_TAR/package/dist/cli/index.js"
if [ ! -f "$CLI_SRC" ]; then
    echo "  ERROR: $CLI_SRC not found in tarball; tarball layout may have changed" >&2
    exit 1
fi
cp -L "$CLI_SRC" "$PACK_ASSETS/usr/bin/bansos-router"
chmod +x "$PACK_ASSETS/usr/bin/bansos-router"
echo "  usr/bin/bansos-router"

mkdir -p "$PACK_ASSETS/usr/share/doc/bansos-router"
cp -L "$TMP_TAR/package/LICENSE" "$PACK_ASSETS/usr/share/doc/bansos-router/LICENSE"
cp -L "$TMP_TAR/package/THIRD-PARTY-NOTICES" "$PACK_ASSETS/usr/share/doc/bansos-router/THIRD-PARTY-NOTICES"
echo "  usr/share/doc/bansos-router/LICENSE"

echo ""
echo "Writing toolchain_bansos.json..."
python3 -I - "$PACK_ASSETS" "$BANSOS_VERSION" <<'PYEOF'
import json, os, sys
pack, version = sys.argv[1], sys.argv[2]
manifest = {
    "name": "bansos",
    "displayName": "bansos-router",
    "version": version,
    "preloadOnly": True,
    "binaries": ["usr/bin/bansos-router"],
    "symlinks": {},
    "env": {},
    "pathDirs": ["usr/bin"],
    "launchers": {},
    "libs": [],
    "ownedPaths": ["usr/bin/bansos-router", "usr/share/doc/bansos-router"],
}
with open(os.path.join(pack, "toolchain_bansos.json"), "w") as f:
    json.dump(manifest, f, indent=4)
    f.write("\n")
print("  toolchain_bansos.json written: 1 binaries, 0 libs, 1 owned path")
PYEOF

echo ""
echo "=== Verifying nothing here is also in the base APK ==="
BASE_USR="$ROOT_DIR/android/app/src/main/assets/usr"
overlap=0
if [ -d "$BASE_USR" ]; then
    while IFS= read -r rel; do
        if [ -e "$BASE_USR/${rel#usr/}" ]; then
            echo "  ERROR: $rel is also shipped by the base APK" >&2
            overlap=$((overlap + 1))
        fi
    done < <(cd "$PACK_ASSETS" && find usr -type f)
    if [ "$overlap" -gt 0 ]; then exit 1; fi
    echo "  none"
else
    echo "  skipped: $BASE_USR is absent"
fi

echo ""
echo "=== Verifying the pack carries no symbolic link ==="
link_count=$(find "$PACK_ASSETS" -type l | wc -l | tr -d ' ')
if [ "$link_count" -ne 0 ]; then
    echo "  ERROR: $link_count symbolic link(s) in the pack:" >&2
    find "$PACK_ASSETS" -type l | sed "s|^$PACK_ASSETS/|     |" >&2
    exit 1
fi
echo "  none"

echo ""
echo "=== bansos-router Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  files: $(find "$PACK_ASSETS/usr" -type f | wc -l | tr -d ' ')"
echo "  du -sk usr/: $(du -sk "$PACK_ASSETS/usr" | cut -f1) KiB"
echo ""
echo "=== bansos-router download complete ==="
echo "Next: ./scripts/package-toolchains.sh bansos   (then cd android && ./gradlew bundleDebug)"
