# hooks ARCHITECTURE.md

> code888/hooks — 钩子能力架构总览（Phase 0）

## 1. 模块位置

五平面总图（本模块标注）：

```
┌─────────────────────────────────────────────────────────┐
│ 1. Surfaces (cli / tui / headless / server)              │
│    ↓                                                     │
├─────────────────────────────────────────────────────────┤
│ 2. Runtime (Agent 状态机)                                │
│    ↓  状态转换点 TriggerHooks（概念交界）                │
├─────────────────────────────────────────────────────────┤
│ 3. Session · [Hooks] · Tools · Workspace · Provider · Config │
│              ↑ 本模块：注册表 + 非阻塞调度                │
│    ↓  通过 protocol.Event 传递                           │
├─────────────────────────────────────────────────────────┤
│ 4. Protocol (Event / Message / ToolCall / …)             │
│    ↓                                                     │
├─────────────────────────────────────────────────────────┤
│ 5. nextpas.core.* (async, 事件调度等可反哺能力)          │
└─────────────────────────────────────────────────────────┘
```

文字链：

```
用户 / 插件
  → Surfaces
    → Runtime
      → Hooks（本模块）← Tools / Session / Workspace 事件交界
        → Protocol.Event
          → nextpas.core（异步等）
```

hooks 是第 3 层**扩展点**，不是 Agent 状态机，也不是工具执行器。

**核心原则**：非阻塞；主流程不感知插件内部；可注册可注销；Event 走 protocol。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 类型契约 | 维护 `HookType` 全枚举与 `HookContext` |
| 注册表 | `RegisterHook` / `DeregisterHook` + `HookId` |
| 调度 | 在触发点按类型、按注册顺序调用回调 |
| 隔离 | 单回调异常不影响其他回调与主流程 |
| 解耦 | 审计/指标/增强逻辑外置 |

**禁止列表**：

| 禁止 | 原因 |
|------|------|
| 阻塞主流程 | CONTRACT 不变量 #3 |
| 直接 chdir / git / 执行工具 | 跨模块、破坏 workspace/tools 边界 |
| 修改 session 生命周期 | 只读 session 引用 |
| 绕过 protocol 自建正式 Event 通道 | CONTRACT 开发契约 |
| 在 hooks 内实现 Runtime 状态推进 | 职责属于 runtime |
| 静默丢弃应在 Pre 阶段执行的钩子 | 违反「特定阶段前执行」 |

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致：

```pascal
type HookType = enum {
  PreToolUse,
  PostToolUse,
  SessionStart,
  SessionEnd,
  BudgetExhausted,
  WorkspaceEvent
}

type HookContext = record
  event   : string
  data    : JSONValue
  session : Session
end;

// HookId：RegisterHook 返回值（不透明）
```

| 类型 | 架构角色 | 主要生产者 / 消费者 |
|------|----------|---------------------|
| `HookType` | 扩展点分类 | runtime/tools 触发；插件注册 |
| `HookContext` | 回调入参 | 触发方填充；回调只读消费 |
| `HookId` | 注销句柄 | Register 产生；Deregister 消费 |
| `Event`（protocol） | 层间事件载体 | 触发链路必须对齐 |

### 3.1 HookType 与触发语义

| HookType | 必须早于 / 晚于 | 说明 |
|----------|-----------------|------|
| PreToolUse | **早于**工具执行体 | CONTRACT #1 |
| PostToolUse | **晚于**工具完成（或确定失败） | 审计结果 |
| SessionStart | 会话可用后尽早 | 初始化扩展 |
| SessionEnd | 销毁资源前 | 成对注销 |
| BudgetExhausted | 预算触顶判定后 | 告警/降级旁路 |
| WorkspaceEvent | 工作区 Event 入总线后 | 不直接操作树 |

## 4. 数据流

