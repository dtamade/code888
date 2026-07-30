# protocol ARCHITECTURE.md

> code888/protocol — 协议层架构总览（Phase 0）

## 1. 模块位置

```
用户 (终端 / VSCode 插件 / 脚本 / TUI)
    ↓ argv / 交互
Surfaces (cli / tui / headless / server)
    ↓
Runtime  (agent 状态机)          ← 消费 Message，发 WorkspaceCommand
    ↓
Session · Hooks · Tools · Workspace · Provider · Config
    ↓  全部通过类型契约
Protocol (Message / Part / Event / ToolSpec / …)  ← 本模块，第 4 层
    ↓
nextpas.core.* (http, json, fs, process, git, tui, …)
```

protocol 位于五平面中的**第 4 层（Protocol）**，是 code888 域内**最稳定、零业务逻辑**的纯数据结构层。

- **上层**：runtime / session / tools / hooks / provider / workspace / config / server 只通过本层类型交互
- **下层**：可选使用 `nextpas.core` 的基础类型（如 JSON 表示）；不依赖任何 agent 模块
- **横向**：不与 cli / tui 形成直接依赖；Surface 经 runtime/session 间接消费协议类型

**核心原则**：只定义契约类型与不变量，不实现行为；历史追加；压缩是 Meta；Tool 必须声明 `PermissionClass`；Event 含时间戳与来源。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 消息契约 | 定义 `Message` / `Part`，统一用户、助手、系统与工具结果的内容模型 |
| 工具契约 | 定义 `ToolSpec` 声明、`ToolCall` 调用、`ToolResult` 回填的三段式 |
| 权限分类 | 定义 `PermissionClass`（Pure…Meta）；裁决语义由上层消费，协议只提供枚举 |
| 事件语义 | 约定 `Event` 必须带时间戳与来源，支撑回放、hooks、可观测性（D7） |
| 预算字段 | 在 `Message`（及 session 侧）挂载 `Budget` 结构，不实现计数逻辑 |
| 层间通道 | 规定层间只能通过 `Message` / `Event` / `WorkspaceCommand` 交互 |
| 错误形状 | 约定 `ToolResult.error` 阶段前缀、`WorkspaceOpFailed` 恢复建议字段语义 |

**禁止**：

- 在 protocol 内实现 Runtime 状态机、工具执行器、权限策略引擎
- 依赖或 `uses` 上层 code888 模块
- 静默改写历史轨（压缩必须是显式 Meta）
- Agent 侧类型「伪装」为可执行 API（无公开过程入口）

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致；此处说明**架构角色**，不另发明字段。

```pascal
type Message = record
  id      : string
  role    : string           // "user" | "assistant" | "system"
  parts   : array of Part
  tools   : array of ToolCall   // 可选
  budget  : Budget
end;

type Part = record
  case kind : PartKind of
    text        : string
    thinking    : string
    tool_use    : ToolCall
    tool_result : ToolResult
    image       : string       // url / data
end;

type ToolCall = record
  id       : string
  name     : string
  input    : JSONValue
  status   : ToolStatus        // pending / executing / completed
end;

type ToolResult = record
  id     : string
  ok     : boolean
  output : JSONValue
  error  : string              // 可选；失败时含阶段
end;

type ToolSpec = record
  name       : string
  input      : JSONSchema
  class      : PermissionClass // Pure / Read / Write / Exec / Net / Meta
  sideeffect : SideEffect
end;

type PermissionClass = enum { Pure, Read, Write, Exec, Net, Meta }
```

### 3.1 类型角色一览

| 类型 | 架构角色 | 主要消费者 |
|------|----------|------------|
| `Message` | 会话历史单元；状态机输入/输出载体 | session, runtime, provider |
| `Part` | 多模态/多语义内容切片（D5） | provider 流式, tui 渲染, tools 回填 |
| `ToolCall` | 模型发起的一次工具调用实例 | runtime, tools, hooks |
| `ToolResult` | 工具执行结果与阶段化错误 | runtime, session, provider |
| `ToolSpec` | 工具注册表项；权限与 schema 来源 | tools, runtime, permission |
| `PermissionClass` | 并行/串行与确认策略的**唯一**分类键 | permission, runtime, tools |
| `Budget` | 资源上限计数结构 | session, runtime |
| `Event` | 可观测状态变化（须含 ts + source） | hooks, session, tui, server |
| `WorkspaceCommand` | 逻辑根/worktree 生命周期命令 | runtime → workspace |

### 3.2 辅助语义（由不变量约束，非独立业务模块）

- **ToolStatus**：`pending → executing → completed`（单向推进，由 runtime/tools 维护）
- **SideEffect**：与 `ToolSpec` 一并声明，供调度与审计参考
- **错误阶段**：`Inferring` / `Authorizing` / `Executing` 写入 `ToolResult.error`
- **Workspace 命令族**（design-conventions）：`Attach | Trust | CreateWorktree | BindWorktree | Apply | SyncDirty | RemoveWorktree | RefreshStatus | CancelOp` 等；协议层保证「经命令切换逻辑根」，具体变体属 workspace 文档

