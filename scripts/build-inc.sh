#!/usr/bin/env sh
# 全量须经顶层：make FULL=1 <target>；禁直跑全量（资源节流）。
# 增量构建指纹守卫（资源节流）：产物新于源码闭包且指纹一致即跳过编译器调用。
# 指纹三部分：①源码文件清单哈希（stat 快径：路径+体积+mtime；命中及封存均校验完整内容）②编译选项+编译器版本哈希 ③外部依赖HEAD+脏状态+最新mtime+core-rev 记录哈希。
# 用法：sh scripts/build-inc.sh <target-name> <output-bin> <fpc-flags-string> <src-list...>
#   exit 0 + SKIP 表示命中，10 表示未命中；其余非零为错误。
#   --refresh-core-state <stamp-path>  持锁比较并发布 Make 状态戳
#   --core-state                       输出同口径快照（锁由编译门面持有）
#   --snapshot|--seal <stage> <name> <out> <flags> <src...>  编译前写候选，编译后只复检
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
BUILD=${BUILD:-$ROOT/build}
FP_DIR="$BUILD/.fingerprints"
LOCK="$BUILD/.build.lock"

_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}

_hash_stdin() {
  digest=$(_sha256) || return 1
  printf '%s\n' "${digest%% *}"
}

_core_path() {
  # core 检出解析（与 Makefile 的 NEXTPAS_CORE 缺省同序 + 纵深回退）。
  CORE="${NEXTPAS_CORE:-$ROOT/../nextPas/core}"
  if [ ! -d "$CORE/src" ] && [ -d "$HOME/projects/nextPas/core/src" ]; then CORE="$HOME/projects/nextPas/core"; fi
  printf '%s\n' "$CORE"
}

_core_head() {
  if command -v git >/dev/null 2>&1 && [ -e "$CORE/.git" ]; then
    git -C "$CORE" rev-parse HEAD 2>/dev/null || echo "no-head"
  elif [ -e "$CORE/../.git" ]; then
    git -C "$CORE/.." rev-parse HEAD 2>/dev/null || echo "no-head"
  else
    echo "no-git"
  fi
}

_core_untracked_hash() {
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
  # The child shell receives the Git root as $0 and each literal path as an argument.
  # shellcheck disable=SC2016
  if ! xargs -0 sh -c '
    cd "$0" || exit 1
    for path do
      [ -f "$path" ] || continue
      blob=$(git hash-object --no-filters -- "$path") || exit 1
      printf "%s\000%s\n" "$path" "$blob"
    done
  ' "$GD" < "$MANIFEST" > "$HASHES"; then
    return 1
  fi
  HASH=$(git -C "$GD" hash-object --stdin < "$HASHES") || return 1
  printf '%s\n' "$HASH"
}

_core_dirty_hash() {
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
    { :; } | _hash_stdin     # 干净仓：哈希空清单（与旧口径一致，不扰动既有指纹）
    return
  fi
  DIFF=$(git -C "$GD" diff HEAD -- "$CORE_PATHSPEC" 2>/dev/null) || return 1
  printf '%s\n---diff---\n%s\n---untracked---\n%s\n' \
    "$ST" "$DIFF" "$UNTRACKED_HASH" | _hash_stdin
}

_core_mtime() {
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
    _hash_stdin < "$ROOT/NEXTPAS_CORE.rev"
  else
    echo "no-revfile"
  fi
}

_fpc_ver() {
  command -v fpc >/dev/null 2>&1 && fpc -iV 2>/dev/null || echo "fpc-unknown"
}

_buildinfo_hash() {
  if [ -f "$BUILD/generated/code888.buildinfo.generated.inc" ]; then
    _hash_stdin < "$BUILD/generated/code888.buildinfo.generated.inc"
  elif [ -f "$ROOT/src/code888.buildinfo.inc" ]; then
    _hash_stdin < "$ROOT/src/code888.buildinfo.inc"
  else
    echo "no-buildinfo"
  fi
}

# 状态格式随封存协议升级：旧 Make 戳和旧指纹须一起失效一次。
_core_state() {
  CORE=$(_core_path)
  head=$(_core_head) || return 1
  dirty=$(_core_dirty_hash) || return 1
  mtime=$(_core_mtime) || return 1
  rev=$(_core_revfile_hash) || return 1
  printf 'core-format=3\ncorepath=%s\ncorehead=%s\ncoredirty=%s\ncoremtime=%s\ncore-rev=%s\n' \
    "$CORE" "$head" "$dirty" "$mtime" "$rev"
}

