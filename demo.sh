#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"
if ! command -v moon >/dev/null 2>&1 && [ -x "$HOME/.moon/bin/moon" ]; then
  export PATH="$HOME/.moon/bin:$PATH"
fi

echo "==> [1/4] Checking MoonBit Toolchain Version"
moon version --all

echo ""
echo "==> [2/4] Running Pure-MoonBit Cross-Backend Showcase (moon run cmd/demo)"
moon run cmd/demo

echo ""
echo "==> [3/4] Running MoonBit Script-Mode Minimal Demo (moon run demo.mbtx)"
moon run demo.mbtx

if command -v node >/dev/null 2>&1; then
  echo "==> [4/4] Running Git Merge Driver CLI on examples/moonbit_move_edit/"
  ./scripts/moongraft-cli.sh merge \
    examples/moonbit_move_edit/base.mbt \
    examples/moonbit_move_edit/ours.mbt \
    examples/moonbit_move_edit/theirs.mbt

  echo ""
  echo "==> Checking the workflow, a dropped edit and a TOML table conflict"
  sample=examples/config-merge
  cli=./scripts/moongraft-cli.sh
  output="$(mktemp -d)"
  trap 'rm -rf "$output"' EXIT
  "$cli" merge "$sample/base.yml" "$sample/left.yml" "$sample/right.yml" -o "$output/result.yml"
  cat "$output/result.yml"
  "$cli" verify-merge "$sample/base.yml" "$sample/left.yml" "$sample/right.yml" "$output/result.yml" --json

  # These two examples must return a conflict, not an I/O error.
  rc=0
  "$cli" verify-merge "$sample/base.yml" "$sample/left.yml" "$sample/right.yml" "$sample/right.yml" --json || rc=$?
  test "$rc" -eq 1
  rc=0
  "$cli" merge "$sample/base.toml" "$sample/left.toml" "$sample/right.toml" -o "$output/result.toml" || rc=$?
  test "$rc" -eq 1
  grep -q '^<<<<<<< ' "$output/result.toml"
  echo "Verified both expected rejections. The TOML output retains conflict markers."
else
  echo "Node.js unavailable. Skipped CLI and configuration checks." >&2
fi

echo ""
echo "✓ MoonGraft minimal demo completed successfully!"
