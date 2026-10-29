#!/usr/bin/env sh
# module-allowlist.txt body 再生成（T-51b；唯一图源 scripts/uses-graph.sh）
#
# 职责：把 scripts/module-allowlist.txt 的 body（`# ===== body` 标记行之后）按当前
# uses 图全量重建。header（标记行及之前）原样保留，语义例外行（理由列 != baseline）
# 原样保留并覆盖其命中的边，其余边一律写 baseline 行。
#
# 用法：
#   sh scripts/module-allowlist-regen.sh            # 原子重写 body
#   sh scripts/module-allowlist-regen.sh --check    # 只校验 body 是否最新（CI/门禁用）
#
# 环境：
#   MODULES_ALLOWLIST_FILE=<path>  覆盖目标文件（负向测试入口）
#
# 退出码：
#   0 = 已重写 / --check 通过
#   1 = --check 发现漂移，或发现死例外（语义行无对应实测边）/ 重复语义行
#   2 = 参数或输入错误
#
# 语义行格式（同机器源）：unit<TAB>允许前缀<TAB>理由<TAB>到期
#   理由 != baseline 即视为语义例外；到期必须为 - 或 YYYY-MM-DD。
#   死例外必须显式删行或修正前缀——不允许「登记了但已无对应边」的静默过期。
set -eu

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$SELF_DIR/.." && pwd)
FILE="${MODULES_ALLOWLIST_FILE:-$SELF_DIR/module-allowlist.txt}"
CHECK=0

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "module-allowlist-regen: 未知参数: $arg（支持 --check / --help）" >&2; exit 2 ;;
  esac
done

if [ ! -f "$FILE" ]; then
  echo "ALLOWLIST-REGEN-ERROR: 文件缺失: $FILE" >&2
  exit 2
fi

TMP_DIR="${TMPDIR:-/tmp}"
GRAPH="$TMP_DIR/module-allowlist-graph.$$"
HDR="$TMP_DIR/module-allowlist-hdr.$$"
SEM="$TMP_DIR/module-allowlist-sem.$$"
BODY="$TMP_DIR/module-allowlist-body.$$"
OUT="$TMP_DIR/module-allowlist-out.$$"
trap 'rm -f "$GRAPH" "$HDR" "$SEM" "$BODY" "$OUT"' EXIT HUP INT TERM

if ! sh "$SELF_DIR/uses-graph.sh" edges "$ROOT" > "$GRAPH"; then
  echo "ALLOWLIST-REGEN-ERROR: uses 图提取失败（scripts/uses-graph.sh edges $ROOT）" >&2
  exit 2
fi

# header = 文件开头到 body 标记行（含）；缺标记即输入错误
awk '/^# ===== body/ { print; found = 1; exit } { print } END { exit found ? 0 : 1 }' \
  "$FILE" > "$HDR" || {
  echo "ALLOWLIST-REGEN-ERROR: 未找到 body 标记行（# ===== body）: $FILE" >&2
  exit 2
}

# 语义行：理由列 != baseline；拒绝空字段/坏到期/重复 (unit,prefix)
awk -F'\t' '
  /^[ \t]*#/ || /^[ \t]*$/ { next }
  {
    if ($1 == "" || $2 == "" || $3 == "") {
      print "ALLOWLIST-REGEN-ERROR: 行字段不足（unit/前缀/理由必需）: " $0 > "/dev/stderr"
      bad = 1
      next
    }
    if ($3 == "baseline") next
    if ($4 != "" && $4 != "-" && $4 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) {
      print "ALLOWLIST-REGEN-ERROR: 到期须为 - 或 YYYY-MM-DD: " $0 > "/dev/stderr"
      bad = 1
      next
    }
    key = $1 SUBSEP $2
    if (key in seen) {
      print "ALLOWLIST-REGEN-ERROR: 重复语义行: " $1 " -> " $2 > "/dev/stderr"
      bad = 1
      next
    }
    seen[key] = 1
    print $1 "\t" $2 "\t" $3 "\t" ($4 == "" ? "-" : $4)
  }
  END { exit bad ? 1 : 0 }
' "$FILE" > "$SEM" || exit 2

# 死例外：每条语义行必须命中至少一条实测边（段边界匹配，与门禁同判据）
dead=0
while IFS="$(printf '\t')" read -r u p r x; do
  [ -z "$u" ] && continue
  if ! awk -F'\t' -v u="$u" -v p="$p" '
      $1 == u && (p == "" || $2 == p || index($2, p ".") == 1) { found = 1; exit }
      END { exit found ? 0 : 1 }
    ' "$GRAPH"; then
    echo "ALLOWLIST-DEAD-EXEMPTION: $u -> $p（语义行无对应实测边；删行或修正前缀）" >&2
    dead=1
  fi
done < "$SEM"
if [ "$dead" = 1 ]; then
  exit 1
fi

# body：语义行覆盖的边不写 baseline；语义行本身附加在末尾，统一排序
awk -F'\t' -v OFS='\t' '
  NR == FNR { ns++; su[ns] = $1; sp[ns] = $2; sr[ns] = $3; sx[ns] = $4; next }
  {
    cover = 0
    for (i = 1; i <= ns; i++) {
      if (su[i] != $1) continue
      if (sp[i] == "" || $2 == sp[i] || index($2, sp[i] ".") == 1) { cover = 1; break }
    }
    if (!cover) print $1, $2, "baseline", "-"
  }
  END {
    for (i = 1; i <= ns; i++) print su[i], sp[i], sr[i], sx[i]
  }
' "$SEM" "$GRAPH" | LC_ALL=C sort > "$BODY"

{ cat "$HDR"; cat "$BODY"; } > "$OUT"

EDGES=$(wc -l < "$GRAPH" | tr -d ' ')
SEMN=$(wc -l < "$SEM" | tr -d ' ')
ROWS=$(wc -l < "$BODY" | tr -d ' ')

if [ "$CHECK" = 1 ]; then
  if cmp -s "$FILE" "$OUT"; then
    echo "module-allowlist: body 最新 — edges=$EDGES rows=$ROWS semantic=$SEMN"
    exit 0
  fi
  echo "ALLOWLIST-REGEN-DRIFT: body 与当前 uses 图不一致 — 运行 sh scripts/module-allowlist-regen.sh 重建" >&2
  diff -u "$FILE" "$OUT" | sed -n '1,80p' >&2 || true
  exit 1
fi

cat "$OUT" > "$FILE"
echo "module-allowlist: body 已重建 — edges=$EDGES rows=$ROWS semantic=$SEMN"
