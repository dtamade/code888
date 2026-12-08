#!/usr/bin/env sh
# docker-smoke.sh — LR-14 image smoke, run against an already-built image.
#
# Usage: sh scripts/docker-smoke.sh [image]
# Checks: version identity JSON, doctor JSON, fake analyze, UID 10001,
# dynamically loaded libgit2 1.9, and the compressed image artifact <=120MiB.
set -eu

DOCKER="${DOCKER:-docker}"
IMAGE="${1:-code888:0.3.0}"
LIMIT=$((120 * 1024 * 1024))
TMP=$(mktemp -d "${TMPDIR:-/tmp}/code888-docker-smoke.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }
ok() { printf 'PASS: %s\n' "$*"; }

version=$("$DOCKER" run --rm "$IMAGE" version --format json)
case "$version" in
  *'"commit":"unknown"'*) bad "version commit is unknown";;
  *'"core_rev":"unknown"'*) bad "version core_rev is unknown";;
  *'"dirty":true'*) bad "image reports dirty tree";;
esac
printf '%s\n' "$version" > "$TMP/version.json"
python3 - "$TMP/version.json" <<'PY' || exit 1
import json, sys
d = json.load(open(sys.argv[1]))
for key in ("version", "commit", "core_rev", "fpc"):
    assert d.get(key), key
assert d.get("dirty") is False, "dirty"
print("PASS: identity", d["version"], d["commit"][:12], d["core_rev"][:12], d["fpc"])
PY

doctor=$("$DOCKER" run --rm "$IMAGE" doctor --format json)
printf '%s\n' "$doctor" > "$TMP/doctor.json"
python3 - "$TMP/doctor.json" <<'PY' || exit 1
import json, sys
d = json.load(open(sys.argv[1]))
assert isinstance(d.get("items"), list) and d["items"], "doctor items"
print("PASS: doctor items", len(d["items"]))
PY

analyze=$("$DOCKER" run --rm "$IMAGE" analyze --local "say hello in one word")
case "$analyze" in
  *fake-reply*) ok "fake analyze";;
  *) bad "fake analyze output missing fake-reply: $analyze";;
esac

uid=$("$DOCKER" run --rm --entrypoint id "$IMAGE" -u)
[ "$uid" = "10001" ] && ok "non-root uid 10001" || bad "uid expected 10001, got $uid"

libs=$("$DOCKER" run --rm --entrypoint sh "$IMAGE" -c 'ldconfig -p 2>/dev/null | grep -m1 libgit2 || true')
case "$libs" in
  *libgit2.so.1.9*) ok "libgit2 1.9 dynamically loadable";;
  *) bad "libgit2 1.9 not found: $libs";;
esac

inspect_size=$("$DOCKER" image inspect "$IMAGE" --format '{{.Size}}')
"$DOCKER" save "$IMAGE" | gzip -1 > "$TMP/image.tar.gz"
compressed=$(wc -c < "$TMP/image.tar.gz" | tr -d ' ')
printf 'INFO: uncompressed=%s bytes compressed=%s bytes limit=%s\n' \
  "$inspect_size" "$compressed" "$LIMIT"
if [ "$inspect_size" -le "$LIMIT" ]; then
  ok "uncompressed image <=120MiB ($inspect_size bytes)"
else
  bad "uncompressed image >120MiB: $inspect_size"
fi

gitv=$("$DOCKER" run --rm --entrypoint git "$IMAGE" --version)
case "$gitv" in
  *"git version"*) ok "git runtime present ($gitv)";;
  *) bad "git runtime missing: $gitv";;
esac

if [ "$fail" -ne 0 ]; then
  echo "docker-smoke: FAILED" >&2
  exit 1
fi
echo "PASS: docker-smoke ($IMAGE)"
