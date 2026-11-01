#!/bin/sh
# check-toolchain.sh — 构建/验收工具链基线（R882 T0.8）。
#
# 目标：把 FPC 版本、目标三元组、core 检出与 tmux 可用性变成可重复的前置门；
# 失败时给出确定绕过路径（升级/切换 FPC 或显式设置 FPC/NEXTPAS_CORE）。
#
# 用法：
#   sh scripts/check-toolchain.sh
#   FPC=/path/to/fpc sh scripts/check-toolchain.sh
#   CODE888_FPC_MIN=3.3.1 CODE888_REQUIRE_TMUX=1 sh scripts/check-toolchain.sh
# 退出：0=基线满足；1=版本/目标/工具缺失。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
FPC_BIN=${FPC:-fpc}
FPC_MIN=${CODE888_FPC_MIN:-3.3.1}
REQUIRE_TMUX=${CODE888_REQUIRE_TMUX:-0}

fail=0
bad() { echo "check-toolchain: FAIL: $*"; fail=1; }

command -v "$FPC_BIN" >/dev/null 2>&1 || {
  bad "fpc not found: $FPC_BIN (bypass: FPC=/path/to/fpc)"
  exit 1
}

FPC_VER=$("$FPC_BIN" -iV 2>/dev/null | tr -d '[:space:]')
FPC_TARGET_OS=$("$FPC_BIN" -iTO 2>/dev/null | tr -d '[:space:]' || true)
FPC_TARGET_CPU=$("$FPC_BIN" -iTP 2>/dev/null | tr -d '[:space:]' || true)

# 版本比较：只取 major.minor.patch，忽略 -hash/日期后缀。
ver_ok=$(awk -v v="$FPC_VER" -v m="$FPC_MIN" '
  function nums(s, a,   n, i, p) {
    n = split(s, a, ".")
    for (i = 1; i <= n; i++) {
      p = index(a[i], "-")
      if (p > 0) a[i] = substr(a[i], 1, p - 1)
    }
    return n
  }
  BEGIN {
    nv = nums(v, av); nm = nums(m, am)
    for (i = 1; i <= 3; i++) {
      x = (i <= nv ? av[i] + 0 : 0)
      y = (i <= nm ? am[i] + 0 : 0)
      if (x > y) { print "yes"; exit }
      if (x < y) { print "no"; exit }
    }
    print "yes"
  }')
[ "$ver_ok" = "yes" ] || bad "fpc $FPC_VER < required $FPC_MIN"

case "$FPC_TARGET_CPU" in
  x86_64|aarch64) : ;;
  *) bad "unexpected target CPU: ${FPC_TARGET_CPU:-unknown} (expected x86_64/aarch64)" ;;
esac
case "$FPC_TARGET_OS" in
  linux|darwin) : ;;
  *) bad "unexpected target OS: ${FPC_TARGET_OS:-unknown} (expected linux/darwin)" ;;
esac

# core 检出：与 Makefile 同序（显式 NEXTPAS_CORE 最高优先）。
if [ -n "${NEXTPAS_CORE:-}" ]; then
  CORE="$NEXTPAS_CORE"
else
  CORE=$(sh "$ROOT/scripts/core-resolve.sh" 2>/dev/null || true)
fi
if [ -z "${CORE:-}" ] || [ ! -d "$CORE/src" ]; then
  bad "core checkout missing (bypass: NEXTPAS_CORE=/path/to/nextPas/core)"
else
  CORE_REV=$(git -C "$CORE" rev-parse --short HEAD 2>/dev/null || echo "unknown")
  CORE_DIRTY=$(git -C "$CORE" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
fi

TMUX_VER=$(tmux -V 2>/dev/null || true)
if [ -z "$TMUX_VER" ]; then
  if [ "$REQUIRE_TMUX" = "1" ]; then
    bad "tmux missing (required by check-tui-pty)"
  else
    echo "check-toolchain: note: tmux not found (PTY gate unavailable; set CODE888_REQUIRE_TMUX=1 to fail)"
  fi
fi

echo "check-toolchain: fpc=$FPC_VER target=${FPC_TARGET_CPU:-?}-${FPC_TARGET_OS:-?} min=$FPC_MIN"
echo "check-toolchain: core=${CORE:-?} rev=${CORE_REV:-?} dirty=${CORE_DIRTY:-?}"
echo "check-toolchain: tmux=${TMUX_VER:-missing} kernel=$(uname -sr)"

if [ "$fail" -eq 0 ]; then
  echo "PASS: check-toolchain"
fi
exit "$fail"
