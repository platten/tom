#!/usr/bin/env bash
# Notarize a signed bundle with Apple, then staple the ticket. Needs both
# halves of a developer account: the identity tool/sign-macos.sh signs with,
# and a notarytool keychain profile (`xcrun notarytool store-credentials`).
# Without them this reports what is missing and stops — nothing local can
# make an un-notarized bundle pass Gatekeeper.
#
#   tool/notarize-macos.sh [app]
#
# The flow is Apple's own: zip the bundle with ditto (--keepParent so the .app
# itself is inside the archive, not its bare Contents), submit and wait for
# the verdict, staple the resulting ticket. Stapling is what lets a first
# launch pass with no network — otherwise Gatekeeper has to reach Apple.
set -euo pipefail
. "$(dirname "$0")/signing-lib.sh"

root=$(tom_root)
tom_load_config "$root"
app="${1:-$(tom_default_app "$root")}"
[ -d "$app" ] || { echo "no such bundle: $app" >&2; exit 1; }

tom_signing_real || {
  echo "notarizing needs a Developer ID: set TOM_SIGN_IDENTITY in tool/signing.env" >&2
  echo '(see `tool/sign-macos.sh status` for what is configured)' >&2
  exit 1
}
[ -n "$TOM_NOTARY_PROFILE" ] || {
  cat >&2 <<'EOF'
notarizing needs keychain credentials. Create them once with either
  xcrun notarytool store-credentials tom-notary \
    --apple-id you@example.com --team-id TEAMID
or, with an App Store Connect API key (no app-specific password):
  xcrun notarytool store-credentials tom-notary \
    --key AuthKeyXXXX.p8 --key-id KEYID --issuer ISSUER
then put TOM_NOTARY_PROFILE=tom-notary in tool/signing.env.
EOF
  exit 1
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
zip="$work/notarize.zip"
tom_run ditto -c -k --keepParent "$app" "$zip"

out=""
# errexit off around the submission: a rejected submission exits non-zero, and
# the point is to print the log pointer, not to die before reaching it.
set +e
tom_capture out xcrun notarytool submit "$zip" \
  --keychain-profile "$TOM_NOTARY_PROFILE" --wait \
  --no-progress --output-format json
rc=$?
set -e

if ! tom_dry; then
  id=$(printf '%s' "$out" |
    grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' |
    head -1)
  case "$out" in
    *'"status": "Accepted"'*) ;;
    *)
      echo "notarization did not come back Accepted (exit $rc, submission ${id:-unknown})" >&2
      echo "  xcrun notarytool log ${id:-<submission-id>} --keychain-profile $TOM_NOTARY_PROFILE" >&2
      exit 1
      ;;
  esac
fi

tom_run xcrun stapler staple "$app"
tom_run xcrun stapler validate "$app"
tom_dry && echo "would be notarized and stapled: $app" ||
  echo "notarized and stapled: $app"
