#!/usr/bin/env sh
# R-A2 — 真实链路离线验收（0.2 优先级①第一片）
#
# 为什么不是 fake：0.1.0 的 e2e/accept-0.1.0.sh 18/18 全是 fake provider，
# 从没走过「真实流解析 → 工具调用 → 授权 → 事件轨 → 五面 verify → 确定性重放」。
# 本脚本用 replay provider + 真实 delta 夹具（tool_use_* 帧）离线驱动整条链路，
# 无 API key、无公网、无需 SIGKILL（恒定重放由轮次上限自然收尾）。
#
# 诚实边界（真机勘察所得，别当成"工具执行成功"）：
#   analyze --local 的确认回调是 AutoApprovePlanCallback，只自动批准 TOOL_PLAN；
#   其它工具（含 Exec）一律 AApproved=False → 结构化拒绝 'user denied: <tool>'。
#   这是 CLI 单轮分析 fail-closed 的有意设计，不是缺陷。因此本门断言的是
#   「工具调用真实到达授权面并被具名拒绝 + 全链路一致性」，不是「副作用写盘」。
#   副作用型工具执行由 daemon/TUI 的交互确认面负责，不在本离线门范围。
#
# 用法：sh e2e/accept-real-chain.sh [path-to-code888-binary]
# 退出：0 全绿 / 非 0 第一处失败用例号
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 90
BIN=${1:-${CODE888_BIN:-$ROOT/build/bin/code888}}
[ -x "$BIN" ] || { echo "accept-real-chain: FAIL binary not executable: $BIN"; exit 91; }

H=$(mktemp -d); chmod 0700 "$H"
FIX=$(mktemp)
PROOF="$H/PROOF.txt"
trap 'rm -rf "$H" "$FIX" "$FIX_B"' EXIT HUP INT TERM

# 夹具分两腿，覆盖 exec 的两条真实路径（此前只有一腿，且断言文面与实现
# 脱节：脚本写「user denied: Exec」，实际拒绝来自 exec allowlist，形如
# 「denied: command chain not allowed」）。两腿都断言，才证明放行与拦截各
# 自生效，而不是「反正都失败了」。
#   腿 A：`echo X > file` 含重定向，不在默认允许列表 → 结构化拒绝，且无副作用。
#   腿 B：`pwd` 在默认允许列表 → 真实执行，工具结果成功。
cat > "$FIX" <<EOF
{"deltas":[
 {"kind":"tool_use_start","tool_id":"c1","tool_name":"Exec","tool_index":0},
 {"kind":"tool_use_end","tool_id":"c1","tool_name":"Exec","tool_index":0,"tool_input":"{\"command\":\"echo PROOF_OK > $PROOF\"}"},
 {"kind":"message_end","finish_reason":"tool_calls","done":true}
]}
EOF

FIX_B=$(mktemp)
PROOF_B="$H/PROOF_B.txt"
cat > "$FIX_B" <<EOF
{"deltas":[
 {"kind":"tool_use_start","tool_id":"c2","tool_name":"Exec","tool_index":0},
 {"kind":"tool_use_end","tool_id":"c2","tool_name":"Exec","tool_index":0,"tool_input":"{\"command\":\"pwd\"}"},
 {"kind":"message_end","finish_reason":"tool_calls","done":true}
]}
EOF

FAIL=0
run() {
  n=$1; want=$2; desc=$3; shift 3
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "accept-real-chain: FAIL case $n ($desc) rc=$rc want=$want"
    echo "  out: $(printf '%s' "$out" | head -c 300)"; FAIL=$n; return 1
  fi
  echo "accept-real-chain: ok   case $n ($desc)"; LAST_OUT="$out"; return 0
}
E() { env HOME="$H" CODE888_HOME="$H/.code888" CODE888_REPLAY_FIXTURE="$FIX" "$@"; }

# 1. 真实链路：replay 流 + Phase3 工具面 + 信任档（工具名/权限勘察已证）
run 1 0 "replay turn with tool_use reaches authorization" \
  E "$BIN" --tools analyze --local --provider replay --model replay \
    --profile full-access --allow exec --effort low "run a tool" || exit $FAIL

# 2. 会话落盘、且不是零消息（真实流被 fold 成多轮）
run 2 0 "session list after real chain" E "$BIN" session list || exit $FAIL
case "$LAST_OUT" in *cli-analyze*) ;; *) echo "case 2: no session"; exit 2;; esac

EV=$(find "$H/.code888/sessions" -path '*/cli-analyze/events.jsonl' -print -quit)
[ -n "$EV" ] && [ -f "$EV" ] || { echo "accept-real-chain: FAIL events.jsonl missing"; exit 3; }

