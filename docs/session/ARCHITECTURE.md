# session ARCHITECTURE.md

> code888/session — 会话架构总览（Phase 0）

## 1. 模块位置

```
Surfaces (cli / tui / server)
    ↓
Runtime / Tools / Hooks
    ↓ SnapshotOf · RecordMessage · Events · Permissions
★ session：Session · Budget · Snapshot · EventQueue · Compactor
    ↓ 类型              ↓ 绑定
protocol            workspace（逻辑根；不持有物理树）
```

在五平面中，session 属于 **第 3 层** 会话域：消息轨 / Budget / 绑定 / 事件的**唯一可变管理者**。Surface 经 runtime 触达；session **不**直接操作 git 或文件系统。

- **上层**：runtime（主）、tools（权限）、hooks（事件）、tui/server（只读快照）
- **下层**：protocol（类型）、workspace（仅 bind/unbind 与逻辑根）
- **禁止**：绕过 runtime 写消息轨（推荐路径）；session 反向依赖 runtime 实现

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 消息轨维护 | 管理 `Message` 历史；追加为主；压缩是显式 Meta |
| Budget 计数 | token 与工具次数；取消时原子释放 |
| 绑定关系 | Session ↔ worktree 至多一对一；维护逻辑根 |
| 快照接口 | `SnapshotOf()` → immutable `SessionSnapshot` |
| 事件队列 | `EventQueue` 有序事实，供 runtime/hooks |
| 压缩策略 | `Compactor`；保留 Meta 与可审计标记 |
| 权限集合 | 会话级 `Permissions`，供 tools 查询 |

**禁止**：session 直接读写业务文件、直接 git、直接持有/销毁物理 worktree、实现 Provider 调用或工具执行器。

## 3. 核心类型

与 [CONTRACT.md](CONTRACT.md) 一致；此处强调架构角色。

```pascal
type TSession = class              // 实现为 class（与 code888.session.core.pas:111 对齐；早期文档笔误为 record）
  id         : string                      // 会话唯一标识
  messages   : array of Message            // 消息历史（追加为主）
  context    : Context                     // 当前上下文信息
  budget     : Budget                      // 资源计量器
  permissions: Permissions                 // 权限集合
  events     : EventQueue                  // 事件队列
  state      : AgentState                  // 当前 AgentState
  compact    : Compactor                   // 压缩策略入口
end;

type SessionSnapshot = record
  id        : string                       // 会话标识
  messages  : array of Message             // 消息历史（只读副本）
  budget    : Budget                       // 预算快照
  state     : AgentState                   // 当前状态
  root      : Path                         // 逻辑根（不持有物理路径）
end;
```

### 3.1 Budget 子系统

```pascal
type Budget = record
  remainingTokens   : Int64                // 剩余 token 数
  remainingToolCalls: Int64                // 剩余工具调用次数
end;

function IsExhausted(self: Budget): Boolean;
procedure AtomicRelease(self: var Budget); // 取消时原子释放
```

Budget 是 session 内最关键的并发安全组件：扣减原子；`BudgetExhausted` 必须携带当前剩余量。

### 3.2 类型角色一览

| 类型 | 架构角色 | 主要消费者 |
|------|----------|------------|
| `Session` | 可变真相源 | runtime |
| `SessionSnapshot` | 不可变投影 | tui / server / UI |
| `Budget` | 资源上限 | runtime 回合前后 |
| `EventQueue` | 有序事实总线（会话内） | runtime / hooks |
| `Compactor` | Meta 压缩入口 | runtime / 显式用户动作 |
| `Permissions` | 会话权限视图 | tools |

## 4. 数据流

