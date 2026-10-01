# config/README.md

> **状态**：M9 DONE（S1-S6：值校验 schema + env overlay + GetOrigin 来源溯源；D-series：文档 truth + allowlist 策略 + 项目层 denylist/双视图 + 语义诚实化 + 62 门测绿） · 门测 `make test-config` · 权威 [`CONTRACT`](./CONTRACT.md) · 进度 [`../plans/ROADMAP.md`](../plans/ROADMAP.md) §1.3
> code888/config — 配置导航（Phase 0）

## 1. 模块职责

管理 TOML 配置的完整生命周期：加载、解析、访问、热重载、模块级配置隔离。

config 位于五平面第 3 层（与 Session · Hooks · Tools · Workspace · Provider 并列），是各模块读取运行参数的**唯一正式入口**。配置格式锁定为 TOML（决策 D9）。

具体职责：

- **配置加载**：从 TOML 文件解析为内存结构；`TConfig.Create` 只接受文件路径（目录作明确错误，不做目录合并，C3 裁决）
- **键值访问**：提供 dot-notation 强类型 Getter（如 `agent.max_rounds`），缺失返回缺省值（不抛错，CONTRACT 不变量 #3）
- **热重载**：监听顶层文件变更，`CheckReload` 轮询成功后触发回调
- **模块隔离**：各模块只读自己命名空间下的配置段，不跨域窥探
- **非阻塞**：`TConfig.Create` / 强类型 Getter / `Watch` / `CheckReload` 不可阻塞 Agent 主循环（CONTRACT 不变量 #6，轮询 defer 裁决见 CONTRACT §9）

**禁止项**：

- 禁止支持 YAML / JSON / 环境变量作为主配置源（主源必须是 TOML）
- 禁止在 config 内实现 Agent 状态推进、工具执行、密钥落盘到业务目录
- 禁止配置加载同步卡住 runtime 状态机
- 禁止跨模块平铺配置键（必须按模块命名空间）

## 2. 核心概念

### 2.0 配置分层栈与密钥（2026-08-14 对照登记）

分层栈（实际两形态，C3 裁决；**env 在最顶层覆盖一切文件**，M9 S5，已落地 2026-08-15）：

```text
形态 A（显式独占，现状冻结为替换语义）：env + [显式 --config 单文件]
形态 B（自动发现）：env + [项目级 <cwd>/.code888/config.toml（顶），用户级 <Code888Home>/config.toml（底）]
  profile / defaults：后移候选，不在当前栈图中占位（文档注销，落地前不实现）
```

显式语义冻结为**替换**：`--config` 给定时只加载该单文件，不叠加用户/项目层（`src/code888.cli.pas:388-433` 现状；压栈候选未落地）。

**来源溯源（M9 S6）**：`GetOrigin(key)` 返回当前生效来源层——`'env'` / 层文件路径 / `'default'`；`Origins` 列出全部层（生效优先级序）。pair 排查「这个值从哪来」用 `GetOrigin`（冲突检测：同 key 多层都有 → 返回生效层，其余层被覆盖）。

**密钥 / 凭据**（C4 标签）：

- auth / 凭据文件权限 **0600**（已落地：`src/code888.server.auth.pas` 严格 0600，权限过宽拒绝启动）；密钥**不落盘**到业务目录（已落地：TOML 只存键名引用 env 或 auth 文件；provider 只内存注入）
- 日志 / 输出**脱敏**：候选（core 反哺提案，登记 [`nextpas-core-bridge.md`](../nextpas-core-bridge.md) §6.6；code888 现状为 `session.export.SanitizeText` 超集 + `workspace.permission` 薄转发，终态收口待 core 落地）
- 完整 env 契约见 [`../plans/env-secrets-draft.md`](../plans/env-secrets-draft.md)（优先级、`__` 映射、assemble.pas 漂移登记）

### 2.1 配置结构（TOML，D9）

配置按模块划分子表，下例为**示例键（非生产键，示意 TOML 形状）**；生产真键见 §2.5：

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

### 2.2 Config 类与回调（C1 形状：class + 强类型 Getter）

