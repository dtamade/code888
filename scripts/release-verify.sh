#!/usr/bin/env sh
# release-verify.sh — 当前版本发布聚合门（0.3.0 起版本化；LR-19 延续）。
# 本地门链 + 干净 dist/包/安装；远端发布环境缺失时明确 BLOCKED（exit 2）。
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 2
fail=0
run() { printf '\n== %s\n' "$*"; "$@" || { echo "FAIL: $*" >&2; fail=1; }; }

run make check-toolchain
run env CORE_PIN=1 make check-core
run make dist
run sh scripts/check-dist.sh
run sh scripts/check-release-identity.sh --bin "$ROOT/build/dist/code888"
run make package
run env REQUIRE_SIGNATURE="${REQUIRE_SIGNATURE:-1}" sh scripts/check-artifact.sh
run env REQUIRE_SIGNATURE="${REQUIRE_SIGNATURE:-1}" sh scripts/check-install-lifecycle.sh
run make check-server-security check-daemon-lifecycle
run make check-session-integrity
run make check-approval-loop
run make check-pty-caps
run python3 scripts/check_server_e2e.py --bin "$ROOT/build/bin/code888"
run python3 scripts/check_real_llm_wire.py --bin "$ROOT/build/bin/code888"
run make docs-check check-modules check-duplication check-editor-structure check-cli-contract check-cli-docs check-usage check-test-tempdir check-install-channels
run make check-release-contract check-release-identity check-docs-truth check-plan-id-graph
run make check-config-docs check-protocol-schema check-error-catalog
run make check-hello-negotiation check-command-receipts check-migration check-readyz check-public-api check-scc check-test-quality check-audit-residual check-permission-sources
run make accept-0.3.0

if [ "${RELEASE_VERIFY_HEAVY:-1}" = "1" ]; then
  run make FULL=1 test
  run make FULL=1 check
fi

if sh scripts/check-release-env.sh; then
  remote=0
else
  echo "BLOCKED (external release): remote/gh/minisign pubkey missing; local gates above still apply" >&2
  remote=2
fi

if [ "$fail" -ne 0 ]; then
  echo "release-verify: FAILED" >&2
  exit 1
fi
if [ "$remote" -ne 0 ]; then
  echo "release-verify: LOCAL PASS; remote release BLOCKED" >&2
  exit 2
fi
echo "PASS: release-verify"