```mermaid
flowchart TD
    subgraph Surfaces["Surfaces 层"]
        CLI[cli]
        TUI[tui]
        HEADLESS[headless / server]
    end

    subgraph System["System 层"]
        RT[runtime 状态机]
        TL[tools 工具执行]
        HK[hooks 扩展点]
    end

    subgraph Session["session 会话域"]
        S[Session 状态容器]
        BUDGET[Budget 资源计量]
        SNAP[SessionSnapshot 只读快照]
        EQ[EventQueue 事件队列]
        COMP[Compactor 压缩策略]
        PERM[Permissions 权限集合]
    end

    subgraph Lower["下层"]
        PROTO[protocol 类型层]
        WS[workspace 工作树域]
    end

    CLI -->|SnapshotOf / 命令| RT
    TUI -->|SnapshotOf / 命令| RT
    HEADLESS -->|SnapshotOf / 命令| RT

    RT -->|SnapshotOf| SNAP
    RT -->|RunTurn / RecordMessage| S
    RT -->|CheckBudget| BUDGET
    RT -->|ReadEvent| EQ

    TL -->|ToolEvent| EQ
    TL -->|QueryPermission| PERM
    HK -->|HookEvent| EQ

    S -->|Message / Part| PROTO
    BUDGET -->|BudgetExhausted| RT
    COMP -->|CompactMeta| S
    S -->|BindWorktree| WS
    SNAP -->|Snapshot| TUI
```

持久化数据流（D19：权威 = `events.jsonl`；`$CODE888_HOME/sessions/<workspace-key>/<id>/`）：

```mermaid
flowchart LR
    subgraph MEM["内存"]
        S["TSession 状态容器"]
        Q["事件队列"]
    end
    subgraph DISK["磁盘（$CODE888_HOME/sessions/<workspace-key>/<id>/）"]
        EV["events.jsonl（权威，一行一 Event）"]
        META["meta.json"]
    end
    CP["Compact（折叠链）"]
    SNAP["TSessionSnapshot（不可变深快照）"]

    S -->|RecordMessage / 状态事件| Q
    Q -->|追加追写| EV
    EV -->|LoadSession 读取| S
    EV -->|CountEventLinesOnDisk / DiskHasMoreEvents（跨连接 reload 判定）| S
    EV -->|长度超阈值 → 折叠| CP
    CP -->|CompactMeta| META
    META -->|载入 title / 计数对齐| S
    S --> SNAP
    EV -.->|ListSessions / FindRecent 扫描| SNAP
```

### 4.1 一次 Turn 的完整数据流

```mermaid
sequenceDiagram
    participant Surface as cli / tui / server
    participant Runtime as runtime
    participant Session as Session
    participant Budget as Budget
    participant EventQ as EventQueue
    participant Provider as provider
    participant Tools as tools
    participant Workspace as workspace

    Surface->>Runtime: RunTurn(userMessage)
    Runtime->>Session: RecordMessage(userMessage)
    Session->>EventQ: Enqueue(MessageAppended)
    Runtime->>Budget: CheckAndReserve(tokens)
    Budget-->>Runtime: OK / BudgetExhausted
    Runtime->>Provider: ChatCompletion(messages, tools)
    Provider-->>Runtime: TStream (逐 chunk)
    Runtime->>Session: RecordMessage(assistantMessage)
    Runtime->>Session: SnapshotOf()
    Session-->>Runtime: SessionSnapshot
    Runtime->>Surface: RenderSnapshot / 推送

    opt 工具调用
        Runtime->>Tools: ExecuteTool(spec)
        Tools->>Workspace: permission.Judge
        Workspace-->>Tools: allow / deny
        Tools-->>Runtime: ToolResult
        Runtime->>Session: RecordMessage(toolResult)
        Runtime->>Budget: DeductToolCall()
    end
```

### 4.2 快照获取流程

```mermaid
flowchart LR
    A[任意上层] -->|SnapshotOf| B[Session]
    B -->|复制当前状态| C[SessionSnapshot]
    C -->|immutable| D[返回给调用方]
```

`SnapshotOf()` 创建快照副本；调用方与 Session 后续修改隔离。

### 4.3 绑定与逻辑根

`BindWorktree(id)` → workspace 确认 → 写入逻辑根供 Snapshot；**不**取得物理树所有权。`UnbindWorktree` 可进入 Suspended，再 Bind 恢复 Active。

## 5. 邻模块交界

### 5.1 上层接口（runtime / tools / hooks → session）

