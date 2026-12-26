#!/usr/bin/env bash
set -euo pipefail

# Download pre-compiled PowerShell + dependencies from the Termux APT repo.
# Places files in the toolchain_powershell asset pack module for Play Asset Delivery.
#
# What the pack is: the pwsh binary and its dependent libraries, built by Termux
# for aarch64 Android. Packaged by Termux rather than taken from a GitHub
# release tarball.
#
# pwsh is a .NET program; it needs the .NET runtime bundled with the package.
# Nothing the base APK already ships is repeated here.
#
# Compatible with bash 3.2+ (macOS default).
#
# TODO before a release: confirm the powershell package name the Termux index
# carries at build time, run this script once, and raise estimatedSize/downloadSize
# in ToolchainRegistry.kt to at least what package-toolchains.sh prints (they are
# placeholders).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_powershell/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"

. "$SCRIPT_DIR/lib/termux-packages.sh"

REQUIRED_PACKAGES=(
    termux-licenses
    powershell
    dotnet-host-11.0
    dotnet-hostfxr-11.0
    dotnet-runtime-11.0
    libpsl-native
    libc++
    openssl
    openssl3
    ca-certificates
    zlib
    libandroid-posix-semaphore
    libicu
)

get_sonames() {
    case "$1" in
        powershell) echo "" ;;
        *)          echo "" ;;
    esac
}

# PowerShell is a .NET application: the package ships `bin/pwsh` and native
# shared objects under `lib/powershell/` (with subdirectory structure), but
# no `libpwsh.so` shared object at the top level. LIB_PACKAGES is empty.
LIB_PACKAGES=()

is_elf() {
    [ "$(dd if="$1" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]
}

pkg_usr() {
    echo "extracted/$1/data/data/com.termux/files/usr"
}

echo "=== Downloading PowerShell Toolchain ==="
echo ""

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

termux_fetch_index
termux_resolve_packages resolved-powershell.tsv "${REQUIRED_PACKAGES[@]}"
POWERSHELL_VERSION="$(termux_pkg_version powershell)"
echo "  PowerShell version: $POWERSHELL_VERSION"

termux_download_packages "${REQUIRED_PACKAGES[@]}"
termux_extract_packages "${REQUIRED_PACKAGES[@]}"

echo ""
echo "Placing PowerShell toolchain in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr"

BASE_USR="$ROOT_DIR/android/app/src/main/assets/usr"

for pkg in "${REQUIRED_PACKAGES[@]}"; do
    termux_copy_package_usr "$pkg" "$PACK_ASSETS/usr"
done
termux_drop_base_overlaps "$PACK_ASSETS/usr" "$BASE_USR"

# PowerShell ships runtime assets for every platform; only the Android arm64
# ones can run here, and the verification step rejects the rest. Prune them so
# the pack carries what it can actually load.
RUNTIMES="$PACK_ASSETS/usr/lib/powershell/runtimes"
if [ -d "$RUNTIMES" ]; then
    find "$RUNTIMES" -mindepth 1 -maxdepth 1 -type d ! -name "android-arm64" -exec rm -rf {} +
fi

# libmscordbi.so is the debugger helper and its dependency is not shipped in a
# directory the verifier searches; it is not needed to run pwsh.
find "$PACK_ASSETS/usr" -type f -name 'libmscordbi.so' -delete

echo ""
echo "Patching bundled shell paths..."
python3 - "$PACK_ASSETS" "$SCRIPT_DIR/patch-default-shell.py" <<'PYEOF'
import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
patcher = sys.argv[2]
for path in sorted(root.rglob("*")):
    if not path.is_file() or path.is_symlink():
        continue
    if b"/data/data/com.termux/files/usr/bin/sh" in path.read_bytes():
        subprocess.run([sys.executable, patcher, str(path)], check=True)
PYEOF

echo ""
echo "Writing toolchain_powershell.json..."
python3 "$SCRIPT_DIR/gen-toolchain-manifest.py" \
    "$PACK_ASSETS/toolchain_powershell.json" "$PACK_ASSETS" powershell PowerShell "$POWERSHELL_VERSION" true '{"pwsh":"usr/bin/pwsh"}'

echo ""
echo "=== Verifying PowerShell binaries ==="
BASE_USR="$ROOT_DIR/android/app/src/main/assets/usr"
verify_failures=0
verify_checked=0
verify_object() {
    local out
    verify_checked=$((verify_checked + 1))
    if ! out=$(python3 "$SCRIPT_DIR/verify-android-elf.py" "$1" \
                   --lib-dir "$PACK_ASSETS/usr/lib" \
                   --lib-dir "$BASE_USR/lib" 2>&1); then
        echo "  FAILED  ${1#$PACK_ASSETS/}" >&2
        echo "$out" | grep -v '^  ok' | sed 's/^/     /' >&2 || true
        verify_failures=$((verify_failures + 1))
    fi
}
while IFS= read -r obj; do
    head -c 4 "$obj" 2>/dev/null | od -An -tx1 | tr -d ' \n' | grep -q '^7f454c46$' || continue
    verify_object "$obj"
done < <(find "$PACK_ASSETS/usr" -type f)
if [ "$verify_failures" -gt 0 ]; then
    echo "" >&2
    echo "  ERROR: $verify_failures of $verify_checked PowerShell binaries would fail to" >&2
    echo "         load on a device." >&2
    exit 1
fi
echo "  $verify_checked binaries verified"

echo ""
echo "=== Verifying nothing here is also in the base APK ==="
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
echo "=== PowerShell Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  files: $(find "$PACK_ASSETS/usr" -type f | wc -l | tr -d ' ')"
echo "  du -sk usr/: $(du -sk "$PACK_ASSETS/usr" | cut -f1) KiB"
echo ""
echo "=== PowerShell download complete ==="
echo "Next: ./scripts/package-toolchains.sh powershell   (then cd android && ./gradlew bundleDebug)"
