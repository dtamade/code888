#!/usr/bin/env sh
# T-61 证据探针：`scripts/worktrees.sh` 的输出契约 / 边界 / 只读性 / 耗时。
#
# 口径（与 docs/remediation.md T-61 卡一致）：
#   - 只读：跑前后各 worktree 的 `git status --porcelain` 逐字节一致；
#   - 可解析：记录类型封闭（repo=2 字段 / wt=5 / wip=4 / sum=5，TAB 分隔），
#     缺省多仓运行末行 `worktrees: OK`；
#   - 边界：显式缺仓 rc=1、非法 --max-wip rc=2、未知 flag rc=2、--help rc=0；
#   - 性能：缺省多仓运行 ≤2 s（卡要求；实测本机 ≈0.3 s）。
#
# 用法: sh probes/worktrees_probe.sh [repo-root]
#   缺省在一次性 fixture 仓上验契约；最后对真实仓（缺省＝本仓）跑一遍只读 + 耗时。
# 结果：逐项 ok/FAIL，末行 `RESULT: pass=N fail=M`（fail>0 ⇒ rc=1）。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WT="$ROOT/scripts/worktrees.sh"
TARGET=${1:-$ROOT}
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
TAB=$(printf '\t')

[ -f "$WT" ] || { echo "FAIL: missing $WT"; echo "RESULT: pass=0 fail=1"; exit 1; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/wt-probe.XXXXXX") || { echo "FAIL: mktemp -d"; exit 1; }
trap 'rm -rf "$SB"' EXIT INT TERM

# ---------- fixture：主仓 + 分支 worktree + detached worktree + 未跟踪文件 ----------
git init -q "$SB/main" || { echo "FAIL: git init"; exit 1; }
git -C "$SB/main" config user.email probe@local
git -C "$SB/main" config user.name probe
printf 'a\n' > "$SB/main/tracked.txt"
git -C "$SB/main" add tracked.txt && git -C "$SB/main" commit -qm init
git -C "$SB/main" worktree add -q -b feat/x "$SB/wt-feat" >/dev/null 2>&1
git -C "$SB/main" worktree add -q --detach "$SB/wt-det" >/dev/null 2>&1
printf 'dirty\n' >> "$SB/main/tracked.txt"       # 主仓：已跟踪改动 M
printf 'untracked\n' > "$SB/main/untracked.txt"   # 未跟踪（-uno 必须排除）
printf 'c\n' >> "$SB/wt-feat/tracked.txt"         # feat worktree：M
printf 'd\n' >> "$SB/wt-det/tracked.txt"          # detached worktree：M

OUT=$(sh "$WT" "$SB/main" 2>"$SB/err.txt"); RC=$?
[ "$RC" -eq 0 ] && ok "fixture 仓 rc=0" || bad "fixture 仓 rc=$RC"
printf '%s\n' "$OUT" | grep -q "^repo	$(printf '%s' "$SB/main")$" && ok "repo 行" || bad "repo 行"
printf '%s\n' "$OUT" | grep -q "^wt	$SB/main	main	dirty=1	last=" && ok "主仓 wt 行（分支/dirty/last）" || bad "主仓 wt 行"
printf '%s\n' "$OUT" | grep -q "^wt	$SB/wt-feat	feat/x	dirty=1" && ok "分支 worktree wt 行" || bad "分支 worktree wt 行"
printf '%s\n' "$OUT" | grep -q "^wt	$SB/wt-det	(detached)	dirty=1" && ok "detached worktree wt 行" || bad "detached worktree wt 行"
printf '%s\n' "$OUT" | grep -q "^wip	$SB/main	 M	 tracked.txt$" && ok "wip 行（状态码 + 路径）" || bad "wip 行"
printf '%s\n' "$OUT" | grep -q "untracked.txt" && bad "未跟踪文件应被 -uno 排除" || ok "未跟踪文件排除"
printf '%s\n' "$OUT" | grep -q "^sum	$SB/main	worktrees=3	dirty_trees=3	wip_files=3$" \
  && ok "sum 行（3 worktree / 3 脏 / 3 wip）" || bad "sum 行: $(printf '%s\n' "$OUT" | grep '^sum')"

# ---------- 只读性：fixture 仓跑前后 status 逐字节一致 ----------
git -C "$SB/main" status --porcelain > "$SB/s1.txt"
sh "$WT" "$SB/main" >/dev/null 2>&1
git -C "$SB/main" status --porcelain > "$SB/s2.txt"
cmp -s "$SB/s1.txt" "$SB/s2.txt" && ok "只读性（fixture status 前后一致）" || bad "只读性（fixture）"

# ---------- 边界 ----------
sh "$WT" "$SB/nonexistent" >"$SB/o1" 2>&1; [ $? -eq 1 ] && ok "显式缺仓 rc=1" || bad "显式缺仓 rc"
grep -q '^FAIL: repo path missing' "$SB/o1" && ok "显式缺仓 FAIL 行动" || bad "显式缺仓 FAIL 行"
sh "$WT" --max-wip 0 "$SB/main" >/dev/null 2>&1; [ $? -eq 2 ] && ok "--max-wip 0 rc=2" || bad "--max-wip 0 rc"
sh "$WT" --max-wip abc "$SB/main" >/dev/null 2>&1; [ $? -eq 2 ] && ok "--max-wip abc rc=2" || bad "--max-wip abc rc"
sh "$WT" --bogus "$SB/main" >/dev/null 2>&1; [ $? -eq 2 ] && ok "未知 flag rc=2" || bad "未知 flag rc"
sh "$WT" --help >"$SB/h" 2>&1; [ $? -eq 0 ] && ok "--help rc=0" || bad "--help rc"
grep -q 'scripts/worktrees.sh' "$SB/h" && ok "--help 打印用法" || bad "--help 内容"

# ---------- 截断与 --all（25 处已跟踪改动）----------
git init -q "$SB/big"
git -C "$SB/big" config user.email probe@local
git -C "$SB/big" config user.name probe
printf 'x\n' > "$SB/big/f.txt" && git -C "$SB/big" add f.txt && git -C "$SB/big" commit -qm init
i=1; while [ "$i" -le 25 ]; do printf 'y\n' > "$SB/big/f$i.txt"; i=$((i + 1)); done
git -C "$SB/big" add -A >/dev/null 2>&1 && git -C "$SB/big" commit -qm second
i=1; while [ "$i" -le 25 ]; do printf 'w\n' >> "$SB/big/f$i.txt"; i=$((i + 1)); done
T=$(sh "$WT" --max-wip 5 "$SB/big" 2>"$SB/err2.txt")
n=$(printf '%s\n' "$T" | grep -c '^wip	')
printf '%s\n' "$T" | grep -q "^sum	$SB/big	worktrees=1	dirty_trees=1	wip_files=25$" \
  && ok "wip_files=25（全量计数，与截断无关）" || bad "wip_files: $(printf '%s\n' "$T" | grep '^sum')"
[ "$n" -eq 5 ] && ok "--max-wip 5 截断为 5 行" || bad "--max-wip 截断行数=$n"
grep -q 'truncated at 5 of 25' "$SB/err2.txt" && ok "截断 note 走 stderr" || bad "截断 note"
T2=$(sh "$WT" --all "$SB/big" 2>/dev/null); n2=$(printf '%s\n' "$T2" | grep -c '^wip	')
[ "$n2" -eq 25 ] && ok "--all 输出全量 25 行" || bad "--all 行数=$n2"

# ---------- 真实仓：记录类型封闭 + 只读 + 耗时 ----------
git -C "$TARGET" rev-parse --show-toplevel >/dev/null 2>&1 || { bad "目标仓不是 git 仓: $TARGET"; printf '\nRESULT: pass=%s fail=%s\n' "$PASS" "$FAIL"; exit 1; }
git -C "$TARGET" status --porcelain > "$SB/real1.txt"
S=$(date +%s%N)
sh "$WT" "$TARGET" > "$SB/all.txt" 2>"$SB/all.err"; RC=$?
E=$(date +%s%N); MS=$(( (E - S) / 1000000 ))
git -C "$TARGET" status --porcelain > "$SB/real2.txt"
[ "$RC" -eq 0 ] && ok "真实仓 rc=0" || bad "真实仓 rc=$RC"
cmp -s "$SB/real1.txt" "$SB/real2.txt" && ok "只读性（真实仓 status 前后一致）" || bad "只读性（真实仓）"
[ "$MS" -le 2000 ] && ok "耗时 ${MS} ms ≤2000 ms" || bad "耗时 ${MS} ms > 2000 ms"
grep -v '^worktrees: OK' "$SB/all.txt" | awk -F"$TAB" '
  ($1=="repo" && NF==2) || ($1=="wt" && NF==5) || ($1=="wip" && NF==4) || ($1=="sum" && NF==5) { next }
  { print "BADLINE: " $0 }
' > "$SB/badlines.txt"
[ ! -s "$SB/badlines.txt" ] && ok "记录类型 / 字段数封闭" || { bad "存在越界行"; head -5 "$SB/badlines.txt"; }
grep -q '^worktrees: OK' "$SB/all.txt" && ok "收尾 OK 行" || bad "收尾 OK 行"
w=$(grep -c '^wt	' "$SB/all.txt"); s=$(grep -c '^sum	' "$SB/all.txt")
[ "$w" -gt 0 ] && [ "$s" -gt 0 ] && ok "真实仓产出 wt=$w / sum=$s 行" || bad "真实仓无记录"

printf '\nRESULT: pass=%s fail=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
