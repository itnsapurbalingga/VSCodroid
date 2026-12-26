#!/usr/bin/env bash
set -euo pipefail

# Download pre-compiled Rust from the Termux APT repo.
# Places files in the toolchain_rust asset pack module for Play Asset Delivery.
#
# Rust's rustc links libc++_shared, libz, liblzma and libzstd, all already in
# the base APK at assets/usr/lib. Nothing here repeats them.
#
# The pack also ships cargo and rustdoc, which are scripts and get shell
# wrappers pointing at the rustc interpreter rather than direct ELF execution.
#
# Compatible with bash 3.2+ (macOS default).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
PACK_ASSETS="$ROOT_DIR/android/toolchain_rust/src/main/assets"
WORK_DIR="$ROOT_DIR/toolchains/termux-packages"
BASE_USR="$ROOT_DIR/android/app/src/main/assets/usr"

. "$SCRIPT_DIR/lib/termux-packages.sh"

REQUIRED_PACKAGES=(
    rust
    # rustc links libLLVM, and rust-lld is a symlink to the lld package's
    # binary; both are separate Termux packages, not parts of rust.
    lld
    libllvm
    # libLLVM links libffi and libxml2, which Termux ships as separate
    # packages; the pack has to carry them or rustc cannot load its backend.
    # librustc_driver also links libandroid-execinfo, likewise separate.
    libffi
    libxml2
    libandroid-execinfo
    # Not a component that ships: it carries usr/share/LICENSES, the shared
    # licence texts rust's copyright symlink may point at. See
    # termux_copy_notices in scripts/lib/termux-packages.sh.
    termux-licenses
)

LIB_PACKAGES=(rust libllvm libffi libxml2 libandroid-execinfo)

echo "=== Downloading Rust Toolchain ==="
echo ""

mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

termux_fetch_index
termux_resolve_packages resolved-rust.tsv "${REQUIRED_PACKAGES[@]}"
RUST_VERSION="$(termux_pkg_version rust)"
echo "  Rust version: $RUST_VERSION"

termux_download_packages "${REQUIRED_PACKAGES[@]}"
termux_extract_packages "${REQUIRED_PACKAGES[@]}"

PKG_USR="extracted/rust/data/data/com.termux/files/usr"

echo ""
echo "Placing Rust toolchain in asset pack..."
rm -rf "$PACK_ASSETS/usr"
mkdir -p "$PACK_ASSETS/usr/bin" "$PACK_ASSETS/usr/lib"

if [ ! -d "$PKG_USR/bin" ]; then
    echo "  ERROR: no bin directory in the rust package at $PKG_USR/bin" >&2
    exit 1
fi
for launcher in rustc cargo rustdoc; do
    if [ ! -f "$PKG_USR/bin/$launcher" ]; then
        echo "  ERROR: required Rust launcher missing: $PKG_USR/bin/$launcher" >&2
        exit 1
    fi
done
for src in "$PKG_USR/bin"/*; do
    if [ -L "$src" ] && [ ! -e "$src" ]; then
        # rust-lld points at lld, which is a separate package; the pack
        # carries no symlinks, so it is materialised below.
        echo "  skip $(basename "$src") (dangling symlink; lld supplies it)"
        continue
    fi
    [ -f "$src" ] || [ -L "$src" ] || continue
    cp -L "$src" "$PACK_ASSETS/usr/bin/$(basename "$src")"
    echo "  bin/$(basename "$src")"
done

if [ -d "$PKG_USR/lib/rustlib" ]; then
    cp -RL "$PKG_USR/lib/rustlib" "$PACK_ASSETS/usr/lib/rustlib"
    echo "  lib/rustlib/"
fi

# rust-lld is a symlink to lld in the same directory; the pack carries no
# symlinks, so the real linker is placed under both names.
if [ -f "extracted/lld/data/data/com.termux/files/usr/bin/lld" ]; then
    cp -L "extracted/lld/data/data/com.termux/files/usr/bin/lld" "$PACK_ASSETS/usr/bin/lld"
    cp -L "$PACK_ASSETS/usr/bin/lld" "$PACK_ASSETS/usr/bin/rust-lld"
    echo "  bin/lld (and rust-lld)"
fi

echo ""
echo "Placing shared libraries..."
# rustc's driver and std are hashed by version, and Termux splits libLLVM's
# dependencies (libffi, libxml2, libandroid-execinfo) into separate packages.
# Copy every shared object each of them provides under the name the dynamic
# linker asks for, without symlinks (the pack carries none). The name is not
# always the file's own: a versioned soname (libxml2.so.16) is copied under
# that name, the real file behind it (libxml2.so.16.1.4) is not a name anything
# loads, and the unversioned libxml2.so beside it is a development symlink to
# the soname. Rust's crates are symlinks into rustlib/... whose link name is the
# soname their users name, so those are copied under their link names. A
# symlink to a sibling file is skipped: its real file is copied under its own
# name, and the alias is not what any DT_NEEDED names here.
for pkg in "${LIB_PACKAGES[@]}"; do
    pkg_lib_dir="extracted/$pkg/data/data/com.termux/files/usr/lib"
    versioned_targets="$WORK_DIR/.so-targets-$pkg.txt"
    : > "$versioned_targets"
    for src in "$pkg_lib_dir"/*.so.*; do
        [ -L "$src" ] || continue
        readlink "$src" | awk -F/ '{print $NF}' >> "$versioned_targets"
    done
    for src in "$pkg_lib_dir"/*.so*; do
        [ -f "$src" ] || continue
        name="$(basename "$src")"
        if [ -L "$src" ]; then
            target="$(readlink "$src")"
            case "$name" in
                *.so.*)  # versioned soname: copy under the soname
                    cp -L "$src" "$PACK_ASSETS/usr/lib/$name"
                    echo "  lib/$name ($pkg)"
                    ;;
                *)
                    case "$target" in
                        */*)  # crate linked out of rustlib/: the link name is the soname
                            cp -L "$src" "$PACK_ASSETS/usr/lib/$name"
                            echo "  lib/$name ($pkg)"
                            ;;
                        *)    # alias to a sibling: the real file is copied under its name
                            ;;
                    esac
                    ;;
            esac
        elif grep -qxF "$name" "$versioned_targets"; then
            :  # real file behind a versioned soname; the soname is copied instead
        else
            cp -L "$src" "$PACK_ASSETS/usr/lib/$name"
            echo "  lib/$name ($pkg)"
        fi
    done
    rm -f "$versioned_targets"
