# 凭据与密钥（credentials）

> 0.3.0 开发中（A02a）。用户可见的现行路径仍是环境变量与 `provider.key_file`；本页记录统一存储的设计与已落地能力。

## 1. 现行来源（0.3.0 起）

| 来源 | 位置 | 校验 | 状态 |
|------|------|------|------|
| 环境变量 | `CODE888_CLAUDE_API_KEY` / `CODE888_GEMINI_API_KEY` / `CODE888_GROK_API_KEY` / `CODE888_OPENAI_API_KEY` | 无（进程环境） | 现行 |
| 密钥文件 | 配置 `provider.key_file` 指向的路径 | 权限必须 `0600`，空文件拒绝 | 现行 |
| OS keyring | Linux Secret Service / macOS Keychain（core `nextpas.core.os.keyring`，K01） | 后端 typed-unavailable/denied/locked | A02a 已提供存储面；CLI 登录/迁移随 A01 接线 |

优先级：环境变量由装配层优先读取；`provider.key_file` 在配置注入时读取；keyring 由 `code888.secrets` 统一面读取（keyring 优先，缺失时回退 0600 文件并给出警告）。项目层配置禁止覆盖 `provider.key_file` 与 `provider.base_url`（防恶意仓库把密钥路径/端点指走）。

## 2. 统一存储 API（`code888.secrets`）

```pascal
TSecrets.Create(const AHome: string; const AStore: ISecretStore = nil);
KeyringAvailable: Boolean;
Store(account, secret): TSecretOutcome;   // keyring 优先；unavailable → 0600 文件 + warning
Load(account): TSecretOutcome;            // keyring 缺失/未命中 → 文件
Delete(account): TSecretOutcome;
List: TStringArray;
```

- 账户名：`provider:<name>` 等；仅允许字母/数字/`.`/`_`/`:`/`-`，禁空、`..`、路径分隔符、NUL。
- 文件回退：`~/.code888/secrets/<account>.secret`，目录 `0700`、文件 `0600`，`WriteAtomic` 原子发布。
- 错误：keyring `denied`/`locked` 是硬错误，不回退（避免用户以为受保护却落明文）；只有 `unavailable` 才回退并带 warning。
- 秘密只经子进程 stdin 传递，绝不进 argv；`TSecretOutcome.Warning/Error`、`List` 与日志均不含 secret。

## 3. 不变量

- `provider.key_file` 权限必须 `0600`；不合规 fail-closed。
- 文件回退权限必须 `0600`；读时不合规 fail-closed。
- 密钥不写入会话事件、导出、日志、错误文本或命令行参数。
- keyring 不可用不阻断启动；回退是显式 warning，用户可关闭/迁移。
- Windows Credential Manager 归 0.4（P05）；当前平台返回 typed-unavailable。

## 4. 测试

- core：`test_keyring` 6/0/0（memory/secret-tool/security 假工具、locked/denied/unavailable/missing、argv 不含 secret、HEAPTRC OK）。
- app：`test_secrets` 6/0/0（memory keyring 往返、文件回退 0600、权限不合规 fail-closed、非法账户、结果文本不含 secret、List 去重）。

## 5. 迁移（A01 接线）

`auth migrate-keyring` 随 `login/logout/auth status`（A01）落地：先备份 `provider.key_file`，写入 keyring 成功后保留/删除文件由命令显式选择；迁移幂等，失败不破坏原文件。未落地前不要手工删除 `provider.key_file`。
