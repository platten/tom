#!/usr/bin/env bash
# Release macOS bundle plus proof that the bridge and the icon actually
# landed inside it. Signing stays ad-hoc (see the README); a notarized
# distribution would set a real identity in the Xcode project first.
set -euo pipefail
cd "$(dirname "$0")/.."

swift tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset
(cd app && flutter build macos --release)

found=0
while IFS= read -r bundle; do
  found=1
  dylib="$bundle/Contents/Frameworks/libtom_bridge.dylib"
  [ -f "$dylib" ] || { echo "no embedded dylib in $bundle" >&2; exit 1; }
  codesign --verify --verbose=2 "$bundle"
  echo "verified: $bundle"
done < <(find app/build/macos/Build/Products/Release -maxdepth 1 -name '*.app')
[ "$found" -eq 1 ] || { echo "no .app under app/build/.../Release" >&2; exit 1; }
