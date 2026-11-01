#!/bin/sh
# check-editor-plan.sh — 编辑器整改计划结构自检（R882 T0.7）。
#
# 单源：docs/tui/remediation.md。检查账本、任务卡、覆盖矩阵、§7 排期与
# §10.10 追溯表一一对应；任一缺项/重号/悬空任务即红。
#
# 用法：sh scripts/check-editor-plan.sh
# 退出：0=全过；1=有缺项（逐条打印缺失/悬空项）。

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DOC=${EDITOR_PLAN_DOC:-"$ROOT/docs/tui/remediation.md"}
[ -f "$DOC" ] || { echo "check-editor-plan: missing $DOC"; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM

fail=0
note() { echo "check-editor-plan: $*"; }
bad() { echo "check-editor-plan: FAIL: $*"; fail=1; }

# ── 1. 账本 ID（§4；A..R 分组，不含 T 任务号） ─────────────────────────
awk '
  /^## 4\./ { in4 = 1 }
  /^## 5\./ { in4 = 0 }
  in4 && /^\|/ {
    id = $2
    gsub(/^[ \t]+|[ \t]+$/, "", id)
    if (id ~ /^[A-R][0-9]+$/) print id
  }
' "$DOC" | sort -u > "$tmp/ledger"
ledger_n=$(wc -l < "$tmp/ledger" | tr -d ' ')
awk -F'|' '
  /^## 4\./ { in4 = 1 }
  /^## 5\./ { in4 = 0 }
  in4 && /^\|/ {
    id = $2
    gsub(/^[ \t]+|[ \t]+$/, "", id)
    if (id ~ /^[A-R][0-9]+$/) print id
  }
' "$DOC" | sort | uniq -d > "$tmp/ledger_dups"
if [ -s "$tmp/ledger_dups" ]; then
  bad "duplicate ledger IDs: $(tr '\n' ' ' < "$tmp/ledger_dups")"
fi

# ── 2. 任务卡（§8） ─────────────────────────────────────────────────────
grep -E '^#### T[0-9]+\.[0-9]+ ' "$DOC" | awk '{ print $2 }' \
  | sort -u > "$tmp/cards"
cards_n=$(wc -l < "$tmp/cards" | tr -d ' ')
grep -E '^#### T[0-9]+\.[0-9]+ ' "$DOC" | awk '{ print $2 }' \
  | sort | uniq -d > "$tmp/card_dups"
if [ -s "$tmp/card_dups" ]; then
  bad "duplicate cards: $(tr '\n' ' ' < "$tmp/card_dups")"
fi

# ── 3. 任务卡字段完整性 ─────────────────────────────────────────────────
fields='问题 根因 目标形态 整改方案 涉及范围 API/架构调整 实现顺序 前置依赖 测试与验证 性能要求 兼容/迁移 完成标准'
missing_fields=0
while IFS= read -r card; do
  [ -n "$card" ] || continue
  awk -v title="#### $card " '
    index($0, title) == 1 { on = 1; next }
    on && /^#{2,4} / { exit }
    on { print }
  ' "$DOC" > "$tmp/card.txt"
  for f in $fields; do
    if ! grep -qF -- "- **$f**" "$tmp/card.txt"; then
      bad "$card missing field: $f"
      missing_fields=$((missing_fields + 1))
    fi
  done
done < "$tmp/cards"

# ── 4. §9 覆盖矩阵 ID / 任务 ────────────────────────────────────────────
awk '
  /^## 9\./ { in9 = 1 }
  /^## 10\./ { in9 = 0 }
  in9 && /^\|/ { print $2 }
' "$DOC" | grep -oE '[A-R][0-9]+' | sort -u > "$tmp/matrix_ids"
matrix_n=$(wc -l < "$tmp/matrix_ids" | tr -d ' ')
comm -23 "$tmp/ledger" "$tmp/matrix_ids" > "$tmp/ids_missing"
comm -13 "$tmp/ledger" "$tmp/matrix_ids" > "$tmp/ids_extra"

awk '
  /^## 9\./ { in9 = 1 }
  /^## 10\./ { in9 = 0 }
  in9 { print }
' "$DOC" | grep -oE 'T[0-9]+\.[0-9]+' | sort -u > "$tmp/matrix_tasks"
comm -23 "$tmp/matrix_tasks" "$tmp/cards" > "$tmp/tasks_orphan"

# ── 5. §7 排期覆盖全部卡 ───────────────────────────────────────────────
awk '
  /^## 7\./ { in7 = 1 }
  /^## 8\./ { in7 = 0 }
  in7 { print }
' "$DOC" | grep -oE 'T[0-9]+\.[0-9]+' | sort -u > "$tmp/w7_tasks"
comm -23 "$tmp/cards" "$tmp/w7_tasks" > "$tmp/cards_not_w7"

# ── 6. §10.10 追溯覆盖全部卡 ───────────────────────────────────────────
awk '
  /^### 10\.10 / { in1010 = 1 }
  /^## 11\./ { in1010 = 0 }
  in1010 { print }
' "$DOC" | grep -oE 'T[0-9]+\.[0-9]+' | sort -u > "$tmp/trace_tasks"
comm -23 "$tmp/cards" "$tmp/trace_tasks" > "$tmp/cards_not_trace"

# ── 7. 汇报 ────────────────────────────────────────────────────────────
note "ledger ids=$ledger_n unique=$ledger_n"
note "cards=$cards_n unique=$cards_n"
note "card fields missing=$missing_fields"
note "§9 ids=$matrix_n missing=$(wc -l < "$tmp/ids_missing" | tr -d ' ') extra=$(wc -l < "$tmp/ids_extra" | tr -d ' ')"
note "tasks in §9 not cards=$(wc -l < "$tmp/tasks_orphan" | tr -d ' ')"
note "cards not in §7=$(wc -l < "$tmp/cards_not_w7" | tr -d ' ')"
note "cards not in §10.10=$(wc -l < "$tmp/cards_not_trace" | tr -d ' ')"

for pair in "ids_missing:§9 missing ledger ID" \
            "ids_extra:§9 extra ID not in ledger" \
            "tasks_orphan:§9 task without card" \
            "cards_not_w7:card missing from §7" \
            "cards_not_trace:card missing from §10.10"; do
  file=${pair%%:*}
  label=${pair#*:}
  if [ -s "$tmp/$file" ]; then
    bad "$label: $(tr '\n' ' ' < "$tmp/$file")"
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: check-editor-plan"
fi
exit "$fail"
