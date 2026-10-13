#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# core pin 单源校验（见 NEXTPAS_CORE.pin + docs/nextpas-core-bridge.md §2.4）
# 规则：缺 pin / 格式错 / 本地 HEAD 与 pin rev 不一致即红（exit 1）。
# 用法: sh scripts/check-core-pin.sh [nextpas-core-root]
#   root 缺省取 $NEXTPAS_CORE，否则取 sibling ../nextPas/core（与 Makefile 一致）。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PIN="$ROOT/NEXTPAS_CORE.pin"
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

# 1. pin 存在
if [ ! -f "$PIN" ]; then
  bad "NEXTPAS_CORE.pin missing: $PIN"
  echo "check-core-pin: FAILED"
  exit 1
fi

# 2. pin 格式：仅允许注释/空行 + origin=/rev=/date= 各恰一次
origin=""; rev=""; date=""
n_origin=0; n_rev=0; n_date=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    ""|"#"*) continue;;
    origin=*) n_origin=$((n_origin + 1)); origin=${line#origin=};;
    rev=*) n_rev=$((n_rev + 1)); rev=${line#rev=};;
    date=*) n_date=$((n_date + 1)); date=${line#date=};;
    *) bad "pin format: unexpected line: $line";;
  esac
done < "$PIN"
[ "$n_origin" -eq 1 ] || bad "pin format: origin= must appear exactly once (found $n_origin)"
[ "$n_rev" -eq 1 ] || bad "pin format: rev= must appear exactly once (found $n_rev)"
[ "$n_date" -eq 1 ] || bad "pin format: date= must appear exactly once (found $n_date)"
case "$origin" in
  ""|*" "*|*"	"*) bad "pin format: origin must be a non-empty URL without whitespace";;
  *"://"*|*"@"*) :;;
  *) bad "pin format: origin not a remote URL: $origin";;
esac
case "$rev" in
  ????????????????????????????????????????)
    case "$rev" in
      *[!0-9a-f]* ) bad "pin format: rev must be 40 lowercase hex chars";;
    esac;;
  *) bad "pin format: rev must be 40 lowercase hex chars (full hash, no branch/abbrev)";;
esac
case "$date" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) :;;
  *) bad "pin format: date must be YYYY-MM-DD";;
esac
if [ "$fail" -ne 0 ]; then
  echo "check-core-pin: FAILED"
  exit 1
fi

# 3. core 检出存在（沿用旧 make check-core 文件断言，不降低门槛）
CORE="${1:-${NEXTPAS_CORE:-$ROOT/../nextPas/core}}"
CORE_SRC="$CORE/src"
[ -d "$CORE_SRC" ] || { bad "NEXTPAS_CORE src missing: $CORE_SRC (set NEXTPAS_CORE to nextPas/core root)"; }
[ -f "$CORE_SRC/nextpas.core.base.pas" ] || bad "nextpas.core.base.pas not found under $CORE_SRC"
[ -f "$CORE_SRC/nextpas.core.test.pas" ] || bad "nextpas.core.test.pas missing"
[ -f "$CORE_SRC/nextpas.core.bench.pas" ] || bad "nextpas.core.bench.pas missing"
if [ "$fail" -ne 0 ]; then
  echo "check-core-pin: FAILED"
  exit 1
fi

# 4. HEAD 漂移：本地检出 HEAD 须等于 pin rev（升级须显式改 pin）
GITDIR=""
if [ -e "$CORE/.git" ]; then GITDIR="$CORE"
elif [ -e "$CORE/../.git" ]; then GITDIR="$CORE/.."
fi
if [ -z "$GITDIR" ]; then
  say "note: no .git under $CORE; skip drift check"
elif ! command -v git >/dev/null 2>&1; then
  say "note: git not found; skip drift check"
else
  head=$(git -C "$GITDIR" rev-parse HEAD 2>/dev/null) || head=""
  if [ -z "$head" ]; then
    say "note: cannot read HEAD in $GITDIR; skip drift check"
  elif [ "$head" != "$rev" ]; then
    bad "core HEAD drift: checkout $head != pin rev $rev (upgrade explicitly: edit NEXTPAS_CORE.pin)"
  else
    say "ok: HEAD matches pin rev $rev"
  fi
  cdate=$(git -C "$GITDIR" log -1 --format=%ad --date=short 2>/dev/null) || cdate=""
  if [ -n "$cdate" ] && [ "$cdate" != "$date" ]; then
    say "note: pin date $date != commit date $cdate (rev authoritative)"
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "check-core-pin: FAILED"
  exit 1
fi
say "check-core-pin: PASS ($origin @ $rev $date)"
