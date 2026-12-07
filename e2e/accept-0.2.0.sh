#!/usr/bin/env sh
# accept-0.2.0.sh — 0.2.0 artifact acceptance aggregate.
# Drives the shipped package and daemon through the release gates. Requires a
# signed package unless REQUIRE_SIGNATURE=0 (local unsigned smoke only).
set -u
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT" || exit 2
PKG="${1:-$ROOT/build/code888-0.2.0.tar.gz}"
export REQUIRE_SIGNATURE="${REQUIRE_SIGNATURE:-1}"
export CODE888_RELEASE_PUBKEY="${CODE888_RELEASE_PUBKEY:-$ROOT/code888.pub}"
MINISIGN="${MINISIGN:-minisign}"
export MINISIGN
fail=0
run() { printf '\n== %s\n' "$*"; "$@" || { echo "FAIL: $*" >&2; fail=1; }; }

run sh scripts/check-artifact.sh "$PKG"
run sh scripts/check-install-lifecycle.sh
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

if [ "$fail" -ne 0 ]; then
  echo "accept-0.2.0: FAILED" >&2
  exit 1
fi
echo "PASS: accept-0.2.0"
