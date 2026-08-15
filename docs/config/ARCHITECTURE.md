# config ARCHITECTURE.md

> code888/config — 配置架构总览（Phase 0）

## 1. 模块位置

五平面总图（本模块标注）：

```
┌─────────────────────────────────────────────────────────┐
│ 1. Surfaces (cli / tui / headless / server)              │
│    ↓  --config / 启动参数 → 请求 LoadConfig               │
├─────────────────────────────────────────────────────────┤
│ 2. Runtime (Agent 状态机)                                │
│    ↓  启动时加载配置；不在 config 内推进状态               │
├─────────────────────────────────────────────────────────┤
│ 3. Session · Hooks · Tools · Workspace · Provider        │
│         · [Config]  ← 本模块                             │
│    ↓  Get(key) 读命名空间；Watch 热重载回调               │
├─────────────────────────────────────────────────────────┤
│ 4. Protocol (Message / Part / Event / …)                 │
│    ↓  config 允许依赖 protocol（类型/约定）               │
├─────────────────────────────────────────────────────────┤
│ 5. nextpas.core.* (toml, fs/watch, json, …)              │
│    ↑  TOML 解析与文件监听能力来源                         │
└─────────────────────────────────────────────────────────┘
```

文字依赖链：

```
用户 / 插件
  → Surfaces (cli / tui / server)
    → Runtime
      → Config（本模块）
        → Protocol（允许依赖）
          → nextpas.core.toml / 相关 core 能力
```

**核心原则**：

- 主配置源 = TOML（D9）
- 热重载必须触发 `ConfigCallback`
- 配置路径不可阻塞 Agent
- 模块只读自己的命名空间
- 通用解析能力反哺 core

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 加载 | `LoadConfig(path)` 解析 TOML 为 `Config` |
| 访问 | `Get(key)` 以 dot-notation 取 `JSONValue?` |
| 热重载 | `Watch` + `onChange`；文件变更 → 重载 → 回调 |
| 隔离 | 按模块前缀划分配置域 |
| 桥接 core | 封装 `nextpas.core.toml`，不复制通用解析器 |
| 分层栈 | defaults → 用户级 → profile（后移）→ 项目级 → `--config` → **env overlay**（M9 S5，已落地 2026-08-15）；完整栈图与密钥条款见 [`README.md`](./README.md) §2.0 |
| 来源溯源 | `GetOrigin(key)` 报生效层（'env'/层路径/'default'）+ `Origins` 层清单（M9 S6，已落地 2026-08-15；审计/冲突排查用） |

**禁止列表**：

| 禁止 | 原因 |
|------|------|
| 主源用 YAML/JSON 替代 TOML | 违反 D9 与 CONTRACT 不变量 #1 |
| 同步阻塞 Agent 主循环 | 违反 CONTRACT 不变量 #4 |
| 热重载改值不回调 | 违反 CONTRACT 不变量 #2 |
| 在 config 内执行工具 / 调 LLM / chdir / git | 跨平面、跨模块 |
| 跨模块平铺键名 | 破坏命名空间隔离 |
| 直接暴露并鼓励调用方改 `toml` 树 | 绕过 `Get` 契约 |
| 密钥业务落盘到工作区 | 密钥生命周期由配置注入，provider 不存储 |

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致；此处说明架构角色，不另发明字段。

```pascal
type Config = record
  toml     : TomlValue
  watch    : boolean
  onChange : ConfigCallback
end;

type ConfigCallback = (newConfig: Config) -> void
```

| 类型 / 符号 | 架构角色 | 主要消费者 |
|-------------|----------|------------|
| `Config` | 一次加载的配置快照/句柄 | runtime, cli, provider, … |
| `TomlValue` | core 解析树 | config 内部 |
| `ConfigCallback` | 热重载通知 | provider 刷新、runtime 再读参数 |
| `LoadConfig` | 唯一正式加载入口 | Surfaces / runtime |
| `Get` | 唯一正式读值入口 | 各 L2 模块 |
| `Watch` | 热重载启动 | 长驻进程（tui/server/runtime） |

## 4. 数据流

```mermaid
flowchart TD
    A[path: 文件或目录] --> B[LoadConfig]
    B --> C[nextpas.core.toml 解析]
    C --> D[Config 实例]
    D --> E[Get key]
    E --> F[JSONValue 或 nil]
    D --> G[Watch]
    G --> H[文件变更事件]
    H --> C
    C --> I[替换 Config]
    I --> J[ConfigCallback newConfig]
```

### 4.1 调用时序

#### 冷启动加载

```mermaid
sequenceDiagram
    participant CLI as cli/tui/server
    participant RT as runtime
    participant CFG as config
    participant TOML as nextpas.core.toml

    CLI->>RT: 启动（含 --config path）
    RT->>CFG: LoadConfig(path)
    CFG->>TOML: Parse(path)
    TOML-->>CFG: TomlValue
    CFG-->>RT: Config
    RT->>CFG: Get("provider.openai.model")
    CFG-->>RT: JSONValue?
```

#### 热重载

