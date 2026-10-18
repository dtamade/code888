#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 协作与工作树可见性（T-61）：**只读**视图 —— 列出各仓的 worktree / 分支 / 脏文件数 /
# 最后提交，并给出「写者清单」（谁在改哪些未提交文件），供每个 src/** 任务开工前避让；
# 发现他人在改同一文件时按 docs/design-conventions.md「并行会话写者边界」处理。
# 用法: sh scripts/worktrees.sh [--all] [--max-wip N] [repo-root...]
#   --all     : 不截断 wip 文件清单（缺省每个 worktree 最多 20 条，防刷屏；计数仍为全量）
#   显式给出的 repo-root 不存在 ⇒ 红（rc=1）；缺省发现路径不存在 ⇒ 只打印 note 跳过。
# 输出口径（可解析；字段以 TAB 分隔，首列是记录类型；各仓内按 worktree list 原序）：
#   repo<TAB><仓根>
#   wt<TAB><worktree 路径><TAB><分支|(detached)><TAB>dirty=<n><TAB>last=<hash> <date> <subject>
#   wip<TAB><worktree 路径><TAB><状态码><TAB><文件相对路径>
#   sum<TAB><仓根><TAB>worktrees=<n><TAB>dirty_trees=<n><TAB>wip_files=<n>
# 只读契约（可安全地在他人正在工作的仓上跑）：只执行 rev-parse / worktree list / log /
#   status --porcelain；不写仓、不动 index、不 fetch/prune/pull、不 stash、不 worktree 增删。
#   跑完各仓 `git status --porcelain` 与跑前逐字节一致（只读性可复验）。
# 性能：逐 worktree 命令在**有界并行**窗口内执行（缺省 8，WORKTREES_JOBS 覆盖），
#   每个 worktree 只跑一次 `git status`（结果复用给计数与 wip 清单）。实测 44 worktree ≈0.4 s。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MAXWIP=20
ALLWIP=0
JOBS=${WORKTREES_JOBS:-8}
REPOS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --all) ALLWIP=1; shift ;;
    --max-wip)
      shift
      case "${1:-}" in
        ''|*[!0-9]*) echo "worktrees: illegal --max-wip '${1:-}' (need 1..9999)" >&2; exit 2 ;;
      esac
      [ "$1" -ge 1 ] && [ "$1" -le 9999 ] || { echo "worktrees: illegal --max-wip '$1' (need 1..9999)" >&2; exit 2; }
      MAXWIP="$1"; shift ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    -*) echo "worktrees: unknown flag '$1'" >&2; exit 2 ;;
    *) REPOS="$REPOS $1"; shift ;;
  esac
done
case "$JOBS" in ''|*[!0-9]*) JOBS=8 ;; esac
[ "$JOBS" -ge 1 ] || JOBS=1

note() { printf 'note\t%s\n' "$*" >&2; }
TAB=$(printf '\t')

# 显式仓：路径必须存在且是 git 仓（否则红）；缺省仓：存在才列。
EXPLICIT=0
if [ -z "${REPOS# }" ]; then
  REPOS=" $ROOT $ROOT/../nextPas $HOME/projects/codex $HOME/projects/opencode $HOME/projects/grok-build"
else
  EXPLICIT=1
fi

# 单 worktree 处理（并行 worker 调用；只读）：产出 <idx>.rec（展示行）与 <idx>.sum（计数）。
# 每个 worktree 只跑一次 git status，复用给 dirty 计数与 wip 清单。
process_one() {
  pidx="$1"; pwp="$2"; pwb="$3"
  pst="$TMPD/$pidx.st"
  if ! git -C "$pwp" status --porcelain -uno > "$pst" 2>/dev/null; then
    printf 'wt\t%s\t%s\tdirty=unknown\tlast=none\n' "$pwp" "$pwb" > "$TMPD/$pidx.rec"
    printf 'unknown%s0\n' "$TAB" > "$TMPD/$pidx.sum"
    return 0
  fi
  pd=$(wc -l < "$pst" | tr -d ' ')
  case "$pd" in ''|*[!0-9]*) pd=unknown ;; esac
  plast=$(git -C "$pwp" log -1 --format='%h %ad %s' --date=short 2>/dev/null || true)
  printf 'wt\t%s\t%s\tdirty=%s\tlast=%s\n' "$pwp" "$pwb" "$pd" "${plast:-none}" > "$TMPD/$pidx.rec"
  pdirty=0
  if [ "$pd" != "unknown" ] && [ "$pd" -gt 0 ]; then
    pdirty=1
    pwipn=0
    while IFS= read -r pline; do
      [ -n "$pline" ] || continue
      pwipn=$((pwipn + 1))
      if [ "$ALLWIP" -eq 1 ] || [ "$pwipn" -le "$MAXWIP" ]; then
        printf 'wip\t%s\t%s\t%s\n' "$pwp" "${pline%"${pline#??}"}" "${pline#??}" >> "$TMPD/$pidx.rec"
      fi
    done < "$pst"
    if [ "$ALLWIP" -eq 0 ] && [ "$pd" -gt "$MAXWIP" ]; then
      printf 'note\t%s: wip list truncated at %s of %s (use --all)\n' "$pwp" "$MAXWIP" "$pd" >&2
    fi
  fi
  printf '%s%s%s\n' "$pd" "$TAB" "$pdirty" > "$TMPD/$pidx.sum"
}

