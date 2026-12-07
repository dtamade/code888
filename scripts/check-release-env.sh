#!/usr/bin/env sh
# check-release-env.sh — 真实远程发布环境前置（不伪造本地替代）。
# 退出：0=齐全；2=BLOCKED（缺远程/认证/签名公钥/工具）。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
blocked=""

if ! git -C "$ROOT" remote get-url origin >/dev/null 2>&1; then
  blocked="$blocked; git remote origin missing"
fi
if command -v gh >/dev/null 2>&1; then
  gh auth status >/dev/null 2>&1 || blocked="$blocked; gh not authenticated"
else
  blocked="$blocked; gh missing"
fi
M="${MINISIGN:-minisign}"
if command -v "$M" >/dev/null 2>&1 || [ -x "$M" ]; then
  :
else
  blocked="$blocked; minisign missing ($M)"
fi
pub="${CODE888_RELEASE_PUBKEY:-$ROOT/code888.pub}"
[ -f "$pub" ] || blocked="$blocked; release public key missing ($pub)"

if [ -n "$blocked" ]; then
  echo "BLOCKED (external release)$blocked" >&2
  exit 2
fi
echo "PASS: check-release-env"
