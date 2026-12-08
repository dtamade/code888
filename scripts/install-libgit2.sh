#!/usr/bin/env sh
# install-libgit2.sh — build and install the pinned libgit2 used by CI/release.
#
# nextpas.core supports libgit2 1.8–1.10 (its FFI structs are pinned to the
# 1.9 ABI). Ubuntu 24.04 ships 1.7, which is outside that matrix, so CI and
# the release job build the pinned version from source instead of trusting the
# distro package.
#
# Env:
#   LIBGIT2_VERSION  default 1.9.0
#   LIBGIT2_SHA256   default pinned archive hash (GitHub tag tarball)
#   LIBGIT2_PREFIX   default /usr/local
#   RUNNER_TEMP/TMPDIR  build workspace
#
# Local build flags deliberately disable SSH/HTTPS: code888's tested git
# surface is local repositories; remote transports are a 0.4 concern.
set -eu

VERSION="${LIBGIT2_VERSION:-1.9.0}"
URL="${LIBGIT2_URL:-https://github.com/libgit2/libgit2/archive/refs/tags/v${VERSION}.tar.gz}"
SHA256="${LIBGIT2_SHA256:-75b27d4d6df44bd34e2f70663cfd998f5ec41e680e1e593238bbe517a84c7ed2}"
PREFIX="${LIBGIT2_PREFIX:-/usr/local}"
BASE="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
SRC="${BASE}/libgit2-${VERSION}"
BUILD="${BASE}/libgit2-build-${VERSION}"
ARCHIVE="${BASE}/libgit2-${VERSION}.tar.gz"

need() { command -v "$1" >/dev/null 2>&1 || { echo "install-libgit2: missing $1" >&2; exit 1; }; }
need curl
need tar
need cmake
need sha256sum

if [ ! -f "$ARCHIVE" ]; then
  curl -fsSL --retry 3 --retry-delay 2 -o "$ARCHIVE" "$URL"
fi
echo "${SHA256}  ${ARCHIVE}" | sha256sum -c -

rm -rf "$SRC" "$BUILD"
mkdir -p "$SRC" "$BUILD"
tar -xzf "$ARCHIVE" -C "$SRC" --strip-components=1
cmake -S "$SRC" -B "$BUILD" \
  -DBUILD_SHARED_LIBS=ON -DBUILD_TESTS=OFF -DBUILD_CLI=OFF \
  -DUSE_SSH=OFF -DUSE_HTTPS=OFF -DREGEX_BACKEND=builtin >/dev/null
cmake --build "$BUILD" -j"$(nproc 2>/dev/null || echo 2)" >/dev/null

install_build() {
  cmake --install "$BUILD" --prefix "$PREFIX"
}
if [ -w "$PREFIX" ] || [ -w "$(dirname "$PREFIX")" ]; then
  install_build
else
  sudo cmake --install "$BUILD" --prefix "$PREFIX"
fi
if [ "$PREFIX" = "/usr/local" ] && [ -x /sbin/ldconfig ]; then
  if [ -w /etc/ld.so.cache ] 2>/dev/null; then /sbin/ldconfig; else sudo /sbin/ldconfig; fi
fi
[ -e "${PREFIX}/lib/libgit2.so.1.9" ] || {
  echo "install-libgit2: expected ${PREFIX}/lib/libgit2.so.1.9 after install" >&2
  exit 1
}
echo "install-libgit2: ${VERSION} installed under ${PREFIX}"
