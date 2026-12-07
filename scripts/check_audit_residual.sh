#!/usr/bin/env sh
# check_audit_residual.sh — LR-59 audit status single-source gate.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
f="$ROOT/docs/plans/AUDIT-STATUS.md"
[ -f "$f" ] || { echo "FAIL: AUDIT-STATUS.md missing" >&2; exit 1; }
fail=0
grep -q 'AUDIT-20261126' "$f" || { echo "FAIL: no current audit link" >&2; fail=1; }
grep -q 'fixed' "$f" || { echo "FAIL: no fixed disposition" >&2; fail=1; }
grep -q 'accepted' "$f" || { echo "FAIL: no accepted disposition" >&2; fail=1; }
grep -q 'deferred' "$f" || { echo "FAIL: no deferred disposition" >&2; fail=1; }
if grep -qE 'TODO|待定|open without' "$f"; then
  echo "FAIL: audit status has unresolved placeholder" >&2; fail=1
fi
[ "$fail" -eq 0 ] && echo "PASS: check-audit-residual"
exit "$fail"
