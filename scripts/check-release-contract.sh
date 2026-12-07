#!/usr/bin/env sh
# check-release-contract.sh — 0.2.0 发布契约（RELEASE-0.2.0.md）结构门。
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DOC="$ROOT/docs/plans/RELEASE-0.2.0.md"
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }
need() { grep -q -- "$1" "$DOC" 2>/dev/null || bad "RELEASE-0.2.0 missing: $1"; }

[ -f "$DOC" ] || { echo "FAIL: $DOC missing" >&2; exit 1; }
need '## 1. 版本与渠道'
need '## 2. 平台矩阵'
need '## 3. 安装、升级与卸载'
need '## 4. 安全姿态'
need '## 5. 兼容与迁移'
need '## 6. 非目标'
need '## 7. 发布门与证据'
need '0.2.0'
need 'Linux x86_64'
need 'loopback'
need 'UDS'
need 'SHA256SUMS'
need 'minisign'
need 'SBOM'
need 'FULL=1 make release-verify'
need '远程/手机'
[ "$fail" -eq 0 ] && echo "PASS: check-release-contract"
exit "$fail"
