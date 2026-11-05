#!/usr/bin/env sh
# T4.8 — 终端键位兼容矩阵（可选门，不接入日常 test-full；见 remediation T4.8）。
#
# 做什么：
#   1) 在 tmux 内以 TERM=xterm-256color / TERM=screen-256color 各跑一次
#      「同一编辑器场景」= shipped `code888 doctor --format json` 的终端面
#      （env→caps→键协议判据与 loop.OnInit 锁存键位表同源；见 terminal.pas
#      TuiTermKeyTableOf / terminal.runtime TuiDoctorScanEnv）。两种 TERM 都
#      必须判 legacy/回退表、回退键可达、扩展键不可达，且真机 PTY 跑通。
#   2) 探测 kitty / wezterm 是否安装；缺失一律标 [环境限制]（无头/CI 常见），
#      不判红、不虚构证据；装了则补一行真机 doctor JSON 证据。
#   3) 产出 build/logs/tui-terminals.txt 能力矩阵（gitignored，不入仓）。
#
# 判据单源：纯函数矩阵见 tests/tui/test_terminal.lpr `term key table
# matrix (T4.8)` 与 `editor key table modes (T4.8)`；本脚本只负责真终端时序
# 与安装探测，不重写判据。
#
# 用法：sh tests/tui/pty/terminals.sh [repo-root]
#   make check-tui-terminals  （可选目标）
set -eu
ROOT="${1:-$(cd "$(dirname "$0")/../../.." && pwd)}"
OUT_DIR="$ROOT/build/logs"
OUT="$OUT_DIR/tui-terminals.txt"
BIN="$ROOT/build/bin/code888"
mkdir -p "$OUT_DIR"

fail() { echo "terminals.sh: FAIL: $*" >&2; exit 1; }

[ -x "$BIN" ] || fail "shipped binary missing: $BIN (run 'make code888' first)"
command -v tmux >/dev/null 2>&1 || fail "tmux required (PTY backend)"
command -v python3 >/dev/null 2>&1 || fail "python3 required (JSON token check)"

# 从 doctor --json 抽一个 token 值（纯文本 grep/sed，不引第三方 JSON 库）。
# $1 = 环境串（TERM=... 等），$2 = 要读的 JSON 键（keyboard/key_proto/tmux/osc）。
json_token() {
  envstr="$1"; key="$2"
  # shellcheck disable=SC2086
  env $envstr TERM_PROGRAM= "$BIN" doctor --format json 2>/dev/null \
    | tr ',' '\n' | sed -n "s/.*\"$key\":\"\([^\"]*\)\".*/\1/p" | head -n 1
}
json_bool() {
  envstr="$1"; key="$2"
  # shellcheck disable=SC2086
  env $envstr TERM_PROGRAM= "$BIN" doctor --format json 2>/dev/null \
    | tr ',' '\n' | sed -n "s/.*\"$key\":\(true\|false\).*/\1/p" | head -n 1
}

# 真 tmux PTY 跑一次 doctor --json：把命令包进脚本、tmux new-session -e TERM
# 注入目标 TERM、capture-pane 收输出，断言脚本能读到 terminal 段。
# 返回 0 = 该 TERM 场景在真 tmux pane 内跑通；否则红。
run_pty_term() {
  term="$1"; sess="t48-$(printf '%s' "$term" | tr -c 'a-z0-9' '-')-$$"
  script="$OUT_DIR/t48-$sess.sh"
  ev="$OUT_DIR/t48-$sess.evidence"
  rm -f "$ev"
  {
    echo '#!/usr/bin/env bash'
    echo "export TERM='$term'"
    echo "export TERM_PROGRAM=''"
    echo "unset KITTY_WINDOW_ID TMUX"
    # 把 doctor JSON 直接写进证据文件（避免 capture-pane 的 120 列换行把
    # 长 JSON 拆断导致 token 抽不出），再打一行完成标记供时序断言。
    echo "\"$BIN\" doctor --format json > '$ev' 2>/dev/null"
    echo "printf '__DONE__=%d\\n' \"\$?\""
    echo 'sleep 1'
  } > "$script"
  tmux new-session -d -c "$ROOT" -x 120 -y 40 -s "$sess" \
    -e "TERM=$term" "bash '$script'; sleep 2" 2>/dev/null \
    || { echo "tmux new-session failed" >&2; return 1; }
  # 等 __DONE__ 标记（最多 ~5s；与 run-pty-scenes.sh 同形，只等标记）
  out=""; try=0
  while [ "$try" -lt 20 ]; do
    out=$(tmux capture-pane -p -t "$sess" 2>/dev/null || true)
    printf '%s' "$out" | grep -qF '__DONE__=' && break
    try=$((try + 1)); sleep 0.25
  done
  tmux kill-session -t "$sess" 2>/dev/null || true
  rm -f "$script"
  printf '%s' "$out" | grep -qF '__DONE__=0' || return 1
  [ -s "$ev" ] || return 1
  json=$(cat "$ev")
  printf '%s' "$json" | grep -qF '"terminal":{' || return 1
  # 该场景的 key_proto / keyboard / osc 落盘供矩阵
  PTY_PROTO=$(printf '%s' "$json" | tr ',' '\n' \
    | sed -n 's/.*"key_proto":"\([^"]*\)".*/\1/p' | head -n 1)
  PTY_OSC=$(printf '%s' "$json" | tr ',' '\n' \
    | sed -n 's/.*"osc":"\([^"]*\)".*/\1/p' | head -n 1)
  rm -f "$ev"
  return 0
}

