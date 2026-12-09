#!/usr/bin/env sh
# check-cli-docs.sh — C03a gate: generated CLI reference zero-drift, documented
# commands must exist in the live CLI, and the gate itself must go red for both
# failures (deleted reference row / undocumented command citation).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
BIN="$ROOT/build/bin/code888"
GEN="scripts/gen-cli-docs.py"
REF="docs/cli/REFERENCE.md"

[ -x "$BIN" ] || { echo "FAIL: missing CLI binary $BIN" >&2; exit 1; }
[ -f "$REF" ] || { echo "FAIL: missing generated reference $REF" >&2; exit 1; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/code888-cli-docs.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM HUP

python3 "$GEN" --check

# Negative control 1: a deleted command row must be reported as reference drift.
ROW='| `version` |'
n=$(grep -cF "$ROW" "$REF")
[ "$n" = "1" ] || { echo "FAIL: negative control fixture drifted (version rows=$n)" >&2; exit 1; }
grep -vF "$ROW" "$REF" > "$TMP/reference-deleted-row.md"
if python3 "$GEN" --check --reference "$TMP/reference-deleted-row.md" > "$TMP/neg1.log" 2>&1; then
  echo "FAIL: negative control 1 stayed green (deleted row not caught)" >&2
  exit 1
fi
grep -q 'reference drift' "$TMP/neg1.log" || {
  echo "FAIL: negative control 1 failed without drift diagnosis" >&2
  cat "$TMP/neg1.log" >&2
  exit 1
}

# Negative control 2: a documented command absent from the live CLI must be caught.
printf '# negative fixture\n\n`code888 frobnicate-xyz`\n' > "$TMP/undocumented.md"
if python3 "$GEN" --check --extra-doc "$TMP/undocumented.md" > "$TMP/neg2.log" 2>&1; then
  echo "FAIL: negative control 2 stayed green (undocumented command not caught)" >&2
  exit 1
fi
grep -q 'unknown command root' "$TMP/neg2.log" || {
  echo "FAIL: negative control 2 failed without command diagnosis" >&2
  cat "$TMP/neg2.log" >&2
  exit 1
}

echo "PASS: check-cli-docs (zero drift + 2 negative controls red)"
