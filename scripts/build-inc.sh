#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 增量构建指纹守卫（资源节流）：产物新于源码闭包且指纹一致即跳过编译器调用。
# 指纹三部分：①源码文件清单哈希（stat 快径：路径+体积+mtime；seal 另存全内容哈希备查）②编译选项+编译器版本哈希 ③外部依赖HEAD+脏状态+最新mtime+core-rev 记录哈希。
# 用法：sh scripts/build-inc.sh <target-name> <output-bin> <fpc-flags-string> <src-list...>
#   exit 0 + 输出 SKIP 时调用方直接返回；exit 10 时调用方必须执行编译，成功后调 --seal 回写。
#   sh scripts/build-inc.sh --seal <target-name> <output-bin> <fpc-flags-string> <src-list...>
#   sh scripts/build-inc.sh --refresh-core-state <stamp-path>
# 复检恒跑：无跳过旋钮；快径命中即毫秒级 SKIP，未命中一律 exit 10（删文件/换选项/依赖脏全部失效）。
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
FP_DIR="$ROOT/build/.fingerprints"
LOCK="$ROOT/build/.build.lock"
mkdir -p "$FP_DIR" 2>/dev/null || true
touch "$LOCK" 2>/dev/null || true

_hash_stdin() { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null || cat; }

_core_path() {
  # core 检出解析（与 Makefile 的 NEXTPAS_CORE 缺省同序 + 纵深回退）。
  CORE="${NEXTPAS_CORE:-$ROOT/../nextPas/core}"
  if [ ! -d "$CORE/src" ] && [ -d "$HOME/projects/nextPas/core/src" ]; then CORE="$HOME/projects/nextPas/core"; fi
  printf '%s\n' "$CORE"
}

_core_head() {
  CORE=$(_core_path)
  if command -v git >/dev/null 2>&1 && [ -e "$CORE/.git" ]; then
    git -C "$CORE" rev-parse HEAD 2>/dev/null || echo "no-head"
  elif [ -e "$CORE/../.git" ]; then
    git -C "$CORE/.." rev-parse HEAD 2>/dev/null || echo "no-head"
  else
    echo "no-git"
  fi
}

_core_untracked_hash() {
  CORE=$(_core_path)
  GD=$(git -C "$CORE" rev-parse --show-toplevel 2>/dev/null) || return 1
  # core/src is on the Pascal unit/include search paths used by Make.
  [ -d "$CORE/src" ] || return 0

  PREFIX=$(git -C "$CORE/src" rev-parse --show-prefix 2>/dev/null) || return 1
  PREFIX=${PREFIX%/}
  [ -n "$PREFIX" ] || PREFIX=.
  PATHSPEC=":(literal)$PREFIX"
  TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/build-inc-untracked.XXXXXX") || return 1
  MANIFEST="$TMP_DIR/paths"
  HASHES="$TMP_DIR/content-hashes"
  trap 'rm -rf "$TMP_DIR"' 0
  trap 'exit 1' HUP INT TERM
  if ! git -C "$GD" ls-files --others --exclude-standard -z -- "$PATHSPEC" > "$MANIFEST" ||
     ! git -C "$GD" ls-files --others --ignored --exclude-standard -z -- "$PATHSPEC" >> "$MANIFEST"; then
    return 1
  fi
  if [ ! -s "$MANIFEST" ]; then
    return 0
  fi
  if ! CORE_GIT_DIR="$GD" xargs -0 sh -c '
    cd "$CORE_GIT_DIR" || exit 1
    for path do
      [ -f "$path" ] || continue
      blob=$(git hash-object --no-filters -- "$path") || exit 1
      printf "%s\000%s\n" "$path" "$blob"
    done
  ' sh < "$MANIFEST" > "$HASHES"; then
    return 1
  fi
  HASH=$(git -C "$GD" hash-object --stdin < "$HASHES") || return 1
  printf '%s\n' "$HASH"
}

