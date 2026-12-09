#!/usr/bin/env sh
# code888 bootstrap installer (D01a, POSIX sh).
#
# One command (Linux x86_64):
#   curl -fsSL https://raw.githubusercontent.com/dtamade/code888/main/scripts/install.sh | sh
#
# Flags:
#   --version <ver>      release version without leading v (default: latest tag)
#   --prefix <dir>       install prefix (default: $PREFIX or ~/.local)
#   --no-modify-path     do not print PATH hint
#   --insecure-skip-verify  skip minisign (SHA256 is always required)
#   --uninstall          remove the program, keep ~/.code888
#
# Environment:
#   CODE888_RELEASE_BASE  override asset base (network/file URL; testing)
#   CODE888_VERSION       default version
#   CODE888_RELEASE_PUBKEY  local public key override
#   curl/wget + sha256sum/shasum + minisign are required; missing verifier is
#   fail-closed unless --insecure-skip-verify.
set -eu

PREFIX="${PREFIX:-$HOME/.local}"
VERSION="${CODE888_VERSION:-}"
BASE="${CODE888_RELEASE_BASE:-}"
PUBKEY_OVERRIDE="${CODE888_RELEASE_PUBKEY:-}"
NO_MODIFY=0
INSECURE=0
UNINSTALL=0
FROM=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) shift; VERSION="${1:-}";;
    --prefix) shift; PREFIX="${1:-}";;
    --no-modify-path) NO_MODIFY=1;;
    --insecure-skip-verify) INSECURE=1;;
    --uninstall) UNINSTALL=1;;
    --from) shift; FROM="${1:-}";;
    -h|--help) sed -n '1,24p' "$0"; exit 0;;
    *) echo "install.sh: unknown arg: $1" >&2; exit 2;;
  esac
  shift
done

[ -n "$PREFIX" ] || { echo "FAIL: empty --prefix" >&2; exit 2; }
VERSION="${VERSION#v}"

if [ "$UNINSTALL" = "1" ]; then
  rm -f "$PREFIX/bin/code888"
  rm -rf "$PREFIX/lib/code888" "$PREFIX/share/code888"
  rm -f "$PREFIX/share/man/man1/code888.1"
  echo "uninstall: removed code888 from $PREFIX; ~/.code888 user data kept"
  exit 0
fi

OS="${CODE888_FORCE_OS:-$(uname -s 2>/dev/null || echo unknown)}"
ARCH="${CODE888_FORCE_ARCH:-$(uname -m 2>/dev/null || echo unknown)}"
case "$OS" in
  Linux) ;;
  Darwin)
    echo "BLOCKED (external macOS runner): code888 0.3.0 macOS beta assets are not published; use a Linux x86_64 host" >&2
    exit 3;;
  *)
    echo "FAIL: unsupported OS: $OS (Linux x86_64 only in 0.3.0)" >&2; exit 2;;
esac
case "$ARCH" in
  x86_64|amd64) ;;
  *) echo "FAIL: unsupported arch: $ARCH (Linux x86_64 only in 0.3.0)" >&2; exit 2;;
esac

fetch() {
  url="$1"; dest="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 2 --retry-delay 1 -o "$dest" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$dest" "$url"
  else
    echo "FAIL: curl or wget required" >&2; return 2
  fi
}

if [ -n "$FROM" ]; then
  [ -f "$FROM" ] || { echo "FAIL: --from not found: $FROM" >&2; exit 2; }
  if [ -f "$FROM/install.sh" ]; then
    exec sh "$FROM/install.sh" --from "$FROM" --prefix "$PREFIX" \
      $([ "$NO_MODIFY" = 1 ] && echo --no-modify-path) \
      $([ "$INSECURE" = 1 ] && echo --insecure-skip-verify)
  fi
  echo "FAIL: --from expects a package directory containing install.sh" >&2
  exit 2
fi

