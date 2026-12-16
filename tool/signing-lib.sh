# Shared plumbing for tool/sign-macos.sh, tool/notarize-macos.sh and
# tool/distribute-macos.sh: one place where the signing identity, the notary
# profile and the dry-run switch get resolved. Sourced, never run.
#
# Standing configuration lives in tool/signing.env (gitignored; see
# tool/signing.example.env for the template). A variable that is already set
# when a script starts beats the file — the file is this machine's default,
# the command line is today's deliberate override. The file is parsed as data
# (KEY=VALUE lines for the known keys only), never sourced: it configures the
# scripts, it cannot run code in them. It is still trusted configuration —
# machine-local, gitignored, and worth reviewing like any other local secret.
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
    # The file is data, never a script: only KEY=VALUE lines whose key is one
    # of TOM_CONFIG_KEYS are honoured, comments and blanks are skipped, and
    # anything else is reported and ignored — sourcing it would let this file
    # run arbitrary code in every signing script. Trust still matters (the
    # file picks this machine's identity and notary profile), so it stays
    # gitignored and machine-local; what it can no longer do is execute.
    local line value
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in ''|'#'*) continue ;; esac
      key="${line%%=*}"
      value="${line#*=}"
      case " $TOM_CONFIG_KEYS " in
        *" $key "*) ;;
        *) echo "signing.env: ignoring unsupported entry: $key" >&2; continue ;;
      esac
      # One layer of matching quotes comes off, as sourcing would have done.
      case "$value" in
        \"*\") value="${value#\"}"; value="${value%\"}" ;;
        \'*\') value="${value#\'}"; value="${value%\'}" ;;
      esac
      printf -v "$key" '%s' "$value"
    done < "$file"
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

# A command line worth copy-pasting: every argument goes through printf '%q',
# so whatever a log line shows pastes back exactly — plain words still print
# bare, anything with a space, quote or shell metacharacter comes out escaped
# instead of wrapped in a quoting scheme that lies about embedded quotes.
tom_pretty() {
  local out="" arg
  for arg in "$@"; do
    out="$out $(printf '%q' "$arg")"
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

# The hook-absence proof (Review Focus 3): no Mach-O in the bundle may name a
# TOM_TEST_* launch seam. The match is the TOM_TEST_ prefix itself, so a seam
# added later is covered the day it lands — no key list to keep in sync.
# Fails CLOSED: an enumeration, classification or scan error stops the release
# rather than passing a bundle nobody proved clean. Every file in the bundle
# is considered, not just the two directories the first version of this check
# looked at.
tom_check_hooks() {
  local bundle="$1" list binary mime scan count rc hooks=0
  list="$(mktemp)"
  # shellcheck disable=SC2064 # $list is this function's own mktemp path
  trap "rm -f '$list'" RETURN
  if ! find "$bundle" -type f -print0 > "$list"; then
    echo "hook proof: cannot enumerate $bundle" >&2
    return 1
  fi
  while IFS= read -r -d '' binary; do
    # Fail closed before anything else: an unreadable file answers nothing
    # (`file` prints "cannot open" and still exits 0 on this macOS), so a
    # silence-is-consent scan would let it sail through unproven.
    if [ ! -r "$binary" ]; then
      echo "hook proof: cannot read $binary" >&2
      return 1
    fi
    if ! mime="$(file -b --mime-type "$binary" 2>/dev/null)"; then
      echo "hook proof: cannot classify $binary" >&2
      return 1
    fi
    case "$mime" in
      *x-mach-binary*) ;;
      *) continue ;;
    esac
    # strings and grep are separated on purpose: grep -c exits 1 on zero
    # matches (the normal clean result), so folding them into one pipeline
    # would make a clean binary and a failed scan indistinguishable. The
    # exit status is captured for the same reason: 1 is "no matches", but
    # anything >= 2 (unreadable input, bad pattern) is a failed scan and
    # fails closed, never a clean result.
    if ! scan="$(strings "$binary")"; then
      echo "hook proof: cannot scan $binary" >&2
      return 1
    fi
    rc=0
    count="$(printf '%s\n' "$scan" | grep -cF 'TOM_TEST_' 2>/dev/null)" || rc=$?
    case "$rc" in
      0) ;;
      1) count=0 ;;
      *)
        echo "hook proof: cannot scan $binary for hooks" >&2
        return 1
        ;;
    esac
    hooks=$((hooks + count))
  done < "$list"
  [ "$hooks" -eq 0 ] || {
    echo "release bundle $bundle names $hooks TOM_TEST_* hook strings" >&2
    return 1
  }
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
