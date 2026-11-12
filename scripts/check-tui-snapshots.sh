#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# U8 快照门（insta 对等：文本快照零字节漂移）。
# 对每个 backend: tmux 的场景复刻 capture-pane 全量输出，与
# tests/tui/pty/snapshots/<name>.txt 逐字节比对；漂移即红。
# pty-smoke 后端为索引，不在此执行（见 run-pty-scenes.sh）。
# 用法: sh scripts/check-tui-snapshots.sh [--regen] [repo-root]
#   缺省比对；--regen 重写快照（需作者确认后提交，提交信息注明原因）。
set -eu
REGEN=0
if [ "${1:-}" = "--regen" ]; then REGEN=1; shift; fi
ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
DIR="$ROOT/tests/tui/pty"
SNAP="$DIR/snapshots"
FAIL=0
RUN=0
mkdir -p "$SNAP"
for f in "$DIR"/*.yaml; do
  [ -e "$f" ] || continue
  NAME=$(sed -n 's/^name: //p' "$f" | head -n 1)
  BACKEND=$(sed -n 's/^backend: //p' "$f" | head -n 1)
  if [ "$BACKEND" = "pty-smoke" ]; then
    echo "SKIP $NAME (backend pty-smoke)"
    continue
  fi
  COLS=$(sed -n 's/^size: {cols: \([0-9]*\),.*/\1/p' "$f" | head -n 1)
  ROWS=$(sed -n 's/^size: {cols: [0-9]*, rows: \([0-9]*\)}.*/\1/p' "$f" | head -n 1)
  RSTR=$(sed -n 's/^resize: {cols: \([0-9]*\), rows: \([0-9]*\)}.*/\1x\2/p' "$f" | head -n 1)
  CMD=$(sed -n "s/^command: '\(.*\)'/\1/p" "$f" | head -n 1)
  [ -n "$COLS" ] || COLS=120
  [ -n "$ROWS" ] || ROWS=40
  [ -n "$CMD" ] || CMD='printf "pty-probe\n"; sleep 2'
  # T1.5：命令经临时脚本执行（含内嵌单引号的场景不再被 tmux 的 bash -c
  # 引号层打断）；末尾 sleep 2 保活，短场景（探针单行即退）也有稳定终态。
  SNAP_DIR="$ROOT/build/logs/snap-run"
  mkdir -p "$SNAP_DIR"
  SCRIPT="$SNAP_DIR/$NAME.sh"
  {
    echo '#!/usr/bin/env bash'
    printf '%s\n' "$CMD"
    echo 'sleep 2'
  } > "$SCRIPT"
  SESS="snap-$(echo "$NAME" | tr -c 'a-z0-9' '-')-$$"
  # -c "$ROOT"：tmux 缺省用 server cwd（常是主仓），worktree 门会跑错树二进制。
  tmux new-session -d -c "$ROOT" -x "$COLS" -y "$ROWS" -s "$SESS" "timeout 30s bash '$SCRIPT'" 2>/dev/null
  sleep 0.5
  if [ -n "$RSTR" ]; then
    RW=$(echo "$RSTR" | cut -dx -f1)
    RH=$(echo "$RSTR" | cut -dx -f2)
    tmux resize-window -t "$SESS" -x "$RW" -y "$RH" 2>/dev/null || true
    sleep 0.3
  fi
  OUT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
  # 稳态捕获：重载场景（~50MB 二进制的真会话）首帧与分段输出受机器负载
  # 影响，固定 0.5s 可能早于开画或拦在半程（历史两次假漂移即此）→ 轮询到
  # 「非空且相隔 150ms 两次一致」为止（≤4s），快照取场景终态；仍空即
  # FAIL 且永不写空快照（空结果不是任何场景的合法终态）。
  # T8.5：轮询上限 4s → 9s。探针是 55MB 静态二进制，共享机重载（load>20）
  # 下加载+初始化可超 4.5s；历史实测 3 跑 2 次不同场景「empty capture」。
  # 仍空即 FAIL 且永不写空快照（空结果不是任何场景的合法终态），不放宽门。
  WAIT=0
  while [ "$WAIT" -lt 60 ]; do
    sleep 0.15
    NEXT=$(tmux capture-pane -p -t "$SESS" 2>/dev/null || true)
    if [ -n "$OUT" ] && [ "$NEXT" = "$OUT" ]; then
      break
    fi
    OUT="$NEXT"
    WAIT=$((WAIT + 1))
  done
  tmux kill-session -t "$SESS" 2>/dev/null || true
  RUN=$((RUN + 1))
  DEST="$SNAP/$NAME.txt"
  if [ -z "$OUT" ]; then
    echo "FAIL $NAME empty capture (scene never painted)"
    FAIL=1
    continue
  fi
  if [ "$REGEN" -eq 1 ]; then
    printf '%s\n' "$OUT" > "$DEST"
    echo "REGEN $NAME"
    continue
  fi
  if [ ! -f "$DEST" ]; then
    echo "FAIL $NAME missing snapshot (run with --regen)"
    FAIL=1
    continue
  fi
  if ! printf '%s\n' "$OUT" | cmp -s - "$DEST"; then
    echo "FAIL $NAME snapshot drift"
    FAIL=1
    continue
  fi
  echo "PASS $NAME"
done
if [ "$FAIL" -ne 0 ]; then
  echo "check-tui-snapshots: FAILED"
  exit 1
fi
echo "check-tui-snapshots: 全部通过 (run=$RUN)"
exit 0
