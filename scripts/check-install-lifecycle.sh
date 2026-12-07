#!/usr/bin/env sh
# check-install-lifecycle.sh — install / upgrade / uninstall / user-data 保留门（LR-13）。
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION=$(sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" "$ROOT/src/code888.version.pas" | head -n 1)
PKG="${1:-$ROOT/build/code888-$VERSION.tar.gz}"
PREV="${PREV_PACKAGE:-$ROOT/build/code888-0.1.0.tar.gz}"
PUB="${CODE888_RELEASE_PUBKEY:-$ROOT/code888.pub}"
MINISIGN="${MINISIGN:-minisign}"
P=$(mktemp -d)
H=$(mktemp -d)
trap 'rm -rf "$P" "$H"' EXIT INT TERM
mkdir -p "$H/.code888"
echo sentinel > "$H/.code888/sentinel"

if [ -f "$PREV" ]; then
  HOME="$H" sh "$ROOT/install.sh" --from "$PREV" --prefix "$P" \
    --insecure-skip-verify --no-modify-path >/dev/null
  old=$("$P/bin/code888" version | awk '{print $2}')
  echo "ok: installed prev $old"
fi

if [ -f "$PKG.minisig" ] && [ -f "$PUB" ] && { [ -x "$MINISIGN" ] || command -v "$MINISIGN" >/dev/null 2>&1; }; then
  HOME="$H" PATH="$(dirname "$MINISIGN"):$PATH" sh "$ROOT/install.sh" --from "$PKG" --prefix "$P" \
    --pubkey "$PUB" --no-modify-path >/dev/null
else
  HOME="$H" sh "$ROOT/install.sh" --from "$PKG" --prefix "$P" \
    --insecure-skip-verify --no-modify-path >/dev/null
  echo "warn: package unsigned or minisign/pubkey unavailable; install used --insecure-skip-verify" >&2
fi
new=$("$P/bin/code888" version --format json | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
[ "$new" = "$VERSION" ] || { echo "FAIL: installed version $new != $VERSION" >&2; exit 1; }
echo "ok: installed $new"

HOME="$H" sh "$ROOT/install.sh" --uninstall --prefix "$P" >/dev/null
[ ! -e "$P/bin/code888" ] || { echo "FAIL: binary still present after uninstall" >&2; exit 1; }
[ -f "$H/.code888/sentinel" ] || { echo "FAIL: uninstall removed user data" >&2; exit 1; }
echo "PASS: check-install-lifecycle (install/upgrade/uninstall/user-data)"
