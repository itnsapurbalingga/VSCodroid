#!/usr/bin/env bash
set -euo pipefail

# Download pre-compiled Perl from the Termux APT repo.
# Places files in the toolchain_perl asset pack module for Play Asset Delivery.
#
# Perl links libc++_shared, libz and libiconv, all already in the base APK at
# assets/usr/lib. Nothing here repeats them: an entry both the base module and
# a pack carry is a conflict bundletool refuses.
#
# Compatible with bash 3.2+ (macOS default).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_perl/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"

. "$SCRIPT_DIR/lib/termux-packages.sh"

REQUIRED_PACKAGES=(
    perl
    # Not a component that ships: it carries usr/share/LICENSES, the shared
    # licence texts perl's copyright symlink may point at. See
    # termux_copy_notices in scripts/lib/termux-packages.sh.
    termux-licenses
)

get_sonames() {
    case "$1" in
        perl) echo "libperl.so" ;;
        *)    echo "" ;;
    esac
}

LIB_PACKAGES=(perl)

echo "=== Downloading Perl Toolchain ==="
echo ""

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

termux_fetch_index
termux_resolve_packages resolved-perl.tsv "${REQUIRED_PACKAGES[@]}"
PERL_VERSION="$(termux_pkg_version perl)"
echo "  Perl version: $PERL_VERSION"

termux_download_packages "${REQUIRED_PACKAGES[@]}"
termux_extract_packages "${REQUIRED_PACKAGES[@]}"

PKG_USR="extracted/perl/data/data/com.termux/files/usr"

echo ""
echo "Placing Perl toolchain in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr/bin" "$PACK_ASSETS/usr/lib"

if [ ! -d "$PKG_USR/bin" ]; then
    echo "  ERROR: no bin directory in the perl package at $PKG_USR/bin" >&2
    exit 1
fi
if [ ! -f "$PKG_USR/bin/perl" ]; then
    echo "  ERROR: required Perl launcher missing: $PKG_USR/bin/perl" >&2
    exit 1
fi
for src in "$PKG_USR/bin"/*; do
    [ -f "$src" ] || [ -L "$src" ] || continue
    cp -L "$src" "$PACK_ASSETS/usr/bin/$(basename "$src")"
    echo "  bin/$(basename "$src")"
done

if [ -d "$PKG_USR/lib/perl5" ]; then
    cp -RL "$PKG_USR/lib/perl5" "$PACK_ASSETS/usr/lib/perl5"
    echo "  lib/perl5/"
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
rm -rf "$PACK_ASSETS/usr/lib/perl5/pod" 2>/dev/null || true
find "$PACK_ASSETS/usr" -type d -name "man" -exec rm -rf {} + 2>/dev/null || true
AFTER_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
echo "  Perl: ${BEFORE_SIZE}K -> ${AFTER_SIZE}K (saved $((BEFORE_SIZE - AFTER_SIZE))K)"

echo ""
echo "Pointing compiled-in default shells at /system/bin/sh..."
python3 "$SCRIPT_DIR/patch-default-shell.py" \
    "$PACK_ASSETS/usr/bin/perl"

termux_copy_notices "$PACK_ASSETS/usr" "${REQUIRED_PACKAGES[@]}"

echo ""
echo "Writing toolchain_perl.json..."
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

OWNED_PATHS="\"usr/share/doc/perl\""
cat > "$PACK_ASSETS/toolchain_perl.json" << EOF
{
    "name": "perl",
    "displayName": "Perl",
    "version": "$PERL_VERSION",
    "binaries": $BINARIES,
    "env": {
        "PERL5LIB": "\$FILESDIR/usr/lib/perl5",
        "PERL_LOCAL_LIB_ROOT": "\$HOME/perl5"
    },
    "pathDirs": ["usr/bin"],
    "installRoot": "usr/lib/perl5",
    "ownedPaths": [$OWNED_PATHS],
    "libs": ["libperl.so"],
    "scriptWrappers": {
        "interpreter": "perl",
        "scripts": $SCRIPT_WRAPPERS
    }
}
EOF
echo "  toolchain_perl.json written"

echo ""
echo "=== Verifying Perl binaries ==="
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
    echo "  ERROR: $verify_failures of $verify_checked Perl binaries would fail to load on a device." >&2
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
echo "=== Perl Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  perl binary: $(du -sh "$PACK_ASSETS/usr/bin/perl" 2>/dev/null | cut -f1)"
echo ""

echo "=== Perl download complete ==="
echo "Next: cd android && ./gradlew bundleDebug"
