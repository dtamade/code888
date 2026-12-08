#!/usr/bin/env sh
# install-fpc-3.3.1.sh — 固定 FPC 3.3.1 的获取/校验（CI/Docker/发布前置）。
#
# 用法:
#   sh scripts/install-fpc-3.3.1.sh --check
#   sh scripts/install-fpc-3.3.1.sh --from fpc-3.3.1.tar.gz --sha256 <hex> --prefix /opt/fpc-3.3.1
#   sh scripts/install-fpc-3.3.1.sh --url https://.../fpc-3.3.1.tar.gz --sha256 <hex> --prefix /opt/fpc-3.3.1
#
# 设计：URL/归档与 sha256 由发布负责人冻结（LR-00/LR-05）；脚本只做下载、校验、
# 解包、`fpc -iV` 断言。没有固定 URL/sha256 时拒绝安装，避免“碰巧拿到 3.2.x”。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE="check"
FROM=""
URL=""
SHA=""
PREFIX="${FPC331_PREFIX:-/opt/fpc-3.3.1}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --check) MODE="check";;
    --from) shift; FROM="${1:-}"; MODE="install";;
    --url) shift; URL="${1:-}"; MODE="install";;
    --sha256) shift; SHA="${1:-}";;
    --prefix) shift; PREFIX="${1:-}";;
    -h|--help)
      sed -n '1,20p' "$0"; exit 0;;
    *) echo "install-fpc-3.3.1: unknown arg: $1" >&2; exit 2;;
  esac
  shift
done

fpc_version() { "$1" -iV 2>/dev/null | tr -d '[:space:]' || true; }

if [ "$MODE" = "check" ]; then
  command -v fpc >/dev/null 2>&1 || { echo "FAIL: fpc not found" >&2; exit 1; }
  v=$(fpc_version fpc)
  case "$v" in
    3.3.1*) echo "PASS: fpc $v"; exit 0;;
    *) echo "FAIL: fpc $v, require 3.3.1" >&2; exit 1;;
  esac
fi

[ -n "$SHA" ] || { echo "FAIL: --sha256 is required (pin the archive)" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/fpc331.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
if [ -n "$FROM" ]; then
  [ -f "$FROM" ] || { echo "FAIL: archive not found: $FROM" >&2; exit 1; }
  cp "$FROM" "$tmp/fpc.tar.gz"
elif [ -n "$URL" ]; then
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$URL" -o "$tmp/fpc.tar.gz"
  elif command -v wget >/dev/null 2>&1; then
    wget -q "$URL" -O "$tmp/fpc.tar.gz"
  else
    echo "FAIL: curl/wget missing" >&2; exit 1
  fi
else
  echo "FAIL: --from or --url required" >&2; exit 2
fi
got=$(sha256sum "$tmp/fpc.tar.gz" | cut -d' ' -f1)
[ "$got" = "$SHA" ] || { echo "FAIL: sha256 mismatch: got $got want $SHA" >&2; exit 1; }

mkdir -p "$PREFIX"
tar -xzf "$tmp/fpc.tar.gz" -C "$PREFIX" --strip-components=1 2>/dev/null || \
  tar -xzf "$tmp/fpc.tar.gz" -C "$PREFIX"

# Portable archive uses $FPCDIR/../.. in fpc.cfg.  Non-interactive builds
# (CI, daemons, scripts) do not reliably discover that config, so freeze the
# extracted prefix and make the fpc wrapper load the config explicitly.
cfg="$PREFIX/bin/x86_64-linux/fpc.cfg"
if [ -f "$cfg" ]; then
  tmpcfg="$cfg.tmp.$$"
  sed "s|\$FPCDIR/../..|$PREFIX|g" "$cfg" > "$tmpcfg"
  mv "$tmpcfg" "$cfg"
  cat > "$PREFIX/bin/fpc" <<'SH'
#!/bin/sh
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "$DIR/x86_64-linux/ppcx64" -n "@$DIR/x86_64-linux/fpc.cfg" "$@"
SH
  chmod +x "$PREFIX/bin/fpc"
fi

fpcbin=""
for cand in "$PREFIX/bin/fpc" "$PREFIX/fpc/bin/fpc" "$PREFIX/lib/fpc/3.3.1/ppcx64"; do
  [ -x "$cand" ] && { fpcbin="$cand"; break; }
done
[ -n "$fpcbin" ] || { echo "FAIL: extracted archive has no fpc binary under $PREFIX" >&2; exit 1; }
v=$(fpc_version "$fpcbin")
case "$v" in
  3.3.1*) echo "PASS: installed fpc $v at $fpcbin";;
  *) echo "FAIL: installed fpc $v, require 3.3.1" >&2; exit 1;;
esac