```mermaid
flowchart TD
    A[Runtime / Tools / Session / Workspace] --> B[构造 protocol.Event]
    B --> C[映射 HookType + HookContext]
    C --> D[按注册顺序调度回调]
    D --> E[回调1]
    D --> F[回调2]
    D --> G[回调N]
    E --> H[异常捕获隔离]
    F --> H
    G --> H
    H --> I[主流程继续 非阻塞]
```

### 4.1 调用时序

#### PreToolUse（不可阻塞）

```mermaid
sequenceDiagram
    participant RT as runtime/tools
    participant HK as hooks
    participant CB as UserHook
    participant EX as 工具执行体

    RT->>HK: 触发 PreToolUse + HookContext
    HK-->>RT: 立即返回（异步/旁路调度）
    HK->>CB: 回调执行
    CB-->>HK: 完成或异常（隔离）
    RT->>EX: 执行工具（不等待钩子阻塞）
```

> **M10 S1 落定**：进程内插件模型 → 同步顺序调度（注册序），回调契约「快速返回」保证非阻塞语义（CONTRACT #3）。Fire 对当前列表**快照**后遍历：回调内 Register/Deregister 延后到下一轮生效（TC-ERR-003），Deregister 顺序移除保持注册序（§4.2）。veto/改写参数不在本刀范围（需改 CONTRACT）。
>
> **M10 S4 候选（2026-08-14 方向升级）**：matcher + 三档门语义（对照 grok-build GateKind + fail-open / codex matcher 别名去重）——见 [`CONTRACT.md`](./CONTRACT.md) §3.1。对照短表：grok-build GateKind（Observe/Tool/Stop 三档，fail-open 默认放行；借：三档模型 + 默认观察型）/ codex matcher（注册时编译事件名匹配 + 别名去重；借：预编译 matcher，拒：别名机制超出 code888 六事件规模）/ opencode hooks（20 事件面更广，但无门档分级；拒：事件面靠 CONTRACT 扩，不学门档缺失）。veto/改写仍不在 S4 范围。
>
> **M10 外部执行器（已落地 2026-08-15）**：慢回调外置为可选投递目标（observe 投递即返、门有界等待 fail-closed、FIFO 顺序、Shutdown 生命周期）——见 [`CONTRACT.md`](./CONTRACT.md) §3.2 与 [`EXECUTOR.md`](./EXECUTOR.md)。内置参考实现 `code888.hooks.executor.THookExecutorImpl`；未设置时同步核不变。

#### 注册 / 注销

```mermaid
sequenceDiagram
    participant Plugin
    participant HK as hooks

    Plugin->>HK: RegisterHook(PreToolUse, cb)
    HK-->>Plugin: HookId
    Note over HK: 存入该类型回调列表（顺序）
    Plugin->>HK: DeregisterHook(id)
    HK-->>Plugin: 移除；之后不再触发
```

#### SessionEnd 清理

```mermaid
sequenceDiagram
    participant RT as runtime/session
    participant HK as hooks
    participant Plugin

    RT->>HK: SessionEnd 上下文
    HK->>Plugin: 各 SessionEnd 回调
    Plugin->>HK: DeregisterHook(各 id)
    Note over HK: 无泄漏注册项（门测可断言）
```

### 4.2 多钩子顺序

```
Register(A), Register(B), Register(C) 同类型
触发 → A → B → C
Deregister(B) 后 → A → C（顺序移除，不 swap）
```

顺序稳定、可测；不保证跨线程的实时时序墙钟，只保证逻辑注册序。

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `runtime` | ← 触发 | Pre/Post/Session/Budget 等 | **M10 S2 已接线**：BindSession→session_start、Destroy→session_end、DeductBudget 捕获→budget_exhausted、工具执行前后→tool_use/tool_result（`SetHookRegistry` 注入，nil=关闭） |
| `tools` | ← 触发 | PreToolUse / PostToolUse | 执行前后（当前触发点在 runtime 工具闭环，工具本体不感知 hooks） |
| `session` | 间接 | `HookContext.session`、Budget | 只读会话；预算事件 |
| `workspace` | ← 触发 | WorkspaceEvent → Event | **M10 S3 已接线**：`Emit` 单点触发（kind=事件名，payload=序列化事件）；不直接 git |
| `protocol` | → 使用 | `Event` | 必须通过 protocol 传递 |
| `config` | ← 可读 | hooks 开关等 | 不实现调度 |
| `provider` | 无直接 | — | 不在 hooks 内调 LLM |
| `nextpas.core` | → 使用 | async / 调度 | 可反哺 |

