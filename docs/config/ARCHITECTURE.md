# config ARCHITECTURE.md

> code888/config — 配置架构总览（Phase 0）

## 1. 模块位置

五平面总图（本模块标注）：

```
┌─────────────────────────────────────────────────────────┐
│ 1. Surfaces (cli / tui / headless / server)              │
│    ↓  --config / 启动参数 → 请求 TConfig.Create               │
├─────────────────────────────────────────────────────────┤
│ 2. Runtime (Agent 状态机)                                │
│    ↓  启动时加载配置；不在 config 内推进状态               │
├─────────────────────────────────────────────────────────┤
│ 3. Session · Hooks · Tools · Workspace · Provider        │
│         · [Config]  ← 本模块                             │
│    ↓  强类型 Getter 读命名空间；Watch/CheckReload 热重载回调               │
├─────────────────────────────────────────────────────────┤
│ 4. Protocol（约定无代码依赖，C20）                 │
│    ↓  配置侧引用约定，不 uses               │
├─────────────────────────────────────────────────────────┤
│ 5. nextpas.core.* (config/config.watcher/regex/text.conv/…)              │
│    ↑  TOML 解析与文件监听能力来源                         │
└─────────────────────────────────────────────────────────┘
```

文字依赖链：

```
用户 / 插件
  → Surfaces (cli / tui / server)
    → Runtime
      → Config（本模块）
        → Protocol（约定无代码依赖，C20）
          → nextpas.core.config / config.watcher / 相关 core 能力
```

**核心原则**：

- 主配置源 = TOML（D9）
- 热重载成功才触发回调（CONTRACT #2）
- 配置路径不可阻塞 Agent（轮询语义见 CONTRACT §9，C5/C14）
- 模块只读自己的命名空间
- 通用解析能力反哺 core

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 加载 | `TConfig.Create(APath / ALayers)` 解析 TOML 为实例（目录作明确错误，C3） |
| 访问 | 强类型 Getter（`GetStr/GetInt/GetBool/GetFloat/GetStrArray`，缺失回缺省） |
| 热重载 | `Watch` + `CheckReload` 轮询；文件变更且合并成功 → 回调（只盯顶层） |
| 隔离 | 按模块前缀划分配置域 |
| 桥接 core | 封装 `nextpas.core.config(.watcher)`，不复制通用解析器 |
| 分层栈 | 与 README §2.0 一致：形态 A 显式独占 / 形态 B `[用户,项目]` + env 顶；profile/defaults 后移（C3） |
| 来源溯源 | `GetOrigin(key)` 报生效层（'env'/层路径/'default'）+ `Origins` 层清单（空 env 不含 'env'，只返文件层，见 CONTRACT §10，C11） |

**禁止列表**：

| 禁止 | 原因 |
|------|------|
| 主源用 YAML/JSON 替代 TOML | 违反 D9 与 CONTRACT 不变量 #1 |
| 同步阻塞 Agent 主循环 | 违反 CONTRACT 不变量 #6 |
| 热重载改值不回调 | 违反 CONTRACT 不变量 #2 |
| 在 config 内执行工具 / 调 LLM / chdir / git | 跨平面、跨模块 |
| 跨模块平铺键名 | 破坏命名空间隔离 |
| 项目层设信任/隔离/路由键 | 低信任层（版本库可提交）不可碰凭据/出口/身份（D4 denylist 六键） |
| 直接暴露并鼓励调用方改解析树 | 绕过强类型 Getter 契约 |
| 密钥业务落盘到工作区 | 密钥生命周期由配置注入，provider 不存储 |

## 3. 核心类型（C1：class，与 CONTRACT §2 同形）

与 [CONTRACT.md](CONTRACT.md) 一致；此处说明架构角色，不另发明字段。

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

| 类型 / 符号 | 架构角色 | 主要消费者 |
|-------------|----------|------------|
| `TConfig` | 一次加载的配置快照/句柄（class） | runtime, cli, provider, … |
| core `TConfig` | core 解析/合并/env 底座 | config 内部（`FCfg` + 分层实例） |
| `TConfigChangeEvent` | 热重载通知 | provider 刷新、runtime 再读参数 |
| `TConfig.Create` | 唯一正式加载入口 | Surfaces / runtime |
| 强类型 Getter | 唯一正式读值入口 | 各 L2 模块 |
| `Watch/CheckReload` | 热重载启动/轮询（只盯顶层） | 长驻进程（tui/server/runtime，生产接线见 CONTRACT §14，C14） |