## 4. 数据流

```mermaid
flowchart TD
    U[用户 / Provider 流 / 工具结果] --> M[Message + Part]
    M --> S[session 历史轨追加]
    M --> R[runtime 状态机]
    R --> TS[ToolSpec 查表]
    R --> TC[ToolCall pending]
    TC --> AUTH{PermissionClass 裁决}
    AUTH -->|Pure/Read 可并行| EX[tools 执行]
    AUTH -->|Write/Exec/Net/Meta 串行| EX
    EX --> TR[ToolResult]
    TR --> M2[tool_result Part → 新 Message]
    M2 --> S
    R --> WC[WorkspaceCommand]
    WC --> WS[workspace]
    WS --> EV[Event / WorkspaceEvent]
    EV --> H[hooks / tui / server]
    R --> PR[provider: Message[] + ToolSpec[]]
    PR --> PART[流式 Part: text/thinking/tool_use]

    subgraph protocol 边界 — 纯数据
        M
        M2
        TS
        TC
        TR
        WC
        EV
        PART
    end
```

### 4.1 调用时序（一轮工具调用）

```mermaid
sequenceDiagram
    participant User as 用户 / Surface
    participant RT as runtime
    participant Prov as provider
    participant Sess as session
    participant Tools as tools
    participant Perm as workspace/permission
    participant WS as workspace
    participant Proto as protocol 类型

    User->>RT: 用户意图
    RT->>Sess: 追加 user Message
    RT->>Prov: Message[] + ToolSpec[]
    Prov-->>RT: stream Part (text / thinking / tool_use)
    RT->>Proto: 物化 ToolCall status=pending
    RT->>Perm: 只读 PermissionClass
    Perm-->>RT: 放行 / 拒绝 / 需确认
    RT->>Tools: ToolCall status=executing
    Tools-->>RT: ToolResult ok|error(阶段)
    RT->>Sess: 追加 tool_result Message
    opt 需改逻辑根
        RT->>WS: WorkspaceCommand
        WS-->>RT: WorkspaceEvent → Event 总线
    end
    RT-->>User: 可观测 Event / 最终 Message
```

### 4.2 历史与 Meta 压缩

```mermaid
flowchart LR
    A[既有 Message 历史] --> B{操作类型}
    B -->|普通轮次| C[仅 Append 新 Message]
    B -->|压缩/摘要| D[PermissionClass.Meta]
    D --> E[显式 Meta 动作 + Event]
    E --> F[追加压缩结果或替换策略由 session 定义]
    C --> G[历史单调增长语义]
    F --> H[禁止静默原地篡改无审计]
```

### 4.3 权限与并行（D6）

```mermaid
flowchart TD
    TC[ToolCall + ToolSpec.class] --> C{PermissionClass}
    C -->|Pure| P[可并行]
    C -->|Read| P
    C -->|Write| S[串行]
    C -->|Exec| S
    C -->|Net| S
    C -->|Meta| S
    P --> X[执行]
    S --> X
    note1[裁决不看工具名，只看 class]
```

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `runtime` | ← 消费 / → 不依赖 | `Message`, `ToolCall`, `ToolResult`, `WorkspaceCommand` | 状态机推进与发令；protocol 无回调 |
| `session` | ← 消费 | `Message[]`, `Budget`, `Event` | 历史轨、预算、事件队列；快照为辅 |
| `provider` | ← 消费 | `Message[]`, `ToolSpec[]`, 流式 `Part` | 只认协议类型，不直接管密钥 |
| `tools` | ← 消费 / 产出 | 注册 `ToolSpec`，产出 `ToolResult` | 能力实现在 tools，契约在 protocol |
| `hooks` | ← 消费 | `Event` | 钩子只听事件，不改协议形状 |
| `workspace` | 共享语义 | `WorkspaceCommand` + Event 族 | 逻辑根与 worktree；Agent 不 chdir |
| `workspace/permission` | ← 消费 | 只读 `PermissionClass` | 比「按工具名 ACL」更纯粹 |
| `config` | ← 间接 | 影响 Budget 默认、class 策略 | config 不反向定义类型 |
| `server` | ← 消费 | `Message` / `Part` / `Event` 语义 | LSP/RPC 载荷对齐 |
| `tui` / `cli` | 间接 | 经 session/runtime | Surface 不直接拥有协议实现 |
| `nextpas.core` | → 可选 | json 等基础表示 | 通用结构反哺 core |

### 5.1 依赖方向约束

```
Surfaces (cli / tui / server)
        ↓
     runtime
        ↓
 session · tools · hooks · workspace · provider · config
        ↓  只依赖类型
     protocol   ← 本模块（无出边到 agent 域）
        ↓  可选
   nextpas.core
```

