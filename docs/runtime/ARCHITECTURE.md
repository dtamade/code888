# runtime ARCHITECTURE.md

> code888/runtime — 运行时状态机架构总览（Phase 0）

## 1. 模块位置

```
用户 (终端 / TUI / VSCode 插件 / headless)
    ↓ argv / UI 事件 / LSP
Surfaces (cli / tui / server)
    ↓ RunTurn / Cancel / GetState
┌─────────────────────────────────────────┐
│  ★ runtime（Agent 状态机）← 本模块      │
│                                         │
│  AgentState FSM · Turn 调度 · 命令发射   │
└─────────────────────────────────────────┘
    ↓
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec)
```

runtime 位于五平面中的第2层（Runtime），是 agent 的**状态机心脏**。它接收 Surface 层命令，驱动一轮 turn 的完整生命周期，发出 WorkspaceCommand 与 Workspace 层交互，调 Provider / Tools / Permission 执行语义能力，不直接操作文件系统或 git。

**核心原则**：只做状态推进和命令分发，不包含任何业务逻辑（D1）。

## 2. 核心职责

| 职责 | 说明 |
|------|------|
| 状态机推进 | 按 AgentState 顺序推进 Turn 生命周期 |
| Provider 调度 | 在 Inferring 阶段调 `ChatCompletion` 接收流式 Part |
| 工具裁决 | 在 ToolPending 阶段解析 tool_use，交 Permission 裁决 |
| Tools 执行 | 在 Executing 阶段委托 Tools 执行语义能力 |
| Workspace 交互 | 仅发 WorkspaceCommand，不直接 chdir 或操作 git |
| GetState | 返回只读 SessionSnapshot 用于 TUI / UI 渲染 |
| Cancel | 标记 Cancelled，释放 in-flight 资源 |

**禁止**：直接读写文件系统、直接操作 git、直接管理 worktree、直接管理 session 持久化、直接调用 tools 执行。

## 3. 核心类型

```pascal
type AgentState = enum {
  Idle
  Preparing
  Inferring
  ToolPending
  Authorizing
  Executing
  Observing
  Completing
  Cancelled
  Failed
  PausedWorkspace     // 因 Workspace 突变而暂停
}
```

### 3.1 Turn 生命周期

```text
Idle → Preparing → Inferring → ToolPending → Authorizing → Executing → Observing → (Completing → Idle | Inferring)
```

图式（含失败/取消/重推理分支；`PausedWorkspace` 为 Workspace 突变暂停，可恢复 Idle/Inferring）：

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Preparing: RunTurn*
    Preparing --> Inferring
    Inferring --> ToolPending: 有 tool_use
    Inferring --> Completing: 无 tool_use
    ToolPending --> Authorizing: 逐个 tool_call 裁决
    Authorizing --> Executing: 通过/审批
    Executing --> Observing: 本轮全部完成
    Observing --> Inferring: 剩余 tool_calls（re-infer）
    Observing --> Completing: 无剩余
    Inferring --> Failed: provider/折叠错误
    Inferring --> Cancelled: Cancel
    Executing --> Cancelled: Cancel
    Completing --> Idle
    Failed --> Idle: 下一 RunTurn（合法起点）
    Cancelled --> Idle: 下一 RunTurn（合法起点）
    Idle --> PausedWorkspace: Workspace 突变
    PausedWorkspace --> Idle: 恢复
```

### 3.2 WorkspaceCommand

Runtime 发给 Workspace 的唯一命令接口：

```pascal
type WorkspaceCommand = record
  op : WorktreeOp          // Attach / Detach / Create / Apply / ...
  name : string            // worktree 名称
  ref : string             // git ref
  materializer : string    // materializer 标识
  apply_mode : ApplyMode   // L1 / L2 / L3
end;
```

## 4. 数据流

```mermaid
flowchart TD
    subgraph Surfaces["Surfaces 层"]
        CLI[cli]
        TUI[tui]
        SERVER[server]
    end

    subgraph Runtime["runtime 状态机"]
        FSM[AgentState FSM]
        Turn[Turn 调度]
        Provider[Provider ChatCompletion]
        Tools[Tools 执行]
        Permission[Permission 裁决]
        Workspace[Workspace Command]
    end

    subgraph Lower["下层"]
        PROTO[protocol Message / Part]
        SESS[session 状态容器]
        WS[workspace 工作树域]
    end

    CLI -->|RunTurn / Cancel / GetState| FSM
    TUI -->|RunTurn / Cancel / GetState| FSM
    SERVER -->|RunTurn / Cancel / GetState| FSM

    FSM -->|RunTurn| Turn
    Turn -->|Prepare| Preparing
    Preparing -->|Inferring| Inferring
    Inferring -->|ToolUse| ToolPending
    ToolPending -->|Authorize| Authorizing
    Authorizing -->|Execute| Executing
    Executing -->|ToolResult| Observing
    Observing -->|Complete| Completing
    Completing -->|Idle| Idle

    Turn -->|Provider| Provider
    Turn -->|Tools| Tools
    Turn -->|Permission| Permission
    Turn -->|WorkspaceCommand| Workspace

    Provider -->|TStream| Protocol
    Tools -->|ToolResult| Protocol
    Permission -->|PermissionDecision| Protocol
    Workspace -->|WorkspaceCommand| WS

    Protocol -->|Message / Part / Event| SESS
    Protocol -->|ToolSpec| Tools
