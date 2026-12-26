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

REQUIRED_PACKAGES=(powershell)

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
mkdir -p "$PACK_ASSETS/usr/bin" "$PACK_ASSETS/usr/lib"

POWERSHELL_USR="extracted/powershell/data/data/com.termux/files/usr"

require() {
    if [ ! -e "$1" ]; then
        echo "  ERROR: $1 is not in the package; Termux moved something this" >&2
        echo "         script places by name." >&2
        exit 1
    fi
}

if [ ! -d "$POWERSHELL_USR/bin" ]; then
    echo "  ERROR: no bin directory in the powershell package at $POWERSHELL_USR/bin" >&2
    exit 1
fi
for src in "$POWERSHELL_USR/bin"/*; do
    [ -f "$src" ] || [ -L "$src" ] || continue
    cp -L "$src" "$PACK_ASSETS/usr/bin/$(basename "$src")"
    echo "  bin/$(basename "$src")"
done

echo ""
echo "Placing shared libraries..."
for pkg in "${LIB_PACKAGES[@]}"; do
    pkg_lib_dir="$(pkg_usr "$pkg")/lib"
    for soname in $(get_sonames "$pkg"); do
        if [ -f "$pkg_lib_dir/$soname" ] || [ -L "$pkg_lib_dir/$soname" ]; then
            cp -L "$pkg_lib_dir/$soname" "$PACK_ASSETS/usr/lib/$soname"
            echo "  $soname ($(du -sh "$PACK_ASSETS/usr/lib/$soname" | cut -f1))"
        else
            echo "  ERROR: $soname not found in $pkg (looked in $pkg_lib_dir)" >&2
            exit 1
        fi
    done
done

if [ -d "$POWERSHELL_USR/include" ]; then
    echo ""
    echo "Placing headers..."
    cp -RL "$POWERSHELL_USR/include/." "$PACK_ASSETS/usr/include/"
    echo "  include/ ($(find "$PACK_ASSETS/usr/include" -type f | wc -l | tr -d ' ') files)"
fi

echo ""
echo "Writing toolchain_powershell.json..."
python3 -I - "$PACK_ASSETS" "$POWERSHELL_VERSION" <<'PYEOF'
import json, os, sys
pack, version = sys.argv[1], sys.argv[2]
usr = os.path.join(pack, "usr")

def files(sub):
    root = os.path.join(usr, sub)
    if not os.path.isdir(root):
        return []
    return sorted(f for f in os.listdir(root) if os.path.isfile(os.path.join(root, f)))

binaries = ["usr/bin/" + f for f in files("bin")]
libs = [f for f in os.listdir(os.path.join(usr, "lib")) if ".so" in f] \
    if os.path.isdir(os.path.join(usr, "lib")) else []
owned = ["usr/lib"]
for sub in ("usr/include", "usr/share/doc"):
    if os.path.isdir(os.path.join(pack, sub)):
        owned += [sub + "/" + e for e in sorted(os.listdir(os.path.join(pack, sub)))]

symlinks = {"pwsh": "usr/bin/pwsh"}
manifest = {
    "name": "powershell",
    "displayName": "PowerShell",
    "version": version,
    "preloadOnly": True,
    "binaries": binaries,
    "symlinks": symlinks,
    "env": {},
    "pathDirs": ["usr/bin"],
    "launchers": {},
    "libs": libs,
    "ownedPaths": owned,
}
with open(os.path.join(pack, "toolchain_powershell.json"), "w") as f:
    json.dump(manifest, f, indent=4)
    f.write("\n")
print("  toolchain_powershell.json written: %d binaries, %d libs, %d owned paths"
      % (len(binaries), len(libs), len(owned)))
PYEOF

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
