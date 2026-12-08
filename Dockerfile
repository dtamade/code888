# code888 0.3.0 image (multi-stage, distroless-style runtime, non-root).
#
# Build (private nextPas checkout via deploy-key secret):
#   docker build \
#     --build-arg FPC331_URL=https://.../fpc-3.3.1.tar.gz \
#     --build-arg FPC331_SHA256=<sha256> \
#     --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
#     --build-arg CODE888_COMMIT=$(git rev-parse HEAD) \
#     --build-arg SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) \
#     --secret id=core_deploy_key,src=$HOME/.ssh/nextPas_deploy \
#     -t code888:0.3.0 .
#
# The runtime is a scratch image assembled from the pruned Debian rootfs: it
# keeps the shell/coreutils/git/ca-certificates needed by tools and drops
# perl, apt/dpkg, docs, locales and unused git server helpers. Base images can
# be digest-pinned through BUILD_IMAGE/RUNTIME_IMAGE for release builds.
ARG BUILD_IMAGE=ubuntu:24.04
ARG RUNTIME_IMAGE=debian:bookworm-slim
FROM ${BUILD_IMAGE} AS build
ARG FPC331_URL
ARG FPC331_SHA256
ARG CORE_REV
ARG CODE888_COMMIT
ARG SOURCE_DATE_EPOCH
ARG CORE_ORIGIN=git@github.com:dtamade/nextPas.git
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends git make ca-certificates curl xz-utils openssh-client binutils libc6-dev \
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
RUN --mount=type=secret,id=core_deploy_key,required=false set -eu; \
  origin="${CORE_ORIGIN:-$(sed -n 's/^origin=//p' /src/NEXTPAS_CORE.rev)}"; \
  rev=${CORE_REV:-$(sed -n 's/^rev=//p' /src/NEXTPAS_CORE.rev)}; \
  if [ -f /run/secrets/core_deploy_key ]; then \
    mkdir -p /root/.ssh; cp /run/secrets/core_deploy_key /root/.ssh/core_deploy_key; \
    chmod 600 /root/.ssh/core_deploy_key; \
    ssh-keyscan github.com >> /root/.ssh/known_hosts 2>/dev/null; \
    export GIT_SSH_COMMAND="ssh -i /root/.ssh/core_deploy_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes"; \
  fi; \
  git clone "$origin" /src/nextPas; \
  git -C /src/nextPas checkout --detach "$rev"; \
  git -C /src/nextPas status --porcelain
COPY . /src
RUN set -eu; \
  [ -n "$CODE888_COMMIT" ] || { echo "FAIL: CODE888_COMMIT build arg is required for identity" >&2; exit 1; }; \
  [ -n "$SOURCE_DATE_EPOCH" ] || { echo "FAIL: SOURCE_DATE_EPOCH build arg is required for reproducibility" >&2; exit 1; }; \
  export NEXTPAS_CORE=/src/nextPas/core; \
  export SOURCE_DATE_EPOCH; \
  export CODE888_BUILD_COMMIT="$CODE888_COMMIT"; \
  export CODE888_BUILD_DIRTY=false; \
  export CODE888_BUILD_ROOT=/src; \
  make CORE_PIN=1 check-toolchain check-core; \
  make CORE_PIN=1 dist; \
  ./build/dist/code888 version --format json

