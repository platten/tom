#!/usr/bin/env bash
# Set up — or simply audit — the macOS environment every other tool/ script
# assumes: the Rust toolchain behind cargo test (edition 2024 means 1.85 or
# newer), the Swift toolchain behind the Swift suite, Xcode — its license and
# its first-launch pieces included — behind every xcodebuild, and the honest
# state of the Developer-ID material behind the release scripts. Passwordless
# installs it performs (only under --install-rustup; rustup is user-scoped
# and reversible); everything that needs sudo, an Apple account, or the
# App Store it prints as the exact command and leaves to the human —
# accepting Apple's license and moving the
# active developer directory are the machine's decisions, and signing secrets
# never pass through a setup script at all. ./tool/sign-macos.sh status stays
# the one authority on the identity path; this script only reports whether
# there is an identity to find.
#
#   tool/setup-macos.sh            audit, and report what is owed
#   tool/setup-macos.sh --check    audit only; install nothing
#   tool/setup-macos.sh --verify   also run ./tool/dev.sh when ready enough
#   tool/setup-macos.sh --install-rustup
#                                  opt in to a rustup install: the installer
#                                  is fetched to a file and checked against a
#                                  pinned sha256 before it runs — a live
#                                  installer is never piped into a shell
#
# The UI suite stays manual like its own briefs: ~35 minutes, the screen
# unlocked, one run at a time, nothing else building — dev.sh's header keeps
# the command, and a locked screen is how a run dies in its first minute
# ("Timed out while enabling automation mode") without executing a test.
set -euo pipefail
# The usage text is the header comment, read before the cd so $0 still means
# what the caller wrote.
usage=$(sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//')
cd "$(dirname "$0")/.."

install_rustup=no
verify=no
for arg in "$@"; do
  case "$arg" in
    --check)  install_rustup=no ;;
    --verify) verify=yes ;;
    --install-rustup) install_rustup=yes ;;
    -h|--help) printf '%s\n' "$usage"; exit 0 ;;
    *) echo "usage: setup-macos.sh [--check] [--verify] [--install-rustup]" >&2; exit 2 ;;
  esac
done

todos=''
fails=''
ok()   { printf '  ok    %s\n' "$*"; }
note() { printf '  note  %s\n' "$*"; }
todo() { printf '  todo  %s\n' "$1"
         [ $# -gt 1 ] && todos="${todos}$1
    $2
"
         return 0; }
fail() { printf '  FAIL  %s\n' "$1"; fails="${fails}$1"$'\n'; return 0; }
header() { printf '\n%s\n' "$1"; }

# version_at_least NEED HAVE — dot-separated, the first two fields decide.
version_at_least() {
  awk -v need="$1" -v have="$2" 'BEGIN{
    split(need, n, "."); split(have, h, ".")
    for (i = 1; i <= 2; i++) {
      if (h[i]+0 > n[i]+0) exit 0
      if (h[i]+0 < n[i]+0) exit 1
    }
    exit 0
  }'
}

header 'the machine itself'
[ "$(uname -s)" = Darwin ] || { echo 'setup-macos.sh audits a macOS machine; this is not one' >&2; exit 1; }
os_major=$(sw_vers -productVersion | cut -d. -f1)
if [ "$os_major" -ge 26 ]; then
  ok "macOS $(sw_vers -productVersion) (the app's floor is 26)"
else
  fail "macOS $(sw_vers -productVersion) — the app's floor is 26; nothing builds the Runner here until the OS is upgraded"
fi

# The active developer directory is the one xcrun/xcodebuild use with no
# prefix; dev.sh and the release scripts default DEVELOPER_DIR to Xcode's own
# path, so a Command-Line-Tools-active machine still builds — the license and
# components are what actually gate xcodebuild.
devdir=$(xcode-select -p 2>/dev/null || true)
if [ -z "$devdir" ]; then
  todo 'no active developer directory — no swift, no xcrun, no git' 'xcode-select --install'
elif [ "$devdir" = "/Applications/Xcode.app/Contents/Developer" ]; then
  ok "developer directory: $devdir"
else
  note "developer directory: $devdir (Command Line Tools; dev.sh's DEVELOPER_DIR default covers builds, but the switch below is the permanent answer)"
  todo 'make Xcode the active developer directory' 'sudo xcode-select -s /Applications/Xcode.app/Contents/Developer'
fi

