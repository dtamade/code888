#!/usr/bin/env sh
# check-release-contract.sh — 当前版本发布契约（RELEASE-<version>.md）结构门。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION=$(sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" "$ROOT/src/code888.version.pas" | head -n 1)
DOC="$ROOT/docs/plans/RELEASE-$VERSION.md"
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }
need() { grep -q -- "$1" "$DOC" 2>/dev/null || bad "RELEASE-$VERSION missing: $1"; }

[ -f "$DOC" ] || { echo "FAIL: $DOC missing" >&2; exit 1; }
need '## 1. 版本与渠道'
need '## 2. 平台矩阵'
need '## 3. 安装、升级与卸载'
need '## 4. 安全姿态'
need '## 5. 兼容与迁移'
need '## 6. 非目标'
need '## 7. 发布门与证据'
need "$VERSION"
need 'Linux x86_64'
need 'macOS'
need 'beta'
need '0.4'
need 'loopback'
need 'UDS'
need 'TLS'
need '配对'
need 'SHA256SUMS'
need 'minisign'
need 'SBOM'
need 'FULL=1 make release-verify'
need "accept-$VERSION"
[ "$fail" -eq 0 ] && echo "PASS: check-release-contract ($VERSION)"
exit "$fail"
