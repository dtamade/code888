#!/usr/bin/env sh
# T-01/T-02 证据探针：`scripts/core-resolve.sh` 的解析顺序 / 输出契约 / 只读性，
# 以及「脚本侧单源 ≡ Makefile 缺省行」的一致性断言（bridge §2.4）。
#
# 口径（与 docs/remediation.md T-01/T-02 卡一致）：
#   - 顺序：候选参数 $1 → 显式 $NEXTPAS_CORE → 专用 main 血缘检出 → sibling → 纵深回退；
#   - 判据：纯存在性（与 Makefile `$(wildcard …)` 逐项同序）；血缘只走 stderr note，绝不改选；
#   - 契约：stdout 恰一行、绝对路径、已规范化（无 `/..`、无 `/.`）；无副作用、只读；
#   - 一致性：`make -n check-core` 展开出的 $(NEXTPAS_CORE) 与解析器输出逐字节相同。
#
# 用法: sh probes/core-resolve-probe.sh [repo-root]
# 结果：逐项 ok/FAIL，末行 `RESULT: pass=N fail=M`（fail>0 ⇒ rc=1）。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TARGET=${1:-$ROOT}
RS="$TARGET/scripts/core-resolve.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$3] got [$2])"; fi; }

[ -f "$RS" ] || { echo "FAIL: missing $RS"; echo "RESULT: pass=0 fail=1"; exit 1; }

SB=$(mktemp -d "${TMPDIR:-/tmp}/core-resolve.XXXXXX") || { echo "FAIL: mktemp -d"; exit 1; }
trap 'rm -rf "$SB"' EXIT INT TERM

# ---------- fixture：假 app 树 + 三条候选检出，逐级验证解析顺序 ----------
FX="$SB/fx"
mkdir -p "$FX/app/scripts" "$FX/home/projects/nextPas/core/src" || { echo "FAIL: fixture mkdir"; exit 1; }
cp "$RS" "$FX/app/scripts/core-resolve.sh" || { echo "FAIL: fixture cp"; exit 1; }
CHMOD_OK=1; chmod +x "$FX/app/scripts/core-resolve.sh" 2>/dev/null || CHMOD_OK=0
# 解析器用 `sh` 调用，可执行位非必需；仅在失败时提示。

run_fx() { # run_fx <home> [env-override] ; 输出 stdout 到 $SB/out，stderr 到 $SB/err
  if [ "${2:-}" = "unset" ] || [ "${2:-}" = "" ]; then
    env -u NEXTPAS_CORE HOME="$1" sh "$FX/app/scripts/core-resolve.sh" >"$SB/out" 2>"$SB/err"
  else
    env HOME="$1" NEXTPAS_CORE="$2" sh "$FX/app/scripts/core-resolve.sh" >"$SB/out" 2>"$SB/err"
  fi
  printf '%s' "$?"
}

# 1) 只有纵深回退：$HOME/projects/nextPas/core
rc=$(run_fx "$FX/home")
chk "fallback: rc=0 (only \$HOME candidate)" "$rc" "0"
chk "fallback: \$HOME/projects/nextPas/core" "$(cat "$SB/out")" "$FX/home/projects/nextPas/core"
chk "fallback: stdout is one line" "$(wc -l < "$SB/out" | tr -d ' ')" "1"

# 2) 加 sibling：sibling 胜出（且输出已规范化，无 `/..`）
mkdir -p "$FX/nextPas/core/src"
rc=$(run_fx "$FX/home")
chk "sibling: rc=0" "$rc" "0"
chk "sibling: <parent>/nextPas/core" "$(cat "$SB/out")" "$FX/nextPas/core"
case "$(cat "$SB/out")" in *"/.."*|*"/./"*) bad "sibling: path not normalized";; *) ok "sibling: path normalized (no /.. or /./)";; esac

