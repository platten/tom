#!/usr/bin/env bash
# Wrap the signed release bundle in a DMG — the artifact recipients actually
# mount. The bundle inside is already signed, notarized and stapled by
# tool/sign-macos.sh and tool/notarize-macos.sh; the DMG is a different
# artifact and gets its own notarization ticket (a ticket binds to the exact
# bytes Apple received, so the app's ticket does not cover the outer image).
#
#   tool/make-dmg.sh [app]
#
# The DMG is staged from the bundle (ditto, so the signed/stapled bytes pass
# through untouched) with the classic /Applications symlink, built with
# diskutil, codesigned with the same identity, notarized, stapled and
# validated — a full zip of the app would never pass Gatekeeper's quarantine
# checks on a recipient's machine the way a notarized DMG does.
set -euo pipefail
. "$(dirname "$0")/signing-lib.sh"

root=$(tom_root)
tom_load_config "$root"
app="${1:-$(tom_default_app "$root")}"
[ -d "$app" ] || { echo "no such bundle: $app" >&2; exit 1; }

# The DMG only ships what the app is — prove the .app it wraps is signed
# and valid before asking Apple to vouch for it.
codesign --verify "$app" 2>&1 | head -1 >&2

version=$(tom_bundle_version "$app")
out="$root/dist/tom-$version.dmg"
# The replacement is built beside the live artifact under a staging name and
# renamed over it only after signing, notarization and stapling have passed —
# the live DMG is never deleted before its replacement exists and is proven
# (diskutil cannot write over an existing file, hence the staging name).
# The staging name must END IN .dmg: stapler infers the file type from the
# extension, and a `.new` suffix resolves as a generic Document —
# "Stapler is incapable of working with Document files" (exit 66, witnessed
# on the v0.9.1 run). The dot prefix and `.staging` keep it unmistakably a
# staging file that can never collide with the release name
# dist/tom-<version>.dmg.
staged="$root/dist/.tom-$version.staging.dmg"
# diskutil needs the destination's directory to exist; a clean machine has
# no dist/ (it is gitignored), so the image creation died on the first run
# anywhere but a machine with a leftover one. A dry run writes nothing.
tom_dry || mkdir -p "$root/dist"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
staging="$work/staging"
mkdir -p "$staging"
tom_run ditto "$app" "$staging/$(basename "$app")"
tom_run ln -s /Applications "$staging/Applications"

# diskutil packs the staged folder into a read-only compressed image.
# Destination must not exist — diskutil has no -ov, so remove the staging
# name first. Only the staging file is ever removed; the live artifact is
# untouched until the rename below.
tom_run rm -f "$staged"
tom_run diskutil image create from --format UDZO --volumeName TOM "$staging" "$staged"

if tom_signing_real; then
  tom_run codesign --force --sign "$TOM_SIGN_IDENTITY" --timestamp "$staged"
fi

if tom_signing_real && ! tom_dry && [ -z "$TOM_NOTARY_PROFILE" ]; then
  # Real run without keychain credentials: the DMG gets built and signed,
  # but no ticket can be produced — label it honestly, never pretend it
  # shipped.
  echo "note: identity configured but no TOM_NOTARY_PROFILE — DMG not notarized." >&2
  echo "      Gatekeeper needs the ticket, so this DMG is for local runs only." >&2
elif tom_signing_real; then
  tom_notarize "$staged" "$staged"
fi

# The live artifact moves only now: same filesystem as the staging file, so
# the rename is atomic and a recipient never sees a half-written DMG.
tom_run mv -f "$staged" "$out"

# The honest readout: what was produced, who signed it, whether Apple vouched.
printf '\nartifact    %s\n' "$out"
printf 'identity    %s\n' "$(tom_signing_real && printf '%s' "$TOM_SIGN_IDENTITY" || printf 'ad-hoc')"
printf 'notarized   %s\n' \
  "$([ -n "$TOM_NOTARY_PROFILE" ] && tom_signing_real && printf 'yes' || printf 'no')"
