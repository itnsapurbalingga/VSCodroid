#!/usr/bin/env bash
set -euo pipefail

# Download pre-compiled Go from the Termux APT repo.
# Places files in the toolchain_go asset pack module for Play Asset Delivery.
#
# Go's toolchain (go, gofmt, go vet) links libc++_shared and libz, both already
# in the base APK at assets/usr/lib. Nothing here repeats them: an entry the
# base module and a pack both carry is a conflict bundletool refuses.
#
# Compatible with bash 3.2+ (macOS default).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_go/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"

. "$SCRIPT_DIR/lib/termux-packages.sh"

REQUIRED_PACKAGES=(
    golang
    # Not a component that ships: it carries usr/share/LICENSES, the shared
    # licence texts golang's copyright symlink may point at. See
    # termux_copy_notices in scripts/lib/termux-packages.sh.
    termux-licenses
)

get_sonames() {
    case "$1" in
        # Go is statically linked: the toolchain ships no libgo.so, and the
        # runtime's libc++_shared/libz come from the base APK. Requiring a
        # soname the package does not carry made the placement step fail.
        golang) echo "" ;;
        *)      echo "" ;;
    esac
}

LIB_PACKAGES=(golang)

echo "=== Downloading Go Toolchain ==="
echo ""

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

termux_fetch_index
termux_resolve_packages resolved-go.tsv "${REQUIRED_PACKAGES[@]}"
GO_VERSION="$(termux_pkg_version golang)"
echo "  Go version: $GO_VERSION"

termux_download_packages "${REQUIRED_PACKAGES[@]}"
termux_extract_packages "${REQUIRED_PACKAGES[@]}"

PKG_USR="extracted/golang/data/data/com.termux/files/usr"

echo ""
echo "Placing Go toolchain in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr/bin" "$PACK_ASSETS/usr/lib"

if [ ! -d "$PKG_USR/bin" ]; then
    echo "  ERROR: no bin directory in the golang package at $PKG_USR/bin" >&2
    exit 1
fi
for launcher in go gofmt; do
    if [ ! -f "$PKG_USR/bin/$launcher" ]; then
        echo "  ERROR: required Go launcher missing: $PKG_USR/bin/$launcher" >&2
        exit 1
    fi
done
for src in "$PKG_USR/bin"/*; do
    [ -f "$src" ] || [ -L "$src" ] || continue
    cp -L "$src" "$PACK_ASSETS/usr/bin/$(basename "$src")"
    echo "  bin/$(basename "$src"])"
done

if [ -d "$PKG_USR/lib/go" ]; then
    cp -RL "$PKG_USR/lib/go" "$PACK_ASSETS/usr/lib/go"
    echo "  lib/go/"
fi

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
rm -rf "$PACK_ASSETS/usr/lib/go/doc" 2>/dev/null || true
find "$PACK_ASSETS/usr" -type d -name "man" -exec rm -rf {} + 2>/dev/null || true
AFTER_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
echo "  Go: ${BEFORE_SIZE}K -> ${AFTER_SIZE}K (saved $((BEFORE_SIZE - AFTER_SIZE))K)"

echo ""
echo "Pointing compiled-in default shells at /system/bin/sh..."
# The toolchain binaries are static and name no shell, but its misc/ scripts
# still carry Termux shebangs; sweep the pack so none ships unreachable.
while IFS= read -r -d '' f; do
    python3 "$SCRIPT_DIR/patch-default-shell.py" "$f" || exit 1
done < <(grep -rlZ --binary-files=text '/data/data/com.termux/files/usr/bin/sh' "$PACK_ASSETS" 2>/dev/null)

termux_copy_notices "$PACK_ASSETS/usr" "${REQUIRED_PACKAGES[@]}"

echo ""
echo "Writing toolchain_go.json..."
BINARIES='['
SCRIPT_WRAPPERS='{'
FIRST_BIN=true
FIRST_SW=true
for cmd in "$PACK_ASSETS/usr/bin"/*; do
    [ -f "$cmd" ] || continue
    name="$(basename "$cmd")"
    [ "$FIRST_BIN" = true ] && FIRST_BIN=false || BINARIES+=','
    BINARIES+="\"usr/bin/$name\""
    if ! python3 -c "import sys; sys.exit(0 if open(sys.argv[1],'rb').read(4)==b'\x7fELF' else 1)" "$cmd" 2>/dev/null; then
        [ "$FIRST_SW" = true ] && FIRST_SW=false || SCRIPT_WRAPPERS+=','
        SCRIPT_WRAPPERS+="\"$name\":\"usr/bin/$name\""
    fi
done
BINARIES+=']'
SCRIPT_WRAPPERS+='}'

OWNED_PATHS="\"usr/share/doc/golang\""
cat > "$PACK_ASSETS/toolchain_go.json" << EOF
{
    "name": "go",
    "displayName": "Go",
    "version": "$GO_VERSION",
    "binaries": $BINARIES,
    "env": {
        "GOPATH": "\$HOME/go",
        "GOROOT": "\$FILESDIR/usr/lib/go"
    },
    "pathDirs": ["usr/bin"],
    "installRoot": "usr/lib/go",
    "ownedPaths": [$OWNED_PATHS],
    "libs": [],
    "scriptWrappers": {
        "interpreter": "go",
        "scripts": $SCRIPT_WRAPPERS
    }
}
EOF
echo "  toolchain_go.json written"

echo ""
echo "=== Verifying Go binaries ==="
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
    # .syso files are object archives for other build targets, not loadable
    # ELF images; checking them as device binaries rejects valid cross-target
    # objects (wrong e_machine, no 16 KB alignment).
    case "$obj" in
        *.syso) continue ;;
    esac
    if [ "$(dd if="$obj" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; then
        verify_object "$obj"
    fi
done < <(find "$PACK_ASSETS/usr" -type f)

if [ "$verify_failures" -gt 0 ]; then
    echo "" >&2
    echo "  ERROR: $verify_failures of $verify_checked Go binaries would fail to load on a device." >&2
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
echo "=== Go Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  go binary: $(du -sh "$PACK_ASSETS/usr/bin/go" 2>/dev/null | cut -f1)"
echo ""

echo "=== Go download complete ==="
echo "Next: cd android && ./gradlew bundleDebug"
