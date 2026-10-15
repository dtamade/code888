# code888 发布镜像（FPC 3.3.1+；core 默认取最新 nextpas.core main，禁 sibling 死路径；
# 需要复现历史镜像时传 --build-arg CORE_REV=<40hex> 锁定该 rev）
# 构建示例：docker build -t code888:<VERSION> .（上下文为仓库根；<VERSION> 以 src/code888.version.pas CODE888_VERSION 为准，此处仅占位不硬编码）
# 取码口径见 docs/nextpas-core-bridge.md §2.4；版本单源见 src/code888.version.pas。
ARG CORE_REV=
FROM ubuntu:24.04
ARG CORE_REV
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends fpc git make ca-certificates \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /work
COPY NEXTPAS_CORE.rev /work/code888/NEXTPAS_CORE.rev
RUN set -eu; \
  origin=$(sed -n 's/^origin=//p' /work/code888/NEXTPAS_CORE.rev); \
  rec_rev=$(sed -n 's/^rev=//p' /work/code888/NEXTPAS_CORE.rev); \
  git clone "$origin" /work/nextPas; \
  if [ -n "$CORE_REV" ]; then \
    git -C /work/nextPas checkout --detach "$CORE_REV"; \
  else \
    git -C /work/nextPas checkout --detach origin/main; \
    echo "core follow: latest main (recorded last-verified rev: $rec_rev)"; \
  fi; \
  git -C /work/nextPas rev-parse HEAD | tee /work/core-head.txt
COPY . /work/code888
RUN make -C /work/code888 NEXTPAS_CORE=/work/nextPas/core code888 \
  && /work/code888/build/bin/code888 version
ENTRYPOINT ["/work/code888/build/bin/code888"]
