#!/usr/bin/env bash
# The full dev loop from a clean checkout: regenerate the gitignored bridge
# glue (cargo cannot compile without it), run the Rust tests, build the debug
# dylib the Flutter tests dlopen, then test and analyze the app.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v flutter_rust_bridge_codegen >/dev/null || {
  echo "flutter_rust_bridge_codegen not on PATH (pin 2.13.0)" >&2
  exit 1
}

flutter_rust_bridge_codegen generate
cargo test --workspace
cargo build -p tom-bridge
(cd app && flutter test && flutter analyze)
echo "dev loop green"
