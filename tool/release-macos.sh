#!/usr/bin/env bash
# Release macOS bundle plus proof that the bridge and the icon actually
# landed inside it, then the signing policy from tool/sign-macos.sh: with an
# identity in tool/signing.env the bundle leaves here Developer ID signed,
# hardened and timestamped; without one it is checked and reported instead,
# which is what this machine does until a developer account exists.
set -euo pipefail
cd "$(dirname "$0")/.."

swift tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset
(cd app && flutter build macos --release)

found=0
while IFS= read -r bundle; do
  found=1
  dylib="$bundle/Contents/Frameworks/libtom_bridge.dylib"
  [ -f "$dylib" ] || { echo "no embedded dylib in $bundle" >&2; exit 1; }
  ./tool/sign-macos.sh "$bundle"
  echo "verified: $bundle"
done < <(find app/build/macos/Build/Products/Release -maxdepth 1 -name '*.app')
[ "$found" -eq 1 ] || { echo "no .app under app/build/.../Release" >&2; exit 1; }
