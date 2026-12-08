# code888 0.3.0 development image (multi-stage, non-root, pinned FPC/core).
#
# Build:
#   docker build \
#     --build-arg FPC331_URL=https://.../fpc-3.3.1.tar.gz \
#     --build-arg FPC331_SHA256=<sha256> \
#     --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
#     -t code888:0.3.0 .
ARG BUILD_IMAGE=ubuntu:24.04
FROM ${BUILD_IMAGE} AS build
ARG FPC331_URL
ARG FPC331_SHA256
ARG CORE_REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends git make ca-certificates curl xz-utils \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY scripts/install-fpc-3.3.1.sh /src/scripts/install-fpc-3.3.1.sh
RUN set -eu; \
  if [ -n "$FPC331_URL" ]; then \
    sh /src/scripts/install-fpc-3.3.1.sh --url "$FPC331_URL" --sha256 "$FPC331_SHA256" --prefix /opt/fpc-3.3.1; \
  else \
    echo "FAIL: FPC331_URL/FPC331_SHA256 build args are required for a reproducible image" >&2; exit 1; \
  fi; \
  echo "/opt/fpc-3.3.1/bin" > /etc/profile.d/fpc.sh
ENV PATH=/opt/fpc-3.3.1/bin:$PATH
COPY NEXTPAS_CORE.rev /src/NEXTPAS_CORE.rev
RUN set -eu; \
  origin=$(sed -n 's/^origin=//p' /src/NEXTPAS_CORE.rev); \
  rev=${CORE_REV:-$(sed -n 's/^rev=//p' /src/NEXTPAS_CORE.rev)}; \
  git clone "$origin" /src/nextPas; \
  git -C /src/nextPas checkout --detach "$rev"; \
  git -C /src/nextPas status --porcelain
COPY . /src
RUN set -eu; \
  export NEXTPAS_CORE=/src/nextPas/core; \
  export SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD); \
  export CODE888_BUILD_ROOT=/src; \
  make CORE_PIN=1 check-toolchain check-core; \
  make CORE_PIN=1 dist; \
  ./build/dist/code888 version --format json

# libgit2 1.9 (core support matrix 1.8–1.10; Ubuntu 24.04 ships 1.7).
FROM ubuntu:24.04 AS libgit2
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends ca-certificates curl cmake build-essential \
  && rm -rf /var/lib/apt/lists/*
COPY scripts/install-libgit2.sh /src/scripts/install-libgit2.sh
RUN LIBGIT2_PREFIX=/opt/libgit2 sh /src/scripts/install-libgit2.sh

FROM ubuntu:24.04
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends ca-certificates git zlib1g \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --create-home --uid 10001 code888
COPY --from=libgit2 /opt/libgit2/lib/libgit2.so.1.9* /usr/local/lib/
RUN echo "/usr/local/lib" > /etc/ld.so.conf.d/code888-libgit2.conf && ldconfig
COPY --from=build /src/build/dist/code888 /usr/local/bin/code888
COPY --from=build /src/docs/user-guide.md /usr/share/doc/code888/user-guide.md
COPY --from=build /src/SECURITY.md /usr/share/doc/code888/SECURITY.md
USER 10001
WORKDIR /home/code888
ENTRYPOINT ["/usr/local/bin/code888"]
