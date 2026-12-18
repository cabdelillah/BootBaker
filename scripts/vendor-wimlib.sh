#!/bin/bash
# Copies Homebrew's wimlib into Vendor/wimlib so the app can bundle it.
# Rewrites install names so wimlib-imagex finds libwim next to itself.
set -euo pipefail
SRC="${WIMLIB_PREFIX:-$(brew --prefix wimlib)}"
DST="$(cd "$(dirname "$0")/.." && pwd)/Vendor/wimlib"
mkdir -p "$DST"
cp -f "$SRC/bin/wimlib-imagex" "$DST/wimlib-imagex"
cp -f "$SRC/lib/libwim.15.dylib" "$DST/libwim.15.dylib"
cp -f "$SRC/COPYING" "$SRC/COPYING.GPLv3" "$SRC/COPYING.LGPL" "$DST/"
chmod u+w "$DST/wimlib-imagex" "$DST/libwim.15.dylib"
OLD=$(otool -L "$DST/wimlib-imagex" | awk '/libwim/ {print $1}')
install_name_tool -change "$OLD" "@executable_path/libwim.15.dylib" "$DST/wimlib-imagex"
install_name_tool -id "@executable_path/libwim.15.dylib" "$DST/libwim.15.dylib"
# Strip Homebrew's signatures; the Xcode build re-signs with the app's identity.
codesign --remove-signature "$DST/wimlib-imagex" || true
codesign --remove-signature "$DST/libwim.15.dylib" || true
"$SRC/bin/wimlib-imagex" --version | head -1 > "$DST/VERSION"
echo "Vendored $(cat "$DST/VERSION") into $DST"
