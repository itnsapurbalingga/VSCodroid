#!/usr/bin/env bash
set -euo pipefail

# Download pre-compiled Kotlin from the Termux APT repo.
# Places files in the toolchain_kotlin asset pack module for Play Asset Delivery.
#
# Kotlin's kotlinc links libc++_shared and libz, both already in the base APK
# at assets/usr/lib. Nothing here repeats them: an entry both the base module
# and a pack carry is a conflict bundletool refuses.
#
# Compatible with bash 3.2+ (macOS default).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_kotlin/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"

. "$SCRIPT_DIR/lib/termux-packages.sh"

REQUIRED_PACKAGES=(
    kotlin
    # Not a component that ships: it carries usr/share/LICENSES, the shared
    # licence texts kotlin's copyright symlink may point at. See
    # termux_copy_notices in scripts/lib/termux-packages.sh.
    termux-licenses
)

get_sonames() {
    case "$1" in
        # Kotlin/JVM ships jars, not a shared library; the launcher finds them
        # under $KOTLIN_HOME/lib.
        kotlin) echo "" ;;
        *)      echo "" ;;
    esac
}

LIB_PACKAGES=(kotlin)

echo "=== Downloading Kotlin Toolchain ==="
echo ""

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

termux_fetch_index
termux_resolve_packages resolved-kotlin.tsv "${REQUIRED_PACKAGES[@]}"
KOTLIN_VERSION="$(termux_pkg_version kotlin)"
echo "  Kotlin version: $KOTLIN_VERSION"

termux_download_packages "${REQUIRED_PACKAGES[@]}"
termux_extract_packages "${REQUIRED_PACKAGES[@]}"

PKG_USR="extracted/kotlin/data/data/com.termux/files/usr"

echo ""
echo "Placing Kotlin toolchain in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr/bin" "$PACK_ASSETS/usr/lib"

if [ ! -d "$PKG_USR/bin" ]; then
    echo "  ERROR: no bin directory in the kotlin package at $PKG_USR/bin" >&2
    exit 1
fi
for launcher in kotlinc kotlin; do
    if [ ! -f "$PKG_USR/opt/kotlin/bin/$launcher" ]; then
        echo "  ERROR: required Kotlin launcher missing: $PKG_USR/opt/kotlin/bin/$launcher" >&2
        exit 1
    fi
done
if [ ! -d "$PKG_USR/opt/kotlin" ]; then
    echo "  ERROR: no kotlin installation at $PKG_USR/opt/kotlin" >&2
    exit 1
fi
cp -RL "$PKG_USR/opt/kotlin" "$PACK_ASSETS/usr/lib/kotlin"
echo "  lib/kotlin/ (bin + lib + license)"

echo ""
echo "Placing shared libraries..."
for pkg in "${LIB_PACKAGES[@]}"; do
    sonames="$(get_sonames "$pkg")"
    [ -z "$sonames" ] && continue
    pkg_lib_dir="extracted/$pkg/data/data/com.termux/files/usr/lib"
    for soname in $sonames; do
        src=""
        if [ -f "$pkg_lib_dir/$soname" ] || [ -L "$pkg_lib_dir/$soname" ]; then
            src="$pkg_lib_dir/$soname"
        else
            base_soname="$(echo "$soname" | sed 's/\.so\..*/\.so/')"
            if [ "$base_soname" != "$soname" ] && ( [ -f "$pkg_lib_dir/$base_soname" ] || [ -L "$pkg_lib_dir/$base_soname" ] ); then
                src="$pkg_lib_dir/$base_soname"
            fi
        fi
        if [ -n "$src" ] && ( [ -f "$src" ] || [ -L "$src" ] ); then
            cp -L "$src" "$PACK_ASSETS/usr/lib/$soname"
            echo "  $soname ($(du -sh "$PACK_ASSETS/usr/lib/$soname" | cut -f1))"
        else
            echo "  ERROR: $soname not found in $pkg (looked in $pkg_lib_dir)" >&2
            exit 1
        fi
    done
done

