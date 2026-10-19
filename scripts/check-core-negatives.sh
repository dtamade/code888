#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# core 跟随门反例覆盖（scripts/check-core.sh 的可执行反例；口径见 docs/nextpas-core-bridge.md §2.4）：
#   valid 须 PASS；missing-dir / missing-facade / missing-record / malformed-record 四探针须
#   fail-closed（exit 非零）；rev-mismatch（记录 rev ≠ 检出 HEAD）须 PASS —— 跟随最新 main
#   的语义反转就钉在这一条上（旧 pin 门在此处是红，现在是绿）。
#   能力硬门（T-01）三探针：capability-present（假树含标记串 → PASS）、
#   capability-comments-ignored（清单里的 `#` 注释/空行必须被忽略，真串仍须被核到 → PASS）、
#   capability-missing（清单含必然不存在的串 → fail-closed 且报错文本点名该串）。
#   探针自建暂存仅删自身产物（禁 destructive git：不碰 core 工作树内容，只读 rev-parse）。
#   暂存尊重 TMPDIR（共享 /tmp 满时仍可跑）；用法: sh scripts/check-core-negatives.sh [nextpas-core-root]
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
# $5 = 能力清单覆盖（CORE_REQUIRED_SYMBOLS，可选）；$6 = 报错必须点名的子串（可选）。
# record: real=不给记录文件 | mismatch=合法形状但 rev 与检出不同 | malformed=垃圾行
run_probe() {
  name="$1"; expect="$2"; core_arg="$3"; record="$4"; syms="${5:-}"; want_sub="${6:-}"
  D=$(mktemp -d "${TMPDIR:-/tmp}/core-neg-XXXXXX") || { bad "probe $name: mktemp failed"; return; }
  mkdir -p "$D/root/scripts"
  cp "$CORE_SCRIPT" "$D/root/scripts/" || { bad "probe $name: cp failed"; rm -rf "$D"; return; }
  # 真清单随判据一起入场：门禁的清单缺失即红是设计（fail-closed），故假根必须自备清单；
  # 需要造缺能力/含注释场景的探针用 $5 显式覆盖。
  [ -f "$ROOT/scripts/core-required-symbols.txt" ] && cp "$ROOT/scripts/core-required-symbols.txt" "$D/root/scripts/"
  case "$record" in
    mismatch)
      printf 'origin=https://github.com/dtamade/nextPas.git\nrev=0000000000000000000000000000000000000000\ndate=2026-09-24\n' > "$D/root/NEXTPAS_CORE.rev" ;;
    malformed)
      printf 'garbage line\n' > "$D/root/NEXTPAS_CORE.rev" ;;
    real) : ;;
  esac
  if [ -n "$syms" ]; then
    if out=$(CORE_REQUIRED_SYMBOLS="$syms" sh "$D/root/scripts/check-core.sh" "$core_arg" 2>&1); then rc=0; else rc=1; fi
  else
    if out=$(sh "$D/root/scripts/check-core.sh" "$core_arg" 2>&1); then rc=0; else rc=1; fi
  fi
  case "$expect" in
    pass)
      [ "$rc" -eq 0 ] || { bad "probe $name should PASS (rc=$rc)"; printf '%s\n' "$out" | head -3; } ;;
    fail)
      [ "$rc" -ne 0 ] || { bad "probe $name should fail closed (rc=0)"; printf '%s\n' "$out" | head -3; } ;;
  esac
  if [ -n "$want_sub" ]; then
    case "$out" in
      *"$want_sub"*) say "ok: probe $name message names [$want_sub]" ;;
      *) bad "probe $name message does not name [$want_sub]"; printf '%s\n' "$out" | head -3 ;;
    esac
  fi
  [ "$rc" -eq 0 ] && [ "$expect" = "pass" ] && say "ok: probe $name PASS"
  [ "$rc" -ne 0 ] && [ "$expect" = "fail" ] && say "ok: probe $name fail-closed"
  rm -rf "$D"
}

# 假 core（缺 bench facade）：src 下只有 base/test，各含一个能力标记串
# （带 $5 清单是为了**隔离臂**：本探针只允许因「缺 facade」红，能力门不得额外误红）
D_FAKE=$(mktemp -d "${TMPDIR:-/tmp}/core-neg-fake-XXXXXX")
mkdir -p "$D_FAKE/core/src"
printf 'unit nextpas.core.base;\nTCapProbeMarker\n' > "$D_FAKE/core/src/nextpas.core.base.pas"
printf 'unit nextpas.core.test;\n' > "$D_FAKE/core/src/nextpas.core.test.pas"
printf 'TCapProbeMarker\tdeadbeef\t假树隔离臂标记\n' > "$D_FAKE/syms.txt"

run_probe missing-dir fail "$D_FAKE/nonexistent/core" mismatch "$D_FAKE/syms.txt"
run_probe missing-facade fail "$D_FAKE/core" mismatch "$D_FAKE/syms.txt"
run_probe missing-record fail "$CORE" none
run_probe malformed-record fail "$CORE" malformed
run_probe rev-mismatch pass "$CORE" mismatch

# 能力硬门（T-01）正/反臂：假树三 facade 齐（无 git 元数据 → 走 grep -rF 退化解）
D_CAP=$(mktemp -d "${TMPDIR:-/tmp}/core-neg-cap-XXXXXX")
mkdir -p "$D_CAP/core/src"
: > "$D_CAP/core/src/nextpas.core.base.pas"
: > "$D_CAP/core/src/nextpas.core.test.pas"
: > "$D_CAP/core/src/nextpas.core.bench.pas"
printf 'type TCapProbeMarker = record end;\n' > "$D_CAP/core/src/probe.unit.pas"
printf 'TCapProbeMarker\tdeadbeef\t假树正臂（能力在树上）\n' > "$D_CAP/syms-ok.txt"
# 注释与空行必须被忽略：漏忽略＝把 `#` 头当符号核验（T-01 首版实测 24 条误红），
# 该探针同时钉住「忽略注释」与「真串仍被核到」两侧。
printf '# 注释行必须被忽略\n\nTCapProbeMarker\tdeadbeef\t正臂（含注释与空行）\n' > "$D_CAP/syms-comments.txt"
printf 'ZZZ_ABSENT_SYMBOL_T01\tdeadbeef\t假树负臂（必然不存在）\n' > "$D_CAP/syms-missing.txt"
printf 'unit nextpas.core.absent_unit;\tdeadbeef\t假树单元臂负向（单元文件必然不在）\n' > "$D_CAP/syms-unit-missing.txt"

run_probe capability-present pass "$D_CAP/core" mismatch "$D_CAP/syms-ok.txt"
run_probe capability-comments-ignored pass "$D_CAP/core" mismatch "$D_CAP/syms-comments.txt"
run_probe capability-missing fail "$D_CAP/core" mismatch "$D_CAP/syms-missing.txt" ZZZ_ABSENT_SYMBOL_T01
run_probe capability-unit-missing fail "$D_CAP/core" mismatch "$D_CAP/syms-unit-missing.txt" absent_unit.pas

rm -rf "$D_CAP" "$D_FAKE"

if [ "$fail" -ne 0 ]; then
  echo "check-core-negatives: FAILED"
  exit 1
fi
echo "check-core-negatives: PASS (valid + rev-mismatch + capability-present/comment-ignored PASS；missing-dir/missing-facade/missing-record/malformed-record/capability-missing/capability-unit-missing fail-closed 且点名缺口)"
