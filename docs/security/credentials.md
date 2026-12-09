# 凭据与密钥（credentials）

> 0.3.0 开发中（A02a + A01）。用户可用 `code888 login/logout/auth status`；环境变量与 `provider.key_file` 继续生效。本页记录统一存储、来源优先级与迁移口径。

## 1. 现行来源（0.3.0 起）

| 来源 | 位置 | 校验 | 状态 |
|------|------|------|------|
| 环境变量 | `CODE888_CLAUDE_API_KEY` / `CODE888_GEMINI_API_KEY` / `CODE888_GROK_API_KEY` / `CODE888_OPENAI_API_KEY` | 无（进程环境） | 现行 |
| 密钥文件 | 配置 `provider.key_file` 指向的路径 | 权限必须 `0600`，空文件拒绝 | 现行 |
| OS keyring | Linux Secret Service / macOS Keychain（core `nextpas.core.os.keyring`，K01） | 后端 typed-unavailable/denied/locked | `code888 login` 写入；`auth migrate-keyring` 迁移 |
| 登录存储 | keyring，缺失时 `~/.code888/secrets/` 0600 文件 | 文件 0600 / 空值拒绝 | A01 `provider:<family>` API key；`oauth:<family>` token JSON |

优先级（A01）：环境变量 > `provider.key_file`（仅 openai 配置注入）> 登录存储 API key > 登录存储 OAuth access token > builtin（fake/replay）。环境变量与 key_file 仍是显式覆盖；登录存储作为未显式配置时的装配回退。项目层配置禁止覆盖 `provider.key_file` 与 `provider.base_url`（防恶意仓库把密钥路径/端点指走）。

## 2. 统一存储 API（`code888.secrets`）

```pascal
TSecrets.Create(const AHome: string; const AStore: ISecretStore = nil);
KeyringAvailable: Boolean;
Store(account, secret): TSecretOutcome;   // keyring 优先；unavailable → 0600 文件 + warning
Load(account): TSecretOutcome;            // keyring 缺失/未命中 → 文件
Delete(account): TSecretOutcome;
List: TStringArray;
MigrateAccountToKeyring(account, out migrated, out error): Boolean;
```

- 账户名：`provider:<name>` 等；仅允许字母/数字/`.`/`_`/`:`/`-`，禁空、`..`、路径分隔符、NUL。
- 文件回退：`~/.code888/secrets/<account>.secret`，目录 `0700`、文件 `0600`，`WriteAtomic` 原子发布。
- 错误：keyring `denied`/`locked` 是硬错误，不回退（避免用户以为受保护却落明文）；只有 `unavailable` 才回退并带 warning。
- 秘密只经子进程 stdin 传递，绝不进 argv；`TSecretOutcome.Warning/Error`、`List` 与日志均不含 secret。
- `CODE888_SECRETS_BACKEND=file` 强制 0600 文件回退（无桌面 keyring 的容器/CI/测试；默认 `auto`）。

## 3. 不变量

- `provider.key_file` 权限必须 `0600`；不合规 fail-closed。
- 文件回退权限必须 `0600`；读时不合规 fail-closed。
- 密钥不写入会话事件、导出、日志、错误文本或命令行参数。
- keyring 不可用不阻断启动；回退是显式 warning，用户可关闭/迁移。
- Windows Credential Manager 归 0.4（P05）；当前平台返回 typed-unavailable。

## 4. 测试

- core：`test_keyring` 6/0/0（memory/secret-tool/security 假工具、locked/denied/unavailable/missing、argv 不含 secret、HEAPTRC OK）。
- app：`test_secrets` 6/0/0（memory keyring 往返、文件回退 0600、权限不合规 fail-closed、非法账户、结果文本不含 secret、List 去重）。
- app：`test_auth` 7/0/0（能力矩阵、API key/status/logout、env/key_file、OAuth device/refresh/revoke、网络负控、登录存储回喂装配、file→keyring 迁移）。
- CLI：`check-cli-contract` 162 项（含 auth status/logout 格式矩阵与 login→status→logout 真机链）。

## 5. 登录与迁移（A01）

```bash
code888 login openai                 # TTY 隐藏输入 API key
printf '%s\n' "$KEY" | code888 login openai --api-key-stdin
code888 auth status --format json    # provider/source/scopes/expires_at/healthy
code888 logout openai                # 删除本地 provider:<family> + oauth:<family>
code888 auth migrate-keyring         # 0600 文件 → keyring，store-first
```

- 0.3.0 能力矩阵：anthropic/openai/gemini/grok 走 API key；fake/replay 为 builtin。Device code（RFC 8628）默认未对官方 provider 开放；私有网关/测试可用 `CODE888_AUTH_DEVICE_URL`/`TOKEN_URL`/`REVOKE_URL`/`CLIENT_ID`/`SCOPES` 开启并按能力矩阵显示。
- `auth status` 只输出来源/健康/scope/到期，不输出 key/token；不含 secret 的 JSON schema v1。
- `auth migrate-keyring`：先把文件值写入 keyring，成功后才删除 0600 文件；store 失败保留原文件（重试安全）。不复制明文备份。
- `code888 init`（A04）真 provider 走同一登录路径（隐藏输入/`--api-key-stdin`）；config 不含密钥，`--force` 只备份 `config.toml`，不复制 secret。
- `login/logout` 对 keyring 不可用回退 0600 文件并打印 warning；`logout` 只清本地，不触网。未实现 OAuth 远端 revoke 的强制调用（`TAuthDeviceFlow.Revoke` 可显式调用）。
