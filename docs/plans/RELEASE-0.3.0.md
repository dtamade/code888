# code888 0.3.0 — 发布契约（Peer Table · 0.3.0 目标冻结）

> **状态**：0.3.0 开发线目标冻结（2026-12-08）；尚未发布。发布前本文件与
> [`../remediation.md`](../remediation.md) 顶部 0.3.0 Plan 的所有 P0 门必须绿。
> 0.2.0 已发布口径见 [`RELEASE-0.2.0.md`](./RELEASE-0.2.0.md)（历史）。
>
> 基线：`main`（0.3.0 开发线）；版本语义 `0.3.0`；FPC 3.3.1；core 发布 pin
> 记录在 `NEXTPAS_CORE.rev`，发布构建必须检出该精确 rev。

## 1. 版本与渠道

- **SemVer**：stable `0.3.0`；候选 `0.3.0-rc.N`；开发 `0.3.0-dev.N+<sha>`。
- **构建身份**：`code888 version` 输出
  `code888 0.3.0 (<channel>, <short-sha>, core <short>, fpc <ver>, <date>)`；
  `code888 version --format json` 输出同源字段
  `name/version/channel/commit/commit_short/core_rev/core_short/fpc/build_date/dirty`。
- **渠道**：GitHub Release tar.gz + 外层/包内 SHA256 + minisign + CycloneDX SBOM；
  npm 薄包装（0.3.0）；Homebrew/Docker 归 0.4.0；容器镜像可选。
- **支持期**：0.3.x 安全修复；0.2.0 在 0.3.0 发布日进入维护期。

## 2. 平台矩阵

| 平台 | 0.3.0 状态 | 证据要求 |
|---|---|---|
| Linux x86_64 | **GA** | 干净构建 + 一行安装 + `FULL=1 make release-verify` + `accept-0.3.0` |
| Linux aarch64 | best-effort | 构建/安装 smoke；未过不进 GA |
| macOS arm64/x86_64 | **beta** | 有 runner/FPC darwin/公证则产资产；否则 `BLOCKED (external macOS runner)`；不冒充 GA |
| Windows | 0.4.0 | 不发布 0.3.0 Windows 包 |
| 其它 | 不支持 | 文档明确 |

## 3. 安装、升级与卸载

- **安装**：Linux 一行安装（GitHub Release 固定 URL + SHA256 + minisign）；npm
  薄包装（下载平台二进制并校验）；`install.sh` 保留 `--from/--prefix/--version/
  --no-modify-path/--uninstall`。
- **make 安装**：`make install PREFIX=... DESTDIR=...` 安装二进制、README、
  LICENSE、THIRD-PARTY-NOTICES、用户手册、补全、man；`make uninstall` 只删程序，
  保留 `~/.code888` 用户数据。
- **升级**：`code888 update --check` / `update` / `--rollback`（0.3.0 新增）；
  0.2.0→0.3.0 按 `docs/user/upgrade.md`；不得静默降级/覆盖用户数据。
- **卸载**：`install.sh --uninstall` 或 `make uninstall`；不删除
  sessions/config/credentials。

## 4. 安全姿态

- **默认只绑 loopback `127.0.0.1` / UDS**。远程为显式 `--listen` + TLS +
  设备配对；无 TLS 的非回环绑定拒绝。默认不暴露公网入站。
- **远程/TLS/配对**：0.3.0 提供自持 LAN/tailnet/SSH 路径 + 设备 token/吊销；
  hub/codelink 不再是唯一路径；远程 PWA 需认证。
- **服务端定义上限**：`session/create` 的 root 必须落在 `--allowed-root` 内；
  客户端 profile 不得超过服务端上限；`full-access`/`sandbox=none` 仅本机
  UDS + 显式 flag。
- **传输**：Bearer/设备 token，常量时间比较；query token 禁用；Origin/CORS
  allowlist；token 轮换/吊销即时失效；方法 scope 默认拒绝。
