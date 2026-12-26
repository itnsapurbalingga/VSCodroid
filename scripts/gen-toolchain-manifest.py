#!/usr/bin/env python3
"""Write a toolchain manifest for a pack whose usr/ tree is already laid out.

    gen-toolchain-manifest.py OUT PACKAGE NAME DISPLAY VERSION PRELOAD [SYMLINKS_JSON]

The app installs the whole usr/ tree, but the manifest is what names it:
`binaries` are the executables in usr/bin, `libs` the shared objects directly
in usr/lib, and `ownedPaths` the directories that hold everything else (a
payload under usr/lib/opencode, a .NET tree under usr/lib/dotnet). An owned
path must be under usr/ and at least three components deep, and every file in
the pack has to be named by one of the three, so this generator fails rather
than write a manifest that would leave a file behind on uninstall.

Usage is deliberately plain: the download scripts pass the pack directory and
the metadata they already have, and this does the walk once.
"""

import json
import os
import sys

if len(sys.argv) < 6:
    sys.exit(__doc__)

out, pack, name, display, version = sys.argv[1:6]
preload_only = sys.argv[6] != "false"
symlinks = json.loads(sys.argv[7]) if len(sys.argv) > 7 else {}
usr = os.path.join(pack, "usr")


def rel(path):
    return os.path.relpath(path, pack).replace(os.sep, "/")


binaries, libs, owned = [], set(), set()
for root, dirs, files in os.walk(usr):
    dirs.sort()
    for filename in sorted(files):
        path = os.path.join(root, filename)
        if os.path.islink(path):
            sys.exit(f"ERROR: symlink in pack, the manifest generator refuses it: {rel(path)}")
        entry = rel(path)
        if root == os.path.join(usr, "bin"):
            binaries.append(entry)
        elif root == os.path.join(usr, "lib") and ".so" in filename:
            # *.so*, not *.so: a versioned soname (libxml2.so.16) is a real
            # file and the dynamic linker asks for it by that name.
            libs.add(filename)
        else:
            # Payload below the top level of usr/lib, or under usr/share: its
            # directory owns the whole subtree.
            directory = os.path.dirname(entry)
            if len(directory.split("/")) < 3:
                sys.exit(
                    f"ERROR: {entry} is not named by binaries/libs and its directory "
                    f"{directory} is too shallow to be an owned path"
                )
            owned.add(directory)

manifest = {
    "name": name,
    "displayName": display,
    "version": version,
    "preloadOnly": preload_only,
    "binaries": binaries,
    "symlinks": symlinks,
    "env": {},
    "pathDirs": ["usr/bin"],
    "launchers": {},
    "libs": sorted(libs),
    "ownedPaths": sorted(owned),
}
with open(out, "w", encoding="utf-8") as handle:
    json.dump(manifest, handle, indent=4)
    handle.write("\n")
print(
    f"  {name} manifest: {len(binaries)} binaries, {len(libs)} libs, "
    f"{len(owned)} owned paths"
)