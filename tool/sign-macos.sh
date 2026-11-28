#!/usr/bin/env bash
# Sign a built .app for distribution — or, with no Developer ID on this
# machine, verify what Xcode built and print the exact commands that would
# have run. Two modes in one script, so what a release artifact looks like
# never depends on which machine happened to build it.
#
#   tool/sign-macos.sh [app]   sign (or check) a bundle; default is the one
#                              release build under app/build/.../Release
#   tool/sign-macos.sh status  what is configured and what is still missing
#
# With an identity in tool/signing.env: every nested Mach-O is re-signed
# innermost first, the hardened runtime is switched on, a secure timestamp is
# taken, and Release.entitlements goes on the bundle — the shape notarization
# inspects for. Ad-hoc: nothing is re-signed, because an ad-hoc signature
# cannot carry the hardened runtime (its library validation would then reject
# the ad-hoc dylib the same bundle seals) and Gatekeeper rejects the result on
# another machine regardless. What ad-hoc mode still does is useful: it proves
# every embedded binary is covered by a signature and reports who signed what.
set -euo pipefail
. "$(dirname "$0")/signing-lib.sh"

root=$(tom_root)
tom_load_config "$root"

tom_status() {
  local ids n configured_have
  printf 'config       %s' "$TOM_CONFIG_FILE"
  [ -f "$TOM_CONFIG_FILE" ] || printf ' (absent — copy tool/signing.example.env over it)'
  printf '\n'
  printf 'identity     %s\n' "${TOM_SIGN_IDENTITY:-(none — ad-hoc mode)}"
  ids=$(tom_keychain_identities)
  n=$(printf '%s\n' "$ids" |
    sed -nE 's/^[[:space:]]*([0-9]+) valid identities found.*/\1/p')
  printf 'keychain     %s valid code-signing identities\n' "${n:-0}"
  if [ -n "${TOM_SIGN_IDENTITY:-}" ] && [ "$TOM_SIGN_IDENTITY" != "-" ]; then
    if printf '%s\n' "$ids" | grep -qF -- "$TOM_SIGN_IDENTITY"; then
      configured_have=yes
    else
      configured_have=no
    fi
    printf '             configured one present: %s\n' "$configured_have"
  fi
  printf 'team id      %s\n' "${TOM_TEAM_ID:-(not asserted)}"
  printf 'entitlements %s%s\n' "$TOM_ENTITLEMENTS" \
    "$([ -f "$TOM_ENTITLEMENTS" ] || printf ' (missing!)')"
  printf 'notary       %s\n' \
    "${TOM_NOTARY_PROFILE:-(no keychain profile — notarization will be skipped)}"
  printf 'dist dir     %s\n' "$TOM_DIST_DIR"
  printf 'dry run      %s\n' "$(tom_dry && echo yes || echo no)"

  if ! tom_signing_real; then
    printf '\nNo identity yet. Once an Apple Developer account exists:\n'
    printf '  1. Developer ID Application certificate + private key, imported\n'
    printf '     into the login keychain (keychain access or `security import`)\n'
    printf '  2. echo the identity name into tool/signing.env as TOM_SIGN_IDENTITY\n'
    printf '  3. xcrun notarytool store-credentials tom-notary \\\n'
    printf '       --apple-id you@example.com --team-id TEAMID \\\n'
    printf '       [--key AuthKey.p8 --key-id K --issuer U]     (API key instead)\n'
    printf '  4. TOM_NOTARY_PROFILE=tom-notary in tool/signing.env\n'
    printf 'Then ./tool/distribute-macos.sh builds, signs, notarizes, staples\n'
    printf 'and packages. Nothing else changes.\n'
  fi
}

tom_gatekeeper() {
  local app="$1"
  printf '$ spctl --assess --type execute -vv %s\n' "$app"
  tom_dry && return 0
  if spctl --assess --type execute -vv "$app" 2>&1 | sed 's/^/     /'; then
    return 0
  fi
  return 1
}

tom_sign_one() {
  local app="$1" targets t verdict
  [ -d "$app" ] || { echo "no such bundle: $app" >&2; return 1; }
  targets=$(tom_targets "$app")

  # Before touching anything: does every Mach-O have an owner? A binary
  # nobody signs must stop the build, not ride into a notarized artifact.
  tom_check_covered "$app" "$targets"

  if tom_signing_real; then
    # The keychain is not consulted on a dry run: that is exactly the mode for
    # seeing what would happen on a machine that has the certificate, which
    # this one does not yet.
    if ! tom_dry; then
      tom_keychain_identities | grep -qF -- "$TOM_SIGN_IDENTITY" || {
        echo "identity not in the keychain: $TOM_SIGN_IDENTITY" >&2
        echo 'match the name from `security find-identity -v -p codesigning` exactly' >&2
        return 1
      }
    fi
    [ -f "$TOM_ENTITLEMENTS" ] || {
      echo "no entitlements file: $TOM_ENTITLEMENTS" >&2
      return 1
    }
    echo "signing nested code with: $TOM_SIGN_IDENTITY"
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      tom_run codesign --force --sign "$TOM_SIGN_IDENTITY" \
        --timestamp --options runtime "$t"
    done <<EOF
$targets
EOF
    # The bundle last: its seal hashes everything signed above.
    tom_run codesign --force --sign "$TOM_SIGN_IDENTITY" \
      --timestamp --options runtime --entitlements "$TOM_ENTITLEMENTS" "$app"
  else
    echo "ad-hoc mode (no TOM_SIGN_IDENTITY): leaving the build's signatures alone."
    echo "would sign, innermost first:"
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      printf '  codesign --force --sign "$IDENTITY" --timestamp --options runtime %s\n' "$t"
    done <<EOF
$targets
EOF
    printf '  codesign --force --sign "$IDENTITY" --timestamp --options runtime \\\n'
    printf '    --entitlements %s %s\n' "$TOM_ENTITLEMENTS" "$app"
  fi

  echo "verifying"
  tom_run codesign --verify --strict --verbose=2 "$app"
  printf 'who signed what:\n'
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    tom_show_identity "$t"
  done <<EOF
$targets
EOF
  tom_show_identity "$app"

  if [ -n "$TOM_TEAM_ID" ] && tom_signing_real && ! tom_dry; then
    # Captured into a variable, not piped into grep -q: grep exits at the
    # first match, the pipe closes under codesign, and pipefail then reports
    # the pipeline as failed even when the team id is on the line.
    local dvv=""
    dvv=$(codesign -dvv "$app" 2>&1) || dvv=""
    grep -q "TeamIdentifier=$TOM_TEAM_ID\$" <<< "$dvv" || {
      echo "signed bundle does not carry team id $TOM_TEAM_ID" >&2
      return 1
    }
  fi

  verdict=0
  tom_gatekeeper "$app" || verdict=1
  if [ "$verdict" = "1" ]; then
    if tom_signing_real; then
      if ! tom_dry && xcrun stapler validate "$app" >/dev/null 2>&1; then
        echo "stapled ticket but Gatekeeper still rejects: broken artifact" >&2
        return 1
      fi
      echo "note: rejected above is expected until the ticket is stapled — run"
      echo "      tool/notarize-macos.sh before shipping this bundle."
    else
      echo "note: ad-hoc builds are rejected by Gatekeeper on other machines;"
      echo "      fine for local runs. See tool/sign-macos.sh status."
    fi
  fi
}

case "${1:-}" in
  status) tom_status ;;
  -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) tom_sign_one "${1:-$(tom_default_app "$root")}" ;;
esac
