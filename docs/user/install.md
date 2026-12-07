# Install code888 0.2.0 (Local GA)

Supported GA: **Linux x86_64** (glibc). macOS/Windows are experimental and not
part of the 0.2.0 GA promise.

## From a release package

1. Download `code888-0.2.0.tar.gz`, `code888-0.2.0.tar.gz.sha256`,
   `code888-0.2.0.tar.gz.minisig`, and `code888.pub` from the project release
   page (published by the release workflow).
2. Verify and install:

```bash
sha256sum -c code888-0.2.0.tar.gz.sha256
minisign -Vm code888-0.2.0.tar.gz -p code888.pub -x code888-0.2.0.tar.gz.minisig
tar -xzf code888-0.2.0.tar.gz -C /tmp/code888-pkg
/tmp/code888-pkg/install.sh --from code888-0.2.0.tar.gz --prefix "$HOME/.local" \
  --pubkey code888.pub
```

`install.sh` extracts to `$PREFIX/lib/code888/0.2.0` and links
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
  --build-arg FPC331_URL=https://.../fpc-3.3.1.tar.gz \
  --build-arg FPC331_SHA256=<sha256> \
  --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
  -t code888:0.2.0 .
docker run --rm -it -v "$HOME/.code888:/home/code888/.code888" code888:0.2.0 version
```

The release image runs as UID 10001. Mount `~/.code888` for sessions/config.

## Uninstall

```bash
install.sh --uninstall --prefix "$HOME/.local"
# or: make uninstall PREFIX="$HOME/.local"
```

User data under `~/.code888` is kept.