```

### 4.1 Turn 主路径时序

```mermaid
sequenceDiagram
    participant Surface as cli / tui / server
    participant Runtime as runtime
    participant Session as Session
    participant Provider as provider
    participant Tools as tools
    participant Permission as permission
    participant Workspace as workspace

    Surface->>Runtime: RunTurn(userMessage)
    Runtime->>Session: AppendMessage + Prepare
    Session-->>Runtime: OK
    Runtime->>Provider: ChatCompletion
    Provider-->>Runtime: TStream (chunk)
    Runtime->>Session: AppendMessage + Observing
    Runtime->>Session: GetState()
    Runtime->>Surface: RenderSnapshot(snapshot)

    alt 工具调用
        Runtime->>Tools: ExecuteTool(spec)
        Tools->>Permission: Judge(ToolSpec.class)
        Permission-->>Tools: allow / deny
        Tools-->>Runtime: ToolResult
        Runtime->>Session: AppendMessage + Observing
    end

    alt Workspace 突变
        Runtime->>Workspace: WorkspaceCommand
        Workspace-->>Runtime: WorkspaceEvent
        Runtime->>Session: AppendMessage + PausedWorkspace
    end
```

## 5. 邻模块交界

| 邻模块 | 方向 | 协议 / 交互 | 说明 |
|--------|------|-------------|------|
| `session` | → 调用 | `AppendMessage` / `GetState` | runtime 推进 session 状态 |
| `session` | ← 返回 | `SessionSnapshot` | GetState 只读快照 |
| `provider` | → 调用 | `ChatCompletion` | Inferring 阶段流式推理 |
| `tools` | → 调用 | `ExecuteTool` | Executing 阶段语义能力 |
| `permission` | → 调用 | `Judge` | ToolPending 阶段裁决 |
| `workspace` | → 调用 | `WorkspaceCommand` | 发命令，不直接操作 |
| `protocol` | ↓ 依赖 | Message / Part / Event / ToolSpec | 使用协议类型 |
| `cli / tui / server` | ↑ 被调用 | RunTurn / Cancel / GetState | Surface 层入口 |

### 5.1 依赖方向约束

```
Surfaces (cli / tui / server)
    ↓ RunTurn / Cancel / GetState
Runtime  ← 你在这里
    ↓ 发 WorkspaceCommand
    ↓ 调 Provider / Tools / Permission
Session · Hooks · Tools · Workspace · Provider · Config
    ↓
Protocol (Message / Part / Event / ToolSpec)
```

- runtime 依赖见 `module-registry.md` runtime 行（protocol + session + workspace 及经其的 tools/permission/provider 接口 + 已登记 core 门面）；业务语义只经 WorkspaceCommand 与小接口装配，不直写文件 IO、chdir、git
- runtime **被** Surfaces 调用；session 由 runtime 持有/调用（D21），不反向持有 runtime

## 6. 状态机

```mermaid
stateDiagram-v2
    [*] --> Idle : RunTurn / Init

    Idle --> Preparing : 用户意图
    Preparing --> Inferring : 准备完成
    Inferring --> ToolPending : 模型返回 tool_use
    Inferring --> Completing : 完成推理
    ToolPending --> Authorizing : 解析 tool_use
    Authorizing --> Executing : 权限允许
    Executing --> Observing : 工具结果
    Observing --> Inferring : 更多工具调用
    Observing --> Completing : 无更多工具
    Completing --> Idle : Turn 完成

    Idle --> Cancelled : Cancel
    Cancelled --> Idle : 恢复

    Inferring --> PausedWorkspace : Workspace 突变
    PausedWorkspace --> Idle : 恢复
    PausedWorkspace --> Inferring : 恢复后继续