_core_dirty_hash() {
  CORE=$(_core_path)
  command -v git >/dev/null 2>&1 || { echo "no-git"; return; }
  GD=$(git -C "$CORE" rev-parse --show-toplevel 2>/dev/null) || { echo "no-git"; return; }
  CORE_PREFIX=$(git -C "$CORE" rev-parse --show-prefix 2>/dev/null) || return 1
  [ -n "$CORE_PREFIX" ] || CORE_PREFIX=.
  CORE_PATHSPEC=":(literal)$CORE_PREFIX"
  ST=$(git -C "$GD" status --porcelain -- "$CORE_PATHSPEC" 2>/dev/null) || return 1
  UNTRACKED_HASH=$(_core_untracked_hash) || {
    echo "build-inc: failed to hash untracked core inputs" >&2
    return 1
  }
  if [ -z "$ST" ] && [ -z "$UNTRACKED_HASH" ]; then
    { :; } | _hash_stdin | cut -d' ' -f1     # 干净仓：哈希空清单（与旧口径一致，不扰动既有指纹）
    return
  fi
  DIFF=$(git -C "$GD" diff HEAD -- "$CORE_PATHSPEC" 2>/dev/null) || return 1
  printf '%s\n---diff---\n%s\n---untracked---\n%s\n' \
    "$ST" "$DIFF" "$UNTRACKED_HASH" | _hash_stdin | cut -d' ' -f1
}

_core_mtime() {
  CORE=$(_core_path)
  if command -v git >/dev/null 2>&1 && [ -e "$CORE/.git" ]; then
    git -C "$CORE" log -1 --format=%ct 2>/dev/null || echo "no-time"
  elif [ -e "$CORE/../.git" ]; then
    git -C "$CORE/.." log -1 --format=%ct 2>/dev/null || echo "no-time"
  elif [ -d "$CORE/src" ]; then
    find "$CORE/src" -type f -printf '%T@\n' 2>/dev/null | sort -rn | head -n 1
  else
    echo "no-core"
  fi
}

_core_revfile_hash() {
  if [ -f "$ROOT/NEXTPAS_CORE.rev" ]; then
    _hash_stdin < "$ROOT/NEXTPAS_CORE.rev" | cut -d' ' -f1
  else
    echo "no-revfile"
  fi
}

_fpc_ver() {
  command -v fpc >/dev/null 2>&1 && fpc -iV 2>/dev/null || echo "fpc-unknown"
}

_buildinfo_hash() {
  if [ -f "$ROOT/build/generated/code888.buildinfo.generated.inc" ]; then
    _hash_stdin < "$ROOT/build/generated/code888.buildinfo.generated.inc" | cut -d' ' -f1
  elif [ -f "$ROOT/src/code888.buildinfo.inc" ]; then
    _hash_stdin < "$ROOT/src/code888.buildinfo.inc" | cut -d' ' -f1
  else
    echo "no-buildinfo"
  fi
}

# 快径清单哈希：路径+体积+纳秒mtime（stat，只读元数据，毫秒级；stat 命中后再验全内容哈希关窗口）
_src_stat_hash() {
  for f in "$@"; do
    if stat -c '%n %s %y' "$f" 2>/dev/null; then :;
    elif stat -c '%n %s %Y' "$f" 2>/dev/null; then :;
    else ls -ld "$f" 2>/dev/null || echo "missing $f";
    fi
  done | sort | _hash_stdin | cut -d' ' -f1
}

if [ "${1:-}" = "--refresh-core-state" ]; then
  STATE_PATH="${2:-}"
  [ -n "$STATE_PATH" ] || { echo "build-inc: missing core-state stamp path" >&2; exit 2; }
  CORE_PATH=$(_core_path)
  CORE_HEAD=$(_core_head)
  CORE_DIRTY=$(_core_dirty_hash) || exit 1
  CORE_MTIME=$(_core_mtime)
  CORE_REV=$(_core_revfile_hash)
  CORE_STATE=$(printf 'corepath=%s\ncorehead=%s\ncoredirty=%s\ncoremtime=%s\ncore-rev=%s\n' \
    "$CORE_PATH" "$CORE_HEAD" "$CORE_DIRTY" "$CORE_MTIME" "$CORE_REV")
  mkdir -p "$(dirname -- "$STATE_PATH")" "$(dirname -- "$LOCK")" || exit 1
  touch "$LOCK" || exit 1
  flock "$LOCK" sh -c '
    state_path=$1
    state=$2
    if [ -f "$state_path" ] && [ "$(cat "$state_path")" = "$state" ]; then exit 0; fi
    tmp="$state_path.tmp.$$"
    trap '\''rm -f "$tmp"'\'' EXIT HUP INT TERM
    printf "%s\n" "$state" > "$tmp" || exit 1
    mv -f "$tmp" "$state_path"
  ' sh "$STATE_PATH" "$CORE_STATE"
  exit $?
fi