# Full Xcode, probed by path so the answer does not depend on which directory
# is active or whether DEVELOPER_DIR is exported. The app floor is macOS 26,
# which means the macOS 26 SDK, which means a recent Xcode.
xcode='/Applications/Xcode.app'
xcode_have=no
if [ -d "$xcode" ]; then
  xcode_ver=$("$xcode/Contents/Developer/usr/bin/xcodebuild" -version 2>/dev/null | head -1 | awk '{print $2}' || true)
  if [ -n "$xcode_ver" ] && version_at_least 26 "$xcode_ver"; then
    xcode_have=yes
    ok "Xcode $xcode_ver at $xcode"
  else
    fail "Xcode ${xcode_ver:-unreadable} at $xcode — the app needs a macOS 26-SDK Xcode"
  fi
  # The license probe runs through Xcode's own xcrun because every build here
  # ends up using Xcode's toolchain whether the switch happened or not.
  license_probe=$("$xcode/Contents/Developer/usr/bin/xcrun" clang -v 2>&1 || true)
  if printf '%s' "$license_probe" | grep -qi licen; then
    todo 'the Xcode license is not accepted — xcodebuild refuses until it is' \
         'sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch'
  else
    ok 'Xcode license accepted'
  fi
else
  fail 'no Xcode at /Applications/Xcode.app — the Runner build, the UI suite and the release scripts all need full Xcode, not just the Command Line Tools'
fi

# Everything below reads the toolchain the build scripts will read: the same
# default dev.sh applies, kept only where Xcode actually exists.
if [ "$xcode_have" = yes ]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$xcode/Contents/Developer}"
fi

header 'the Rust half (cargo test --workspace)'
cargo_have=no
# rustup installs into ~/.cargo/bin and edits the profiles for *new* shells;
# this script's own shell may predate that, so the file is trusted before PATH.
if ! command -v cargo >/dev/null && [ -x "$HOME/.cargo/bin/cargo" ]; then
  # shellcheck disable=SC1091
  . "$HOME/.cargo/env"
fi
if command -v cargo >/dev/null; then
  cargo_have=yes
elif [ "$install_rustup" = yes ]; then
  if ! command -v curl >/dev/null; then
    fail 'no cargo and no curl to fetch rustup'
  else
    # Never pipe a live installer into a shell: fetch it to a file, check its
    # sha256 against the pin below, and only then run it. The pin covers
    # upstream's bootstrap script; when rustup changes it, the check fails
    # loudly and updating the pin (or installing by hand) is the fix — never
    # a silent run of unverified bytes.
    # Pinned 2026-12-16 from https://sh.rustup.rs.
    rustup_installer_sha256=d890e2fef6fa991b19cde2e608199bc1dca4e37f41f884edf8849ff693048de6
    note 'cargo is missing — installing rustup from the pinned installer (user-scoped, no sudo, adds ~/.cargo/bin)'
    installer=$(mktemp)
    if curl --proto '=https' --tlsv1.2 -sSfL https://sh.rustup.rs -o "$installer" &&
       [ "$(shasum -a 256 "$installer" | awk '{print $1}')" = "$rustup_installer_sha256" ]; then
      if sh "$installer" -s -- -y >/dev/null; then
        # shellcheck disable=SC1091
        . "$HOME/.cargo/env"
        command -v cargo >/dev/null && cargo_have=yes
      else
        fail 'rustup install failed — the installer output above says why'
      fi
    else
      fail 'rustup installer failed its sha256 check — upstream changed the bootstrap; update the pin in setup-macos.sh or install rustup by hand from https://rustup.rs'
    fi
    rm -f "$installer"
  fi
else
  todo 'cargo missing — nothing was installed' \
       'run ./tool/setup-macos.sh --install-rustup (pinned-checksum install), or install rustup from https://rustup.rs'
fi
if [ "$cargo_have" = yes ]; then
  cargo_ver=$(cargo --version | awk '{print $2}')
  if version_at_least 1.85 "$cargo_ver"; then
    ok "cargo $cargo_ver (edition 2024 wants 1.85+)"
  elif command -v rustup >/dev/null; then
    if [ "$install_rustup" = yes ]; then
      note "cargo $cargo_ver is below the 1.85 edition-2024 floor — rustup update stable"
      rustup update stable >/dev/null && cargo_ver=$(cargo --version | awk '{print $2}')
      if version_at_least 1.85 "$cargo_ver"; then ok "cargo $cargo_ver now"; else fail "rustup update left cargo at $cargo_ver"; fi
    else
      todo "cargo $cargo_ver is below the 1.85 edition-2024 floor" 'rustup update stable'
    fi
  else
    todo "cargo $cargo_ver is below the 1.85 edition-2024 floor and rustup is not what installed it" \
         'upgrade however your Rust came (brew upgrade rust, or install rustup and use it)'
  fi