| 调用方 | 接口 | 方向 | 说明 |
|--------|------|------|------|
| runtime | `SnapshotOf()`（runtime 侧旧名 `GetState()`；session 域唯一入口） | → session | 只读 `SessionSnapshot` |
| runtime | `RunTurn()` 协作 | → session | 追加消息、消耗 Budget、触发压缩 |
| runtime | `RecordMessage(msg, source)`（= `AppendMessage(msg)` + `message_appended` 事件；非别名） | → session | 消息轨追加 |
| runtime | `AppendEvent(ev)` + `GetEvent()`（历史别名 `EventQueue Enqueue/Read`） | → session | 写事件 / 读事件驱动 FSM |
| tools | `Permissions.Query()` | → session | 执行前权限视图 |
| hooks | `EventQueue.Enqueue()` | → session | 写入钩子相关事实 |

### 5.2 下层接口（session → protocol / workspace）

| 调用方 | 接口 | 方向 | 说明 |
|--------|------|------|------|
| session | `Message` / `Part` | → protocol | 消息轨类型 |
| session | `Event` | → protocol | 事件形状 |
| session | `ToolSpec` 引用 | → protocol | 规格类型引用 |
| session | `BindWorktree(id)` | → workspace | 绑定并取逻辑根 |
| session | `UnbindWorktree()` | → workspace | 解绑 |

### 5.3 侧向接口（session ↔ tui / server）

| 调用方 | 接口 | 方向 | 说明 |
|--------|------|------|------|
| tui | `SnapshotOf()`（runtime 侧旧名 `GetState()`；session 域唯一入口） | ← session | 只读渲染 |
| tui | `RenderSnapshot` | → tui | 在 tui 模块内完成 |
| server | 经 runtime 快照/事件 | ← | 推 LSP 通知；不直写 session |

### 5.4 依赖方向约束

```
runtime ──(SnapshotOf / RunTurn)──→ session ──(类型)──→ protocol
                                                    ──(bind)──→ workspace
tools ──(PermissionQuery)──→ session
hooks ──(AppendEvent)──→ session
tui / server ──(SnapshotOf 只读)──→ session
```

- session **只依赖** protocol（类型）与 workspace（绑定）
- session **被** runtime / tools / hooks / tui 调用
- session **禁止**反向依赖 runtime / cli / tui / provider 的实现 unit

## 6. 状态机（Session 生命周期）

session 拥有**会话生命周期状态**（与 runtime 的 `AgentState` 协同但不等同）：

```mermaid
stateDiagram-v2
    [*] --> Idle : Create(id)

    Idle --> Active : 首条消息追加
    Active --> Active : 追加消息 / 工具结果入轨
    Active --> Compacting : 显式 Compact
    Compacting --> Active : 压缩完成，保留 Meta
    Active --> BudgetExhausted : Budget 耗尽
    BudgetExhausted --> Active : 重置 / 补充预算
    Active --> Suspended : worktree 解绑
    Suspended --> Active : 重新绑定
    Active --> Terminated : 显式结束 / 策略超时
    Terminated --> [*]
```

| 状态 | 含义 |
|------|------|
| Idle | 已创建，尚无消息 |
| Active | 可追加、可耗 Budget、可工具结果入轨 |
| Compacting | 压缩中，消息轨短暂冻结写入 |
| BudgetExhausted | 资源耗尽，需补充或结束 |
| Suspended | 解绑 worktree，暂停活跃绑定 |
| Terminated | 结束；快照仍可读，拒绝新业务追加 |

**与 runtime `AgentState` 的关系**：

- `AgentState`（Idle/Inferring/ToolPending/…）描述**回合内**推理与工具阶段
- 本生命周期描述**会话级**容器是否可写、是否绑定、是否耗尽
- 两者经 runtime 协同；session 不替代 runtime FSM（D1）

**有状态要点**：Session 是有状态模块；`SessionSnapshot` 投影无状态（不可变值对象语义）。

## 7. 不变量

### 7.1 消息轨

1. **历史追加为主** — 只追加不原地改写；压缩为显式 Meta，标记而非无审计物理抹除
2. **压缩需显式触发** — 不自动压缩；经 `Compactor.Compact()` 或等价显式 API
3. **压缩保留 Meta** — `CompactMeta` 记录范围与摘要，保证可审计

### 7.2 绑定关系

4. **一对一绑定** — 至多一个 active worktree
5. **不持有物理树** — 只维护绑定与逻辑根；生命周期归 workspace
6. **可解绑可恢复** — Unbind → Suspended；再 Bind → Active

