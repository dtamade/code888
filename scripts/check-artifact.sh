#!/usr/bin/env sh
# check-artifact.sh — 发布包成员/两层校验和/签名/SBOM/许可证门（LR-12）。
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION=$(sed -n "s/.*CODE888_VERSION *= *'\([^']*\)'.*/\1/p" "$ROOT/src/code888.version.pas" | head -n 1)
PKG="${1:-$ROOT/build/code888-$VERSION.tar.gz}"
MINISIGN="${MINISIGN:-minisign}"
PUB="${CODE888_RELEASE_PUBKEY:-${PUBKEY:-$ROOT/code888.pub}}"
require_sig="${REQUIRE_SIGNATURE:-1}"
fail=0
bad() { printf 'FAIL: %s\n' "$*" >&2; fail=1; }

[ -f "$PKG" ] || { echo "FAIL: package missing: $PKG" >&2; exit 1; }
[ -f "$PKG.sha256" ] || bad "outer checksum missing: $PKG.sha256"
if [ -f "$PKG.sha256" ]; then
  ( cd "$(dirname "$PKG")" && sha256sum -c "$(basename "$PKG").sha256" ) >/dev/null 2>&1 || bad "outer sha256 mismatch"
fi
if [ -f "$PKG.minisig" ]; then
  if [ -x "$MINISIGN" ] || command -v "$MINISIGN" >/dev/null 2>&1; then
    "$MINISIGN" -Vm "$PKG" -p "$PUB" -x "$PKG.minisig" >/dev/null 2>&1 || bad "minisign verification failed"
  else
    bad "minisign tool missing for signature verification"
  fi
else
  [ "$require_sig" = "0" ] || bad "signature missing: $PKG.minisig"
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
tar -xzf "$PKG" -C "$tmp"
for m in code888 install.sh README.md LICENSE THIRD-PARTY-NOTICES CHANGELOG.md docs/user-guide.md "docs/releases/$VERSION.md" NEXTPAS_CORE.rev build-info.json core-head.txt completions/code888.bash completions/code888.zsh man/code888.1 LICENSES/nextpas.core-MIT.txt SHA256SUMS.pkg; do
  [ -e "$tmp/$m" ] || bad "package member missing: $m"
done
( cd "$tmp" && sha256sum -c SHA256SUMS.pkg ) >/dev/null 2>&1 || bad "in-package SHA256SUMS.pkg mismatch"
if [ -f "$tmp/build-info.json" ]; then
  if grep -q "$ROOT\|$HOME\|/home/" "$tmp/build-info.json" "$tmp/core-head.txt"; then
    bad "build-info/core-head leaks absolute paths"
  fi
fi
if [ -f "$tmp/LICENSES/nextpas.core-MIT.txt" ]; then
  grep -qi 'MIT License' "$tmp/LICENSES/nextpas.core-MIT.txt" || bad "core MIT text not found"
fi
# SBOM: package may ship sbom.json/cdx.json next to artifact, not inside (release workflow uploads it).
if [ -f "$PKG.sbom.json" ]; then
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d.get("bomFormat")=="CycloneDX"' "$PKG.sbom.json" || bad "SBOM is not CycloneDX"
else
  bad "SBOM missing: $PKG.sbom.json"
fi

[ "$fail" -eq 0 ] && echo "PASS: check-artifact ($PKG)"
exit "$fail"
