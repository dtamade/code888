#!/usr/bin/env sh
# install.sh — code888 0.2.0 安装/升级/卸载（POSIX）。
#
# 用法:
#   ./install.sh [--from <tar.gz|dir>] [--prefix <dir>] [--version <ver>]
#                [--pubkey <file>] [--no-modify-path] [--insecure-skip-verify]
#   ./install.sh --uninstall [--prefix <dir>]
#
# 设计: 默认安装到 ~/.local；不修改 shell rc（只打印 PATH 提示）；卸载只删程序，
# 保留 ~/.code888 用户数据。发布包内自带本脚本和 SHA256SUMS.pkg。
set -eu

PREFIX="${PREFIX:-$HOME/.local}"
FROM=""
WANT_VERSION=""
PUBKEY="${CODE888_RELEASE_PUBKEY:-}"
NO_MODIFY=0
INSECURE=0
UNINSTALL=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --from) shift; FROM="${1:-}";;
    --prefix) shift; PREFIX="${1:-}";;
    --version) shift; WANT_VERSION="${1:-}";;
    --pubkey) shift; PUBKEY="${1:-}";;
    --no-modify-path) NO_MODIFY=1;;
    --insecure-skip-verify) INSECURE=1;;
    --uninstall) UNINSTALL=1;;
    -h|--help) sed -n '1,14p' "$0"; exit 0;;
    *) echo "install.sh: unknown arg: $1" >&2; exit 2;;
  esac
  shift
done

if [ "$UNINSTALL" = "1" ]; then
  rm -f "$PREFIX/bin/code888"
  rm -rf "$PREFIX/lib/code888" "$PREFIX/share/code888"
  rm -f "$PREFIX/share/man/man1/code888.1"
  echo "uninstall: removed code888 from $PREFIX; ~/.code888 user data kept"
  exit 0
fi

[ -n "$FROM" ] || { echo "FAIL: --from <tar.gz|dir> required (or use --uninstall)" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/code888-install.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM

if [ -d "$FROM" ]; then
  src="$FROM"
elif [ -f "$FROM" ]; then
  # 同一目录的外层校验和/签名
  if [ -f "$FROM.sha256" ]; then
    ( cd "$(dirname "$FROM")" && sha256sum -c "$(basename "$FROM").sha256" ) >/dev/null 2>&1 || {
      echo "FAIL: sha256 verification failed for $FROM" >&2; exit 1;
    }
  fi
  if [ -f "$FROM.minisig" ]; then
    if [ -n "$PUBKEY" ] && command -v minisign >/dev/null 2>&1; then
      minisign -Vm "$FROM" -p "$PUBKEY" -x "$FROM.minisig" >/dev/null 2>&1 || {
        echo "FAIL: minisign verification failed for $FROM" >&2; exit 1;
      }
    elif [ "$INSECURE" = "1" ]; then
      echo "warn: minisign unavailable/pubkey missing; --insecure-skip-verify" >&2
    else
      echo "FAIL: signature present but minisign/pubkey missing (use --insecure-skip-verify for local test)" >&2
      exit 1
    fi
  else
    [ "$INSECURE" = "1" ] || { echo "FAIL: missing $FROM.minisig (use --insecure-skip-verify for local test)" >&2; exit 1; }
  fi
  tar -xzf "$FROM" -C "$tmp"
  src="$tmp"
else
  echo "FAIL: --from not found: $FROM" >&2; exit 2
fi

[ -x "$src/code888" ] || { echo "FAIL: package has no code888 binary" >&2; exit 1; }
if [ -f "$src/SHA256SUMS.pkg" ]; then
  ( cd "$src" && sha256sum -c SHA256SUMS.pkg ) >/dev/null 2>&1 || {
    echo "FAIL: in-package SHA256SUMS.pkg verification failed" >&2; exit 1;
  }
fi

if [ -f "$src/build-info.json" ]; then
  ver=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$src/build-info.json")
  commit=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("commit_short","unknown"))' "$src/build-info.json")
else
  if ver_json=$("$src/code888" version --format json 2>/dev/null); then
    ver=$(printf '%s' "$ver_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
    commit=$(printf '%s' "$ver_json" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("commit_short","unknown"))')
  else
    # 0.1.x package: plain "code888 X.Y.Z (phaseN)"
    ver=$("$src/code888" version 2>/dev/null | awk '{print $2}')
    commit="unknown"
  fi
fi
[ -n "$ver" ] || { echo "FAIL: cannot read package version" >&2; exit 1; }
if [ -n "$WANT_VERSION" ] && [ "$WANT_VERSION" != "$ver" ]; then
  echo "FAIL: package version $ver != requested $WANT_VERSION" >&2; exit 1
fi

dest="$PREFIX/lib/code888/$ver"
mkdir -p "$dest" "$PREFIX/bin" "$PREFIX/share/code888" "$PREFIX/share/man/man1"
install -m 0755 "$src/code888" "$dest/code888"
for f in README.md LICENSE THIRD-PARTY-NOTICES CHANGELOG.md docs/user-guide.md docs/releases/0.2.0.md NEXTPAS_CORE.rev build-info.json core-head.txt; do
  [ -f "$src/$f" ] && install -m 0644 "$src/$f" "$dest/$(basename "$f")"
done
[ -d "$src/completions" ] && cp -R "$src/completions" "$dest/completions"
[ -d "$src/man" ] && cp -R "$src/man" "$dest/man"
ln -sfn "../lib/code888/$ver/code888" "$PREFIX/bin/code888"
[ -f "$dest/completions/code888.bash" ] && install -m 0644 "$dest/completions/code888.bash" "$PREFIX/share/code888/code888.bash"
[ -f "$dest/completions/code888.zsh" ] && install -m 0644 "$dest/completions/code888.zsh" "$PREFIX/share/code888/code888.zsh"
[ -f "$dest/man/code888.1" ] && install -m 0644 "$dest/man/code888.1" "$PREFIX/share/man/man1/code888.1"

echo "installed: code888 $ver ($commit) -> $PREFIX/bin/code888"
if [ "$NO_MODIFY" = "0" ]; then
  case ":$PATH:" in
    *":$PREFIX/bin:"*) :;;
    *) echo "hint: add $PREFIX/bin to PATH (e.g. export PATH=\"$PREFIX/bin:\$PATH\")";;
  esac
fi
