#!/usr/bin/env bash
# The full dev loop from a clean checkout: regenerate the gitignored bridge
# glue (cargo cannot compile without it), run the Rust tests, build the debug
# dylib that serves BOTH suites, then test and analyze the Flutter app (the
# behavioral spec until Stage 2 deletes it), test TomKit, and build the native
# macOS app last so the loop ends having built the app that actually runs.
# The UI suite is deliberately not here: it drives a launched app for ~35
# minutes and needs the screen unlocked — run it on its own, like its briefs
# always did:
#   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
#     xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
#     -destination 'platform=macOS' test -only-testing:RunnerUITests
set -euo pipefail
cd "$(dirname "$0")/.."

command -v flutter_rust_bridge_codegen >/dev/null || {
  echo "flutter_rust_bridge_codegen not on PATH (pin 2.13.0)" >&2
  exit 1
}

flutter_rust_bridge_codegen generate
cargo test --workspace
cargo build -p tom-bridge
(cd swift && swift test)
(cd app && flutter test && flutter analyze)
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
echo "dev loop green"
