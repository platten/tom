# Shared plumbing for tool/sign-macos.sh, tool/notarize-macos.sh and
# tool/distribute-macos.sh: one place where the signing identity, the notary
# profile and the dry-run switch get resolved. Sourced, never run.
#
# Standing configuration lives in tool/signing.env (gitignored; see
# tool/signing.example.env for the template). A variable that is already set
# when a script starts beats the file — the file is this machine's default,
# the command line is today's deliberate override.
#
# Everything degrades on purpose when no identity is configured: this machine
# has no Apple Developer account yet, so "no identity" is a supported mode
# (verify what Xcode built, change nothing) rather than an error.

# Repo root, so the scripts work from any working directory.
tom_root() { cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd; }

# The keys signing.env may set.
TOM_CONFIG_KEYS="TOM_SIGN_IDENTITY TOM_TEAM_ID TOM_ENTITLEMENTS \
TOM_NOTARY_PROFILE TOM_DIST_DIR TOM_DRY_RUN"

# Loads tool/signing.env, then fills in defaults. Call once per script.
tom_load_config() {
  local root="$1" file="${TOM_SIGNING_ENV:-$root/tool/signing.env}"
  local key saved was_set i

  TOM_CONFIG_FILE="$file"
  # Snapshot first: sourcing would otherwise let the file overwrite whatever
  # the caller passed in on the command line.
  local saved_values=() was_set_flags=()
  for key in $TOM_CONFIG_KEYS; do
    saved_values+=("${!key-}")
    was_set_flags+=("${!key+set}")
  done
  if [ -f "$file" ]; then
    set -o allexport
    # shellcheck disable=SC1090
    . "$file"
    set +o allexport
  fi
  i=0
  for key in $TOM_CONFIG_KEYS; do
    if [ -n "${was_set_flags[$i]}" ]; then
      eval "$key=\${saved_values[$i]}"
    fi
    i=$((i + 1))
  done

  : "${TOM_SIGN_IDENTITY:=}"
  : "${TOM_TEAM_ID:=}"
  : "${TOM_ENTITLEMENTS:=$root/app/macos/Runner/Release.entitlements}"
  : "${TOM_NOTARY_PROFILE:=}"
  : "${TOM_DIST_DIR:=$root/dist}"
  : "${TOM_DRY_RUN:=0}"
  # Relative paths in the config are repo-relative, because the scripts can be
  # called from any working directory.
  case "$TOM_ENTITLEMENTS" in
    /*) : ;;
    *) TOM_ENTITLEMENTS="$root/$TOM_ENTITLEMENTS" ;;
  esac
  case "$TOM_DIST_DIR" in
    /*) : ;;
    *) TOM_DIST_DIR="$root/$TOM_DIST_DIR" ;;
  esac
  export TOM_SIGN_IDENTITY TOM_TEAM_ID TOM_ENTITLEMENTS TOM_NOTARY_PROFILE \
    TOM_DIST_DIR TOM_DRY_RUN
}

tom_dry() { [ "${TOM_DRY_RUN:-0}" = "1" ]; }

# Ad-hoc is a mode, not a failure: "-" or empty means "nothing to sign with",
# and re-signing ad-hoc gains nothing over what Xcode already did.
tom_signing_real() { [ -n "${TOM_SIGN_IDENTITY:-}" ] && [ "$TOM_SIGN_IDENTITY" != "-" ]; }

# A command line worth copy-pasting: arguments with spaces get quoted, plain
# ones stay bare so the output stays readable.
tom_pretty() {
  local out="" arg
  for arg in "$@"; do
    case "$arg" in
      *[!A-Za-z0-9_@%+=:,./-]*) arg="'$arg'" ;;
    esac
    out="$out $arg"
  done
  printf '%s' "${out# }"
}

# Prints "$ cmd" and runs it, unless this is a dry run.
tom_run() {
  printf '$ %s\n' "$(tom_pretty "$@")"
  tom_dry && return 0
  "$@"
}

# tom_capture <cmd...> — echoes the command, runs it, and yields its stdout;
# a dry run prints the literal marker instead, so whatever parsing follows
# still has something to look at. Callers capture it with out=$(tom_capture ...)
# and see the command's real exit code in $?.
tom_capture() {
  printf '$ %s\n' "$(tom_pretty "$@")" >&2
  if tom_dry; then
    printf '%s\n' '(dry run)'
    return 0
  fi
  "$@"
}

# The built release bundle, when a script is called without one.
tom_default_app() {
  local root="$1" dir found n
  dir="$root/app/build/macos/Build/Products/Release"
  [ -d "$dir" ] || { echo "no release build under $dir" >&2; return 1; }
  found=$(find "$dir" -maxdepth 1 -name '*.app' | sort)
  n=$(printf '%s\n' "$found" | grep -c . || true)
  [ "$n" = "1" ] || {
    echo "expected exactly one .app in $dir, found $n — pass a path" >&2
    return 1
  }
  printf '%s\n' "$found"
}

# Nested code only, innermost first — the order codesign demands, because
# sealing an outer bundle hashes what is inside it. The main executable is
# deliberately absent: signing the .app seals it. Dylibs living inside a
# framework are left out too, since signing one after its framework was
# sealed would invalidate that framework's signature.
tom_targets() {
  local app="$1"
  find "$app/Contents/Frameworks" -maxdepth 1 -name '*.framework' 2>/dev/null | sort
  find "$app/Contents/Frameworks" -name '*.dylib' 2>/dev/null |
    grep -v '/[^/]*\.framework/' | sort
  find "$app/Contents/XPCServices" -maxdepth 1 -name '*.xpc' 2>/dev/null | sort
  find "$app/Contents/Library/LoginItems" -maxdepth 1 -name '*.app' 2>/dev/null | sort
  return 0
}

# Fails if any Mach-O in the bundle has no owner: not a nested container we
# sign, not inside one, and not under Contents/MacOS where the bundle's own
# seal covers it. A newly embedded binary must surface here as an error
# rather than sail through into a notarized artifact unsigned.
tom_check_covered() {
  local app="$1" targets="$2" f covered t
  while IFS= read -r -d '' f; do
    case "$(file -b --mime-type "$f")" in
      *x-mach-binary*) ;;
      *) continue ;;
    esac
    covered=0
    case "$f" in
      "$app/Contents/MacOS/"*) covered=1 ;;
    esac
    while [ "$covered" = "0" ] && IFS= read -r t; do
      [ -n "$t" ] || continue
      case "$f" in
        "$t"|"$t"/*) covered=1; break ;;
      esac
    done <<EOF
$targets
EOF
    [ "$covered" = "1" ] || {
      echo "uncovered Mach-O, nothing would sign it: $f" >&2
      return 1
    }
  done < <(find "$app/Contents" -type f -print0)
}

# Verifies one target and prints how it is signed (ad-hoc vs Developer ID,
# and whether the hardened runtime flag took).
tom_show_identity() {
  local target="$1" line
  line=$(codesign -dvv "$target" 2>&1 |
    grep -E '^(Signature|Authority|CodeDirectory)' |
    sed -E 's/CodeDirectory v=[0-9]+ size=[0-9]+ //' |
    tr '\n' ' ')
  printf '  %s\n     %s\n' "$target" "$line"
}

# Valid code-signing identities in the keychain (empty when none).
tom_keychain_identities() { security find-identity -v -p codesigning 2>/dev/null || true; }

# Version from the bundle's Info.plist, for artifact names.
tom_bundle_version() {
  local plist="$1/Contents/Info.plist" short build
  short=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist" 2>/dev/null || echo 0)
  build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist" 2>/dev/null || echo 0)
  if [ "$short" = "$build" ]; then printf '%s' "$short"; else printf '%s+%s' "$short" "$build"; fi
}

# Submit an artifact to Apple's notarization service ($1), wait for the
# verdict, then staple and validate the ticket into $2. The ticket binds to
# the exact bytes Apple received, so $1 is the artifact Apple sees — a ditto
# zip of a bundle for a .app, the .dmg itself for a disk image — while $2 is
# the artifact the ticket is embedded into. Nothing may touch $2 after
# stapling: the ticket covers the bytes as of the submission.
tom_notarize() {
  local submitted="$1" stapled="$2" out="" rc
  set +e
  out=$(tom_capture xcrun notarytool submit "$submitted" \
    --keychain-profile "$TOM_NOTARY_PROFILE" --wait \
    --no-progress --output-format json)
  rc=$?
  set -e
  if tom_dry; then
    tom_run xcrun stapler staple "$stapled"
    tom_run xcrun stapler validate "$stapled"
    printf 'would be notarized and stapled: %s\n' "$stapled"
    return 0
  fi
  case "$out" in
    *'"status": "Accepted"'*|*'"status":"Accepted"'*) : ;;
    *)
      # A submission that fails to even print a UUID (wrong profile, offline)
      # must still print the log pointer — pipefail would otherwise kill the
      # script silently before the message reaches stderr.
      local id
      id=$(printf '%s' "$out" |
        grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' |
        head -1 || true)
      echo "notarization did not come back Accepted (exit $rc, submission ${id:-unknown})" >&2
      echo "  xcrun notarytool log ${id:-<submission-id>} --keychain-profile $TOM_NOTARY_PROFILE" >&2
      return 1
      ;;
  esac
  tom_run xcrun stapler staple "$stapled"
  tom_run xcrun stapler validate "$stapled"
  echo "notarized and stapled: $stapled"
}
