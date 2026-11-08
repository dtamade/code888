#!/usr/bin/env sh
# code888 0.1.0 真机可用性验收（"拿到就能用"）
#
# 目标：在全新隔离 HOME、无任何 API key、无用户/项目配置的前提下，
# 走真实用户会走的 CLI 主链路，证明产品可安装、可运行、会话可持久化、
# 可校验、可导出、可续接。全部断言用命令退出码 + 输出内容，不用肉眼。
#
# 用法：sh e2e/accept-0.1.0.sh [path-to-code888-binary]
#   缺省 = ./build/bin/code888；可用 CODE888_BIN 覆盖。
#   CODE888_HOME 若外部设定则用其值，否则脚本自建隔离 HOME 并退出时清理。
# 退出：0 = 全部通过；非 0 = 第一处失败的用例号（stdout 有点名）。
#
# 边界：本脚本只验 local CLI 主链路（fake provider，不触公网 LLM）。
#   daemon RPC 路径由 scripts/check-server-e2e.sh / smoke_tui.py 覆盖；
#   TUI 交互起屏由 scripts/smoke_tui.py 覆盖。三者合起来 = 0.1.0
#   发布门 docs/plans/RELEASE-0.1.0.md 判据 5 的"正常使用"证据面。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 90
BIN=${1:-${CODE888_BIN:-$ROOT/build/bin/code888}}
if [ ! -x "$BIN" ]; then
  echo "accept-0.1.0: FAIL binary not executable: $BIN"
  exit 91
fi

OWNED_HOME=0
if [ -n "${CODE888_HOME:-}" ]; then
  H="$CODE888_HOME"
else
  H="$HOME/.cache/gotmp/opencode/accept-0.1.0-$$"
  rm -rf "$H"
  mkdir -p "$H" || exit 92
  chmod 0700 "$H"
  OWNED_HOME=1
fi
cleanup() {
  [ "$OWNED_HOME" -eq 1 ] && rm -rf "$H"
}
trap cleanup EXIT HUP INT TERM

# 每条用例：run <编号> <期望RC> <描述> <命令...>
FAIL=0
run() {
  n=$1; want=$2; desc=$3; shift 3
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "accept-0.1.0: FAIL case $n ($desc) rc=$rc want=$want"
    echo "  cmd: $*"
    echo "  out: $(printf '%s' "$out" | head -c 300)"
    FAIL=$n
    return 1
  fi
  echo "accept-0.1.0: ok   case $n ($desc)"
  # 用例输出留作断言输入（调用方按需检查）
  LAST_OUT="$out"
  return 0
}

# 1. version / help / doctor：无密钥环境也可自检
run 1 0 "version"            env HOME="$H" "$BIN" version || exit $FAIL
case "$LAST_OUT" in *"0.1.0"*) ;; *) echo "accept-0.1.0: FAIL case 1 version text: $LAST_OUT"; exit 1;; esac
run 2 0 "help"               env HOME="$H" "$BIN" help || exit $FAIL
run 3 0 "doctor json"        env HOME="$H" "$BIN" doctor --format json || exit $FAIL
case "$LAST_OUT" in *'"name":"build binary","ok":true'*) ;; *) echo "accept-0.1.0: FAIL case 3 doctor binary ok"; exit 3;; esac

# 2. 真一问一答（fake provider，无公网）
run 4 0 "analyze (fresh)"    env HOME="$H" "$BIN" --provider fake --model fake-model analyze "请用一句话说明你能做什么" || exit $FAIL
case "$LAST_OUT" in *"fake-reply"*) ;; *) echo "accept-0.1.0: FAIL case 4 no model reply"; exit 4;; esac

# 3. 会话落盘 + list（plain/json）
run 5 0 "session list"       env HOME="$H" "$BIN" session list || exit $FAIL
case "$LAST_OUT" in *"cli-analyze"*) ;; *) echo "accept-0.1.0: FAIL case 5 no session persisted"; exit 5;; esac
run 6 0 "session list json"  env HOME="$H" "$BIN" session list --format json || exit $FAIL
case "$LAST_OUT" in *'"id":"cli-analyze"'*) ;; *) echo "accept-0.1.0: FAIL case 6 json missing id"; exit 6;; esac

# 4. 状态 / 完整性 / 确定性重放
run 7 0 "session state"      env HOME="$H" "$BIN" session state --session cli-analyze || exit $FAIL
run 8 0 "session verify"     env HOME="$H" "$BIN" session verify --session cli-analyze || exit $FAIL
case "$LAST_OUT" in *"ok=TRUE"*"errors=0"*) ;; *) echo "accept-0.1.0: FAIL case 8 verify not clean: $LAST_OUT"; exit 8;; esac
run 9 0 "session replay"     env HOME="$H" "$BIN" session replay cli-analyze --verify --all || exit $FAIL

# 5. 导出（默认脱敏）+ 其它只读命令面
run 10 0 "export sanitized"  env HOME="$H" "$BIN" export --session cli-analyze || exit $FAIL
case "$LAST_OUT" in *'"sanitized":true'*"fake-reply"*) ;; *) echo "accept-0.1.0: FAIL case 10 export shape"; exit 10;; esac
run 11 0 "server schema"     env HOME="$H" "$BIN" server schema || exit $FAIL
run 12 0 "permission rules"  env HOME="$H" "$BIN" permission rules || exit $FAIL
run 13 0 "worktree list"     env HOME="$H" "$BIN" worktree list || exit $FAIL
run 14 0 "mcp status json"   env HOME="$H" "$BIN" mcp status --format json || exit $FAIL
run 15 0 "workflow list"     env HOME="$H" "$BIN" workflow list --format json || exit $FAIL
run 16 0 "completion bash"   env HOME="$H" "$BIN" completion bash || exit $FAIL

# 6. -c 续接（同一会话第二轮），再验一次完整性
run 17 0 "analyze (continue)" env HOME="$H" "$BIN" -c --provider fake --model fake-model analyze "再补一句" || exit $FAIL
case "$LAST_OUT" in *"fake-reply"*) ;; *) echo "accept-0.1.0: FAIL case 17 no reply on continue"; exit 17;; esac
run 18 0 "verify after 2 turns" env HOME="$H" "$BIN" session verify --session cli-analyze || exit $FAIL
case "$LAST_OUT" in *"ok=TRUE"*"errors=0"*) ;; *) echo "accept-0.1.0: FAIL case 18 verify after continue: $LAST_OUT"; exit 18;; esac

echo "accept-0.1.0: PASS (18/18 user-facing CLI checks, fresh HOME, no API keys)"
exit 0