case "${1:-}" in
  --core-state) _core_state; exit;;
  --refresh-core-state)
    stamp=${2:?build-inc: missing core-state stamp path}
    mkdir -p "$BUILD" "$(dirname -- "$stamp")"
    exec 9>>"$LOCK"
    flock 9
    state=$(_core_state)
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$state" ]; then exit 0; fi
    tmp=$(mktemp "$stamp.XXXXXX")
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$state" > "$tmp"
    mv -f "$tmp" "$stamp"
    exit;;
  --snapshot|--seal)
    mode=$1
    stage=${2:?build-inc: missing staging directory}
    shift 2;;
  *) mode=check;;
esac

NAME=${1:?build-inc: missing target-name}
OUT=${2:?build-inc: missing output}
FLAGS=$3
shift 3
FP="$FP_DIR/$NAME.fp"

# 快径只比较元数据，命中后仍需比较整个源码清单。
_src_stat_hash() {
  stats=$(stat -c '%n %s %y' "$@" 2>/dev/null || ls -ld "$@") || return 1
  stats=$(printf '%s\n' "$stats" | LC_ALL=C sort) || return 1
  printf '%s\n' "$stats" | _hash_stdin
}

_header() {
  printf 'flags=%s\nfpcver=%s\n%s\nbuildinfo=%s\nsrcstat=%s\nsrccount=%s\n' \
    "$FLAGS" "$version" "$state" "$buildinfo" "$srcstat" "$#"
}

_fingerprint() {
  printf '%s\n---src-full---\n%s\n' "$header" "$manifest"
  if [ -f "$ROOT/NEXTPAS_CORE.rev" ]; then
    echo '---core-rev-file---'
    cat "$ROOT/NEXTPAS_CORE.rev"
  fi
}

if [ "$mode" = check ]; then
  [ -x "$OUT" ] && [ -f "$FP" ] || exit 10
  for f do
    [ -e "$f" ] && [ ! "$f" -nt "$OUT" ] || exit 10
  done
fi

# 先取 core、再取应用；链接后按相反顺序复检，保留 R48 的最后一次 core 检查。
if [ "$mode" = --seal ]; then
  state=$(cat "$stage/core-state")
else
  state=$(_core_state)
fi
# The caller's list only covers files it knows about. When it declares no
# dependency list at all — a direct probe, or a wrapper that cannot enumerate a
# closure — the entry can still reach any source sitting on its -Fu search path,
# and FPC will happily link a stale PPU for it. Add those sources to the input
# set so a change in them invalidates the accepted fingerprint, exactly as a
# declared input would.
_implicit_inputs() {
  # Any list beyond the entry means the caller enumerated its own inputs.
  [ "$#" -le 1 ] || return 0
  for flag in $FLAGS; do
    case "$flag" in
      -Fu?*) printf '%s\n' "${flag#-Fu}";;
    esac
  done | while IFS= read -r dir; do
    [ -d "$dir" ] || continue
    # The flag may be relative to the request's directory, which is the current
    # one here; leave it as given so the hashed path matches what FPC reads.
    for f in "$dir"/*.pas "$dir"/*.inc; do
      [ -f "$f" ] && printf '%s\n' "$f"
    done
  done | LC_ALL=C sort -u
}

implicit=$(_implicit_inputs "$@")
if [ -n "$implicit" ]; then
  while IFS= read -r f; do set -- "$@" "$f"; done <<LIST
$implicit
LIST
fi

version=$(_fpc_ver)
buildinfo=$(_buildinfo_hash)
srcstat=$(_src_stat_hash "$@")
header=$(_header "$@")
if [ "$mode" = check ]; then
  sealed_header=$(sed '/^---src-full---$/q' "$FP")
  [ "$sealed_header" = "$header
---src-full---" ] || exit 10
fi

# 分开哈希与排序，避免上游读失败被 sort 的成功状态掩盖。
manifest=$(_sha256 "$@")
manifest=$(printf '%s\n' "$manifest" | LC_ALL=C sort)
case "$mode" in
  --snapshot)
    printf '%s\n' "$state" > "$stage/core-state"
    _fingerprint > "$stage/new"
    # 单元可跨程序入口共享，构建信息是闭包之外单独生成的 include。
    printf '%s  @buildinfo\n%s\n' "$buildinfo" "$manifest" > "$stage/inputs";;
  --seal)
    _fingerprint > "$stage/after"
    current=$(_core_state)
    if [ "$current" != "$state" ]; then
      echo "build-inc: $NAME: core inputs changed during compilation; retry with stable inputs" >&2
      exit 1
    fi
    if ! cmp -s "$stage/new" "$stage/after"; then
      echo "build-inc: $NAME: application inputs changed during compilation; retry with stable inputs" >&2
      exit 1
    fi;;
  check)
    sealed_manifest=$(sed '1,/^---src-full---$/d; /^---core-rev-file---$/,$d' "$FP")
    [ "$manifest" = "$sealed_manifest" ] || exit 10
    echo "SKIP $NAME (incremental, fingerprint match)";;
esac