- **资源**：连接上限、速率限制、首帧/空闲超时、分页、出站信用、PTY 帽。
- **审批**：`approval/request` → `approval/decide` 驱动 confirm；超时/断开
  fail-closed；breakpoint 与普通审批同源；allow-always 受权限内核约束。
- **插件**：声明式插件 + manifest 签名/能力/信任；任意代码插件不在 0.3.0。
- **会话/日志**：`~/.code888` 0700、events/meta/journal 0600；单写者/文件锁；
  配额/保留期/GC；`doctor --bundle` 脱敏。
- **供应链**：core MIT 全文随包；SBOM；minisign 公钥随包/随 Release。

## 5. 兼容与迁移

- **会话**：0.3.0 读 0.2.0 会话；新会话沿用 `session_format=1`；未来版本拒绝；
  `session migrate` 保留；checkpoint 旧 `fs_restored=false` 保持诚实。
- **配置**：接受 0.2.0 键；`schema_version=1`；权限 profile 继续有效并映射到
  0.3.0 模式；未知键 warn/strict 可 deny；`config migrate` 写 `.bak`。
- **协议**：JSON-RPC 1 加性；ACP 新增；旧客户端/新 daemon 协商；未来版本拒绝。
- **CLI**：新命令/flag 加性；退出码 0–5 保持；`analyze` 保留；`exec` 新面；
  `--format` 与 `--output-format` 关系在 0.3.0 文档冻结。
- **事件**：cursor 带 generation；daemon 重启 generation++；旧 cursor reset/全量同步。
- **平台**：Linux x86_64 GA；macOS beta；Windows 0.4。

## 6. 非目标（0.3.0 明确不做）

- Windows GA、macOS GA、移动原生 App、桌面 App、云多租户/团队、企业 MDM/SSO。
- 任意代码插件、插件市场规模化/eval、浏览器/computer-use、GitHub App/Action、
  定时任务/文档解析、MCP server 模式（归 0.4/0.5）。
- provider 数量竞赛、换语言/重写内核、第二套 test/bench、照搬六家重型基础设施。
- 把未实现的 0.4 能力写进 0.3.0 GA 矩阵或 release notes。

## 7. 发布门与证据

发布候选必须在**同一 commit**上通过：

```bash
make check-toolchain check-release-contract check-release-identity \
     check-docs-truth check-plan-id-graph check-cli-contract
SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD) make CORE_PIN=1 dist
make check-dist check-artifact check-install-lifecycle
FULL=1 make test
FULL=1 make check
FULL=1 make release-verify
make accept-0.3.0
```

- **制品**：`build/code888-<version>.tar.gz` + 外层 SHA256 + 包内
  `SHA256SUMS.pkg` + minisign + SBOM + `build-info.json`（无构建根/绝对路径）。
- **可复现**：两次干净 dist sha256 一致；不一致用 `cmp -l` 定位并红。
- **发布**：tag `v0.3.0` 触发 release workflow；构建 → 签名 → GitHub Release/
  渠道；runner/账号缺失标 `BLOCKED (external ...)`，不得伪造。
- **macOS beta**：无 runner/FPC darwin/公证时只出 Linux GA，macOS 标
  `BLOCKED (external macOS runner)`；不冒充 GA。
- **签核**：release_owner / backup / security_reviewer / quality 在本文件末尾
  记录；任何一项无证据不得签 stable。

## 8. 签核

| 角色 | 负责人 | 日期 | 证据 |
|---|---|---|---|
| release_owner | 项目所有者（solo maintainer） | 2026-12-08 | 本文件冻结（0.3.0 目标） |
| backup | 项目所有者（第二维护者到位后更新） | 2026-12-08 | 本文件冻结 |
| security_reviewer | 项目所有者（外部安全评审 0.3.0 后置） | 2026-12-08 | `SECURITY.md` + 0.3.0 Plan |
| quality | 项目所有者 | 2026-12-08 | `FULL=1 make release-verify` + `accept-0.3.0` 日志 |
