#!/usr/bin/env sh
# 发布验收常驻门：可复现入口构建 + version/--help 双跑一致 + 模块门 + 安装路径冒烟
# 用法：make release-check（约 10s；重型门 test/bench-check/smoke-tui 另跑）
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="$ROOT/build/bin/code888"
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

# 1. 入口构建：零警告零提示（强制重编入口两单元，其余用缓存）
touch "$ROOT/programs/code888.lpr" "$ROOT/src/code888.cli.pas"
if ! out=$(make -C "$ROOT" code888 2>&1); then
  bad "entry build failed"; printf '%s\n' "$out"
elif printf '%s\n' "$out" | grep -qiE "warning|note:|error"; then
  bad "entry build not warning-free"; printf '%s\n' "$out" | grep -iE "warning|note:|error"
else
  say "ok: entry build warning-free"
fi

# 2. version 双跑一致 + 内容形状
v1=$("$BIN" version 2>&1); v2=$("$BIN" version 2>&1)
if [ "$v1" != "$v2" ] || [ -z "$v1" ]; then
  bad "version double-run mismatch"
elif ! printf '%s' "$v1" | grep -Eq "^code888 [0-9]+\.[0-9]+\.[0-9]+ \(phase[0-9]+\)$"; then
  bad "version shape unexpected: $v1"
else
  say "ok: version double-run identical ($v1)"
fi

# 3. --help 双跑一致 + 非空
h1=$("$BIN" --help 2>&1); h2=$("$BIN" --help 2>&1)
if [ "$h1" != "$h2" ] || [ -z "$h1" ]; then
  bad "help double-run mismatch"
else
  say "ok: help double-run identical ($(printf '%s' "$h1" | wc -l) lines)"
fi

# 4. 模块门 + 文档门
if make -C "$ROOT" check-modules >/dev/null 2>&1; then
  say "ok: check-modules"
else
  bad "check-modules"
fi
if make -C "$ROOT" docs-check >/dev/null 2>&1; then
  say "ok: docs-check"
else
  bad "docs-check"
fi

# 5. 安装路径冒烟：拷出构建树仍可跑
inst=$(mktemp -d)
trap 'rm -rf "$inst"' EXIT INT TERM
cp "$BIN" "$inst/code888"
iv=$("$inst/code888" version 2>&1)
if [ "$iv" = "$v1" ]; then
  say "ok: install-path smoke ($inst)"
else
  bad "install-path version mismatch: $iv"
fi

if [ "$fail" -ne 0 ]; then
  echo "release-check: FAILED"
  exit 1
fi
echo "release-check: PASS"