```mermaid
sequenceDiagram
    participant FS as 文件系统
    participant CFG as config
    participant TOML as nextpas.core.toml
    participant CB as ConfigCallback 订阅方

    Note over CFG: Watch 已启动，watch=true
    FS->>CFG: 变更事件
    CFG->>TOML: 重新 Parse
    alt 解析成功
        TOML-->>CFG: 新 TomlValue
        CFG->>CFG: 替换 Config
        CFG->>CB: onChange(newConfig)
    else 解析失败
        TOML-->>CFG: 错误
        Note over CFG: 保留旧 Config，不半成品回调
    end
```

### 4.2 Get 路径解析（概念）

```
Get("provider.openai.model")
  → 拆分 ["provider","openai","model"]
  → 在 TomlValue 树下行
  → 命中 → JSONValue
  → 未命中 → nil（不抛业务异常）
```

### 4.3 目录合并（若 path 为目录）

Phase 0 契约允许 path 为文件或目录。目录策略（文档级约定，实现时遵守）：

- 合并同命名空间表，后写覆盖规则需在实现中明确且可测
- 合并后仍是单一 `Config` 视图
- 不得引入非 TOML 文件作为主源

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `cli` | ← 被调用 | path / `--config` | cli 只解析参数，不解析 TOML 语义树 |
| `tui` / `server` | ← 被调用 | 启动加载 + 可选 Watch | 长驻进程适合热重载 |
| `runtime` | ← 被调用 | `LoadConfig` / `Get` | 启动与再配置；不阻塞状态机 |
| `provider` | ← 被读 | `provider.*` 键 | 密钥注入给 provider，config 不替 provider 调 API |
| `workspace` | ← 被读 | `workspace.*` | apply_mode / isolation 等 |
| `session` | ← 被读 | `session.*` | budget 默认等 |
| `hooks` | ← 被读 | `hooks.*` | 开关与扩展配置 |
| `protocol` | → 依赖 | 类型/约定 | registry 允许 config → protocol |
| `nextpas.core.toml` | → 依赖 | Parse / TomlValue | 解析与可能的 watch 能力 |

### 5.1 依赖方向

```
Surfaces → Runtime → Config → Protocol → nextpas.core
                         ↘ nextpas.core.toml（直接）
```

- config **允许依赖**：`protocol`、`nextpas.core.*`（toml 等）
- config **被** Surfaces / runtime / 各 L2 模块读取
- config **禁止**依赖：tools 执行路径、provider HTTP 实现细节、workspace git 实现
- 依赖只朝内（design-conventions / module-registry）

## 6. 状态机或无状态说明

config **不是** Agent 状态机。它维护「配置句柄」的轻量生命周期：

```mermaid
stateDiagram-v2
    [*] --> Unloaded
    Unloaded --> Loaded : LoadConfig 成功
    Unloaded --> Failed : LoadConfig 失败
    Failed --> Loaded : 修正 path 后重试
    Loaded --> Watching : Watch 且 watch=true
    Watching --> Reloading : 文件变更
    Reloading --> Loaded : 解析成功 + 回调
    Reloading --> Watching : 解析失败（保留旧配置）
    Loaded --> Loaded : Get（无迁移）
```

| 状态 | 含义 |
|------|------|
| Unloaded | 尚未成功加载 |
| Loaded | 有合法 `Config`，可 `Get` |
| Watching | 已启动监听 |
| Reloading | 变更后重解析中（应短、不阻塞 Agent） |
| Failed | 初始加载失败，调用方可见错误 |

**要点**：

- 无 Agent 语义状态（不 Inferring / 不 ToolUse）
- `Get` 是无副作用读（相对配置树）
- 回调在 Loaded 更新后触发，订阅方负责幂等

## 7. 不变量

### 7.1 格式与入口

1. **TOML 主源**：配置必须从 TOML 解析（CONTRACT #1，D9）
2. **唯一加载入口**：对外加载走 `LoadConfig`
3. **唯一读值入口**：对外读值走 `Get`；不鼓励直接改 `toml`
4. **缺失为 nil**：未知键返回 `nil`，不假装有默认业务对象（默认策略可另层）

### 7.2 热重载

5. **必须回调**：热重载成功后必须触发 `ConfigCallback`（CONTRACT #2）
6. **失败保留旧值**：重载解析失败不得清空为半成品配置
7. **回调幂等**：同一逻辑配置多次通知，订阅方结果一致

### 7.3 性能与 Agent 安全

8. **不可阻塞 Agent**：加载与重载不得卡住 runtime 主循环（CONTRACT #4）
9. **Watch 非阻塞启动**：`Watch` 返回后监听在旁路进行
10. **短临界区**：替换 `Config` 指针/句柄应尽量短

### 7.4 隔离与边界

11. **命名空间**：模块只读自己的前缀
12. **不执行业务**：config 不跑工具、不调 LLM、不 chdir、不 git
13. **依赖朝内**：只依赖 protocol + core
14. **密钥不进 provider 存储**：config 可持有配置中的 key 字符串供注入；provider 侧不持久化（见 provider CONTRACT）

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
| 缺失键 nil | TC-FUNC / TC-EDGE |
| 不阻塞 | TC-INV / TC-DEP |
| 命名空间 | TC-DOMAIN / TC-DEP |
| 依赖方向 | TC-DEP / TC-COMPILE |

---

本文件作为 config 层架构文档。公开 API 与不变量以 [CONTRACT.md](CONTRACT.md) 为准。