```pascal
type TConfig = class
  constructor Create(const APath: string); overload;
  constructor Create(const ALayers: array of string); overload; // ≥1 层，后层覆盖前层
  function GetStr(const Key: string; const Default: string = ''): string;
  function GetInt(const Key: string; Default: Int64 = 0): Int64;
  function GetBool(const Key: string; Default: Boolean = False): Boolean;
  function GetFloat(const Key: string; ADefault: Double = 0.0): Double; // 生产消费：provider 限流键
  function GetStrArray(const Key: string): TStringArray;
  function ToJson: string; // 保留：调试/bench 出口（C14）
  procedure Watch(const OnChange: TConfigChangeEvent); // 重复 Watch=幂等换回调；Watch(nil) 即 Unwatch（C10）
  procedure Unwatch; // 停监听（释 watcher + 清回调；C10）
  function CheckReload: Boolean; // 轮询一次；坏 TOML 返回 False 且保持旧配置
  function GetOrigin(const Key: string): string; // 'env' / 层路径 / 'default'
  function Origins: TStringArray; // 空 env 不含 'env'，只返文件层（C11 已落地）
end;

type TConfigChangeEvent = procedure(ASender: TObject);
```

- 内部经 `nextpas.core.config.TConfig` + `nextpas.core.config.watcher` 实现；调用方**只用强类型 Getter**，不直接摸解析树
- `Origins` 去留：保留（审计/冲突排查）；`ToJson` 去留：保留（调试/bench 出口）；`GetFloat` 去留：保留（`provider.assemble` 经适配器消费 `provider.rate_per_second/burst`）
- 热重载回调必须幂等；回调抛错不回滚已合并配置（记因，C9：线程亲和，跨线程各建实例）

### 2.3 热重载机制

配置文件变更时的标准路径：

1. 文件系统事件到达（由 core 能力或 Watch 实现提供）
2. 重新解析 TOML（失败则保留旧配置，不静默清空）
3. 校验结构可解析（Phase 0：至少语法合法）
4. 替换内存中的 `Config` 实例
5. 触发已注册的 `ConfigCallback(newConfig)`

热重载**必须**触发回调（CONTRACT 不变量 #2）；不得静默改值而不通知。

### 2.4 与 nextpas.core 的关系

TOML 解析由 `nextpas.core.config`（+ `nextpas.core.config.watcher` 热重载）提供。config 在其上封装 agent 语义：

- 命名空间隔离与默认值策略
- 热重载与回调调度
- 与 protocol 类型在配置侧的引用约定

若通用解析 / 文件监听 / 路径点分解析在 core 更合适，必须**反哺** `nextpas.core`。

### 2.5 模块级命名空间（C6：生产真键；示例键另见 §2.1）

| 前缀 | 消费方 | 生产真键 |
|------|--------|----------|
| `agent.*` | runtime | `agent.max_rounds` / `agent.token_budget` / `agent.budget_warn_threshold` |
| `provider.*` | provider | `provider.retry_max` / `provider.rate_per_second`（GetFloat） |
| `tools.*` | tools/runtime | `tools.sandbox` / `tools.review_high_risk` / `tools.fetch_timeout_ms` |
| `hooks.*` | hooks | `hooks.tool_gate` / `hooks.trusted_sources` |
| `permission.*` | permission | `permission.profile` |
| `runtime.*` | runtime | `runtime.doom_loop_threshold` |

## 3. 公开入口

与 [CONTRACT.md](CONTRACT.md) 对齐；本表不发明正式 API。

| 入口 | 签名（契约） | 说明 |
|------|--------------|------|
| `TConfig.Create` | `constructor Create(const APath: string)` / `Create(const ALayers: array of string)` | 单文件或 ≥1 层；后层覆盖前层；任一层失败 → `EConfigError`；目录作明确错误 |
| `GetStr/GetInt/GetBool/GetFloat` | 强类型 Getter（缺失回缺省，不抛错） | dot-notation 取值 |
| `GetStrArray` | `function GetStrArray(const Key: string): TStringArray` | 数组整值读 |
| `ToJson` | `function ToJson: string` | 通用 JSON 出口（保留，调试/bench） |
| `Watch` | `procedure Watch(const OnChange: TConfigChangeEvent)` | 启动监听（只盯顶层）；重复 Watch 幂等换回调；`Watch(nil)` 即 `Unwatch` |
| `Unwatch` | `procedure Unwatch` | 停监听（释 watcher + 清回调；C10） |
| `CheckReload` | `function CheckReload: Boolean` | 手动轮询一次；坏 TOML → False + 保持旧配置 |
| `GetOrigin/Origins` | 来源查询 + 层清单 | `'env'` / 层路径 / `'default'` |
| `Validate/DiscoverConfigLayers` | 值校验 + 层发现 | schema 校验 / 纯函数层发现 |

### 3.1 公开类型速查（C1：以实现 `src/code888.config.pas:47-88` 为准）