## 4. 数据流

```mermaid
flowchart TD
    A[path: 单文件] --> B[TConfig.Create]
    B --> C[nextpas.core.config 解析 + MergeFrom + LoadFromEnv]
    C --> D[TConfig 实例]
    D --> E[强类型 Getter]
    E --> F[值或缺省]
    D --> G[Watch + CheckReload 轮询]
    G --> H[顶层文件变更事件]
    H --> C
    C --> I[全层 Rebuild 成功]
    I --> J[TConfigChangeEvent 回调]
    C --> K[合并失败：保持旧配置，不回调]
```

> `ToJson` 为通用 JSON 出口（保留，调试/bench）；`Origins` 为层清单（保留，审计）；闲置判定见 CONTRACT §14（C14）。

### 4.1 调用时序

#### 冷启动加载

```mermaid
sequenceDiagram
    participant CLI as cli/tui/server
    participant RT as runtime
    participant CFG as config
    participant TOML as nextpas.core.config

    CLI->>RT: 启动（含 --config path）
    RT->>CFG: TConfig.Create(path)
    CFG->>TOML: TryLoadFromFile + MergeFrom + LoadFromEnv
    TOML-->>CFG: 合并后配置
    CFG-->>RT: TConfig
    RT->>CFG: GetStr("agent.name", "")
    CFG-->>RT: 值或缺省
```

#### 热重载

```mermaid
sequenceDiagram
    participant FS as 文件系统
    participant CFG as config
    participant TOML as nextpas.core.config
    participant CB as TConfigChangeEvent 订阅方

    Note over CFG: Watch 已启动
    FS->>CFG: 顶层变更事件（watcher 只盯顶层）
    CFG->>TOML: CheckReload + Rebuild 全层合并
    alt 合并成功
        CFG->>CFG: 原位替换合并态
        CFG->>CB: OnChange(Self)
    else 合并失败
        TOML-->>CFG: 错误
        Note over CFG: 快照恢复旧配置，不回调（CONTRACT #2）
    end
```

### 4.2 Getter 路径解析（概念）

```
GetStr("agent.max_rounds", "")
  → 点路径下行（大小写不敏感，与 core Has 一致）
  → 命中 → 强类型值
  → 未命中 → 缺省值（不抛业务异常，CONTRACT #3）
```

### 4.3 目录路径（C3 裁决：明确错误）

`TConfig.Create` 不接受目录：目录路径走 `TryLoadFromFile` 失败 → `EConfigError`（与缺失/坏 TOML 同形）。
目录合并为收回项，不再作为文档级约定；`TC-EDGE-006` 按明确错误断言。

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `cli` | ← 被调用 | path / `--config`（显式替换语义） | cli 只解析参数，不解析 TOML 语义树 |
| `tui` / `server` | ← 被调用 | 启动加载 + 可选 Watch/CheckReload（C14：生产接线缺省 defer） | 长驻进程适合热重载 |
| `runtime` | ← 被调用 | `TConfig.Create` / 强类型 Getter | 启动与再配置；不阻塞状态机 |
| `provider` | ← 被读 | `provider.*` 键（限流/重试） | config 不替 provider 调 API |
| `runtime`装配 | ← 被读 | `agent.*` / `runtime.*` / `tools.*` | 预算/重试/sandbox/fetch 等（`ApplyRuntimeConfig` 未知 sandbox→off，fail-closed） |
| `session` | ← 被读 | `session.*` | budget 默认等 |
| `hooks` | ← 被读 | `hooks.*` | 开关与扩展配置 |
| `protocol` | → 约定 | 类型/约定（无代码依赖，C20） | registry：config → protocol 为约定 |
| `nextpas.core.config(.watcher)` | → 依赖 | TryLoad/Merge/env/watch | 解析、合并、env overlay、监听底座 |

### 5.1 依赖方向

```
Surfaces → Runtime → Config → nextpas.core（protocol 为约定无代码依赖）
                         ↘ nextpas.core.config / config.watcher（直接）
```

