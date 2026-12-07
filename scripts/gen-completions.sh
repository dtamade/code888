#!/usr/bin/env sh
# gen-completions.sh — 生成发布用 bash/zsh completion（LR-12）。
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="${1:-$ROOT/build/dist/code888}"
OUT="${2:-$ROOT/build/dist/completions}"
[ -x "$BIN" ] || { echo "FAIL: binary missing: $BIN" >&2; exit 1; }
mkdir -p "$OUT"
h=$(mktemp -d)
trap 'rm -rf "$h"' EXIT INT TERM
CODE888_HOME="$h" "$BIN" completion bash > "$OUT/code888.bash"
CODE888_HOME="$h" "$BIN" completion zsh > "$OUT/code888.zsh"
echo "PASS: completions -> $OUT"
