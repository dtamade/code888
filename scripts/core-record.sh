#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 刷新 NEXTPAS_CORE.rev 记录：记录 = 最近一次全量验证通过的 core rev（非锁定；
# 开发口径跟随最新 core main，口径见 docs/nextpas-core-bridge.md §2.4）。
# 只改 rev=/date= 两行，origin= 与历史注释原样保留；刷新时点 = 全量门测绿后。
# 用法: sh scripts/core-record.sh [nextpas-core-root] [rev] [date]
#   不给 rev/date 时取该检出 HEAD 与提交 short 日期；无 git 的校验树（tar 解包）显式给两值。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REVFILE="$ROOT/NEXTPAS_CORE.rev"
[ -f "$REVFILE" ] || { echo "FAIL: $REVFILE missing" >&2; exit 1; }
grep -q '^rev=' "$REVFILE" || { echo "FAIL: $REVFILE has no rev= line" >&2; exit 1; }
grep -q '^date=' "$REVFILE" || { echo "FAIL: $REVFILE has no date= line" >&2; exit 1; }

if [ "${1:-}" != "" ]; then
  CORE="$1"
elif [ "${NEXTPAS_CORE:-}" != "" ]; then
  CORE="$NEXTPAS_CORE"
elif [ -d "$ROOT/../nextPas/core/src" ]; then
  CORE="$ROOT/../nextPas/core"
else
  CORE="$HOME/projects/nextPas/core"
fi

REV="${2:-}"
DATE="${3:-}"
if [ -z "$REV" ] || [ -z "$DATE" ]; then
  command -v git >/dev/null 2>&1 || { echo "FAIL: git not found; pass rev+date explicitly" >&2; exit 1; }
  [ -d "$CORE/src" ] || { echo "FAIL: core src missing: $CORE/src" >&2; exit 1; }
  if [ -z "$REV" ]; then
    REV=$(git -C "$CORE/src" rev-parse HEAD 2>/dev/null) || { echo "FAIL: cannot read HEAD in $CORE/src" >&2; exit 1; }
  fi
  if [ -z "$DATE" ]; then
    DATE=$(git -C "$CORE/src" log -1 --format=%cd --date=short 2>/dev/null || echo "")
  fi
fi

case "$REV" in
  ????????????????????????????????????????) case "$REV" in *[!0-9a-f]*) REV="" ;; esac ;;
  *) REV="" ;;
esac
[ -n "$REV" ] || { echo "FAIL: rev must be 40 lowercase hex chars (got: ${2:-})" >&2; exit 1; }
case "$DATE" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) : ;;
  *) echo "FAIL: date must be YYYY-MM-DD (got: ${3:-})" >&2; exit 1 ;;
esac

old_rev=$(sed -n 's/^rev=//p' "$REVFILE" | head -n 1 | tr -d '\r')
tmp="$REVFILE.tmp.$$"
# tr -d '\r'：Windows 检出（autocrlf）留下的 CRLF 在写回时归一为 LF（.gitattributes 另钉 LF）。
sed -e "s/^rev=.*/rev=$REV/" -e "s/^date=.*/date=$DATE/" "$REVFILE" | tr -d '\r' > "$tmp"
mv "$tmp" "$REVFILE"
echo "core-record: rev ${old_rev:-none} -> $REV (date $DATE)"
echo "core-record: $REVFILE updated; dev policy follows latest main, this record is a traceability point"
