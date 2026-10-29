#!/bin/sh
# T-56「后刀」回收门禁（G-26）。
#
# 口径：src/ 内禁止「后刀 / FOLLOW-UP」文本（含注释与实现体）。
# 每处标记必须有归宿：接线（带门测）/ 删除（附理由）/ 引用 ROADMAP 编号
# （如 P2-161）。归宿写法直接引用编号，不再保留「后刀」字样，便于零容忍门禁。
#
# 用法：sh scripts/check-followup.sh
# 退出：0 = 零命中；1 = 命中（逐行列出）；2 = 环境错误。

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd) || exit 2
cd "$ROOT" || exit 2

HITS=$(grep -rnE "后刀|FOLLOW-UP|FOLLOW_UP" src --include='*.pas' 2>/dev/null)
if [ -n "$HITS" ]; then
  printf '%s\n' "$HITS" | while IFS= read -r line; do
    echo "FOLLOWUP-MARKER: $line"
  done
  echo "check-followup: FAIL（$(printf '%s\n' "$HITS" | grep -c .) 处无归宿标记；口径：grep -rnE \"后刀|FOLLOW-UP|FOLLOW_UP\" src --include='*.pas'）"
  exit 1
fi

echo "check-followup: PASS (src/ 零后刀/FOLLOW-UP 标记)"