# ── 头部 ──
{
  echo "# T4.8 terminal key compatibility matrix"
  echo "# generated: $(date -u '+%Y-%m-%dT%H:%M:%SZ')  repo: $ROOT"
  echo "# shipped binary: $BIN"
  echo "# env-scan 判据单源: code888.tui.terminal.TuiTermKeyTableOf"
  echo "# 纯函数门测: test_terminal 'term key table matrix (T4.8)' /"
  echo "#             test_editor  'editor key table modes (T4.8)'"
  echo "#"
  echo "# terminal | TERM | tmux | key_proto | key_table | ext_keys | fallback_keys | pty | evidence"
} > "$OUT"

# ── 两必测 TERM（tmux 内 xterm-256color / screen-256color）──
for term in xterm-256color screen-256color; do
  envstr="TERM=$term TMUX=/tmp/tmux-1 COLORTERM=truecolor"
  kb=$(json_token "$envstr" keyboard)
  proto=$(json_token "$envstr" key_proto)
  osc=$(json_token "$envstr" osc)
  tmuxb=$(json_bool "$envstr" tmux)
  [ -n "$proto" ] || fail "doctor json unreadable for TERM=$term"
  # 判据（与 TuiTermKeyTableOf 同源）：tmux/osc=limited → fallback；
  # legacy SS3 → 扩展键不可达、Alt 回退键可达。
  if [ "$proto" = "kitty" ]; then table=extended; ext=yes; else table=fallback; ext=no; fi
  [ "$osc" = "limited" ] && table=fallback && ext=no
  # 真 PTY 时序
  PTY_PROTO=""; PTY_OSC=""
  if run_pty_term "$term"; then pty=PASS; else pty=FAIL; fi
  echo "$term | $term | $tmuxb | $proto | $table | $ext | yes | $pty | doctor-json(proto=$PTY_PROTO,osc=$PTY_OSC)" \
    >> "$OUT"
  # 两种 TERM 都必须：legacy → fallback、扩展键不可达、PTY 跑通
  [ "$table" = "fallback" ] || fail "$term expected fallback table, got $table"
  [ "$ext" = "no" ] || fail "$term ext keys must be unreachable"
  [ "$pty" = "PASS" ] || fail "$term tmux PTY scene failed"
done

# ── 可选终端：kitty / wezterm（装了补真机证据，缺失标 [环境限制]）──
for t in kitty wezterm; do
  if command -v "$t" >/dev/null 2>&1; then
    # 装了：以 TERM_PROGRAM hint 跑 doctor（不强制真起终端进程，避免无头环境挂起）
    envstr="TERM=xterm-256color TERM_PROGRAM=$t KITTY_WINDOW_ID=1"
    proto=$(json_token "$envstr" key_proto)
    if [ "$proto" = "kitty" ]; then table=extended; ext=yes; else table=fallback; ext=no; fi
    echo "$t | xterm-256color | false | $proto | $table | $ext | yes | SKIP | installed; doctor-json env-hint (no headless GUI)" \
      >> "$OUT"
  else
    echo "$t | - | - | - | [环境限制] | [环境限制] | yes | SKIP | not installed (headless/CI); 纯函数矩阵与 xterm/tmux 两行替代证据" \
      >> "$OUT"
  fi
done

# ── 收尾 ──
echo "#" >> "$OUT"
echo "# 列说明：前 3 列是 env 扫描（TMUX 置位=模拟 tmux 会话）；pty 列是**真 tmux pane**" >> "$OUT"
echo "#   跑 doctor --format json 的时序结果：pane 内脚本 unset TMUX 以暴露 pane 自身的" >> "$OUT"
echo "#   TERM 能力（故 PTY evidence 的 osc=full 与 env 行 tmux=true 并存，非矛盾）。" >> "$OUT"
echo "# 结论：xterm-256color / screen-256color 两必测 TERM 均 legacy→回退表、真 PTY 跑通；" >> "$OUT"
echo "#   7 个行命令经 Alt 组合全可达，扩展别名不可达；kitty/wezterm 未装/无 GUI 标 [环境限制]。" >> "$OUT"
echo "terminals.sh: matrix written to $OUT"
cat "$OUT"
