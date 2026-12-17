#!/usr/bin/env sh
# accept-0.3.0.sh — 0.3.0 W0 baseline artifact acceptance aggregate.
# Drives the shipped package/daemon through the release gates. Feature-specific
# 0.3.0 checks (login/models/ACP/VS Code/remote/plugins) are added by their
# owning tasks; this baseline must stay green after every cut.
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 2
VERSION=$(sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" "$ROOT/src/code888.version.pas" | head -n 1)
PKG="${1:-$ROOT/build/code888-$VERSION.tar.gz}"
export REQUIRE_SIGNATURE="${REQUIRE_SIGNATURE:-1}"
export CODE888_RELEASE_PUBKEY="${CODE888_RELEASE_PUBKEY:-$ROOT/code888.pub}"
export PREV_PACKAGE="${PREV_PACKAGE:-$ROOT/build/code888-0.2.0.tar.gz}"
MINISIGN="${MINISIGN:-minisign}"
export MINISIGN
fail=0
run() { printf '\n== %s\n' "$*"; "$@" || { echo "FAIL: $*" >&2; fail=1; }; }

run sh scripts/check-release-contract.sh
run sh scripts/check-dist.sh "$ROOT/build/dist/code888"
run sh scripts/check-release-identity.sh --bin "$ROOT/build/dist/code888"
run sh scripts/check-artifact.sh "$PKG"
run sh scripts/check-install-lifecycle.sh "$PKG"
run python3 scripts/check_server_security.py "$ROOT/build/bin/code888"
run python3 scripts/check_session_integrity.py "$ROOT/build/bin/code888"
run python3 scripts/check_approval_decide.py --bin "$ROOT/build/bin/code888"
run python3 scripts/check_hello_negotiation.py "$ROOT/build/bin/code888"
run python3 scripts/check_command_receipts.py "$ROOT/build/bin/code888"
run python3 scripts/check_migration.py "$ROOT/build/bin/code888"
run python3 scripts/check_readyz.py "$ROOT/build/bin/code888"
run python3 scripts/check_permission_sources.py "$ROOT/build/bin/code888"
run python3 scripts/check_crash_matrix.py
run python3 scripts/check_real_llm_wire.py --bin "$ROOT/build/bin/code888"
# R66：ACP 跨进程 e2e——独立客户端经 stdio 驱动 code888 acp 走完整会话。
# 此前的 ACP 验证全在进程内（test_acp），编辑器集成面对的进程边界无人覆盖。
run python3 e2e/acp_client.py --bin "$ROOT/build/bin/code888"
# R68：首启向导——新用户第一步，此前无独立门。验「装完知道下一步」。
run python3 scripts/check_init.py "$ROOT/build/bin/code888"
# R69：workflow 用户路径——spec 落盘 → list/run/status → 落轨；含拼错字段
# 必须给出合法字段名（UX-23 的可发现性）。
run python3 scripts/check_workflow.py "$ROOT/build/bin/code888"
# R70：MCP 端到端——真实 stdio 子进程握手 + 工具发现 + 调用受 allowlist 约束。
run python3 scripts/check_mcp.py "$ROOT/build/bin/code888"
# R71：新用户旅程——init 自曝 fake、login 给出可选 provider、非 TTY 有替代路径。
run python3 scripts/check_onboarding.py "$ROOT/build/bin/code888"

if [ "$fail" -ne 0 ]; then
  echo "accept-0.3.0: FAILED" >&2
  exit 1
fi
echo "PASS: accept-0.3.0 ($VERSION baseline)"
