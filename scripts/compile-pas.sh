#!/usr/bin/env sh
# 串行编译门面；全量仍须经 make FULL=1 <target>（scripts/full-guard.sh）。
# sh scripts/compile-pas.sh [--force] <name> <output> <lpr> [fpc-args...] [-- <src-list...>]
set -eu
force=0
if [ "${1:-}" = --force ]; then force=1; shift; fi
name=${1:?compile-pas: missing name}
out=${2:?compile-pas: missing output}
lpr=${3:?compile-pas: missing lpr}
shift 3
ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
BUILD=${BUILD:-$ROOT/build}
inc="$ROOT/scripts/build-inc.sh"
fp="$BUILD/.fingerprints/$name.fp"
bindir=$(dirname -- "$out")
mkdir -p "$BUILD/.fingerprints" "$bindir"

# 指纹只含调用方参数。保留原 argv 边界，随机暂存路径仅交给 FPC。
flags='' nflags=0 lib=''
for arg do
  [ "$arg" != -- ] || break
  flags="$flags $arg"
  nflags=$((nflags + 1))
  case "$arg" in -FU?*) lib=${arg#-FU};; esac
done

fingerprint() {
  mode=$1; shift
  shift "$nflags"
  if [ "${1:-}" = -- ]; then shift; fi
  if [ "$mode" = seal ]; then
    sh "$inc" --seal "$snapshot" "$name" "$out" "$flags" "$@" "$lpr"
  else
    sh "$inc" "$name" "$out" "$flags" "$@" "$lpr"
  fi
}

check_cache() {
  if fingerprint check "$@"; then exit 0; else rc=$?; fi
  [ "$rc" = 10 ] || exit "$rc"
}

# 共享读锁防止命中发布中的半对产物；升级到写锁后须复检，等待者复用前一写者的结果。
exec 9>>"$BUILD/.build.lock"
if [ "$force" = 0 ] && [ -x "$out" ] && [ -f "$fp" ]; then
  flock -s 9
  check_cache "$@"
  flock -u 9
fi
flock 9
if [ "$force" = 0 ]; then check_cache "$@"; fi

bin_stage=$(mktemp -d "$bindir/.compile.XXXXXX")
unit_stage='' fp_stage='' publishing=0
cleanup() {
  trap '' HUP INT TERM
  if [ "$publishing" = 1 ]; then rollback "$@"; fi
  rm -rf "$bin_stage"
  if [ -n "$unit_stage" ]; then rm -rf "$unit_stage"; fi
  if [ -n "$fp_stage" ]; then rm -rf "$fp_stage"; fi
}
trap 'cleanup "$@"' EXIT
trap 'exit 1' HUP INT TERM
fp_stage=$(mktemp -d "$BUILD/.fingerprints/.seal.XXXXXX")
snapshot="$fp_stage/core-state"
newbin="$bin_stage/${out##*/}"
sh "$inc" --core-state > "$snapshot"

# 同 mtime 的旧 PPU 也能被 FPC 复用。仅在专用缓存的整个代际匹配时开放 -Fu。
managed=0 reuse=0
if [ -n "$lib" ]; then
  mkdir -p "$lib"
  unit_stage=$(mktemp -d "$lib/.compile.XXXXXX")
  for cache in "$BUILD/lib" "$BUILD/lib-bench" "$BUILD/lib-dist"; do
    if [ ! -L "$cache" ] && [ "$lib" -ef "$cache" ]; then managed=1; break; fi
  done
  if [ "$managed" = 1 ] && cmp -s "$snapshot" "$lib/.core-state"; then reuse=1; fi
else
  unit_stage=$(mktemp -d "$bin_stage/.units.XXXXXX")
fi

run_fpc() {
  # 移走闭包和原输出选项，将其余选项按原顺序留在 argv 尾部。
  before_sep=1
  for arg do
    shift
    [ "$before_sep" = 1 ] || continue
    case "$arg" in
      --) before_sep=0;;
      -FU*|-FE*) ;;
      *) set -- "$@" "$arg";;
    esac
  done
  if [ "$reuse" = 1 ]; then set -- "-Fu$lib" "$@"; fi
  timeout 600 fpc "-FU$unit_stage" "-FE$bin_stage" "$@" "-o$newbin" "$lpr"
}
run_fpc "$@"
[ -f "$newbin" ] && [ -x "$newbin" ] || { echo "compile-pas: missing executable: $name" >&2; exit 1; }
fingerprint seal "$@" > "$fp_stage/new"

# 同代只移走会被覆盖的单元，换代另移走专用缓存中可能被其他目标误用的旧 PPU / 对象。
backup_units() {
  mkdir "$previous"
  if [ "$managed" = 1 ]; then
    if [ -f "$lib/.core-state" ]; then mv -f "$lib/.core-state" "$previous/"; fi
    if [ "$reuse" = 0 ]; then
      for ext in ppu o; do
        set -- "$lib"/*."$ext"
        if [ -f "$1" ]; then mv -f "$@" "$previous/"; fi
      done
    fi
  fi
  set --
  for item in "$unit_stage"/*; do
    dest="$lib/${item##*/}"
    if [ -f "$dest" ]; then set -- "$@" "$dest"; fi
  done
  if [ "$#" -gt 0 ]; then mv -f "$@" "$previous/"; fi
}

# 仅回收实际移出的新文件；批量 mv 部分失败时仍在暂存区的条目不碰。
rollback() {
  if [ ! -f "$newbin" ]; then
    if [ -f "$newbin.previous" ]; then mv -f "$newbin.previous" "$out"; else rm -f "$out"; fi
  fi
  if [ -f "$fp_stage/previous" ]; then
    mv -f "$fp_stage/previous" "$fp"
  elif [ ! -f "$fp_stage/new" ]; then
    rm -f "$fp"
  fi
  if [ -z "$lib" ] || [ ! -d "$previous" ]; then return; fi
  if [ "$managed" = 1 ] && [ ! -f "$unit_stage/.state" ]; then rm -f "$lib/.core-state"; fi
  for item do
    if [ ! -f "$item" ]; then rm -f "$lib/${item##*/}"; fi
  done
  set -- "$previous"/*
  if [ -f "$1" ]; then mv -f "$@" "$lib/"; fi
  if [ -f "$previous/.core-state" ]; then mv -f "$previous/.core-state" "$lib/"; fi
}

# 保存暂存清单给 EXIT 回退。每次改名都在目标所在的文件系统内，指纹最后发布。
previous="$unit_stage/.previous"
set -- "$unit_stage"/*
if [ ! -f "$1" ]; then set --; fi
if [ "$managed" = 1 ]; then cp "$snapshot" "$unit_stage/.state"; fi
if [ -f "$out" ]; then ln "$out" "$newbin.previous"; fi
publishing=1
if [ -f "$fp" ]; then mv -f "$fp" "$fp_stage/previous"; fi
if [ -n "$lib" ]; then
  backup_units
  if [ "$#" -gt 0 ]; then mv -f "$@" "$lib/"; fi
  if [ "$managed" = 1 ]; then mv -f "$unit_stage/.state" "$lib/.core-state"; fi
fi
mv -fT "$newbin" "$out"
mv -fT "$fp_stage/new" "$fp"
publishing=0