done

echo ""
echo "Stripping unnecessary files..."
BEFORE_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
rm -rf "$PACK_ASSETS/usr/lib/rustlib/doc" 2>/dev/null || true
find "$PACK_ASSETS/usr" -type d -name "man" -exec rm -rf {} + 2>/dev/null || true
AFTER_SIZE=$(du -sk "$PACK_ASSETS/usr" | cut -f1)
echo "  Rust: ${BEFORE_SIZE}K -> ${AFTER_SIZE}K (saved $((BEFORE_SIZE - AFTER_SIZE))K)"

echo ""
echo "Pointing compiled-in default shells at /system/bin/sh..."
# rustc is static and names no shell, but rust-gdb/rust-gdbgui are shell
# scripts with Termux shebangs; sweep the pack so none ships unreachable.
while IFS= read -r -d '' f; do
    python3 "$SCRIPT_DIR/patch-default-shell.py" "$f" || exit 1
done < <(grep -rlZ --binary-files=text '/data/data/com.termux/files/usr/bin/sh' "$PACK_ASSETS" 2>/dev/null)

termux_copy_notices "$PACK_ASSETS/usr" "${REQUIRED_PACKAGES[@]}"

# Notices are copied after the drop because they replace per-package
# symlinks with real files, so dropping before them would leave the
# replacement in the pack (usr/share/doc/libffi/copyright among them).
echo ""
echo "Dropping anything the base APK already ships..."
termux_drop_base_overlaps "$PACK_ASSETS/usr" "$BASE_USR"

echo ""
echo "Writing toolchain_rust.json..."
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

LIBS='['
FIRST_LIB=true
# *.so*, not *.so: libxml2.so.16 is a real file whose name carries its
# soname, and the manifest must list it or the attribution check calls the
# pack unrecorded.
for lib in "$PACK_ASSETS/usr/lib"/*.so*; do
    [ -f "$lib" ] || continue
    name="$(basename "$lib")"
    [ "$FIRST_LIB" = true ] && FIRST_LIB=false || LIBS+=','
    LIBS+="\"$name\""
done
LIBS+=']'

OWNED_PATHS="\"usr/share/doc/rust\""
cat > "$PACK_ASSETS/toolchain_rust.json" << EOF
{
    "name": "rust",
    "displayName": "Rust",
    "version": "$RUST_VERSION",
    "binaries": $BINARIES,
    "env": {
        "CARGO_HOME": "\$HOME/.cargo",
        "RUSTUP_HOME": "\$HOME/.rustup",
        "RUST_SRC_PATH": "\$FILESDIR/usr/lib/rustlib/src/rust"
    },
    "pathDirs": ["usr/bin"],
    "installRoot": "usr/lib/rustlib",
    "ownedPaths": [$OWNED_PATHS],
    "libs": $LIBS,
    "scriptWrappers": {
        "interpreter": "rustc",
        "scripts": $SCRIPT_WRAPPERS
    }
}
EOF
echo "  toolchain_rust.json written"

echo ""
echo "=== Verifying Rust binaries ==="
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
    echo "  ERROR: $verify_failures of $verify_checked Rust binaries would fail to load on a device." >&2
    exit 1
fi
echo "  $verify_checked binaries verified: architecture, dependencies, 16 KB alignment"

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
echo "=== Rust Toolchain Size Summary ==="
echo "  Asset pack: $(du -sh "$PACK_ASSETS" | cut -f1) total"
echo "  rustc binary: $(du -sh "$PACK_ASSETS/usr/bin/rustc" 2>/dev/null | cut -f1)"
echo ""

echo "=== Rust download complete ==="
echo "Next: cd android && ./gradlew bundleDebug"
