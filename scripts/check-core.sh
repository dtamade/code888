#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# core 跟随门（口径见 docs/nextpas-core-bridge.md §2.4）：
#   开发口径 = 直接消费最新 nextpas.core main，不锁 rev。本门三分工：
#     ① 检出存在性/完整性（core/src + base/test/bench 三 facade）缺失即红；
#     ② 记录 NEXTPAS_CORE.rev 三键（origin/rev/date）可解析，缺/坏即红（发布取码依赖）；
#     ③ 检出事实（rev/branch/date/src 脏数 + 相对 origin/main 领先落后）打印并写
#        build/core-head.txt 证据。
#   HEAD 与记录 rev 不一致属常态（记录 = 最近一次全量验证点），只报 note，永不因此红。
#   CRLF 容错：记录文件在 Windows 检出（autocrlf）下可能变 CRLF，三键解析剥尾 CR（.gitattributes 另钉 LF）。
# 用法: sh scripts/check-core.sh [nextpas-core-root]
#   root 缺省取 $NEXTPAS_CORE，否则 sibling ../nextPas/core，再退 $HOME/projects/nextPas/core。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REVFILE="$ROOT/NEXTPAS_CORE.rev"
fail=0

say() { printf '%s\n' "$*"; }
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }

# core 检出解析（与 Makefile 的 NEXTPAS_CORE 缺省同序）
if [ "${1:-}" != "" ]; then
  CORE="$1"
elif [ "${NEXTPAS_CORE:-}" != "" ]; then
  CORE="$NEXTPAS_CORE"
elif [ -d "$ROOT/../nextPas/core/src" ]; then
  CORE="$ROOT/../nextPas/core"
else
  CORE="$HOME/projects/nextPas/core"
fi
CORE_SRC="$CORE/src"

# 1. 存在性/完整性
[ -d "$CORE_SRC" ] || bad "nextpas.core src missing: $CORE_SRC (set NEXTPAS_CORE to the nextPas/core root)"
[ -f "$CORE_SRC/nextpas.core.base.pas" ] || bad "nextpas.core.base.pas not found under $CORE_SRC"
[ -f "$CORE_SRC/nextpas.core.test.pas" ] || bad "nextpas.core.test.pas missing"
[ -f "$CORE_SRC/nextpas.core.bench.pas" ] || bad "nextpas.core.bench.pas missing"

# 2. 记录文件三键（origin/rev/date；发布取码与离线映射读它）
rec_origin=""; rec_rev=""; rec_date=""
if [ ! -f "$REVFILE" ]; then
  bad "NEXTPAS_CORE.rev missing: $REVFILE (last-verified core rev record; see docs/nextpas-core-bridge.md §2.4)"
else
  # CRLF 容错：Windows 检出（autocrlf）可能给三键带尾 CR；.gitattributes 已钉 LF，此处再剥一层。
  rec_origin=$(sed -n 's/^origin=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  rec_rev=$(sed -n 's/^rev=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  rec_date=$(sed -n 's/^date=//p' "$REVFILE" | head -n 1 | tr -d '\r')
  if [ -z "$rec_origin" ] || printf '%s' "$rec_origin" | grep -q '[[:space:]]'; then
    bad "rev record: origin must be a non-empty URL without whitespace"
  else
    case "$rec_origin" in
      *"://"*|*"@"*) :;;
      *) bad "rev record: origin not a remote URL: $rec_origin";;
    esac
  fi
  case "$rec_rev" in
    ????????????????????????????????????????)
      case "$rec_rev" in
        *[!0-9a-f]*) bad "rev record: rev must be 40 lowercase hex chars";;
      esac;;
    *) bad "rev record: rev must be 40 lowercase hex chars (full hash, no branch/abbrev)";;
  esac
  case "$rec_date" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) :;;
    *) bad "rev record: date must be YYYY-MM-DD";;
  esac
fi

# 3. 检出事实（报告 + 证据；报告式不等断言）
head=""; branch=""; cdate=""; dirty=""; diverge=""
if [ ! -d "$CORE_SRC" ]; then
  say "note: core src missing, checkout facts skipped"
elif ! command -v git >/dev/null 2>&1; then
  say "note: git not found; checkout facts skipped"
else
  if git -C "$CORE_SRC" rev-parse --git-dir >/dev/null 2>&1; then
    head=$(git -C "$CORE_SRC" rev-parse HEAD 2>/dev/null || true)
    branch=$(git -C "$CORE_SRC" rev-parse --abbrev-ref HEAD 2>/dev/null || true)
    cdate=$(git -C "$CORE_SRC" log -1 --format=%cd --date=short 2>/dev/null || true)
    dirty=$(git -C "$CORE_SRC" status --porcelain -- . 2>/dev/null | wc -l | tr -d ' ')
    diverge=$(git -C "$CORE_SRC" rev-list --left-right --count origin/main...HEAD 2>/dev/null || true)
  else
    say "note: no git metadata under $CORE_SRC (archive/export tree); rev/branch/date unknown"
    head="none"; branch="none"; cdate="none"; dirty="unknown"
  fi
fi
if [ -z "$head" ]; then head="none"; fi
if [ -z "$branch" ]; then branch="none"; fi
if [ -z "$cdate" ]; then cdate="none"; fi
if [ -z "$dirty" ]; then dirty="none"; fi
if [ -z "$diverge" ]; then diverge="none"; fi
dirty_src=$(printf '%s' "$dirty" | cut -f1)
behind=$(printf '%s' "$diverge" | cut -f1)
ahead=$(printf '%s' "$diverge" | cut -f2)

say "core src         : $CORE_SRC"
say "checkout rev     : $head"
say "checkout branch  : $branch (date $cdate)"
say "src dirty files  : $dirty_src"
if [ "$behind" = "none" ] || [ "$ahead" = "none" ]; then
  say "vs origin/main   : unknown (origin/main ref absent in this checkout)"
else
  say "vs origin/main   : behind $behind / ahead $ahead"
fi
say "recorded rev     : ${rec_rev:-none} (${rec_date:-none})"
if [ "$head" != "none" ] && [ -n "$rec_rev" ] && [ "$head" != "$rec_rev" ]; then
  say "note: checkout != recorded rev (expected: record = last verified point; refresh after a green FULL run: make core-record)"
fi

mkdir -p "$ROOT/build" 2>/dev/null || true
{
  echo "core_root=$CORE_SRC"
  echo "core_rev=$head"
  echo "core_branch=$branch"
  echo "core_date=$cdate"
  echo "core_src_dirty=$dirty_src"
  echo "core_vs_origin_main=behind=$behind ahead=$ahead"
  echo "record_rev=${rec_rev:-none}"
  echo "record_date=${rec_date:-none}"
  echo "record_origin=${rec_origin:-none}"
  echo "policy=follow-latest-main"
  echo "gate=report-only (rev drift is expected; see docs/nextpas-core-bridge.md §2.4)"
} > "$ROOT/build/core-head.txt" 2>/dev/null || say "note: cannot write build/core-head.txt"

if [ "$fail" -ne 0 ]; then
  echo "check-core: FAILED"
  exit 1
fi
say "check-core: PASS (follow latest main; checkout $head [$branch] @ $cdate, src dirty $dirty_src; record ${rec_rev:-none})"
