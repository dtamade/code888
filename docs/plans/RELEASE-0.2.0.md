# code888 0.2.0 — 发布契约（Local GA · 历史）

> **历史**：0.2.0 已发布（tag `v0.2.0`，`8b2af42f`）。现行 0.3.0 发布契约见
> [`RELEASE-0.3.0.md`](./RELEASE-0.3.0.md)；本文件仅保留 0.2.0 口径追溯。

> **本文件是 0.2.0 对外发布口径的唯一判据**。整改任务单源见
> [`../remediation.md`](../remediation.md) 顶部「Launch Readiness」；历史 0.1.0
> 口径见 [`RELEASE-0.1.0.md`](./RELEASE-0.1.0.md)。两者冲突时以本文件为准。
>
> 基线：`main`（0.2.0 开发线）；版本语义 `0.2.0`；FPC 3.3.1；core 发布 pin
> 记录在 `NEXTPAS_CORE.rev`，发布构建必须检出该精确 rev。

## 1. 版本与渠道

- **SemVer**：stable `0.2.0`；候选 `0.2.0-rc.N`；开发 `0.2.0-dev.N+<sha>`。
- **构建身份**：`code888 version` 输出
  `code888 0.2.0 (<channel>, <short-sha>, core <short>, fpc <ver>, <date>)`；
  `code888 version --format json` 输出同源字段
  `name/version/channel/commit/commit_short/core_rev/core_short/fpc/build_date/dirty`。
- **渠道**：GitHub Release（或等价制品库）tar.gz + `SHA256SUMS` + minisign 签名 +
  CycloneDX SBOM；容器镜像（ghcr.io 或等价）。0.2.0 不发布 npm/Homebrew/AUR。
- **支持期**：0.2.x 安全修复；0.1.0 在 0.2.0 发布日 EOL。

## 2. 平台矩阵

| 平台 | 0.2.0 状态 | 证据要求 |
|---|---|---|
| Linux x86_64 | **GA** | 干净容器构建 + 本机 artifact acceptance + `FULL=1 make release-verify` |
| Linux aarch64 | nightly/best-effort | 未 smoke 不进 GA |
| macOS | experimental | 不承诺 TUI/daemon/PTY 等价；不发布 GA 包 |
| Windows | experimental | 同上；无 OS sandbox 时默认 read-only |
| 其它 | 不支持 | 文档明确 |

## 3. 安装、升级与卸载

- **安装**：`install.sh`（POSIX）默认 `~/.local`，支持
  `--prefix` / `--version` / `--from <dir>` / `--no-modify-path` / `--uninstall`；
  下载 tar.gz + `SHA256SUMS` + `SHA256SUMS.minisig`，先验签再校验，解包到
  `$PREFIX/lib/code888/<version>` 并 symlink `$PREFIX/bin/code888`。
- **make 安装**：`make install PREFIX=... DESTDIR=...` 安装二进制、README、
  LICENSE、THIRD-PARTY-NOTICES、用户手册、补全、man；`make uninstall` 只删程序，
  保留 `~/.code888` 用户数据。
- **升级**：`code888 update --check` 只打印建议命令；0.2.x 原地升级；
  0.1.0→0.2.0 按 `docs/user/migration-0.2.md`；不支持回滚写入。
- **卸载**：`install.sh --uninstall` 或 `make uninstall`；不删除
  sessions/config/credentials。

## 4. 安全姿态

- **默认只绑 loopback `127.0.0.1` / UDS**。0.2.0 **不提供** `--allow-remote`；任何非回环
  绑定直接拒绝并给可读错误。公网入站明确禁止。
- **远程/手机/TLS 不在 0.2.0 GA**；TLS、设备 token、远程 relay 在 0.3
  （Plan LR-22b）。
- **服务端定义上限**：`session/create` 的 root 必须落在 `--allowed-root` 内；
  客户端 profile 不得超过服务端上限；`full-access`/`sandbox=none` 仅本机
  UDS + 显式 flag。
- **传输**：单 bearer token，常量时间比较；query token 禁用；Origin/CORS
  allowlist；token 轮换即时失效（auth generation）；方法 scope 默认拒绝。
- **资源**：默认连接上限、每 token/IP 速率限制、首帧/空闲超时、`state/messages`
  分页、出站字节信用；PTY 内存/CPU/超时帽。