# 3) 加专用 main 血缘检出：专用检出胜出；无 git 元数据时不打血缘 note
DEDFX="$FX/nextPas/.worktrees/code888-core-main/core"
mkdir -p "$DEDFX/src"
rc=$(run_fx "$FX/home")
chk "dedicated: rc=0" "$rc" "0"
chk "dedicated: wins over sibling" "$(cat "$SB/out")" "$DEDFX"
chk "dedicated: no stderr note without git metadata" "$(wc -c < "$SB/err" | tr -d ' ')" "0"

# 4) 环境变量覆盖：胜过全部候选
rc=$(run_fx "$FX/home" "$FX/override/core")
chk "env: rc=0" "$rc" "0"
chk "env: NEXTPAS_CORE wins" "$(cat "$SB/out")" "$FX/override/core"

# 5) 缺 src 的专用检出不算命中（判据是 <cand>/core/src）
rmdir "$DEDFX/src" 2>/dev/null
rc=$(run_fx "$FX/home")
chk "dedicated-without-src: falls back to sibling" "$(cat "$SB/out")" "$FX/nextPas/core"
rmdir "$DEDFX" "$FX/nextPas/.worktrees/code888-core-main" "$FX/nextPas/.worktrees" 2>/dev/null

# 6) 候选参数 $1：回显（并优先于环境变量）
rc=$(env HOME="$FX/home" NEXTPAS_CORE="$FX/override/core" sh "$FX/app/scripts/core-resolve.sh" "$FX/third/core" >"$SB/out" 2>"$SB/err"; printf '%s' "$?")
chk "arg: rc=0" "$rc" "0"
chk "arg: \$1 wins over env" "$(cat "$SB/out")" "$FX/third/core"

# ---------- 真实仓：与 Makefile 缺省行一致 + 可用性 + 只读性 ----------
cd "$TARGET" || { echo "FAIL: cd $TARGET"; echo "RESULT: pass=$PASS fail=$((FAIL + 1))"; exit 1; }
BEFORE=$(git status --porcelain 2>/dev/null)

real=$(env -u NEXTPAS_CORE sh "$RS" 2>"$SB/real.err")
[ -n "$real" ] && ok "real: resolver prints a path" || bad "real: resolver printed nothing"
case "$real" in /*) ok "real: absolute path";; *) bad "real: not absolute ($real)";; esac
case "$real" in *"/.."*|*"/./"*) bad "real: not normalized ($real)";; *) ok "real: normalized";; esac
[ -f "$real/src/nextpas.core.base.pas" ] && ok "real: resolved checkout has nextpas.core.base.pas" \
  || bad "real: resolved checkout lacks src/nextpas.core.base.pas ($real)"

if [ -d "$TARGET/../nextPas/.worktrees/code888-core-main/core/src" ]; then
  DED_N=$(CDPATH= cd -- "$TARGET/../nextPas/.worktrees/code888-core-main/core" && pwd)
  chk "real: dedicated main checkout wins (exists)" "$real" "$DED_N"
else
  printf 'note: dedicated main checkout absent on this machine; skip its priority assertion\n'
fi

mk=$(env -u NEXTPAS_CORE make --no-print-directory -n check-core 2>/dev/null \
      | sed -n 's/^[[:space:]]*sh scripts\/check-core\.sh "\(.*\)"$/\1/p' | head -n 1)
[ -n "$mk" ] && ok "makefile: check-core recipe exposes \$(NEXTPAS_CORE)" \
  || bad "makefile: cannot read \$(NEXTPAS_CORE) from 'make -n check-core'"
chk "makefile: \$(NEXTPAS_CORE) == resolver output" "$mk" "$real"

again=$(env -u NEXTPAS_CORE sh "$RS" 2>/dev/null)
chk "real: deterministic (two runs identical)" "$again" "$real"
AFTER=$(git status --porcelain 2>/dev/null)
chk "real: read-only (git status unchanged)" "$AFTER" "$BEFORE"

printf 'RESULT: pass=%d fail=%d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
