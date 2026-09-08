# config/README.md

> **状态**：M9 DONE（S1-S6：值校验 schema + env overlay + GetOrigin 来源溯源） · 门测 `make test-config` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/config — 配置导航（Phase 0）

## 1. 模块职责

管理 TOML 配置的完整生命周期：加载、解析、访问、热重载、模块级配置隔离。

config 位于五平面第 3 层（与 Session · Hooks · Tools · Workspace · Provider 并列），是各模块读取运行参数的**唯一正式入口**。配置格式锁定为 TOML（决策 D9）。

具体职责：

- **配置加载**：从 TOML 文件解析为内存结构；路径可为单文件或目录（目录内合并）
- **键值访问**：提供 dot-notation 访问（如 `provider.openai.api_key`），缺失返回 `nil`
- **热重载**：监听配置文件变更，重新解析后触发 `ConfigCallback`
- **模块隔离**：各模块只读自己命名空间下的配置段，不跨域窥探
- **非阻塞**：`LoadConfig` / `Get` / `Watch` 不可阻塞 Agent 主循环（CONTRACT 不变量 #4）

**禁止项**：

- 禁止支持 YAML / JSON / 环境变量作为主配置源（主源必须是 TOML）
- 禁止在 config 内实现 Agent 状态推进、工具执行、密钥落盘到业务目录
- 禁止配置加载同步卡住 runtime 状态机
- 禁止跨模块平铺配置键（必须按模块命名空间）

## 2. 核心概念

### 2.0 配置分层栈与密钥（2026-08-14 对照登记）

分层栈（**env 在最顶层覆盖一切文件**，M9 S5，已落地 2026-08-15）：

```text
env（CODE888_*，core LoadFromEnv，__ 分段映射）
  → --config 显式文件
    → 项目级 <cwd>/.code888/config.toml
      → profile（M9 后移候选）
        → 用户级 <Code888Home>/config.toml
          → defaults（编译内置缺省）
```

**来源溯源（M9 S6）**：`GetOrigin(key)` 返回当前生效来源层——`'env'` / 层文件路径 / `'default'`；`Origins` 列出全部层（生效优先级序）。pair 排查「这个值从哪来」用 `GetOrigin`（冲突检测：同 key 多层都有 → 返回生效层，其余层被覆盖）。

**密钥 / 凭据**：

- auth / 凭据文件权限 **0600**；密钥**不落盘**（TOML 只存键名引用 env 或 auth 文件；provider 只 `SetAPIKey` 内存注入）
- 日志 / 输出**脱敏**：url/key 字段过 sanitizer（core 反哺候选，登记 [`nextpas-core-bridge.md`](../nextpas-core-bridge.md) §6.4）
- 完整 env 契约见 [`../plans/env-secrets-draft.md`](../plans/env-secrets-draft.md)（优先级、`__` 映射、assemble.pas 漂移登记）

### 2.1 配置结构（TOML，D9）

配置按模块划分子表，示意：

```toml
[provider.openai]
api_key = "sk-..."
model = "gpt-4o"

[provider.claude]
api_key = "sk-ant-..."
model = "claude-sonnet-4-20250514"

[workspace]
apply_mode = "L1"
isolation = "none"

[session]
max_budget = 1000

[server]
lsp_stdio = true

[hooks]
enabled = true
```

### 2.2 Config 记录与回调

```pascal
type Config = record
  toml     : TomlValue        // 解析后的 TOML 树（来自 nextpas.core.toml）
  watch    : boolean          // 是否启用热重载
  onChange : ConfigCallback   // 变更回调
end;

type ConfigCallback = (newConfig: Config) -> void
```

- `toml`：底层解析树，调用方**不应直接操作**，只通过 `Get`
- `watch`：为 `true` 时配合 `Watch` 启动文件监听
- `onChange`：热重载成功后的通知入口；回调必须幂等

### 2.3 热重载机制

配置文件变更时的标准路径：

1. 文件系统事件到达（由 core 能力或 Watch 实现提供）
2. 重新解析 TOML（失败则保留旧配置，不静默清空）
3. 校验结构可解析（Phase 0：至少语法合法）
4. 替换内存中的 `Config` 实例
5. 触发已注册的 `ConfigCallback(newConfig)`

热重载**必须**触发回调（CONTRACT 不变量 #2）；不得静默改值而不通知。

### 2.4 与 nextpas.core 的关系

TOML 解析由 `nextpas.core.toml` 提供。config 在其上封装 agent 语义：

- 命名空间隔离与默认值策略
- 热重载与回调调度
- 与 protocol 类型在配置侧的引用约定

若通用解析 / 文件监听 / 路径点分解析在 core 更合适，必须**反哺** `nextpas.core`。

### 2.5 模块级命名空间

| 前缀 | 消费方 | 示例键 |
|------|--------|--------|
| `provider.*` | provider | `provider.openai.api_key` |
| `workspace.*` | workspace | `workspace.apply_mode` |
| `session.*` | session | `session.max_budget` |
| `server.*` | server | `server.lsp_stdio` |
| `hooks.*` | hooks | `hooks.enabled` |
| `runtime.*` | runtime | 启动相关默认值 |

## 3. 公开入口

与 [CONTRACT.md](CONTRACT.md) 对齐；本表不发明正式 API。