- protocol **被**几乎所有 L2 agent 模块依赖
- protocol **禁止**反向依赖 runtime / session / tools / hooks / provider / workspace / config / server / cli / tui
- protocol **禁止**实现业务过程；若出现「通用编解码」，评估反哺 `nextpas.core`
- module-registry：`protocol` 允许依赖 L0–L1（core 侧），truth level = source-contract

### 5.2 与 workspace 命令/事件的边界

- **protocol**：规定「必须通过 `WorkspaceCommand` 切换逻辑根」「Event 必须可回放」
- **workspace**：拥有命令变体、cwd、worktree 生命周期与 `WorkspaceEvent` 枚举细节
- **runtime**：只发命令，不直接 libgit2 / chdir（D11 / D15）

## 6. 状态机或「无状态/纯数据」说明

protocol **没有状态机**——它是**无状态、纯数据**的契约层。

```mermaid
stateDiagram-v2
    [*] --> PureData : 类型定义加载
    PureData --> PureData : 上层读写 Message/Event 字段
    note right of PureData
      无 Run / Tick / Dispatch
      无内部可变全局
      无 I/O
    end note
    PureData --> [*] : 进程结束（无协议侧清理）
```

状态与生命周期由邻层持有：

| 状态归属 | 说明 |
|----------|------|
| runtime | Agent 显式状态机（D1）；推进时读写协议字段 |
| session | 历史轨、Budget 计数、Event 队列、绑定 |
| tools | ToolCall 执行中状态；完成后写 `ToolResult` |
| workspace | 逻辑根、worktree、信任与 Apply 进度 |
| ToolCall.status | 唯一「迷你状态」字段，仍由上层推进，协议只枚举合法值 |

**纯数据含义**：

1. 无公开过程 API（对比 cli 的 `RunCli`）
2. 同一组类型值可被序列化、回放、跨进程传递而不改变语义
3. 并发安全由**持有方**（session/runtime）保证；协议类型本身不内置锁
4. 「压缩历史」「耗尽预算」「权限拒绝」都是上层动作 + 协议字段形状，不是 protocol 内部转移

## 7. 不变量

### 7.1 结构与交互

1. **纯数据**：协议必须是纯数据结构，无业务逻辑、无 I/O、无状态机
2. **唯一通道**：任何层都只能通过 `Message` / `Event` / `WorkspaceCommand` 交互
3. **依赖朝内**：protocol 不依赖 code888 上层；上层不得绕过协议私自定义平行消息格式作为主路径

### 7.2 历史与 Meta

4. **历史追加为主**：会话历史以追加 `Message` 为主路径
5. **压缩是 Meta**：压缩/摘要是显式 `PermissionClass.Meta` 动作，禁止静默无审计改写
6. **Event 可回放**：Event 必须包含时间戳和来源，用于回放和诊断（D7）

### 7.3 工具与权限

7. **Tool 必声明 class**：每个 `ToolSpec` 必须声明 `PermissionClass`
8. **裁决不看工具名**：Runtime / permission 裁决时只读 `PermissionClass`，不按工具名特判主路径
9. **并行策略（D6）**：Read（及 Pure）可并行；Write / Exec / Net / Meta 策略串行
10. **ToolCall 状态单向**：`pending → executing → completed`；结果以 `ToolResult` 回填

### 7.4 工作区与错误

11. **逻辑根经命令**：逻辑根切换必须经过 `WorkspaceCommand`；Agent 绝不直接 chdir（D15）
12. **取消分离（D16）**：Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent（事件/命令语义须可区分）
13. **阶段化错误**：`ToolResult.error` 必须包含错误阶段（`Inferring` / `Authorizing` / `Executing`）
14. **Workspace 失败可恢复**：`WorkspaceOpFailed` 必须包含操作名和恢复建议

### 7.5 兼容与演进

15. **向后兼容**：任何协议改动必须保持向后兼容；新增字段/枚举须评估上层 match
16. **改动前读契约**：任何改动前必须先读 `CONTRACT.md`
17. **反哺机制**：通用能力（JSON 工具、编解码）若在 `nextpas.core` 更合适，必须反哺；protocol 只保留 agent 语义
18. **Parts 主流对齐（D5）**：至少支持 text / thinking / tool_use / tool_result / image 语义族

## 8. 相关文档

| 文档 | 用途 |
|------|------|
| [README.md](README.md) | 导航：职责、概念、入口、用法、边界 |
| [CONTRACT.md](CONTRACT.md) | 公开类型、不变量、错误契约 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测矩阵与 CONTRACT/ARCHITECTURE 覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | 五平面、D5–D7、D15–D16 |
| [../module-registry.md](../module-registry.md) | L2、允许 L0–L1、source-contract |
| [../architecture/overview.md](../architecture/overview.md) | 系统总图 |

---

本文件作为 protocol 层架构文档。后续所有模块契约都必须与此对齐。