# 3. 事件轨证据：tool_use 到达、tool_result 具名拒绝（不是 unknown tool / 不是静默丢弃）
n_use=$(grep -c '"kind":"tool_use"' "$EV" || true)
n_res=$(grep -c '"kind":"tool_result"' "$EV" || true)
n_deny=$(grep -c 'denied: command chain not allowed' "$EV" || true)
n_unknown=$(grep -c 'unknown tool' "$EV" || true)
echo "accept-real-chain: evidence tool_use=$n_use tool_result=$n_res deny_chain=$n_deny unknown=$n_unknown"
[ "$n_use" -ge 1 ] || { echo "case 3: tool_use never reached event source"; FAIL=3; exit $FAIL; }
[ "$n_res" -ge 1 ] || { echo "case 3: no tool_result recorded"; FAIL=3; exit $FAIL; }
[ "$n_deny" -ge 1 ] || { echo "case 3: exec allowlist denial not structured in events"; FAIL=3; exit $FAIL; }
[ "$n_unknown" -eq 0 ] || { echo "case 3: tool registry not wired (unknown tool)"; FAIL=3; exit $FAIL; }
[ ! -f "$PROOF" ] || { echo "case 3: denied command still had a side effect"; FAIL=3; exit $FAIL; }
echo "accept-real-chain: ok   case 3 (denied command blocked with no side effect)"

# 3b. 允许列表命中：同一 Exec 工具走通，工具结果成功（证明不是「一律拒绝」）
E_B() { env HOME="$H" CODE888_HOME="$H/.code888" CODE888_REPLAY_FIXTURE="$FIX_B" "$@"; }
run 3b 0 "allowlisted exec runs for real" \
  E_B "$BIN" --tools analyze --local --provider replay --model replay \
    --profile full-access --allow exec --effort low "run pwd" || exit $FAIL
EVB=$(find "$H/.code888/sessions" -path '*/cli-analyze/events.jsonl' -print -quit)
n_ok=$(grep -c '"kind":"tool_result".*"ok":true' "$EVB" 2>/dev/null || true)
echo "accept-real-chain: evidence allowed tool_result_ok=$n_ok"
[ "$n_ok" -ge 1 ] || { echo "case 3b: allowlisted exec never reported success"; FAIL=3; exit $FAIL; }

# 4. 五面一致性：events/meta/index/flightrec/journal/tool_ledger 全绿
run 4 0 "session verify (five-face + tool ledger)" \
  E "$BIN" session verify --session cli-analyze || exit $FAIL
case "$LAST_OUT" in
  *"ok=TRUE"*"errors=0"*"warnings=0"*) ;;
  *) echo "case 4: verify not clean: $LAST_OUT"; FAIL=4; exit $FAIL;;
esac

# 5. 确定性重放：录制流逐字节可复现
run 5 0 "session replay --verify --all" \
  E "$BIN" session replay cli-analyze --verify --all || exit $FAIL

# 6. 导出脱敏面在真实链路后仍成立
run 6 0 "export sanitized after real chain" \
  E "$BIN" export --session cli-analyze || exit $FAIL
case "$LAST_OUT" in *'"sanitized":true'*) ;; *) echo "case 6: export shape"; FAIL=6; exit $FAIL;; esac

# 7. CLI fork 面：整会分支可用，且分支自身干净（0.3.0 新增；TUI 早有节点
#    fork，CLI 此前无入口，同一能力两界面不一致）
E "$BIN" session fork cli-analyze > "$H/fork.out" 2>"$H/fork.err" || {
  echo "case 7: session fork failed: $(cat "$H/fork.out")"; FAIL=7; exit $FAIL; }
NEWID=$(sed -n 's/^forked .* -> \(.*\)$/\1/p' "$H/fork.out" | head -1)
[ -n "$NEWID" ] || { echo "case 7: fork printed no new id"; FAIL=7; exit $FAIL; }
run 7 0 "forked session verifies clean" \
  E "$BIN" session verify --session "$NEWID" || exit $FAIL
case "$LAST_OUT" in
  *"ok=TRUE"*"errors=0"*) ;;
  *) echo "case 7: forked session not clean: $LAST_OUT"; FAIL=7; exit $FAIL;;
esac
# 多次 fork 必须产生不同 id（F1e 单调 id 的前提下，重复 fork 不得互相覆盖）
E "$BIN" session fork cli-analyze > "$H/fork2.out" 2>"$H/fork2.err" || { echo "case 7: second fork failed"; FAIL=7; exit $FAIL; }
NEWID2=$(sed -n 's/^forked .* -> \(.*\)$/\1/p' "$H/fork2.out" | head -1)
[ -n "$NEWID2" ] && [ "$NEWID2" != "$NEWID" ] || {
  echo "case 7: repeated fork reused an id ($NEWID vs $NEWID2)"; FAIL=7; exit $FAIL; }
echo "accept-real-chain: ok   case 7 (cli fork branches and stays clean)"

echo "accept-real-chain: PASS (7/7 — replay stream, tool authorization event source, five-face verify, deterministic replay, export)"
exit 0
