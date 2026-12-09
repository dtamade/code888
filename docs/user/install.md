# Install code888 0.3.0 (Linux x86_64)

Supported target: **Linux x86_64** (glibc). macOS beta assets are not published
in 0.3.0; the bootstrap exits `BLOCKED (external macOS runner)` rather than
pretending GA. Windows is outside 0.3.0.

## One command (recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/dtamade/code888/main/scripts/install.sh | sh
# pinned version:
curl -fsSL https://raw.githubusercontent.com/dtamade/code888/main/scripts/install.sh | sh -s -- --version 0.3.0
```

The bootstrap detects OS/arch, resolves the latest release tag (or `--version`),
downloads the package + `.sha256` + `.minisig` + `code888.pub`, verifies
SHA256 and minisign, then runs the package's `install.sh`. It installs under
`$PREFIX` (default `~/.local`), prints a PATH hint and does not edit your shell
rc. Flags: `--prefix <dir>`, `--no-modify-path`, `--uninstall`,
`--insecure-skip-verify` (SHA256 remains mandatory; use only for local unsigned
tests).

## From a release package (offline/compat)

```bash
VER=0.3.0
BASE="https://github.com/dtamade/code888/releases/download/v$VER"
curl -fsSLO "$BASE/code888-$VER.tar.gz"
curl -fsSLO "$BASE/code888-$VER.tar.gz.sha256"
curl -fsSLO "$BASE/code888-$VER.tar.gz.minisig"
curl -fsSLO "$BASE/code888.pub"
sha256sum -c "code888-$VER.tar.gz.sha256"
minisign -Vm "code888-$VER.tar.gz" -p code888.pub
FRESH=$(mktemp -d)
tar -xzf "code888-$VER.tar.gz" -C "$FRESH"
"$FRESH/install.sh" --from "$FRESH" --prefix "$HOME/.local"
```

`install.sh` extracts to `$PREFIX/lib/code888/$VER` and links
`$PREFIX/bin/code888`. It does not edit your shell rc; add `$PREFIX/bin` to
`PATH` yourself.

## From source

```bash
# FPC 3.3.1 and a sibling nextpas.core checkout are required.
make check-toolchain
make code888
./build/bin/code888 version
```

`make install PREFIX=/usr/local` installs the binary, docs, completions and man
page. `make uninstall` removes the program and keeps `~/.code888`.

## Docker

```bash
docker build \
  --build-arg FPC331_URL=https://github.com/dtamade/code888/releases/download/toolchain-fpc-3.3.1/fpc-3.3.1-x86_64-linux.tar.gz \
  --build-arg FPC331_SHA256=46e4889b8045490c718c0da5d98eb23c26c4d9bebbcec0e96921865040ab176d \
  --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
  --build-arg CODE888_COMMIT=$(git rev-parse HEAD) \
  --build-arg SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) \
  --secret id=core_deploy_key,src=$HOME/.ssh/nextPas_deploy \
  -t code888:0.3.0 .
docker run --rm -it -v "$HOME/.code888:/home/code888/.code888" code888:0.3.0 version
```

The release image runs as UID 10001 and is a scratch-assembled, pruned Debian
12 rootfs (about 105 MB): it keeps the shell, coreutils, git,
ca-certificates and UTF-8 conversion, and ships no apt/dpkg/perl or git server
helpers. Its healthcheck runs `code888 version`. Mount `~/.code888` for
sessions/config. `nextPas` is private: pass the read-only deploy key as the
`core_deploy_key` BuildKit secret (or override `CORE_ORIGIN` for a public
mirror). `CODE888_COMMIT` / `SOURCE_DATE_EPOCH` are required so the image
identity is reproducible; FPC 3.3.1 comes from the pinned
`toolchain-fpc-3.3.1` asset. For a digest-pinned release build, pass
`--build-arg RUNTIME_IMAGE=debian:bookworm-slim@sha256:<digest>` and the same
form for `BUILD_IMAGE`.

## Uninstall

```bash
install.sh --uninstall --prefix "$HOME/.local"
# or: make uninstall PREFIX="$HOME/.local"
```

User data under `~/.code888` is kept.
