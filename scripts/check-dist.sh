#!/usr/bin/env sh
# check-dist.sh — 发布 dist 二进制形状门（LR-10）。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="${1:-$ROOT/build/dist/code888}"
[ -x "$BIN" ] || { echo "FAIL: dist binary missing: $BIN" >&2; exit 1; }
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

f=$(file "$BIN")
case "$f" in
  *"with debug_info"*) bad "dist binary has debug_info";;
esac
case "$f" in
  *"not stripped"*) bad "dist binary is not stripped";;
esac
case "$f" in
  *"stripped"*) :;;
  *) bad "dist binary not reported stripped: $f";;
esac

leak=$(strings "$BIN" 2>/dev/null | grep -c "$ROOT" || true)
[ "$leak" = "0" ] || bad "dist binary contains build root paths: $leak"
homeleak=$(strings "$BIN" 2>/dev/null | grep -c "$HOME" || true)
[ "$homeleak" = "0" ] || bad "dist binary contains HOME paths: $homeleak"

size=$(wc -c < "$BIN" | tr -d ' ')
max=$((25 * 1024 * 1024))
[ "$size" -le "$max" ] || bad "dist binary too large: $size > $max"

# 允许的运行时依赖：libc + loader（当前 ldd 实测）。
while IFS= read -r line; do
  case "$line" in
    ""|*linux-vdso*|*libc.so*|*ld-linux*|*"statically linked"*) :;;
    *) bad "unexpected runtime dependency: $line";;
  esac
done <<EOF
$(ldd "$BIN" 2>/dev/null || true)
EOF

json=$("$BIN" version --format json 2>/dev/null) || bad "version --format json failed"
case "$json" in
  *'"commit":"unknown"'*) bad "build commit is unknown";;
  *'"core_rev":"unknown"'*) bad "core rev is unknown";;
  *'"fpc":"unknown"'*) bad "fpc version is unknown";;
esac

bi="$ROOT/build/dist/build-info.json"
tmpj=$(mktemp)
printf '%s\n' "$json" > "$tmpj"
if [ -f "$bi" ]; then
  cmp -s "$bi" "$tmpj" || bad "build-info.json does not match version json"
else
  bad "build/dist/build-info.json missing"
fi
rm -f "$tmpj"
ch="$ROOT/build/dist/core-head.txt"
if [ -f "$ch" ]; then
  if grep -q "$ROOT\|$HOME" "$ch"; then bad "core-head.txt leaks absolute paths"; fi
else
  bad "build/dist/core-head.txt missing"
fi

[ "$fail" -eq 0 ] && echo "PASS: check-dist ($size bytes, stripped, no build paths)"
exit "$fail"