list_repo() {
  repo="$1"
  if [ ! -d "$repo" ]; then
    if [ "$EXPLICIT" -eq 1 ]; then
      printf 'FAIL: repo path missing: %s\n' "$repo"
      fail=1
    else
      note "repo path missing, skipped: $repo"
    fi
    return 0
  fi
  top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || {
    printf 'FAIL: not a git repo: %s\n' "$repo"
    fail=1
    return 0
  }
  printf 'repo\t%s\n' "$top"
  if ! git -C "$top" worktree list --porcelain 2>/dev/null | awk '
    /^worktree /  { if (p != "") print p "\t" b; p = substr($0, 10); b = "(detached)" }
    /^branch /    { b = substr($0, 8); sub(/^refs\/heads\//, "", b) }
    END           { if (p != "") print p "\t" b }
  ' > "$TMPW"; then
    printf 'FAIL: git worktree list failed: %s\n' "$top"
    fail=1
    return 0
  fi
  rm -f "$TMPD"/*.st "$TMPD"/*.rec "$TMPD"/*.sum "$TMPD"/*.q "$TMPD"/*.dbg
  wtn=0
  while IFS="$TAB" read -r lwp lwb; do
    [ -n "$lwp" ] || continue
    wtn=$((wtn + 1))
    printf '%s\t%s\t%s\n' "$wtn" "$lwp" "$lwb" > "$TMPD/$wtn.q"
  done < "$TMPW"

  # 有界并行：JOBS 个 worker，按 idx 跨步瓜分；每个 worktree 独立落盘，worker 之间无共享写。
  wj=1
  while [ "$wj" -le "$JOBS" ] && [ "$wj" -le "$wtn" ]; do
    (
      wk=$wj
      while [ "$wk" -le "$wtn" ]; do
        IFS="$TAB" read -r _ wwp wwb < "$TMPD/$wk.q"
        process_one "$wk" "$wwp" "$wwb"
        wk=$((wk + JOBS))
      done
    ) &
    wj=$((wj + 1))
  done
  wait

  swts=0; sdirtytrees=0; swipfiles=0
  wk=1
  while [ "$wk" -le "$wtn" ]; do
    [ -f "$TMPD/$wk.rec" ] && cat "$TMPD/$wk.rec"
    if [ -f "$TMPD/$wk.sum" ]; then
      IFS="$TAB" read -r adk adirty < "$TMPD/$wk.sum"
      swts=$((swts + 1))
      if [ "$adirty" = "1" ] && [ "$adk" != "unknown" ]; then
        sdirtytrees=$((sdirtytrees + 1))
        swipfiles=$((swipfiles + adk))
      fi
    fi
    wk=$((wk + 1))
  done
  printf 'sum\t%s\tworktrees=%s\tdirty_trees=%s\twip_files=%s\n' "$top" "$swts" "$sdirtytrees" "$swipfiles"
}

TMPW=$(mktemp "${TMPDIR:-/tmp}/worktrees.XXXXXX" 2>/dev/null) || TMPW=$(mktemp 2>/dev/null) || {
  echo "worktrees: mktemp failed" >&2; exit 2; }
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/worktrees.XXXXXX" 2>/dev/null) || TMPD=$(mktemp -d 2>/dev/null) || {
  echo "worktrees: mktemp -d failed" >&2; rm -f "$TMPW"; exit 2; }
trap 'rm -f "$TMPW"; rm -rf "$TMPD"' EXIT INT TERM

fail=0
for r in $REPOS; do
  list_repo "$r"
done

rm -f "$TMPW"; rm -rf "$TMPD"
trap - EXIT INT TERM
[ "$fail" -eq 0 ] || { echo "worktrees: FAILED"; exit 1; }
echo "worktrees: OK (read-only view; see docs/design-conventions.md 并行会话写者边界)"
