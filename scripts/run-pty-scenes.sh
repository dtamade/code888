#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# K15 PTY 场景库 harness（tmux 后端；裁决见 docs/tui/pty-harness-ruling.md）。
# 后端取 B（复用 tmux 链）；真 pty 交互时序面仍由 smoke_tui.py 覆盖，
# backend: pty-smoke 的 YAML 为索引，不在此执行。
# 用法: sh scripts/run-pty-scenes.sh [repo-root]
#   PTY_ONLY="name1 name2" 只跑指定场景（快速子集；名字空格/逗号分隔）
# 场景 YAML 可选字段（T1.5）：
#   exit_code: N    命令期望退出码（缺省 0；未捕获到标记 = 超时/未执行 → 红）
#   timeout_ms: N   单场景超时（缺省 10000；到点组杀 → 红）
set -eu
ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
DIR="$ROOT/tests/tui/pty"
FAIL=0
RUN=0
ONLY=$(printf '%s' "${PTY_ONLY:-}" | tr ',' ' ')
scene_selected() {
  [ -z "$ONLY" ] && return 0
  for one in $ONLY; do
    [ "$one" = "$1" ] && return 0
  done
  return 1
}
# 场景断言预检：全部 contains 针命中才真（供捕获重试用；缺针不打印，最终判红仍走
# 逐针报告路径）。
scene_needles_ok() {
  printf '%s\n' "$2" | while IFS= read -r needle; do
    [ -n "$needle" ] || continue
    printf '%s' "$1" | grep -qF "$needle" || exit 1
  done
}
run_scene() {
  F="$1"
  NAME=$(sed -n 's/^name: //p' "$F" | head -n 1)
  scene_selected "$NAME" || return 0
  BACKEND=$(sed -n 's/^backend: //p' "$F" | head -n 1)
  if [ "$BACKEND" = "pty-smoke" ]; then
    echo "SKIP $NAME (backend pty-smoke, covered by smoke_tui.py)"
    return 0
  fi
  COLS=$(sed -n 's/^size: {cols: \([0-9]*\),.*/\1/p' "$F" | head -n 1)
  ROWS=$(sed -n 's/^size: {cols: [0-9]*, rows: \([0-9]*\)}.*/\1/p' "$F" | head -n 1)
  RSTR=$(sed -n 's/^resize: {cols: \([0-9]*\), rows: \([0-9]*\)}.*/\1x\2/p' "$F" | head -n 1)
  CMD=$(sed -n "s/^command: '\(.*\)'/\1/p" "$F" | head -n 1)
  EXIT_EXPECT=$(sed -n 's/^exit_code: //p' "$F" | head -n 1)
  TIMEOUT_MS=$(sed -n 's/^timeout_ms: //p' "$F" | head -n 1)
  [ -n "$COLS" ] || COLS=120
  [ -n "$ROWS" ] || ROWS=40
  [ -n "$CMD" ] || CMD='printf "pty-probe\n"; sleep 2'
  CHECK_EXIT=1
  if [ -z "$EXIT_EXPECT" ]; then
    { CHECK_EXIT=0; EXIT_EXPECT=0; }  # 无 exit_code 字段 = 旧场景：不查退出码
  fi
  [ -n "$TIMEOUT_MS" ] || TIMEOUT_MS=10000
  TIMEOUT_S=$(awk -v ms="$TIMEOUT_MS" 'BEGIN { s = ms / 1000; if (s < 1) s = 1; printf "%d", (s == int(s) ? s : int(s) + 1) }')
  SCENE_DIR="$ROOT/build/logs/pty-run"
  mkdir -p "$SCENE_DIR"
  SCRIPT="$SCENE_DIR/$NAME.sh"
  {
    echo '#!/usr/bin/env bash'
    printf '%s\n' "$CMD"
    echo '__rc=$?'
    echo "printf '\\n__PTY_EXIT__=%d\\n' \"\$__rc\""
    echo 'sleep 2'
  } > "$SCRIPT"
  SESS="pty-$(echo "$NAME" | tr -c 'a-z0-9' '-')-$$"
  # -c "$ROOT"：tmux 缺省用 server cwd（常是主仓），worktree 门会跑错树二进制。
  tmux new-session -d -c "$ROOT" -x "$COLS" -y "$ROWS" -s "$SESS" "timeout ${TIMEOUT_S}s bash '$SCRIPT'" 2>/dev/null
  sleep 0.5
  if [ -n "$RSTR" ]; then
    RW=$(echo "$RSTR" | cut -dx -f1)
    RH=$(echo "$RSTR" | cut -dx -f2)
    tmux resize-window -t "$SESS" -x "$RW" -y "$RH" 2>/dev/null || true
    sleep 0.3
  fi
  OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
  NEEDLES=$(sed -n 's/^  - contains: "\(.*\)"/\1/p' "$F")
  # 共享机负载下 0.5s 单拍捕获会截到启动空帧（W7 实测 2/59 假红：同场景隔离
  # 3/3 绿、整轮重跑全绿）：缺针时按 250ms 步进重捕至多 4 次——只在会判红时
  # 多等，正常场景时序不变。
  TRY=0
  if [ "$CHECK_EXIT" = "1" ]; then
    { # 等命令结束标记：标记 = 输出已完整（探针单行 + 标记）。只等标记，
      # 不在缺针时继续等——短场景（~2s）会在 5s 重试窗外被 tmux 收走。
    while [ "$TRY" -lt 20 ]; do
      printf '%s' "$OUT" | grep -qF '__PTY_EXIT__=' && break
      TRY=$((TRY + 1))
      sleep 0.25
      OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
    done
    }
  else
    { # 旧场景（常驻/长睡）：按缺针重捕，不要求退出标记。
    while [ "$TRY" -lt 4 ] && ! scene_needles_ok "$OUT" "$NEEDLES"; do
      TRY=$((TRY + 1))
      sleep 0.25
      OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
    done
    }
  fi
  tmux kill-session -t "$SESS" 2>/dev/null || true
  RUN=$((RUN + 1))
  if [ "$CHECK_EXIT" = "1" ]; then
    GOT_EXIT=$(printf '%s\n' "$OUT" | sed -n 's/.*__PTY_EXIT__=\([0-9][0-9]*\).*/\1/p' | tail -n 1)
    if [ -z "$GOT_EXIT" ]; then
      echo "FAIL $NAME no exit marker (timeout ${TIMEOUT_MS}ms or command aborted)"
      FAIL=1
      return 0
    fi
    if [ "$GOT_EXIT" != "$EXIT_EXPECT" ]; then
      echo "FAIL $NAME exit $GOT_EXIT != expected $EXIT_EXPECT"
      FAIL=1
      return 0
    fi
  fi
  # shellcheck disable=SC2162
  echo "$NEEDLES" | while read -r needle; do
    [ -n "$needle" ] || continue
    if ! printf '%s' "$OUT" | grep -qF "$needle"; then
      echo "FAIL $NAME missing [$needle]"
      exit 3
    fi
  done
  rc=$?
  if [ "$rc" -ne 0 ]; then
    FAIL=1
    return 0
  fi
  FIRST=$(sed -n 's/^  - first_line_contains: "\(.*\)"/\1/p' "$F" | head -n 1)
  if [ -n "$FIRST" ]; then
    if ! printf '%s' "$OUT" | head -n1 | grep -qF "$FIRST"; then
      echo "FAIL $NAME first line missing [$FIRST]"
      FAIL=1
      return 0
    fi
  fi
  echo "PASS $NAME"
}
for f in "$DIR"/*.yaml; do
  [ -e "$f" ] || continue
  run_scene "$f" || FAIL=1
done
if [ "$FAIL" -ne 0 ]; then
  echo "run-pty-scenes: FAILED"
  exit 1
fi
echo "run-pty-scenes: 全部通过 (run=$RUN)"
exit 0
