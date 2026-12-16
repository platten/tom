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
  # A reused bundle gets the same fail-closed hook proof a fresh build gets —
  # the build that produced it might predate the gate, and signing a bundle
  # nobody proved clean is exactly what the proof refuses.
  tom_check_hooks "$app"
  "$root/tool/sign-macos.sh" "$app"
else
  if tom_dry; then
    # A dry run writes nothing, and the build writes the most: say what would
    # run and prove against the build already there (tom_default_app fails
    # honestly on a machine with none — a dry run cannot name an artifact
    # that does not exist).
    echo '$ ./tool/release-macos.sh'
    echo '(dry run: skipping the build)'
  else
    "$root/tool/release-macos.sh"   # build, icon, embed check, sign, verify
  fi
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
if tom_dry; then
  # A dry run notarized nothing and packaged nothing — claiming "Ready to
  # ship" here would be the exact lie the pipeline exists to refuse.
  echo "Dry run: nothing was built, signed, notarized or packaged."
  echo "The commands above are what a real run would execute."
elif [ "$notarized" = "yes" ]; then
  echo "Ready to ship: the ticket is stapled, so recipients pass Gatekeeper"
  echo "even with no network on first launch."
else
  echo "Local artifact only. Once a developer account exists, the same command"
  echo "produces a notarized, stapled build — see tool/sign-macos.sh status."
fi