- config 对 protocol 为**约定无代码依赖**（C20）；对 `nextpas.core.*`（config/config.watcher/regex/text.conv/ed25519/fs/path）为正式依赖
- config **被** Surfaces / runtime / 各 L2 模块读取
- config **禁止**依赖：tools 执行路径、provider HTTP 实现细节、workspace git 实现
- 依赖只朝内（design-conventions / module-registry）

## 6. 状态机或无状态说明

config **不是** Agent 状态机。它维护「配置句柄」的轻量生命周期：

```mermaid
stateDiagram-v2
    [*] --> Unloaded
    Unloaded --> Loaded : TConfig.Create 成功
    Unloaded --> Failed : TConfig.Create 失败（EConfigError）
    Failed --> Loaded : 修正 path 后重试
    Loaded --> Watching : Watch
    Watching --> Reloading : 顶层文件变更（CheckReload 轮询）
    Reloading --> Loaded : 合并成功 + 回调
    Reloading --> Watching : 合并失败（快照恢复旧配置，不回调）
    Loaded --> Loaded : 强类型 Getter（无迁移）
```

| 状态 | 含义 |
|------|------|
| Unloaded | 尚未成功加载 |
| Loaded | 有合法 `TConfig`，可强类型 Getter |
| Watching | 已启动监听（只盯顶层） |
| Reloading | 变更后重解析中（短临界，C5：CheckReload 轮询语义，不阻塞 Agent） |
| Failed | 初始加载失败，调用方可见错误 |

**要点**：

- 无 Agent 语义状态（不 Inferring / 不 ToolUse）
- 强类型 Getter 是无副作用读（相对配置树）
- 回调在全层合并成功后触发，订阅方负责幂等；回调异常不回滚已合并配置（C9 线程亲和）

## 7. 不变量

### 7.1 格式与入口

1. **TOML 主源**：配置必须从 TOML 解析（CONTRACT #1，D9）
2. **唯一加载入口**：对外加载走 `TConfig.Create`（目录作明确错误，C3）
3. **唯一读值入口**：对外读值走强类型 Getter；不直接摸解析树
4. **缺失回缺省**：未知键返回缺省值，不抛错（CONTRACT #3）

### 7.2 热重载

5. **成功才回调**：全层合并成功后触发回调；坏 TOML 快照恢复旧配置，不回调（CONTRACT #2）
6. **失败保留旧值**：重载解析失败不得清空为半成品配置
7. **回调幂等**：同一逻辑配置多次通知，订阅方结果一致

### 7.3 性能与 Agent 安全

8. **不可阻塞 Agent**：加载与重载不得卡住 runtime 主循环（CONTRACT #6；轮询 defer 见 §9，C5/C14）
9. **Watch 非阻塞启动**：`Watch` 返回后监听在旁路进行；`CheckReload` 为短临界轮询
10. **短临界区**：`Rebuild` 成功后原位替换合并态；未命中路径成本见 CONTRACT §11（C11）

### 7.4 隔离与边界

11. **命名空间**：模块只读自己的前缀
12. **不执行业务**：config 不跑工具、不调 LLM、不 chdir、不 git
13. **依赖朝内**：对 protocol 为约定无代码依赖；正式依赖 `nextpas.core.*`（C20）
14. **密钥不进 provider 存储**：config 可持有配置中的 key 字符串供注入；provider 侧不持久化（见 provider CONTRACT）；0600 实处为 `code888.server.auth`（C4）

### 7.5 开发与可测性

15. **改前读 CONTRACT**：任何层改动先读本模块 CONTRACT（CONTRACT #3）
16. **反哺**：通用 TOML/监听/路径解析能力反哺 `nextpas.core`
17. **可测**：加载、缺失键、热重载回调、非阻塞、依赖方向均有 focused gate
18. **补丁局部**：只在现有模块加字段/方法，不跨模块塞逻辑

### 7.6 可测性对照（摘要）

| 不变量 | 建议 TC 前缀 |
|--------|----------------|
| TOML 主源 | TC-FUNC / TC-INV |
| 热重载回调 | TC-FUNC / TC-INV |
| 缺失键回缺省 | TC-FUNC / TC-EDGE |
| 不阻塞 | TC-INV / TC-DEP |
| 命名空间 | TC-DOMAIN / TC-DEP |
| 依赖方向 | TC-DEP / TC-COMPILE |

---

本文件作为 config 层架构文档。公开 API 与不变量以 [CONTRACT.md](CONTRACT.md) 为准。
