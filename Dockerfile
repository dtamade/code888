# code888 发布镜像（FPC 3.3.1+；core 经 NEXTPAS_CORE.pin 取码，禁 sibling 死路径）
# 构建示例：docker build -t code888:<VERSION> .（上下文为仓库根；<VERSION> 以 src/code888.version.pas CODE888_VERSION 为准，此处仅占位不硬编码）
# 取码口径见 docs/nextpas-core-bridge.md §2.4；版本单源见 src/code888.version.pas。
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -y \
  && apt-get install -y --no-install-recommends fpc git make ca-certificates \
  && rm -rf /var/lib/apt/lists/*
WORKDIR /work
COPY NEXTPAS_CORE.pin /work/code888/NEXTPAS_CORE.pin
RUN set -eu; \
  origin=$(sed -n 's/^origin=//p' /work/code888/NEXTPAS_CORE.pin); \
  rev=$(sed -n 's/^rev=//p' /work/code888/NEXTPAS_CORE.pin); \
  git clone "$origin" /work/nextPas; \
  git -C /work/nextPas checkout "$rev"
COPY . /work/code888
RUN make -C /work/code888 NEXTPAS_CORE=/work/nextPas/core code888 \
  && /work/code888/build/bin/code888 version
ENTRYPOINT ["/work/code888/build/bin/code888"]