```pascal
type TConfig = class
  constructor Create(const APath: string); overload;
  constructor Create(const ALayers: array of string); overload;
  function GetStr(const AKey: string; const ADefault: string = ''): string;
  function GetInt(const AKey: string; ADefault: Int64 = 0): Int64;
  function GetBool(const AKey: string; ADefault: Boolean = False): Boolean;
  function GetFloat(const AKey: string; ADefault: Double = 0.0): Double;
  function GetStrArray(const AKey: string): TStringArray;
  function ToJson: string;
  procedure Watch(const AOnChange: TConfigChangeEvent);
  procedure Unwatch;
  function CheckReload: Boolean;
  function GetOrigin(const AKey: string): string;
  function Origins: TStringArray; // 空 env 不含 'env'（C11）
end;

type TConfigChangeEvent = procedure(ASender: TObject);
```

完整契约、不变量见 **[CONTRACT.md](CONTRACT.md)**。数据流与邻层交界见 **[ARCHITECTURE.md](ARCHITECTURE.md)**。

## 4. 典型用法

### 4.1 基础加载与读取

```pascal
var cfg := TConfig.Create(Code888Home + '/config.toml');
var model := cfg.GetStr('agent.name', '');
// 缺失回缺省（不抛错）；默认值策略另见 CONTRACT 不变量 #3
```

### 4.2 热重载订阅

```pascal
var cfg := TConfig.Create(Code888Home + '/config.toml');
cfg.Watch(@OnReload); // 回调必须幂等：多次触发结果一致
if cfg.CheckReload then begin
  RefreshProvider(cfg.GetStr('agent.name', ''));
end;
```

### 4.3 模块级读取（推荐）

```pascal
// 在 provider 装配内——只读 provider.* 命名空间
var rate := cfg.GetFloat('provider.rate_per_second', 0);

// 在 workspace 门面内——只读 workspace.*
// 禁止：provider 去读 workspace.* 业务决策键并据此改 git 行为
```

### 4.4 CLI 指定配置路径（C3：显式替换语义冻结）

```pascal
// cli 解析 --config 后交给 config；显式独占，不叠加发现层
var cfg := TConfig.Create(CliFlagPath); // 失败 → EConfigError，退出码 3
```

### 4.5 加载失败时的预期行为

```pascal
// 路径不存在 / TOML 语法错误 / 目录路径：Create 抛 EConfigError
// 不得返回「空 Config 假装成功」且不通知调用方
// 热重载解析失败：保留旧 Config，可选记录诊断；不触发半成品回调
```

## 5. 依赖与边界

```
Surfaces (cli / tui / server)   ← 读取 --config / 启动参数
        ↓
    Runtime                      ← 启动时 TConfig.Create
        ↓
     Config  ← 本模块
    ↙     ↘
nextpas.core.config(.watcher)  protocol（配置侧引用约定，无代码依赖，C20）
```

| 方向 | 模块 | 交互 |
|------|------|------|
| 被依赖 | runtime | Agent 启动调用 `TConfig.Create` |
| 被依赖 | cli | 解析 `--config` 后加载（显式替换语义） |
| 被依赖 | provider | 读限流键（GetFloat）、重试键等 |
| 被依赖 | session | 读预算键（`session.max_budget` 经 env 映射，见门测） |
| 被依赖 | server | 读 LSP / stdio 配置 |
| 被依赖 | hooks | 读 hooks 开关等 |
| 依赖 | nextpas.core.config + config.watcher + regex/text.conv | TOML 解析、热重载、Pattern 校验底层 |
| 依赖 | protocol | 约定无代码依赖（C20：类型/约定引用，不 `uses`） |

**依赖方向**（module-registry）：config 对 protocol 为约定无代码依赖；通用 TOML/watch/regex 走 `nextpas.core`。

**禁止**：

- config 反向依赖 runtime / tools / hooks 业务逻辑
- 在 config 内发起 LLM HTTP、执行工具、chdir、调 git
- 密钥持久化到非配置路径（密钥仍以 TOML/环境注入为准，provider 不存储）

### 5.1 开发补丁规则

1. 改动前必须先读 [CONTRACT.md](CONTRACT.md)
2. 补丁只在本模块加字段/方法，不跨模块塞逻辑
3. 配置访问只通过强类型 Getter，不直接摸解析树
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
- **最小 focused gate**：TOML 加载成功、缺失键回缺省、热重载触发回调、加载不阻塞
- **反哺候选**：TOML 解析增强、文件监听抽象、dot-notation 路径解析

---

本文件作为 config 层导航。公开 API 以 [CONTRACT.md](CONTRACT.md) 为准。
