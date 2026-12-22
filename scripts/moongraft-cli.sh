#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
JS_ENTRY="$ROOT_DIR/_build/js/release/build/cmd/main/main.js"

# Ask Moon to check its incremental build graph on every source checkout.
# Git may invoke the driver from a shell without the user's interactive PATH.
MOON_BIN="${MOON_BIN:-$(command -v moon || echo "$HOME/.moon/bin/moon")}"
if [ -x "$MOON_BIN" ]; then
  "$MOON_BIN" -C "$ROOT_DIR" build --target js --release --quiet >/dev/null
elif [ ! -f "$JS_ENTRY" ]; then
  echo "MoonBit is required to build the JS CLI" >&2
  exit 2
fi

exec node "$JS_ENTRY" "$@"