### 5.1 依赖方向

```
Surfaces → Runtime → Hooks → Protocol → nextpas.core
                ↗ tools 触发
```

- hooks **允许依赖**（registry）：`protocol + runtime`
- hooks **被** runtime / tools（及会话/工作区事件路径）触发
- hooks **禁止**反向依赖 cli/tui 实现、禁止依赖 workspace git 实现细节
- 依赖只朝内

```
允许：hooks → protocol, hooks → runtime（类型/触发交界）
禁止：hooks → tools 执行实现, hooks → provider HTTP, hooks → git2
```

## 6. 状态机或无状态说明

hooks **没有 Agent 状态机**。它是**注册表 + 调度器**。

单条注册项的生命周期：

```mermaid
stateDiagram-v2
    [*] --> Empty
    Empty --> Registered : RegisterHook
    Registered --> Registered : 同类型再注册其他 id
    Registered --> Firing : 触发该 HookType
    Firing --> Registered : 回调结束（成功或隔离错误）
    Registered --> Empty : DeregisterHook 移除最后一项
    Registered --> Registered : DeregisterHook 移除其中一项
```

| 概念状态 | 含义 |
|----------|------|
| Empty | 该类型下无回调 |
| Registered | 至少一回调 |
| Firing | 正在调度（应短；长任务 internally async） |

**无持久业务状态**：hooks 不缓存工具结果、不持有 worktree、不拥有 cwd。

## 7. 不变量

### 7.1 钩子契约

1. **阶段正确**：`PreToolUse` 在执行前可观测（CONTRACT #1）
2. **入口**：对外注册唯一走 `RegisterHook`；注销走 `DeregisterHook`
3. **枚举封闭**：`HookType` 六值齐全；新增须改 CONTRACT
4. **只注入不执行**：不直接执行工具 / 不推进 runtime 状态

### 7.2 不可阻塞与容错

5. **非阻塞**：钩子调用不可阻塞主流程（CONTRACT #3）
6. **异常隔离**：单回调失败不影响其他回调与主流程
7. **显式注销**：`SessionEnd` 等路径应 Deregister，防泄漏
8. **顺序**：同类型按注册序

### 7.3 数据与 Event

9. **HookContext 只读语义**：不通过 hooks 结束 session
10. **Event 通道**：通过 protocol `Event` 传递（CONTRACT 开发契约）
11. **event/data 防御解析**：回调不假设未文档化的强制 schema

### 7.4 边界与依赖

12. **无 chdir / 无直接 git**：工作区只经 Event/命令平面
13. **依赖朝内**：protocol + runtime；不依赖 Surface 实现
14. **反哺**：通用调度机制适合 core 则反哺
15. **改前读 CONTRACT**（CONTRACT #2）

### 7.5 可测性

16. 每个 `HookType` 至少有注册可触发的门测路径（或显式触发替身）
17. 顺序、注销、异常隔离、非阻塞均有 TC
18. 依赖方向可用 `uses`/审查 TC 固定

### 7.6 可测对照

| 不变量 | TC 前缀 |
|--------|---------|
| 枚举完整 | TC-COMPILE / TC-DOMAIN |
| 注册注销 | TC-FUNC |
| Pre 在执行前 | TC-FUNC / TC-INV |
| 非阻塞 | TC-INV |
| 异常隔离 | TC-ERR |
| Event 通道 | TC-DEP / TC-INV |
| 无 git/chdir | TC-DEP |

---

本文件作为 hooks 层架构文档。公开 API 与不变量以 [CONTRACT.md](CONTRACT.md) 为准。
