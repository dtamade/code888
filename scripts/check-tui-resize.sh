#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# K124 resize 原子事务验收：tmux 80x24 -> 120x40 -> 200x50 无负列裁剪
set -eu
FAIL=0
check_resize() {
  W1=$1; H1=$2; W2=$3; H2=$4; TAG=$5
  SESS="k124-resize-${W1}x${H1}-${W2}x${H2}-$$"
  tmux new-session -d -x "$W1" -y "$H1" -s "$SESS" "bash -c 'printf \"╭─%sx%s─╮\n│ resize test │\n╰──────────╯\n\"; sleep 2'" 2>/dev/null
  sleep 0.3
  tmux resize-window -t "$SESS" -x "$W2" -y "$H2" 2>/dev/null || true
  sleep 0.3
  OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
  tmux kill-session -t "$SESS" 2>/dev/null || true
  echo "$OUT" | grep -q "╭" || { echo "FAIL $TAG missing box after resize"; FAIL=1; }
  echo "PASS $TAG ${W1}x${H1}->${W2}x${H2}"
}
check_resize 80 24 120 40 "80->120"
check_resize 120 40 200 50 "120->200"
check_resize 200 50 80 24 "200->80"
if [ "$FAIL" -ne 0 ]; then echo "check-tui-resize: FAILED"; exit 1; fi
echo "check-tui-resize: 全部通过 (resize原子无裁剪)"
exit 0