| 入口 | 签名（契约） | 说明 |
|------|--------------|------|
| `LoadConfig` | `function LoadConfig(path: string): Config` | 从 path 加载 TOML；可为文件或目录 |
| `Get` | `function Get(key: string): JSONValue?` | dot-notation 取值；缺失返回 `nil` |
| `Watch` | `function Watch(): void` | 启动监听；变更时触发 `ConfigCallback` |
| `Config` | `record` | 内存配置实例 |
| `ConfigCallback` | `(newConfig: Config) -> void` | 热重载通知 |

### 3.1 公开类型速查

```pascal
type Config = record
  toml     : TomlValue
  watch    : boolean
  onChange : ConfigCallback
end;

type ConfigCallback = (newConfig: Config) -> void

function LoadConfig(path: string): Config
function Get(key: string): JSONValue?
function Watch(): void
```

完整契约、不变量见 **[CONTRACT.md](CONTRACT.md)**。数据流与邻层交界见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 基础加载与读取

```pascal
var cfg := LoadConfig('~/.code888/config.toml');
var model := Get('provider.openai.model');
// model = "gpt-4o"（或 nil 若未配置）
if model = nil then
  model := DefaultModel();  // 默认值策略：调用方可兜底，或由 config 层统一提供
```

### 4.2 热重载订阅

```pascal
var cfg := LoadConfig('~/.code888/config.toml');
cfg.watch := True;
cfg.onChange := procedure(newCfg: Config)
begin
  // 回调必须幂等：多次触发结果一致
  RefreshProvider(Get('provider.openai.model'));
end;
Watch();  // 启动监听；不阻塞 Agent 主循环
```

### 4.3 模块级读取（推荐）

```pascal
// 在 provider 模块内——只读 provider.* 命名空间
var apiKey := Get('provider.openai.api_key');

// 在 workspace 模块内——只读 workspace.*
var applyMode := Get('workspace.apply_mode');

// 禁止：provider 去读 workspace.* 业务决策键并据此改 git 行为
```

### 4.4 CLI 指定配置路径

```pascal
// cli 解析 --config 后交给 config，不自己解析 TOML
var path := CliFlag('--config', '~/.code888/config.toml');
var cfg := LoadConfig(path);
```

### 4.5 加载失败时的预期行为

```pascal
// 路径不存在 / TOML 语法错误：LoadConfig 失败（错误形状由实现定义）
// 不得返回「空 Config 假装成功」且不通知调用方
// 热重载解析失败：保留旧 Config，可选记录诊断；不触发半成品回调
```

## 5. 依赖与边界

```
Surfaces (cli / tui / server)   ← 读取 --config / 启动参数
        ↓
    Runtime                      ← 启动时 LoadConfig
        ↓
     Config  ← 本模块
    ↙     ↘
nextpas.core.toml          protocol（配置中可引用协议侧约定）
```

| 方向 | 模块 | 交互 |
|------|------|------|
| 被依赖 | runtime | Agent 启动调用 `LoadConfig` |
| 被依赖 | cli | 解析 `--config` 后加载 |
| 被依赖 | provider | 读 API key、model、base URL |
| 被依赖 | workspace | 读 apply_mode、isolation |
| 被依赖 | session | 读 max_budget 等 |
| 被依赖 | server | 读 LSP / stdio 配置 |
| 被依赖 | hooks | 读 hooks 开关等 |
| 依赖 | nextpas.core.toml | TOML 解析底层 |
| 依赖 | protocol | 允许依赖（module-registry：config → protocol） |

**依赖方向**（module-registry）：config 允许依赖 `protocol`；通用 TOML/fs 走 `nextpas.core`。

**禁止**：

- config 反向依赖 runtime / tools / hooks 业务逻辑
- 在 config 内发起 LLM HTTP、执行工具、chdir、调 git
- 密钥持久化到非配置路径（密钥仍以 TOML/环境注入为准，provider 不存储）

### 5.1 开发补丁规则

1. 改动前必须先读 [CONTRACT.md](CONTRACT.md)
2. 补丁只在本模块加字段/方法，不跨模块塞逻辑
3. 配置访问只通过 `Get(key)`，不直接摸 `toml` 树
4. 新增配置项必须落在对应模块命名空间
5. 热重载回调必须幂等
6. 通用能力反哺 `nextpas.core`

## 6. 相关文档

| 文档 | 用途 |
|------|------|
| [CONTRACT.md](CONTRACT.md) | 公开类型、函数契约、不变量（改代码前必读） |
| [ARCHITECTURE.md](ARCHITECTURE.md) | 五平面位置、数据流、时序、不变量分组 |
| [tests/focused-gate.md](tests/focused-gate.md) | 编译 / 功能 / 边界 / 错误与不变量门测 |
| [../design-conventions.md](../design-conventions.md) | 五平面、**D1–D28**（含 D9 配置=TOML）、文档契约 |
| [../module-registry.md](../module-registry.md) | owner、允许依赖、truth level |
| [../architecture/overview.md](../architecture/overview.md) | 系统五平面总图 |
| [../provider/README.md](../provider/README.md) | 密钥与供应商配置消费方 |
| [../protocol/README.md](../protocol/README.md) | 协议类型与层间通道 |

### 6.1 开发指南摘要

- **Truth level**：focused-runtime（见 module-registry）
- **Unit 命名**：`code888.config.*`（nextpas 范式）
- **最小 focused gate**：TOML 加载成功、缺失键 `nil`、热重载触发回调、加载不阻塞
- **反哺候选**：TOML 解析增强、文件监听抽象、dot-notation 路径解析

---

本文件作为 config 层导航。公开 API 以 [CONTRACT.md](CONTRACT.md) 为准。