- **审批**：`approval/request` → `approval/decide` 驱动 confirm；超时/断开
  fail-closed；breakpoint 与普通审批同源。
- **会话/日志**：`~/.code888` 0700、events/meta/journal 0600；events 单写者/
  文件锁；配额/保留期/磁盘水位；`doctor --bundle` 脱敏。
- **供应链**：core MIT 全文随包；`check-licenses`；SBOM；minisign 公钥随包。

## 5. 兼容与迁移

- **会话**：0.2.x 读 0.1.0 会话；新会话写 `session_format=1`；未来版本拒绝；
  `code888 session migrate --dry-run`。
- **配置**：0.2.x 接受 0.1.0 键；`schema_version=1`；未知键 warn（`strict` 可
  deny）；`permission.profile` 缺键从 0.2.0 起按 read-only 收紧；
  `code888 config migrate --dry-run`。
- **协议**：JSON-RPC 1 加性；`hello` 能力协商；方法/scope 默认 deny；新方法只增；
  deprecated 至少保留 1 个 minor。
- **CLI**：flag 加性；退出码 0–5 保持；`version --format json` 新增；
  TUI 接受 `--provider`；错误文案可改，脚本用 code。
- **事件**：cursor 带 generation；daemon 重启 generation++；旧 cursor 触发
  reset/全量同步。
- **平台**：Linux x86_64 是唯一 GA；其它平台按 §2。

## 6. 非目标（0.2.0 明确不做）

- 公网直接监听、无 TLS 的 LAN 服务、单 token 多租户。
- 远程/手机 GA、hub/codelink 全链、多区域 relay。
- 企业 MDM/租户/计费、桌面/移动全产物矩阵、默认遥测上报。
- 重写内核、换语言、第二套 test/bench、照搬五仓重型基础设施。
- OS service install、Claude/Codex 配置导入、OSC52 读、TUI T6.3 extras。
- 在 0.2.0 内把 300 个未审计单元全部逐行审完；采用「高风险面全审 + 其余抽样 +
  书面风险接受」（Plan LR-57/LR-59）。

## 7. 发布门与证据

发布候选必须在**同一 commit**上通过：

```bash
make check-toolchain check-release-contract check-release-identity \
     check-docs-truth check-plan-id-graph
SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) make CORE_PIN=1 dist
make check-dist check-artifact check-install-lifecycle
FULL=1 make test
FULL=1 make check
FULL=1 make release-verify
```

- **制品**：`build/code888-<version>.tar.gz` + `SHA256SUMS`（外层）
  + 包内 `SHA256SUMS.pkg` + `SHA256SUMS.minisig` + SBOM + `build-info.json`
  （脱敏：无构建根/绝对路径）。
- **可复现**：两次干净 dist 的 sha256 一致；不一致用 `cmp -l`/`diffoscope`
  定位并红。
- **发布**：tag `v0.2.0` 触发 release workflow；构建 → 未签名制品 → 离线/KMS
  签名 → GitHub Release/容器推送。
- **远程证据**：`check-release-env` 检查 remote/gh auth/minisign 公钥；
  缺一项标 `BLOCKED (external release)`，不得用本地代理替代 stable 发布。
- **2026-12-08 GitHub 发布**：release/ci workflow 使用 nextPas 只读 deploy key
  与固定 FPC 3.3.1 资产 `fpc-3.3.1-x86_64-linux.tar.gz`
  （sha256 `46e4889b8045490c718c0da5d98eb23c26c4d9bebbcec0e96921865040ab176d`）；
  minisign 公钥随仓 `code888.pub`。
- **签核**：release_owner / backup / security_reviewer 在
  `docs/plans/RELEASE-0.2.0.md` 末尾记录；任何一项无证据不得签 stable。

## 8. 签核

| 角色 | 负责人 | 日期 | 证据 |
|---|---|---|---|
| release_owner | 项目所有者（solo maintainer，workspace owner） | 2026-12-07 | 本文件冻结 |
| backup | 项目所有者（solo maintainer；第二维护者到位后更新） | 2026-12-07 | 本文件冻结 |
| security_reviewer | 项目所有者（solo maintainer；外部安全评审为 0.2.0 后置） | 2026-12-07 | `SECURITY.md` + Plan LR-57 基线段 |
| quality | 项目所有者（solo maintainer） | 2026-12-07 | `FULL=1 make release-verify` 日志 |
