#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# core 跟随门反例覆盖（scripts/check-core.sh 的可执行反例；口径见 docs/nextpas-core-bridge.md §2.4）：
#   valid 须 PASS；missing-dir / missing-facade / missing-record / malformed-record 四探针须
#   fail-closed（exit 非零）；rev-mismatch（记录 rev ≠ 检出 HEAD）须 PASS —— 跟随最新 main
#   的语义反转就钉在这一条上（旧 pin 门在此处是红，现在是绿）。
# 探针自建暂存仅删自身产物（禁 destructive git：不碰 core 工作树内容，只读 rev-parse）。
# 暂存尊重 TMPDIR（共享 /tmp 满时仍可跑）；用法: sh scripts/check-core-negatives.sh [nextpas-core-root]
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CORE_SCRIPT="$ROOT/scripts/check-core.sh"
if [ "${1:-}" != "" ]; then
  CORE="$1"
elif [ "${NEXTPAS_CORE:-}" != "" ]; then
  CORE="$NEXTPAS_CORE"
elif [ -d "$ROOT/../nextPas/core/src" ]; then
  CORE="$ROOT/../nextPas/core"
else
  CORE="$HOME/projects/nextPas/core"
fi
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

[ -f "$CORE_SCRIPT" ] || { bad "core gate script missing: $CORE_SCRIPT"; echo "check-core-negatives: FAILED"; exit 1; }

# 1. valid（真检出 + 真记录）须 PASS
if out=$(sh "$CORE_SCRIPT" "$CORE" 2>&1); then
  say "ok: valid PASS"
else
  bad "valid core should PASS"; printf '%s\n' "$out" | head -5
fi

# 探针：check-core.sh 以自身路径推导 ROOT，故拷贝脚本到假根下再跑。
# record: real=不给记录文件 | mismatch=合法形状但 rev 与检出不同 | malformed=垃圾行
run_probe() {
  name="$1"; expect="$2"; core_arg="$3"; record="$4"
  D=$(mktemp -d "${TMPDIR:-/tmp}/core-neg-XXXXXX") || { bad "probe $name: mktemp failed"; return; }
  mkdir -p "$D/root/scripts"
  cp "$CORE_SCRIPT" "$D/root/scripts/" || { bad "probe $name: cp failed"; rm -rf "$D"; return; }
  case "$record" in
    mismatch)
      printf 'origin=https://github.com/dtamade/nextPas.git\nrev=0000000000000000000000000000000000000000\ndate=2026-09-24\n' > "$D/root/NEXTPAS_CORE.rev" ;;
    malformed)
      printf 'garbage line\n' > "$D/root/NEXTPAS_CORE.rev" ;;
    real) : ;;
  esac
  if out=$(sh "$D/root/scripts/check-core.sh" "$core_arg" 2>&1); then rc=0; else rc=1; fi
  case "$expect" in
    pass)
      [ "$rc" -eq 0 ] || { bad "probe $name should PASS (rc=$rc)"; printf '%s\n' "$out" | head -3; } ;;
    fail)
      [ "$rc" -ne 0 ] || { bad "probe $name should fail closed (rc=0)"; printf '%s\n' "$out" | head -3; } ;;
  esac
  [ "$rc" -eq 0 ] && [ "$expect" = "pass" ] && say "ok: probe $name PASS"
  [ "$rc" -ne 0 ] && [ "$expect" = "fail" ] && say "ok: probe $name fail-closed"
  rm -rf "$D"
}

# 假 core（缺 bench facade）：src 下只有 base/test
D_FAKE=$(mktemp -d "${TMPDIR:-/tmp}/core-neg-fake-XXXXXX")
mkdir -p "$D_FAKE/core/src"
: > "$D_FAKE/core/src/nextpas.core.base.pas"
: > "$D_FAKE/core/src/nextpas.core.test.pas"

run_probe missing-dir fail "$D_FAKE/nonexistent/core" mismatch
run_probe missing-facade fail "$D_FAKE/core" mismatch
run_probe missing-record fail "$CORE" none
run_probe malformed-record fail "$CORE" malformed
run_probe rev-mismatch pass "$CORE" mismatch

rm -rf "$D_FAKE"

if [ "$fail" -ne 0 ]; then
  echo "check-core-negatives: FAILED"
  exit 1
fi
echo "check-core-negatives: PASS (valid + rev-mismatch PASS; missing-dir/missing-facade/missing-record/malformed-record fail-closed)"
