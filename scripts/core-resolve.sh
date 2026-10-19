#!/usr/bin/env sh
# core 检出解析（**脚本侧单源**；Makefile 的 `NEXTPAS_CORE ?=` 缺省链与本文件逐项同序，
# 一致性由 `probes/core-resolve-probe.sh` 断言；改一处必须同步另一处）。
#
# 解析顺序（命中即返回；判据＝**纯存在性**，与 Makefile `$(wildcard …)` 逐项一致）：
#   1. 候选参数 `$1`（调用方已解析时回显，保持单一语义）
#   2. 显式 `$NEXTPAS_CORE`（环境变量；最高优先，永不覆盖）
#   3. 专用 main 血缘检出 `<parent>/nextPas/.worktrees/code888-core-main/core`（T-02 案 B：
#      把「跟随最新 main 的口径」与「多人共享树的磁盘现状」解耦，见 AGENTS.md #7 邻域）
#   4. sibling `<parent>/nextPas/core`
#   5. 纵深布局回退 `$HOME/projects/nextPas/core`
#
# **健康判据不在本文件**：这里只答「用哪个检出」；单一健康权威是 `make check-core`
# （步 3 = 打印 rev/branch/detached/`src` 脏数 + 相对 origin/main 领先落后；步 4 = 能力硬门
# 逐条核验本仓消费面 `scripts/core-required-symbols.txt`）。为什么不在选路时用 git 血缘过滤：
# 选路判据必须与 Makefile 的 `$(wildcard)` 逐项一致，否则两条解析链会在「血缘不干净」的边界上
# 分叉——静默退回他人共享的脏检出正是 G-02 事故的成因。血缘异常（HEAD 与 origin/main 分叉）
# 时本文件只往 **stderr** 打一条 note 供人工可见，**绝不改选**。
#
# 输出：core 根（形如 `…/nextPas/core`）到 stdout，**恰一行**，绝对路径且已规范化
# （无 `/..`、无 `/.`）；血缘 note（若有）走 stderr。无其它输出、无副作用、只读。
# 用法: sh scripts/core-resolve.sh [candidate-root]
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

# 规范化：存在的路径 `cd` 后取 `pwd`（消掉 `..`/`.`/尾斜杠）；不存在则原样返回。
norm() {
  if [ -d "$1" ]; then
    CDPATH= cd -- "$1" 2>/dev/null && pwd
  else
    printf '%s\n' "$1"
  fi
}

if [ "${1:-}" != "" ]; then norm "$1"; exit 0; fi
if [ "${NEXTPAS_CORE:-}" != "" ]; then norm "$NEXTPAS_CORE"; exit 0; fi

DED="$ROOT/../nextPas/.worktrees/code888-core-main/core"
if [ -d "$DED/src" ]; then
  # 血缘 note（只读、只报、不改选）：HEAD 与 origin/main 互不为祖先＝旁支停靠或本地分叉。
  if command -v git >/dev/null 2>&1 \
     && git -C "$DED" rev-parse --verify -q origin/main >/dev/null 2>&1; then
    if ! git -C "$DED" merge-base --is-ancestor HEAD origin/main 2>/dev/null \
       && ! git -C "$DED" merge-base --is-ancestor origin/main HEAD 2>/dev/null; then
      printf 'note: %s 的 HEAD 与 origin/main 已分叉（旁支停靠或本地分叉）；健康判据以 `make check-core` 为准\n' "$DED" >&2
    fi
  fi
  norm "$DED"; exit 0
fi
if [ -d "$ROOT/../nextPas/core/src" ]; then norm "$ROOT/../nextPas/core"; exit 0; fi
printf '%s\n' "$HOME/projects/nextPas/core"
