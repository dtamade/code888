# LR-14 容器镜像证据（0.3.0，2026-12-09）

- 镜像：`code888:0.3.0`（本地）
- 源提交：`1ba140e3`（`feat(docker): distroless runtime, pinned identity, reproducible build args`）
- core：`6ddde041c509efbacfa5543f21802eede0825d00`（`NEXTPAS_CORE.rev`）
- FPC：3.3.1（`toolchain-fpc-3.3.1` 资产，SHA256 `46e4889b8045490c718c0da5d98eb23c26c4d9bebbcec0e96921865040ab176d`）
- libgit2：1.9.0（SHA256 `307997f0db47eee3397f5e19ce8bec55f02d400bce4e4d777cce91828cac1564`）
- 镜像 `.Size`：**104,756,884 bytes = 99.9 MiB**（门槛 120 MiB / 125,829,120 bytes）
- 压缩制品：29,618,172 bytes（`docker save | gzip -1`）

## 构建命令

文档口径见 `docs/user/install.md`（FPC URL/SHA256、CORE_REV、CODE888_COMMIT、SOURCE_DATE_EPOCH 均为必填；私有 core 走 BuildKit `core_deploy_key` secret）：

```bash
docker build \
  --build-arg FPC331_URL=https://github.com/dtamade/code888/releases/download/toolchain-fpc-3.3.1/fpc-3.3.1-x86_64-linux.tar.gz \
  --build-arg FPC331_SHA256=46e4889b8045490c718c0da5d98eb23c26c4d9bebbcec0e96921865040ab176d \
  --build-arg CORE_REV=$(sed -n 's/^rev=//p' NEXTPAS_CORE.rev) \
  --build-arg CODE888_COMMIT=$(git rev-parse HEAD) \
  --build-arg SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) \
  --secret id=core_deploy_key,src=$HOME/.ssh/nextPas_deploy \
  -t code888:0.3.0 .
```

本次执行环境无法直连 Docker Hub 元数据与 GitHub release 资产，因此构建时用本机镜像源替代外部下载（镜像内容不变）：

- `BUILD_IMAGE=ubuntu:24.04`（本地标签来自 `public.ecr.aws/docker/library/ubuntu:24.04`）
- `RUNTIME_IMAGE=debian:bookworm-slim`（本地已有）
- `FPC331_URL=http://127.0.0.1:8765/fpc-3.3.1-x86_64-linux.tar.gz`（同 SHA256 资产）
- `LIBGIT2_URL=http://127.0.0.1:8765/libgit2-1.9.0.tar.gz`

构建成功，镜像内 `version --format json`（构建阶段与运行时一致）：

```json
{"name":"code888","version":"0.3.0","channel":"dev","commit":"1ba140e34bbfdd59ebaea26dcb580f9b8dccadee","commit_short":"1ba140e34bbf","core_rev":"6ddde041c509efbacfa5543f21802eede0825d00","core_short":"6ddde041c509","fpc":"3.3.1","build_date":"2026-12-08","dirty":false}
```

`.dockerignore` 排除 `.git`，身份来自 `CODE888_COMMIT` / `SOURCE_DATE_EPOCH` 显式 build args（docker-smoke 断言 commit/core 非 `unknown`、dirty=false）；缺任一必填参数在 build 阶段 fail-closed。

## Smoke 输出（`make docker-smoke`）

```text
PASS: identity 0.3.0 1ba140e34bbf 6ddde041c509 3.3.1
PASS: doctor items 9
PASS: fake analyze
PASS: non-root uid 10001
PASS: libgit2 1.9 dynamically loadable
INFO: uncompressed=104756884 bytes compressed=29618172 bytes limit=125829120
PASS: uncompressed image <=120MiB (104756884 bytes)
PASS: git runtime present (git version 2.39.5)
PASS: docker-smoke (code888:0.3.0)
```

运行时附加实测：

```text
$ docker run --rm --entrypoint sh code888:0.3.0 -c 'id -u; git --version; git init ...; git commit ...'
10001
git version 2.39.5
<commit succeeded>
```

## 镜像形态

- scratch 组装的精简 Debian 12 rootfs；保留 shell/coreutils/git/ca-certificates/UTF-8，去掉 perl、apt/dpkg、PAM/e2fs、未用 git server helpers、`right` 时区和多余 gconv。
- 非 root：`USER 10001`，HOME `/home/code888`。
- `HEALTHCHECK`：`code888 version`（30s 间隔，5s 超时，5s start-period）。
- OCI labels：title/description/source/version/revision/base.name/licenses。
- 基础镜像可用 `BUILD_IMAGE`/`RUNTIME_IMAGE` 传 digest 固定（发布构建用 digest 形式）。

## 复现

1. 准备 `nextPas` 只读 deploy key（或 `--build-arg CORE_ORIGIN=<公开镜像>`）。
2. 按上面命令构建（离线环境可将 FPC/libgit2 URL 换成本地镜像资产；SHA256 不变）。
3. `make docker-smoke`（或 `sh scripts/docker-smoke.sh code888:0.3.0`）。
4. 断言：identity commit/core 非 unknown、dirty=false、doctor JSON、fake analyze、uid 10001、libgit2 1.9、git 存在、`.Size` ≤125,829,120 bytes。