echo ""
echo "Stripping unnecessary files..."
BEFORE_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
rm -rf "$PACK_ASSETS/usr/lib/kotlin/doc" 2>/dev/null || true
find "$PACK_ASSETS/usr" -type d -name "man" -exec rm -rf {} + 2>/dev/null || true
AFTER_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
echo "  Kotlin: ${BEFORE_SIZE}K -> ${AFTER_SIZE}K (saved $((BEFORE_SIZE - AFTER_SIZE))K)"

echo ""
echo "Pointing compiled-in default shells at /system/bin/sh..."
# kotlinc is a bash launcher using /data/data/com.termux/files/usr/bin/env
# bash, not the sh path the patcher rewrites; --check below still sweeps the
# whole pack for any file that names the Termux shell.

termux_copy_notices "$PACK_ASSETS/usr" "${REQUIRED_PACKAGES[@]}"

echo ""
echo "Writing toolchain_kotlin.json..."
BINARIES='['
SCRIPT_WRAPPERS='{'
FIRST_BIN=true
FIRST_SW=true
KOTLIN_BIN_DIR="usr/lib/kotlin/bin"
for cmd in "$PACK_ASSETS/$KOTLIN_BIN_DIR"/*; do
    [ -f "$cmd" ] || continue
    name="$(basename "$cmd")"
    [ "$FIRST_BIN" = true ] && FIRST_BIN=false || BINARIES+=','
    BINARIES+="\"$KOTLIN_BIN_DIR/$name\""
    if ! python3 -c "import sys; sys.exit(0 if open(sys.argv[1],'rb').read(4)==b'\x7fELF' else 1)" "$cmd" 2>/dev/null; then
        [ "$FIRST_SW" = true ] && FIRST_SW=false || SCRIPT_WRAPPERS+=','
        SCRIPT_WRAPPERS+="\"$name\":\"$KOTLIN_BIN_DIR/$name\""
    fi
done
BINARIES+=']'
SCRIPT_WRAPPERS+='}'

OWNED_PATHS="\"usr/share/doc/kotlin\""
cat > "$PACK_ASSETS/toolchain_kotlin.json" << EOF
{
    "name": "kotlin",
    "displayName": "Kotlin",
    "version": "$KOTLIN_VERSION",
    "binaries": $BINARIES,
    "env": {
        "KOTLIN_HOME": "\$FILESDIR/usr/lib/kotlin"
    },
    "pathDirs": ["usr/lib/kotlin/bin"],
    "installRoot": "usr/lib/kotlin",
    "ownedPaths": [$OWNED_PATHS],
    "libs": [],
    "scriptWrappers": {
        "interpreter": "kotlin",
        "scripts": $SCRIPT_WRAPPERS
    }
}
EOF
echo "  toolchain_kotlin.json written"

echo ""
echo "=== Verifying Kotlin binaries ==="
verify_failures=0
verify_checked=0
verify_object() {
    local out
    verify_checked=$((verify_checked + 1))
    if ! out=$(python3 "$SCRIPT_DIR/verify-android-elf.py" "$1" \
                   --lib-dir "$PACK_ASSETS/usr/lib" \
                   --lib-dir "$ROOT_DIR/android/app/src/main/assets/usr/lib" 2>&1); then
        echo "  FAILED  ${1#$PACK_ASSETS/}" >&2
        echo "$out" | grep -v '^  ok' | sed 's/^/     /' >&2 || true
        verify_failures=$((verify_failures + 1))
    fi
}
while IFS= read -r obj; do
    if [ "$(dd if="$obj" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; then
        verify_object "$obj"
    fi
done < <(find "$PACK_ASSETS/usr" -type f)

if [ "$verify_failures" -gt 0 ]; then
    echo "" >&2
    echo "  ERROR: $verify_failures of $verify_checked Kotlin binaries would fail to load on a device." >&2
    exit 1
fi
echo "  $verify_checked binaries verified: architecture, dependencies, 16 KB alignment"

echo ""
echo "=== Verifying no file in the pack names a shell it cannot reach ==="
python3 "$SCRIPT_DIR/patch-default-shell.py" --check "$PACK_ASSETS"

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
echo "=== Kotlin Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  kotlinc binary: $(du -sh "$PACK_ASSETS/usr/lib/kotlin/bin/kotlinc" 2>/dev/null | cut -f1)"
echo ""

echo "=== Kotlin download complete ==="
echo "Next: cd android && ./gradlew bundleDebug"