fi

header 'the Swift half (swift test) and the xcodebuild half'
if swift_ver=$(swift --version 2>/dev/null | sed -nE 's/.*Apple Swift version ([0-9]+(\.[0-9]+)*).*/\1/p' | head -1); then
  :
fi
if [ -n "${swift_ver:-}" ]; then
  if version_at_least 6.0 "$swift_ver"; then
    ok "swift $swift_ver (the suite builds Swift 6 strict concurrency)"
  else
    fail "swift $swift_ver — TomKit is Swift 6; the toolchain is too old"
  fi
else
  fail 'no swift compiler — there is no usable developer directory above'
fi
if sdk_ver=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null); then
  if version_at_least 26 "$sdk_ver"; then
    ok "macOS SDK $sdk_ver (the app's floor is 26)"
  else
    fail "macOS SDK $sdk_ver — the app's floor is 26; a newer Xcode (or CLT, for the library alone) is needed"
  fi
else
  fail 'xcrun cannot name the macOS SDK — no usable developer directory above'
fi

header 'the deployment material (reported, never touched — sign-macos.sh status is the authority)'
if [ -f tool/signing.env ]; then
  ok 'tool/signing.env present'
else
  note 'tool/signing.env absent — ad-hoc mode; copy tool/signing.example.env over it when an Apple Developer account exists'
fi
identities=$(security find-identity -v -p codesigning 2>/dev/null |
  sed -nE 's/^[[:space:]]*([0-9]+) valid identities found.*/\1/p' || true)
note "${identities:-0} valid code-signing identities in the keychain"
if [ "${identities:-0}" -eq 0 ]; then
  note 'no Developer ID yet — release-macos.sh and distribute-macos.sh still run and say so honestly (ad-hoc, local-only); ./tool/sign-macos.sh status lists what a real signature would need'
fi

header 'what each entry point can do on this machine right now'
rust_ready=no; [ "$cargo_have" = yes ] && version_at_least 1.85 "${cargo_ver:-0}" && rust_ready=yes
swift_ready=no
if [ "$rust_ready" = yes ] && [ -n "${swift_ver:-}" ] && version_at_least 6.0 "$swift_ver" \
   && [ -n "${sdk_ver:-}" ] && version_at_least 26 "$sdk_ver"; then
  swift_ready=yes
fi
app_ready=no
if [ "$swift_ready" = yes ] && [ "$xcode_have" = yes ] \
   && ! printf '%s' "${license_probe:-}" | grep -qi licen; then
  app_ready=yes
fi
cap() { printf '  %-34s %s\n' "$1" "$2"; }
cap 'cargo test --workspace'  "$([ "$rust_ready" = yes ] && echo ready || echo 'not yet — see the Rust half above')"
cap '(cd swift && swift test)' "$([ "$swift_ready" = yes ] && echo ready || echo 'not yet — swift test needs the dylib cargo builds and a Swift 6 / macOS 26-SDK toolchain')"
cap './tool/dev.sh'           "$([ "$app_ready" = yes ] && echo ready || echo 'not yet — its xcodebuild step wants licensed full Xcode')"
cap 'the RunnerUITests suite' "$([ "$app_ready" = yes ] && echo 'ready — with the screen unlocked, nothing else building, ~35 min' || echo 'not yet — it is exactly ./tool/dev.sh plus a launched app')"
cap './tool/release-macos.sh' "$([ "$app_ready" = yes ] && echo 'ready (ad-hoc mode without an identity)' || echo 'not yet — it starts with a release xcodebuild')"
cap './tool/distribute-macos.sh' "$([ "$app_ready" = yes ] && echo 'ready — a real notarized DMG additionally needs signing.env + identity + notary profile (sign-macos.sh status)' || echo 'not yet')"

if [ "$verify" = yes ]; then
  header 'verification'
  if [ "$app_ready" = yes ]; then
    ./tool/dev.sh
  else
    note '--verify skipped — dev.sh cannot go green before the app half is ready'
  fi
fi

if [ -n "$fails" ]; then
  printf '\nbroken beyond a printed fix:\n%s' "$fails"
  [ -z "$todos" ] || printf 'and still owed:\n%s' "$todos"
  exit 1
fi
if [ -n "$todos" ]; then
  printf '\nstill owed (run these yourself — they need sudo or an account):\n%s' "$todos"
fi
printf '\nenvironment audited%s\n' "$([ "$verify" = yes ] && [ "$app_ready" = yes ] && echo ', dev loop run')"
