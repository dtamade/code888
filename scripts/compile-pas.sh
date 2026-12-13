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
  set -- "$name" "$out" "$flags" "$@" "$lpr"
  if [ "$mode" != check ]; then set -- "$mode" "$fp_stage" "$@"; fi
  sh "$inc" "$@"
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
newbin="$bin_stage/${out##*/}"
fingerprint --snapshot "$@"

# 跨目标合并已验收的依赖。入口总是重新编译；同名 Pascal 单元共用一个 PPU 槽。
# 清单和新单元一起暂存、发布和回退，不能从某个目标的旧指纹推断共享目录的内容。
prepare_units() {
  old="$lib/app-inputs.sha256"
  if ! cmp -s "$fp_stage/core-state" "$lib/.core-state"; then
    old=/dev/null
  elif [ -f "$old" ]; then
    reuse=all
  else
    old=/dev/null
    reuse=core
  fi
  # 新目标可新增尚无 PPU 的单元；已有 PPU 必须找到对应源码摘要。
  # include 无独立 PPU，遇到未登记的路径时保守地重建应用单元。
  LC_ALL=C awk -v missing="$fp_stage/untracked" '
    /\.[lL][pP][rR]$/ { next }
    {
      key = $0; sub(/^[^ ]+  /, "", key)
      unit = (tolower(key) ~ /\.pas$/)
      if (unit) { sub(/^.*\//, "", key); key = tolower(key) }
      if (FILENAME == ARGV[1]) { prior[key] = $0; next }
      if (key in prior) {
        if (prior[key] != $0) changed = 1
      } else if (unit) {
        print substr(key, 1, length(key) - 4) ".ppu" > missing
      } else changed = 1
      current[key] = $0
    }
    END {
      for (k in current) print current[k]
      if (!changed) for (k in prior) if (!(k in current)) print prior[k] > (missing ".keep")
      if (changed) print "changed" > (missing ".reset")
    }
  ' "$old" "$fp_stage/inputs" > "$unit_stage/app-inputs.sha256"
  if [ "$reuse" = all ]; then
    if [ -f "$fp_stage/untracked.reset" ]; then
      reuse=core
    elif [ -f "$fp_stage/untracked" ]; then
      while IFS= read -r ppu; do
        if [ -f "$lib/$ppu" ]; then reuse=core; break; fi
      done < "$fp_stage/untracked"
    fi
    if [ "$reuse" = all ] && [ -f "$fp_stage/untracked.keep" ]; then
      cat "$fp_stage/untracked.keep" >> "$unit_stage/app-inputs.sha256"
    fi
  fi

  # 同 mtime 的旧应用单元仍能被 FPC 选中。仅在应用失效时创建只含 core 的搜索目录。
  case "$reuse" in
    all) lookup=$lib;;
    core)
      lookup="$unit_stage/.core"
      mkdir "$lookup"
      set -- "$lib"/nextpas.core.*
      if [ -f "$1" ]; then ln "$@" "$lookup/"; fi;;
  esac
}

managed=0 reuse=none lookup=''
if [ -n "$lib" ]; then
  mkdir -p "$lib"
  unit_stage=$(mktemp -d "$lib/.compile.XXXXXX")
  for cache in "$BUILD/lib" "$BUILD/lib-bench" "$BUILD/lib-dist"; do
    if [ ! -L "$cache" ] && [ "$lib" -ef "$cache" ]; then managed=1; break; fi
  done
  if [ "$managed" = 1 ]; then prepare_units; fi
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
  if [ -n "$lookup" ]; then set -- "-Fu$lookup" "$@"; fi
  timeout 600 fpc "-FU$unit_stage" "-FE$bin_stage" "$@" "-o$newbin" "$lpr"
}
run_fpc "$@"
[ -f "$newbin" ] && [ -x "$newbin" ] || { echo "compile-pas: missing executable: $name" >&2; exit 1; }
fingerprint --seal "$@"

# 同代只移走会被覆盖的单元，换代另移走专用缓存中可能被其他目标误用的旧 PPU / 对象。
backup_units() {
  mkdir "$previous"
  if [ "$managed" = 1 ]; then
    if [ -f "$lib/.core-state" ]; then mv -f "$lib/.core-state" "$previous/"; fi
    if [ "$reuse" = none ]; then
      for ext in ppu o; do
        set -- "$lib"/*."$ext"
        if [ -f "$1" ]; then mv -f "$@" "$previous/"; fi
      done
    fi
  fi
  set --
  if [ "$reuse" = core ]; then
    for item in "$lib"/*.ppu "$lib"/*.o; do
      case "${item##*/}" in nextpas.core.*) continue;; esac
      if [ -f "$item" ]; then set -- "$@" "$item"; fi
    done
    if [ "$#" -gt 0 ]; then mv -f "$@" "$previous/"; fi
    set --
  fi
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
if [ "$managed" = 1 ]; then cp "$fp_stage/core-state" "$unit_stage/.state"; fi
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
