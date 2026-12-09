#!/usr/bin/env sh
# install-channels.sh — local release-channel fixture + bootstrap negative/positive
# tests for D01a. No GitHub network: assets are served through file:// URLs.
#
# Usage: sh scripts/install-channels.sh [--package <tar.gz>] [--prefix <dir>]
#   The package must have a sibling .sha256; .minisig is optional (unsigned
#   mode is exercised with --insecure-skip-verify).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PKG="${ROOT}/build/code888-0.3.0.tar.gz"
PREFIX=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --package) shift; PKG="${1:-}";;
    --prefix) shift; PREFIX="${1:-}";;
    -h|--help) sed -n '1,8p' "$0"; exit 0;;
    *) echo "install-channels: unknown arg: $1" >&2; exit 2;;
  esac
  shift
done
[ -f "$PKG" ] || { echo "FAIL: package missing: $PKG" >&2; exit 2; }
[ -f "$PKG.sha256" ] || { echo "FAIL: package checksum missing: $PKG.sha256" >&2; exit 2; }
BASE=$(basename "$PKG")
VER=$(printf '%s' "$BASE" | sed -n 's/^code888-\([0-9A-Za-z._-]*\).tar.gz$/\1/p')
[ -n "$VER" ] || { echo "FAIL: cannot derive version from $BASE" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/code888-channels.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM

fixture() {
  dir="$1"
  rm -rf "$dir"; mkdir -p "$dir"
  cp "$PKG" "$dir/$BASE"
  cp "$PKG.sha256" "$dir/$BASE.sha256"
  pub="${CODE888_CHANNEL_PUBKEY:-$ROOT/code888.pub}"
  if [ -f "$PKG.minisig" ] && [ -f "$pub" ]; then
    cp "$PKG.minisig" "$dir/$BASE.minisig"
    cp "$pub" "$dir/code888.pub"
    echo signed
  else
    echo unsigned
  fi
}

run_bootstrap() {
  base="$1"; prefix="$2"; insecure="$3"
  CODE888_RELEASE_BASE="file://$base" \
    sh "$ROOT/scripts/install.sh" --version "$VER" --prefix "$prefix" \
    --no-modify-path $insecure >/dev/null 2>"$TMP/err"
}

assert_ok() {
  desc="$1"; shift
  if ! "$@"; then
    echo "FAIL: $desc" >&2; cat "$TMP/err" >&2; exit 1
  fi
  echo "PASS: $desc"
}

assert_fail() {
  desc="$1"; shift
  if "$@"; then
    echo "FAIL: $desc (expected nonzero)" >&2; exit 1
  fi
  echo "PASS: $desc"
}

BASE_DIR="$TMP/assets"
PATTERN=$(fixture "$BASE_DIR")
if [ "$PATTERN" = "signed" ] && command -v minisign >/dev/null 2>&1; then
  PREFIX_DIR="$TMP/prefix-signed"
  assert_ok "signed install" run_bootstrap "$BASE_DIR" "$PREFIX_DIR" ""
  BAD_SIG="$TMP/assets-bad-sig"
  cp -R "$BASE_DIR" "$BAD_SIG"
  printf 'not a signature\n' > "$BAD_SIG/$BASE.minisig"
  assert_fail "tampered signature rejected" run_bootstrap "$BAD_SIG" "$TMP/prefix-bad-sig" ""
else
  PREFIX_DIR="$TMP/prefix-unsigned"
  assert_ok "unsigned install with explicit skip" run_bootstrap "$BASE_DIR" "$PREFIX_DIR" "--insecure-skip-verify"
  assert_fail "unsigned install fails closed" run_bootstrap "$BASE_DIR" "$TMP/prefix-unsigned-fail" ""
fi

[ -x "$PREFIX_DIR/bin/code888" ] || { echo "FAIL: installed binary missing" >&2; exit 1; }
json=$("$PREFIX_DIR/bin/code888" version --format json)
case "$json" in
  *'"version":"'"$VER"'"'*) echo "PASS: installed version identity";;
  *) echo "FAIL: version identity: $json" >&2; exit 1;;
esac

UHOME="$TMP/home-uninstall"; mkdir -p "$UHOME/.code888"; echo sentinel > "$UHOME/.code888/sentinel"
HOME="$UHOME" CODE888_RELEASE_BASE="file://$BASE_DIR" \
  sh "$ROOT/scripts/install.sh" --uninstall --prefix "$PREFIX_DIR" >/dev/null 2>&1
[ ! -e "$PREFIX_DIR/bin/code888" ] || { echo "FAIL: uninstall kept binary" >&2; exit 1; }
[ -f "$UHOME/.code888/sentinel" ] || { echo "FAIL: uninstall removed user data" >&2; exit 1; }
echo "PASS: uninstall removes program and keeps user data"

# Negative: tampered outer checksum.
BAD="$TMP/assets-bad-sha"
cp -R "$BASE_DIR" "$BAD"
sed -i.bak 's/^/00/' "$BAD/$BASE.sha256" 2>/dev/null || {
  echo "FAIL: cannot tamper checksum" >&2; exit 1;
}
assert_fail "tampered SHA256 rejected" run_bootstrap "$BAD" "$TMP/prefix-bad-sha" "--insecure-skip-verify"

# Negative: missing asset base (offline shape).
assert_fail "offline asset base rejected" run_bootstrap "$TMP/no-such-base" "$TMP/prefix-offline" "--insecure-skip-verify"

# Negative: read-only prefix.
RO="$TMP/ro-prefix"; mkdir -p "$RO"; chmod 500 "$RO"
assert_fail "read-only prefix rejected" run_bootstrap "$BASE_DIR" "$RO" "--insecure-skip-verify"
chmod 700 "$RO" 2>/dev/null || true

echo "PASS: install-channels ($PATTERN fixture, $VER)"
