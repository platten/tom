#!/usr/bin/env bash
# One command from checkout to something shippable: build and verify, apply
# the signing policy, notarize and staple when credentials exist, then
# wrap the bundle in a DMG under dist/. With no developer account the
# pipeline still finishes and says what it produced: an ad-hoc DMG for
# local testing, which a stranger's Mac will refuse to open. That is the
# point — the same script runs before and after the account arrives, so
# nothing about the artifact is a surprise later.
#
#   tool/distribute-macos.sh              build, sign, notarize, package
#   tool/distribute-macos.sh --no-build   reuse the release build already there
set -euo pipefail
. "$(dirname "$0")/signing-lib.sh"

root=$(tom_root)
tom_load_config "$root"

no_build=0
case "${1:-}" in
  "") : ;;
  --no-build) no_build=1 ;;
  -h | --help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//' ; exit 0 ;;
  *) echo "usage: $(basename "$0") [--no-build]" >&2; exit 2 ;;
esac

if [ "$no_build" = "1" ]; then
  # release-macos.sh is what normally signs; reusing a build means applying
  # that policy here instead (codesign --force makes a repeat harmless).
  echo "skipping the build; applying signing policy to what is already there"
fi

if [ "$no_build" = "1" ]; then
  # Reusing a build means one already exists; tom_default_app is the check.
  app=$(tom_default_app "$root")
  "$root/tool/sign-macos.sh" "$app"
else
  "$root/tool/release-macos.sh"   # build, icon, embed check, sign, verify
  # Only now can the bundle exist: on a clean machine (the CI runner) there
  # was no Release product before the build ran.
  app=$(tom_default_app "$root")
fi

notarized=no
if tom_signing_real && [ -n "$TOM_NOTARY_PROFILE" ]; then
  "$root/tool/notarize-macos.sh" "$app"
  notarized=yes
else
  if tom_signing_real; then
    echo "identity configured but no TOM_NOTARY_PROFILE: not notarizing."
    echo "Gatekeeper needs the ticket, so this bundle is for local runs only."
  else
    echo "no identity: producing an ad-hoc artifact (local runs only)."
  fi
fi

"$root/tool/make-dmg.sh" "$app"

echo
echo "gatekeeper   $(spctl --assess --type execute -vv "$app" 2>&1 | tail -1 || true)"
echo
if [ "$notarized" = "yes" ]; then
  echo "Ready to ship: the ticket is stapled, so recipients pass Gatekeeper"
  echo "even with no network on first launch."
else
  echo "Local artifact only. Once a developer account exists, the same command"
  echo "produces a notarized, stapled build — see tool/sign-macos.sh status."
fi
