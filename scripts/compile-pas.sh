#!/usr/bin/env sh
# 串行编译门面（资源节流）：编译写操作经文件锁串行，锁文件不被清理删除。
# 全量须经顶层：子构建不得直跑全量，须经 make FULL=1 <target>（见 scripts/full-guard.sh）。
# 用法：sh scripts/compile-pas.sh <name> <output> <lpr> [fpc-args...] -- <src-list...>
#   产物新于源码闭包且指纹一致即跳过编译器调用（毫秒级 SKIP）；否则持锁编译并回写指纹。
#   指纹三部分由 build-inc.sh 覆盖：源码清单哈希 + 选项/版本哈希 + 依赖HEAD/脏/mtime。
set -u
NAME="${1:-}"; OUT="${2:-}"; LPR="${3:-}"; shift 3 || true
ARGS=""
SRCS=""
SEEN_SEP=0
for a in "$@"; do
  if [ "$a" = "--" ]; then SEEN_SEP=1; continue; fi
  if [ "$SEEN_SEP" = "0" ]; then ARGS="$ARGS $a"; else SRCS="$SRCS $a"; fi
done
[ -n "$NAME" ] || { echo "compile-pas: missing name" >&2; exit 2; }
[ -n "$OUT" ] || { echo "compile-pas: missing output" >&2; exit 2; }
[ -n "$LPR" ] || { echo "compile-pas: missing lpr" >&2; exit 2; }
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
LOCK="$ROOT/build/.build.lock"
mkdir -p "$ROOT/build/.fingerprints" "$(dirname -- "$OUT")" 2>/dev/null || true
touch "$LOCK" 2>/dev/null || true
# shellcheck disable=SC2086
if sh "$ROOT/scripts/build-inc.sh" "$NAME" "$OUT" "$ARGS" $SRCS "$LPR"; then exit 0; fi
# 持锁内重读去重+原子回写：并行多任务同产物在锁内二次复检指纹，命中即跳过；
# 编译+seal 同一锁内原子完成，SKIP 路径不回写，杜绝重复编译拖死机器
export _CP_NAME="$NAME" _CP_OUT="$OUT" _CP_LPR="$LPR" _CP_ARGS="$ARGS" _CP_SRCS="$SRCS"
flock "$LOCK" sh -c 'if sh "$0/scripts/build-inc.sh" "$_CP_NAME" "$_CP_OUT" "$_CP_ARGS" $_CP_SRCS "$_CP_LPR" >/dev/null 2>&1; then echo "SKIP $_CP_NAME (incremental, locked recheck)"; exit 0; fi; timeout 600 fpc $_CP_ARGS -o"$_CP_OUT" "$_CP_LPR" || exit $?; sh "$0/scripts/build-inc.sh" --seal "$_CP_NAME" "$_CP_OUT" "$_CP_ARGS" $_CP_SRCS "$_CP_LPR"' "$ROOT"
rc=$?
exit "$rc"