if [ -z "$BASE" ]; then
  if [ -z "$VERSION" ]; then
    command -v curl >/dev/null 2>&1 || { echo "FAIL: curl required to resolve latest release" >&2; exit 2; }
    api="https://api.github.com/repos/dtamade/code888/releases/latest"
    body=$(mktemp)
    trap 'rm -f "$body"' EXIT INT TERM
    curl -fsSL --retry 2 -o "$body" "$api" || {
      echo "FAIL: cannot resolve latest release; pass --version" >&2; exit 2;
    }
    VERSION=$(sed -n 's/.*"tag_name"[ ]*:[ ]*"v\([^"]*\)".*/\1/p' "$body" | head -n 1)
    rm -f "$body"
    trap - EXIT INT TERM
    [ -n "$VERSION" ] || { echo "FAIL: latest release tag has no version" >&2; exit 2; }
  fi
  BASE="https://github.com/dtamade/code888/releases/download/v$VERSION"
fi
[ -n "$VERSION" ] || { echo "FAIL: --version required with CODE888_RELEASE_BASE" >&2; exit 2; }
case "$VERSION" in ''|*[!A-Za-z0-9._-]*) echo "FAIL: bad version: $VERSION" >&2; exit 2;; esac

pkg="code888-$VERSION.tar.gz"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/code888-bootstrap.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
mkdir -p "$tmp/pkg"
fetch "$BASE/$pkg" "$tmp/$pkg" || { echo "FAIL: download failed: $BASE/$pkg" >&2; exit 2; }
fetch "$BASE/$pkg.sha256" "$tmp/$pkg.sha256" || { echo "FAIL: checksum download failed" >&2; exit 2; }

if command -v sha256sum >/dev/null 2>&1; then
  ( cd "$tmp" && sha256sum -c "$pkg.sha256" ) >/dev/null 2>&1 || {
    echo "FAIL: sha256 verification failed" >&2; exit 1;
  }
elif command -v shasum >/dev/null 2>&1; then
  ( cd "$tmp" && shasum -a 256 -c "$pkg.sha256" ) >/dev/null 2>&1 || {
    echo "FAIL: sha256 verification failed" >&2; exit 1;
  }
else
  echo "FAIL: sha256sum/shasum required" >&2; exit 2
fi

if [ "$INSECURE" = "0" ]; then
  fetch "$BASE/$pkg.minisig" "$tmp/$pkg.minisig" || { echo "FAIL: signature download failed" >&2; exit 1; }
  if [ -n "$PUBKEY_OVERRIDE" ]; then
    pub="$PUBKEY_OVERRIDE"
  else
    fetch "$BASE/code888.pub" "$tmp/code888.pub" || { echo "FAIL: public key download failed" >&2; exit 1; }
    pub="$tmp/code888.pub"
  fi
  command -v minisign >/dev/null 2>&1 || {
    echo "FAIL: minisign missing; use --insecure-skip-verify for a local unsigned test" >&2; exit 1;
  }
  minisign -Vm "$tmp/$pkg" -p "$pub" -x "$tmp/$pkg.minisig" >/dev/null 2>&1 || {
    echo "FAIL: minisign verification failed" >&2; exit 1;
  }
else
  echo "warn: --insecure-skip-verify (SHA256 still verified)" >&2
fi

tar -xzf "$tmp/$pkg" -C "$tmp/pkg" || { echo "FAIL: package extract failed" >&2; exit 2; }
[ -f "$tmp/pkg/install.sh" ] || { echo "FAIL: package has no install.sh" >&2; exit 2; }
set -- --from "$tmp/pkg" --prefix "$PREFIX"
[ "$NO_MODIFY" = "1" ] && set -- "$@" --no-modify-path
[ "$INSECURE" = "1" ] && set -- "$@" --insecure-skip-verify
[ -n "$PUBKEY_OVERRIDE" ] && set -- "$@" --pubkey "$PUBKEY_OVERRIDE"
sh "$tmp/pkg/install.sh" "$@"

if [ -x "$PREFIX/bin/code888" ]; then
  json=$("$PREFIX/bin/code888" version --format json 2>/dev/null || true)
  case "$json" in
    *'"version":"'"$VERSION"'"'*) ;;
    *) echo "FAIL: installed version identity mismatch (want $VERSION): $json" >&2; exit 2;;
  esac
fi