```

- **Idle**：空闲，等待新 turn
- **Preparing**：组装 context、加载 session
- **Inferring**：调 Provider 做流式推理
- **ToolPending**：解析 tool_use，待裁决
- **Authorizing**：交 Permission 判定权限
- **Executing**：委托 Tools 执行语义能力
- **Observing**：收集执行结果，决定下一步
- **Completing**：汇总 turn 结果，通知 Surface
- **Cancelled**：用户取消，释放 in-flight 资源
- **Failed**：不可恢复错误
- **PausedWorkspace**：因 Workspace 突变而暂停（可恢复）

## 6.1 Provider 有界重试（M8 S14）

首次推理与工具后 re-infer 共用 `RequestCompletion`：

1. 调 `ChatCompletion` 并 drain
2. `lecRateLimited` / `lecTransport` 且 `Attempt < maxRetries` → 追加 `session_state` 重试 Event → 按 `RetryAfterMs` 或指数退避（封顶）等待 → 重试
3. `lecContextOverflow` 等非瞬态错误 → 转 `Failed` + Event + 原样抛出
4. 等待经 `nextpas.core.thread` 取消令牌；`Cancel` 打断等待并停止（状态 `Cancelled`）

对照：codex `responses_retry.rs`（借：有界重试 + 服务端延迟优先 + 可观测 + context overflow 排除；拒 transport fallback 下放 runtime）；opencode `session/retry.ts`（借：Retry-After 优先 + 指数退避封顶 + context overflow 排除；拒无限调度与产品化 upsell 动作）；grok `xai-grok-sampler/src/retry.rs`（借：显式重试分类 + 429 低预算；拒 15 次默认与 client rebuild）。

## 6.2 上下文压缩（M8 S15）

`RequestCompletion` 收到 `lecContextOverflow` 且压缩预算剩余：

1. 同一 Provider 摘要调用：`[mrSystem 压缩指令] + 全历史`，无工具（OpenAI `system` role / Anthropic system 块，双协议已支持）
2. 折叠结果提取文本；空摘要或异常 → `Failed` + 原错误抛出
3. 摘要以 `mrSystem` 记录 → `session.Compact(12)` 截断旧历史（尾部窗口保 tool_use/tool_result 配对）
4. 经 `BuildMessages` 重建消息重试原请求；仍溢出且预算用尽 → `Failed`

对照：codex `compact.rs`（借：摘要替换历史 + 有界预算；拒 remote compaction 与 fallback prompt）；opencode `compaction.ts`（借：尾部窗口保留；拒 estimate/prune 分层状态机）；grok（借：压缩触发恢复；拒 prefire 两遍压缩与百分比阈值——错误触发更保守）。

## 6.3 assistant 流观察者（M8 S16）

`RequestCompletion` 经 `DrainCompletionObserved` 拉取：每个 delta 按到达顺序回调 `FStreamObserver`（非 nil 时），同时追加进收集数组，数组仍完整喂 `FoldStreamDeltas`——Fold / 预算 / 重试 / 压缩语义零变化。首次推理、re-infer、压缩摘要三处 LLM 调用全部观察。

对照：codex EventMsg 流（借：delta 实时上送；拒协议事件通道）；opencode stream events（借：流上 tap 不改 fold；拒独立事件 schema 层）；grok sampler events（借：采样期间实时可观测；拒 actor/mailbox 管道）。

## 6.4 死循环检测与步数上限（M8 ③ 预研）

> 对照：opencode DOOM_LOOP + MAX_STEPS_PROMPT（重复 tool+同 input 判定 + 步数上限纯文本收尾）。
> code888 现有状态机合法转移不变（收尾仍走 Cancelled/Failed/Completing），本小节只补「循环编排收尾」的方向契约。

- **DOOM_LOOP 检测**：同一 tool + 同一 input 重复触发达阈值 → 判定死循环；**复用 S10 审批问询**向用户确认（继续 / 终止 / 改指令），不等价于无限重试。
- **max-steps 收尾**：单 turn 推理 + 工具步数超过上限 → 强制**纯文本收尾**（模型输出一条纯文本总结，不再发起新工具调用），落 `turn_finished` 事件。
- **阈值参数**进 config（`runtime.doom_loop_threshold` / `runtime.max_steps`，M9 env 层可覆写，见 env-secrets 契约 `__` 映射）。

## 6.5 并发调度（D37 冻结 + E1/E2 执行接线）

> 策略见 [`../plans/concurrency-scheduling-draft.md`](../plans/concurrency-scheduling-draft.md)。
> Reactor 负责就绪通知，调度器负责准入与排队。状态机合法转移不变。
> `code888.runtime.sched` 为决策单元（纯决策 + 有状态门），不持有执行池；
> 门互斥为叶锁（等待时不持其他锁），成员线程永不重入本门（深度 1）；
> jobs 锁序恒为注册表锁 → 门叶锁（门内不回调注册表），无死锁环。
> 背压组合（D 章 T5 冻结）：同会话 FIFO → 全局/通道门 → turn 有界等位 →
> dispatch/turn 双池（turn 池帽与 TurnCaps 同源）；排队位重启不恢复，
> 调度事件只审计（见 concurrency 草案 §3.2 与 remediation D 章）。
> E-T1 三门口径冻结注记（docs-only，行为零改）：门序恒为会话 FIFO（`TSessionGateTable`）→ 全局/通道门（`TSchedGate`，判定序同路径→全局→通道）→ turn 有界等位（`GTurnWait`，帽取 `TurnCaps.MaxQueued` 活值）→ 执行池（dispatch 短帧池 / turn 长池分离）；全局 `144 = turn 排队 128 + 16 余量`，turn 预留仅注记不改判定序、不做配额隔离；租户键二分——引擎侧 `RelayNormalizeTenant` 统计/审计键 vs 外部真桶键，生产 shed 全落本地聚合键，误读真桶即错，真桶 harness 缺席挂账；有界三副本 `O(n)` 冻结（`TRelayOutbox` 128 / `Unacked` 32 / `audit` 256 / `stats` 64，不抽 Ring）；`coord` 悬空（`CoordAdmit/Start/Finish` 无生产调用，`MaxQueued` 含终态不剪，接线另刀）、presence 全量截帽成本（帽 100/标题 72，大 home `[未验证]`，不建分页）、入站 TLS 缺口（仓内无证据 `[不确定]`，不建 TLS/mDNS，公网禁入站）、D 章注记以代码注释为准（P0-2 出站归属不变）。

## 7. 不变量

### 7.1 状态机

1. **不可跳跃**：正向路径只能顺序推进 `Inferring → ToolPending → Authorizing → Executing`，不可跳跃
2. **Observing 可回环**：Observing 可回环到 Inferring（多轮工具调用）
3. **Completing 转 Idle**：正常 Turn 完成必须转到 Idle
4. **Cancelled ≠ 丢树**：Cancel 后 worktree 仍在，session 仍在
5. **PausedWorkspace 可恢复**：恢复后回到 Idle 或 Inferring

### 7.2 命令分发

6. **只发命令**：Runtime 只发 WorkspaceCommand，不直接操作 workspace
7. **不做 IO**：RunTurn 不得包含任何文件 IO、chdir、git 操作
8. **依赖最小化**：依赖以 `module-registry.md` runtime 行为准（朝内经接口/门面）；RunTurn 不得包含文件 IO、chdir、git 直操作

### 7.3 GetState

9. **只读快照**：GetState 返回的 SessionSnapshot 必须是 immutable 副本
10. **不持有物理路径**：snapshot.root 是逻辑根，不持有 worktree 物理路径

### 7.4 开发约束

11. **改动前读契约**：任何改动前必须先读 `CONTRACT.md`
12. **补丁不跨模块**：只能在现有模块里加字段/方法，绝不跨模块塞逻辑
13. **状态机逻辑集中**：状态机逻辑只在 runtime 模块，不散落到 tools / workspace
14. **turn 宿主能力正交（K2）**：`TTurnRunner` 只持有小接口（预算/审批/工具上下文/钩子/取用/上下文/请求/收尾/团队，`code888.runtime.turn`），`ITurnHost` 为链式聚合别名（兼容冻结）；实现类须在类声明中显式列出全部小接口（FPC QueryInterface 不应答继承祖先）；`ISubagentHost` 推理入口不在链上，经 `ITeamHost.SubHost` 取得

## 8. 相关文档

| 文档 | 用途 |
|------|------|
| [README.md](README.md) | 导航：职责、概念、入口、用法、边界 |
| [CONTRACT.md](CONTRACT.md) | `AgentState`、`RunTurn`/`Cancel`/`GetState`、不变量、错误 |
| [tests/focused-gate.md](tests/focused-gate.md) | 门测矩阵与 CONTRACT/ARCHITECTURE 覆盖对照 |
| [../design-conventions.md](../design-conventions.md) | D1 显式 FSM、D15 逻辑根、D16 Cancel 分离 |
| [../module-registry.md](../module-registry.md) | 允许依赖 protocol + workspace |
| [../protocol/ARCHITECTURE.md](../protocol/ARCHITECTURE.md) | Message / ToolCall / WorkspaceCommand 语义 |
| [../workspace/ARCHITECTURE.md](../workspace/ARCHITECTURE.md) | WorkspaceCommand 消费与事件 |

---

本文件作为 runtime 层架构文档。后续所有模块契约都必须与此对齐。