if [ "${1:-}" = "--seal" ]; then
  shift
  NAME="${1:-}"; OUT="${2:-}"; FLAGS="${3:-}"; shift 3 || true
  FP="$FP_DIR/$NAME.fp"
  CORE_PATH=$(_core_path)
  CORE_HEAD=$(_core_head)
  CORE_DIRTY=$(_core_dirty_hash) || exit 1
  CORE_MTIME=$(_core_mtime)
  CORE_REV=$(_core_revfile_hash)
  {
    echo "flags=$FLAGS"
    echo "fpcver=$(_fpc_ver)"
    echo "corepath=$CORE_PATH"
    echo "corehead=$CORE_HEAD"
    echo "coredirty=$CORE_DIRTY"
    echo "coremtime=$CORE_MTIME"
    echo "core-rev=$CORE_REV"
    echo "buildinfo=$(_buildinfo_hash)"
    echo "srcstat=$(_src_stat_hash "$@")"
    echo "srccount=$#"
    echo "---src-full---"
    for f in "$@"; do [ -e "$f" ] && { sha256sum "$f" 2>/dev/null || shasum -a 256 "$f" 2>/dev/null; }; done | sort
    if [ -f "$ROOT/NEXTPAS_CORE.rev" ]; then echo "---core-rev-file---"; cat "$ROOT/NEXTPAS_CORE.rev"; fi
  } > "$FP.tmp" && mv "$FP.tmp" "$FP"
  exit 0
fi

NAME="${1:-}"; OUT="${2:-}"; FLAGS="${3:-}"; shift 3 || true
[ -n "$NAME" ] || { echo "build-inc: missing target-name" >&2; exit 2; }
[ -n "$OUT" ] || { echo "build-inc: missing output" >&2; exit 2; }
FP="$FP_DIR/$NAME.fp"
[ -x "$OUT" ] || exit 10
[ -f "$FP" ] || exit 10
# 删文件/新于产物：任一源码缺失或新于产物即失效（stat 快径）
for f in "$@"; do
  [ -e "$f" ] || exit 10
  if [ "$f" -nt "$OUT" ]; then exit 10; fi
done
# 头部快比：选项/版本/HEAD/脏/mtime/core-rev 记录/清单stat/计数，任一不同即失效（毫秒级，无全内容哈希）
S_FLAGS=""; S_FPC=""; S_CPATH=""; S_HEAD=""; S_DIRTY=""; S_MTIME=""; S_REVFILE=""; S_BUILDINFO=""; S_STAT=""; S_COUNT=""
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    flags=*) S_FLAGS="${line#flags=}";;
    fpcver=*) S_FPC="${line#fpcver=}";;
    corepath=*) S_CPATH="${line#corepath=}";;
    corehead=*) S_HEAD="${line#corehead=}";;
    coredirty=*) S_DIRTY="${line#coredirty=}";;
    coremtime=*) S_MTIME="${line#coremtime=}";;
    core-rev=*) S_REVFILE="${line#core-rev=}";;
    buildinfo=*) S_BUILDINFO="${line#buildinfo=}";;
    srcstat=*) S_STAT="${line#srcstat=}";;
    srccount=*) S_COUNT="${line#srccount=}";;
    "---src-full---") break;;
  esac
done < "$FP"
[ "flags=$FLAGS" = "flags=$S_FLAGS" ] || exit 10
[ "$(_fpc_ver)" = "$S_FPC" ] || exit 10
[ "$(_core_path)" = "$S_CPATH" ] || exit 10
[ "$(_core_head)" = "$S_HEAD" ] || exit 10
CURRENT_DIRTY=$(_core_dirty_hash) || exit 10
[ "$CURRENT_DIRTY" = "$S_DIRTY" ] || exit 10
[ "$(_core_mtime)" = "$S_MTIME" ] || exit 10
[ "$(_core_revfile_hash)" = "$S_REVFILE" ] || exit 10
[ "$(_buildinfo_hash)" = "$S_BUILDINFO" ] || exit 10
[ "$#" = "$S_COUNT" ] || exit 10
[ "$(_src_stat_hash "$@")" = "$S_STAT" ] || exit 10
# stat 命中后再验全内容哈希：同秒同体积误 SKIP 窗口关闭（纳秒 stat 只做快筛，此处为慢确证）
if grep -q '^---src-full---$' "$FP" 2>/dev/null; then
  _sealed_full=$(sed -n '/^---src-full---$/,/^---core-rev-file---$/p' "$FP" 2>/dev/null | grep -v '^---.*---$' || true)
  _cur_full=$(for f in "$@"; do [ -e "$f" ] && { sha256sum "$f" 2>/dev/null || shasum -a 256 "$f" 2>/dev/null; }; done | sort || true)
  [ "$_cur_full" = "$_sealed_full" ] || exit 10
fi
echo "SKIP $NAME (incremental, fingerprint match)"
exit 0
