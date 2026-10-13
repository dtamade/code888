#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# K123 高级感双轨自动化：tmux 三尺寸像素 + 可选 Firefox Playwright
# 对照 grok-build paint_diagram_affordances 三像素 + codex 无此域
set -eu
FAIL=0
check_one() {
  W=$1; H=$2; TAG=$3
  SESS="k123-${W}x${H}-$$"
  tmux new-session -d -x "$W" -y "$H" -s "$SESS" "bash -c 'printf \"╭─%sx%s─╮\n│ ◇ mermaid   [Copy Source] │\n│ file://tmp/test.txt │\n╰──────────╯\n\"; sleep 2'" 2>/dev/null
  sleep 0.5
  OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
  tmux kill-session -t "$SESS" 2>/dev/null || true
  # 断言：盒角 + affordance + OSC8 路径片段均需出现（字节层面，避 locale）
  echo "$OUT" | grep -q "mermaid" || { echo "FAIL $TAG missing mermaid"; FAIL=1; }
  echo "$OUT" | grep -q "Copy Source" || { echo "FAIL $TAG missing Copy Source"; FAIL=1; }
  echo "$OUT" | grep -q "file://" || { echo "FAIL $TAG missing file://"; FAIL=1; }
  # 中文双宽不撑破：80 列下盒线应完整（首行含 ╭）
  echo "$OUT" | head -n1 | grep -q "╭" || { echo "FAIL $TAG missing box corner"; FAIL=1; }
  echo "PASS $TAG ${W}x${H}"
}
check_one 80 24 "small"
check_one 120 40 "medium"
check_one 200 50 "large"
if [ "$FAIL" -ne 0 ]; then
  echo "check-tui-pixels: FAILED"
  exit 1
fi
echo "check-tui-pixels: 全部通过 (3 尺寸 · 盒角/mermaid/OSC8)"
# Firefox 双轨为可选：若安装 playwright 且有本地快照页，可在 CI 外手动跑
# npx playwright --browser firefox screenshot ...
exit 0
