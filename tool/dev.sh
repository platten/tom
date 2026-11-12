#!/usr/bin/env bash
# The full dev loop from a clean checkout: run the Rust tests, build the debug
# dylib TomKit's tests dlopen, test TomKit, and build the native macOS app last
# so the loop ends having built the app that actually runs.
# The UI suite is deliberately not here: it drives a launched app for ~35
# minutes and needs the screen unlocked — run it on its own, like its briefs
# always did:
#   DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
#     xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
#     -destination 'platform=macOS' test -only-testing:RunnerUITests
set -euo pipefail
cd "$(dirname "$0")/.."

cargo test --workspace
cargo build -p tom-bridge
(cd swift && swift test)
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  xcodebuild -project app/macos/Runner.xcodeproj -scheme Runner \
  -configuration Debug -derivedDataPath app/build/macos build
echo "dev loop green"