# libgit2 1.9 (core support matrix 1.8-1.10; the base image ships an older one).
FROM ${RUNTIME_IMAGE} AS libgit2
ARG LIBGIT2_URL
ARG LIBGIT2_SHA256
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends ca-certificates curl cmake build-essential \
  && rm -rf /var/lib/apt/lists/*
COPY scripts/install-libgit2.sh /src/scripts/install-libgit2.sh
RUN LIBGIT2_PREFIX=/opt/libgit2 LIBGIT2_URL="$LIBGIT2_URL" LIBGIT2_SHA256="$LIBGIT2_SHA256" sh /src/scripts/install-libgit2.sh

# Pruned Debian rootfs: runtime deps only, no package manager/build tools.
FROM ${RUNTIME_IMAGE} AS runtime-root
ENV DEBIAN_FRONTEND=noninteractive
RUN set -eu; \
  apt-get update -y; \
  apt-get install -y --no-install-recommends ca-certificates git zlib1g; \
  apt-get purge -y --allow-remove-essential apt >/dev/null; \
  dpkg --purge --force-depends git-man liberror-perl perl perl-modules-5.36 libperl5.36 >/dev/null 2>&1 || true; \
  rm -f /usr/lib/git-core/scalar /usr/lib/git-core/git-http-push /usr/lib/git-core/git-imap-send \
        /usr/lib/git-core/git-http-fetch /usr/lib/git-core/git-http-backend /usr/lib/git-core/git-daemon \
        /usr/lib/git-core/git-shell /usr/lib/git-core/git-sh-i18n--envsubst \
        /usr/lib/git-core/git-instaweb /usr/lib/git-core/git-add--interactive \
        /usr/lib/git-core/git-filter-branch /usr/lib/git-core/git-cvsserver \
        /usr/lib/git-core/git-archimport /usr/lib/git-core/git-svn /usr/lib/git-core/git-p4 \
        /usr/bin/scalar /usr/bin/git-shell /usr/bin/git-http-backend /usr/bin/git-daemon; \
  rm -f /usr/bin/git; ln -s /usr/lib/git-core/git /usr/bin/git; \
  rm -f /usr/bin/openssl /usr/bin/c_rehash /usr/bin/gpgv /usr/bin/localedef; \
  rm -f /usr/sbin/e2fsck /usr/sbin/debugfs /usr/sbin/mke2fs /usr/sbin/mkfs* /usr/sbin/fsck* \
        /usr/sbin/dumpe2fs /usr/sbin/tune2fs /usr/sbin/e2image /usr/sbin/e2label /usr/sbin/e2undo \
        /usr/sbin/resize2fs /usr/sbin/badblocks /usr/sbin/filefrag /usr/sbin/mklost+found \
        /usr/sbin/blkid /usr/sbin/blkdiscard /usr/sbin/blkzone /usr/sbin/blockdev /usr/sbin/losetup \
        /usr/sbin/mkswap /usr/sbin/swaplabel /usr/sbin/swapoff /usr/sbin/swapon /usr/sbin/wipefs \
        /usr/sbin/zramctl /usr/sbin/fstrim /usr/sbin/hwclock /usr/sbin/rtcwake /usr/sbin/fsfreeze \
        /usr/sbin/useradd /usr/sbin/userdel /usr/sbin/usermod /usr/sbin/groupadd /usr/sbin/groupdel \
        /usr/sbin/groupmod /usr/sbin/adduser /usr/sbin/deluser /usr/sbin/addgroup /usr/sbin/delgroup \
        /usr/sbin/newusers /usr/sbin/chpasswd /usr/sbin/chgpasswd /usr/sbin/pwck /usr/sbin/grpck \
        /usr/sbin/vipw /usr/sbin/vigr /usr/sbin/update-passwd /usr/sbin/pam_* /usr/sbin/unix_* \
        /usr/sbin/dpkg-* /usr/sbin/update-ca-certificates; \
  rm -rf /usr/lib/x86_64-linux-gnu/perl-base /usr/share/perl5 /usr/bin/perl* \
         /usr/lib/x86_64-linux-gnu/security /usr/lib/x86_64-linux-gnu/libpam* \
         /usr/lib/x86_64-linux-gnu/libapt-pkg* /usr/lib/x86_64-linux-gnu/libstdc++* \
         /usr/lib/x86_64-linux-gnu/libdb-5.3* /usr/lib/x86_64-linux-gnu/libgdbm* \
         /usr/lib/x86_64-linux-gnu/libaudit* /usr/lib/x86_64-linux-gnu/libcap-ng* \
         /usr/lib/x86_64-linux-gnu/libcap.so* \
         /usr/lib/x86_64-linux-gnu/libsemanage* /usr/lib/x86_64-linux-gnu/libsepol* \
         /usr/lib/x86_64-linux-gnu/libsystemd* /usr/lib/x86_64-linux-gnu/libudev* \
         /usr/lib/x86_64-linux-gnu/libmount* /usr/lib/x86_64-linux-gnu/libblkid* \
         /usr/lib/x86_64-linux-gnu/libext2fs* /usr/lib/x86_64-linux-gnu/libuuid* \
         /usr/lib/x86_64-linux-gnu/libsmartcols* /usr/lib/x86_64-linux-gnu/libss.so* \
         /usr/lib/x86_64-linux-gnu/libssl.so* /usr/lib/x86_64-linux-gnu/libgcc_s* \
         /etc/apt /etc/pam.d /etc/security /etc/dpkg /etc/systemd /etc/skel \
         /var/cache/* /var/lib/dpkg /var/lib/apt /usr/share/dpkg /usr/lib/dpkg /usr/lib/apt \
         /usr/bin/apt* /usr/bin/dpkg* /usr/share/doc/* /usr/share/man/* /usr/share/locale/*; \
  find /usr/lib/x86_64-linux-gnu/gconv -type f \
       ! -name 'gconv-modules' ! -name 'UTF-8.so' ! -name 'ISO8859-1.so' \
       ! -name 'ANSI_X3.4-1968.so' -delete; \
  rm -f /usr/lib/x86_64-linux-gnu/gconv/gconv-modules.cache; \
  rm -rf /usr/share/zoneinfo/right; \
  mkdir -p /home/code888 /rootfs/usr /rootfs/tmp /rootfs/run /rootfs/root /rootfs/opt \
           /rootfs/srv /rootfs/boot /rootfs/media /rootfs/mnt; \
  chmod 1777 /rootfs/tmp; \
  ln -s usr/bin /rootfs/bin; ln -s usr/lib /rootfs/lib; \
  ln -s usr/lib64 /rootfs/lib64; ln -s usr/sbin /rootfs/sbin; \
  printf 'code888:x:10001:10001:code888:/home/code888:/bin/sh\n' >> /etc/passwd; \
  printf 'code888:x:10001:\n' >> /etc/group; \
  chown -R 10001:10001 /home/code888
COPY --from=build /src/build/dist/code888 /usr/local/bin/code888
COPY --from=libgit2 /opt/libgit2/lib/libgit2.so.1.9* /usr/local/lib/
RUN echo "/usr/local/lib" > /etc/ld.so.conf.d/code888-libgit2.conf && ldconfig

# Scratch image: only the pruned rootfs plus the pinned binary/libgit2.
FROM scratch AS runtime
ARG CODE888_COMMIT
ARG CODE888_VERSION=0.3.0
LABEL org.opencontainers.image.title="code888" \
      org.opencontainers.image.description="code888 AI coding agent runtime" \
      org.opencontainers.image.source="https://github.com/dtamade/code888" \
      org.opencontainers.image.version="${CODE888_VERSION}" \
      org.opencontainers.image.revision="${CODE888_COMMIT}" \
      org.opencontainers.image.base.name="debian:bookworm-slim" \
      org.opencontainers.image.licenses="Apache-2.0"
COPY --from=runtime-root /rootfs/ /
COPY --from=runtime-root /usr /usr
COPY --from=runtime-root /etc /etc
COPY --from=runtime-root /home /home
COPY --from=runtime-root /var /var
ENV HOME=/home/code888 \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
USER 10001
WORKDIR /home/code888
HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 CMD ["/usr/local/bin/code888", "version"]
ENTRYPOINT ["/usr/local/bin/code888"]
