#!/usr/bin/env bash
# Release macOS bundle plus proof that the bridge and the icon actually
# landed inside it, then the signing policy from tool/sign-macos.sh: with an
# identity in tool/signing.env the bundle leaves here Developer ID signed,
# hardened and timestamped; without one it is checked and reported instead,
# which is what this machine does until a developer account exists.
set -euo pipefail
cd "$(dirname "$0")/.."
. tool/signing-lib.sh

swift tool/make_icon.swift app/macos/Runner/Assets.xcassets/AppIcon.appiconset
swift tool/make_menubar_icon.swift app/macos/Runner/Assets.xcassets/MenuBarMark.imageset
# The native shell builds through the same scheme the tests drive — the
# Runner project's "Embed Rust bridge" phase runs the cargo release build and
# embeds the dylib itself, so the loop below finds the bundle and its dylib
# exactly where `flutter build macos --release` used to leave them.
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Release -derivedDataPath app/build/macos build

found=0
while IFS= read -r bundle; do
  found=1
  dylib="$bundle/Contents/Frameworks/libtom_bridge.dylib"
  [ -f "$dylib" ] || { echo "no embedded dylib in $bundle" >&2; exit 1; }
  # The proof that the test hooks stayed home (Review Focus 3): every Mach-O
  # in the whole bundle must name no TOM_TEST_* launch seam. The enum that
  # reads them is `#if DEBUG`, so a release bundle whose strings still carry
  # a key means a debug configuration leaked into the release build — a
  # shipping app that answers a hidden environment variable is exactly what
  # this gate exists to refuse. The bundle fails before signing, not after:
  # a bundle nobody proved clean does not get an identity stamped into it.
  # The check itself lives in tool/signing-lib.sh (tom_check_hooks) so
  # distribute-macos.sh --no-build runs the identical proof before signing a
  # reused bundle: it scans every file in the bundle, matches the TOM_TEST_
  # prefix rather than a key list, and fails closed on any enumeration or
  # scan error. (The Mach-O test is `file -b --mime-type`, the one
  # sign-macos.sh's coverage check already uses: plain `file` answers a
  # universal binary with three lines and the two "(for architecture …)"
  # ones are not paths — the first release run fed `strings` those two names
  # and printed two "can't open file" errors beside a proof that had actually
  # checked the real binaries correctly. Mime-type mode answers one line per
  # file.)
  tom_check_hooks "$bundle"
  ./tool/sign-macos.sh "$bundle"
  echo "verified: $bundle"
done < <(find app/build/macos/Build/Products/Release -maxdepth 1 -name '*.app')
[ "$found" -eq 1 ] || { echo "no .app under app/build/.../Release" >&2; exit 1; }