### 7.3 快照

7. **快照 immutable** — `SnapshotOf()` 与后续 Session 变更隔离
8. **快照不含物理路径** — `root` 为逻辑根，避免陈旧物理路径泄漏

### 7.4 Budget

9. **原子扣减** — token/工具计数并发下不出现部分更新
10. **取消时原子释放** — 不泄漏预留
11. **BudgetExhausted 携带剩余量** — 含 remainingTokens 与 remainingToolCalls

### 7.5 事件队列

12. **事件不携带业务逻辑** — 只含事实
13. **事件有序** — FIFO，不丢不重排

### 7.6 错误与开发

14. **SessionOpFailed 含恢复建议** — 与 CONTRACT 错误契约一致
15. **改动前读 CONTRACT**
16. **补丁不跨模块**
17. **反哺约束** — 通用能力评估 `nextpas.core`
18. **Cancel Agent ≠ 丢树**（D16）— 会话取消路径不暗示 RemoveWorktree
19. **持久化 D19** — `$CODE888_HOME/sessions/<workspace-key>/<session-id>/`；权威 `events.jsonl`；分桶=逻辑根

## 8. 持久化与业界对照（D19）

### 8.1 数据流（resume）

```text
LoadSession(workspaceKey, id)
  → 读 meta.json
  → 按行重放 events.jsonl → 重建 Session（messages 可派生）
  → 读 bindings.json → 与 workspace 绑定校验（不 chdir）
  → SnapshotOf() 只读快照供 TUI
```

```text
Turn 进行中
  → runtime 推进 → session.AppendEvent
  → append events.jsonl
  → 周期性/结束时 SaveMeta
```

### 8.2 对照结论

| 维度 | 参考 | code888 |
|------|------|---------|
| 家目录 | grok/codex 各用私有 dotdir | `~/.code888` + `CODE888_HOME` |
| 分桶 | grok=cwd；codex=日期 | **逻辑根 workspace-key**（D15） |
| 目录 | grok=每会话目录 | **采用** |
| 权威流 | grok=updates；codex=rollout 混合 | **`events.jsonl` = protocol Event**（D7） |
| 单文件 rollout | codex | **不采用**为唯一形态；附属状态需要目录 |

### 8.2.1 五维对照（2026-08-14 登记 · 供后续 Phase 直接援引）

| 维度 | codex | opencode | grok-build | code888 取舍 |
|------|-------|----------|------------|--------------|
| 分支 / fork | thread fork（分支线程树） | session 派生 | — | **已落地（刀 18）**：fork 分支点 = `message_appended` 事件 payload 的 `message.id`（§6.2/§6.5 落定）；`ForkSession` 物理复制父 events 到分支点（含）为新会话 + meta `parent_session_id` 溯源；server `session/load` 加 `beforeMessageId` 接线（响应 `{id,parent}`）；codex/opencode 无等价先例，语义自定 |
| rewind / revert | — | rewind 恢复（多域 checkpoint） | undo 恢复 | **后移**：rewind checkpoint（`prompt_index` 多域）同依赖 M8 runtime |
| 恢复元数据 | rollout 元数据 | session 元数据（parent/session 类型） | 会话 meta | **借鉴（已登记 §6.2）**：parent_session_id / session_kind / sandbox_profile / worktree_label / agent_name——**若实现须可派生或可丢弃**，不改单一真源 |
| with-cursor 事件回放 | — | cursor 回放（增量追尾） | — | **预研**：`LoadEventsSince(afterSeq)` / `ApplyEventsSince` 增量重放（§6.3 后移候选），供多连接追尾与 resume 用量回放复用 |
| resume 用量回放 | rollout 会话用量 | 事件谱含 Usage | 会话用量 | **已领先**：Usage 在 protocol Event 内（`HasUsage`），resume 天然回放；三家无等价单一真源 |

---

### 8.3 相关文档

- [CONTRACT.md](CONTRACT.md) §6  
- [../reference-codebases.md](../reference-codebases.md) §3.1  
- [../design-conventions.md](../design-conventions.md) D19  

---

本文件作为 session 层架构文档。后续所有模块契约都必须与此对齐。
