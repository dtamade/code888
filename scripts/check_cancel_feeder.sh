#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# P0 取消与 feeder 悬挂钉子 harness
# 目标：取消秒返（预取消 RetryWait <1s 即返 True）+ 失败注入后线程计数归零
#   （SSEBridgeLiveCount/SSEFeederLiveCount 回基线，阈值 0 滞留）。
# 原理：编译 tests/provider/test_provider.lpr（P0 新增两用例）并运行全门测；
#   用例内断言计时（<1s）与收束轮询（2s 上限），脚本再断言退出码 0 +
#   输出含两用例行 + Failed: 0。
# 用法：scripts/check_cancel_feeder.sh
# 退出码：0=PASS（取消秒返且零滞留），1=FAIL（含编译/运行/校验任一失败）。
# 只用 nextpas.core.test + 真实 provider.http/feeder 路径；不引公网，不碰 core main。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT/src"
PROV_TEST="$ROOT/tests/provider/test_provider.lpr"
NEXTPAS_CORE="${NEXTPAS_CORE:-$(cd "$ROOT/../nextPas/core" 2>/dev/null && pwd)}"
if [ ! -d "$NEXTPAS_CORE/src" ]; then
  if [ -d "$ROOT/../nextPas/core/src" ]; then
    NEXTPAS_CORE="$ROOT/../nextPas/core"
  # 纵深布局（grok worktree 等）退 $HOME 检出（与 Makefile 缺省、check-core.sh 同序）
  elif [ -d "$HOME/projects/nextPas/core/src" ]; then
    NEXTPAS_CORE="$HOME/projects/nextPas/core"
  fi
fi

fail() { FAILED=1; echo "CHECK-CANCEL-FEEDER FAIL: $1" >&2; exit 1; }

[ -d "$SRC_DIR" ] || fail "src 缺失: $SRC_DIR"
[ -f "$PROV_TEST" ] || fail "门测缺失: $PROV_TEST"
[ -f "$SRC_DIR/code888.provider.http.pas" ] || fail "provider.http 缺失"
[ -f "$SRC_DIR/code888.shared.tokens.pas" ] || fail "shared.tokens 缺失"
[ -f "$SRC_DIR/code888.provider.adaptercommon.pas" ] || fail "adaptercommon 缺失"
[ -d "$NEXTPAS_CORE/src" ] || fail "NEXTPAS_CORE 缺失: $NEXTPAS_CORE (export NEXTPAS_CORE=...)"
command -v fpc >/dev/null 2>&1 || { echo "CHECK-CANCEL-FEEDER FAIL: fpc 缺二进制" >&2; exit 2; }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/cancel-feeder-XXXXXX")" || { echo "CHECK-CANCEL-FEEDER FAIL: mktemp 失败" >&2; exit 2; }
FAILED=0
cleanup() { if [ "$FAILED" = "0" ]; then rm -rf "$TMPD"; else echo "CHECK-CANCEL-FEEDER evidence kept at $TMPD" >&2; fi; }
trap 'cleanup' EXIT INT TERM
LIBD="$TMPD/lib"
mkdir -p "$LIBD" || fail "mkdir 失败"
# 复用 build/lib 预编译 PPU：fresh 重编会触发 fpc bytes.shared 内部 EListError，先填缓存再编；
# 无缓存时退化全量重编（仍按原失败处理，不掩盖真实错误）。
touch "$ROOT/build/.build.lock" 2>/dev/null || true
if flock -s "$ROOT/build/.build.lock" true 2>/dev/null && [ -d "$ROOT/build/lib" ]; then
  cp "$ROOT/build/lib/"*.ppu "$ROOT/build/lib/"*.o "$LIBD/" 2>/dev/null || true
fi

CORE_SRC="$NEXTPAS_CORE/src"
if ! fpc -MObjFPC -Sh -O1 -gl -Sg -FU"$LIBD" -FE"$TMPD" \
  "-Fu$SRC_DIR" "-Fu$CORE_SRC" "-Fi$CORE_SRC" \
  "-o$TMPD/test_provider" "$PROV_TEST" >"$TMPD/build.log" 2>&1; then
  sed 's/^/provider-build: /' "$TMPD/build.log" >&2
  if grep -q "PathWithinRoot" "$TMPD/build.log"; then
    echo "PLAN-ISSUE: tests/provider全门测被域外code888.workspace.permission:667引用core缺失的PathWithinRoot阻塞，与本任务P0两用例无关。" >&2
  fi
  fail "test_provider 编译失败"
fi
[ -x "$TMPD/test_provider" ] || fail "test_provider 二进制缺失"

if ! "$TMPD/test_provider" >"$TMPD/run.log" 2>&1; then
  sed 's/^/provider-run: /' "$TMPD/run.log" >&2
  fail "test_provider 退出码非零"
fi

grep -q "P0 cancel seconds-return" "$TMPD/run.log" \
  || fail "缺取消秒返用例行 (P0 cancel seconds-return)"
grep -q "P0 feeder zero after failure" "$TMPD/run.log" \
  || fail "缺线程归零用例行 (P0 feeder zero after failure)"
grep -q ", 0 failed," "$TMPD/run.log" \
  || fail "Failed 非零（见 run.log）"

echo "CHECK-CANCEL-FEEDER PASS: cancel seconds-return + feeder zero after failure"
