# runtime CONTRACT.md

> code888/runtime — Agent 状态机契约（Phase 0）  
> 决策 **D1 / D15 / D16 / D19 / D21**；交界 session 见 [`../session/CONTRACT.md`](../session/CONTRACT.md)。

## 1. 模块职责

状态机是整个 agent 的「心脏」：推进 `AgentState`、调 Provider / Tools / Permission、发 `WorkspaceCommand`、通过 **其持有的 Session** 追加 Event / 提供快照。

**不做**：文件 IO 细节（经 session 持久化 API）、chdir、git、密钥存储、LSP 帧解析。

## 2. 公开状态

```pascal
type AgentState = (
  Idle,
  Preparing,
  Inferring,
  ToolPending,
  Authorizing,
  Executing,
  Observing,
  Completing,
  Cancelled,
  Failed,
  PausedWorkspace     // 因 Workspace 突变而暂停
);
```

## 3. 核心函数契约（D21）

```pascal
// —— 会话绑定（D21：Runtime 持有当前 Session）——
procedure BindSession(session: Session);
  // Surface / 启动路径在 Create 或 LoadSession 之后调用一次（或切换会话时）
  // 之后 RunTurn/Cancel/GetState 均作用于该 Session
function CurrentSessionId: string;

// —— Turn 入口（二者等价：内部都归一成 user Message）——
procedure RunTurnText(const userText: string);
procedure RunTurnMessage(const userMessage: Message);
  // 1) 构造/校验 user Message（role=user）
  // 2) session.AppendEvent(message_appended)（及内存轨更新）
  // 3) Idle→Preparing→… 推进状态机
  // 4) 调 Provider/Tools/Permission；只发 WorkspaceCommand
  // 不做：直接 fs/git/chdir；不删会话目录

// —— M8 S11/S12：Turn 级预算（转发 session.InitBudget）——
procedure SetBudgetLimits(tokensLimit, toolsLimit: Int64);
  // 语义：每轮推理后扣加权 tokens（见下）；每轮工具执行后扣工具调用数。
  // 预算耗尽（不足扣减被拒 / 已用尽）→ 停止本轮后续推理与工具执行。
  // 不限=0。
  // M8 ②（已落地 2026-08-14）：加权记价 = output×4 + input×1
  //   （取本推理末 message_end delta 的 Usage；无 usage 扣 0）；
  //   SetBudgetWarnThreshold(threshold)（0=关，默认）：
  //   扣减成功后加权 remaining ≤ threshold → 发 budget_warning 事件
  //   （前置 budget_exhausted；每 turn 至多一次），不中断本轮；
  //   耗尽仍硬断（EBudgetExhausted → FBudgetHit）。
  //   config 键：agent.budget_warn_threshold。
  //   权重覆盖：预留「provider Usage 字段覆盖」语义（TTokenUsage 尚无权重字段，
  //   协议层扩展时启用——见 reference-codebases §3.8 对照表）。

// —— M8 S14：Provider 有界重试——
procedure SetProviderRetryPolicy(maxRetries: Integer;
  initialDelayMs: Int64 = 2000; maxDelayMs: Int64 = 30000);
  // 只重试 lecRateLimited / lecTransport；其余错误直接 Failed+抛出。
  // 延迟 RetryAfterMs 优先；否则指数退避封顶。等待可被 Cancel 打断。
  // maxRetries=0 禁用重试。

// —— M8 S15：上下文压缩——
procedure SetCompactionBudget(max: Integer);
  // lecContextOverflow → 摘要压缩（mrSystem + Compact(12)）后重试。
  // 预算内最多压缩 max 次；0=禁用。摘要失败按原溢出错误 Failed。

// —— M8 S16：assistant 流观察者——
procedure SetAssistantStreamCallback(cb: TAssistantStreamCallback);
  // 每次推理（含 re-infer 与压缩摘要）的每个 delta 按序回调。
  // nil=关闭；不改变 Fold 语义。

procedure Cancel;
  // 1) 标记 AgentState=Cancelled（或经合法转移进入）
  // 2) 协作停止 in-flight Provider/Tools
  // 3) session.AppendEvent（如 session_state / turn_cancelled）
  // 4) SaveMeta（或等价刷盘）
  // 不做：RemoveWorktree；不做删除 $CODE888_HOME/sessions/... 目录
  // 不做：自动 Apply

function GetState: SessionSnapshot;
  // 返回 **不可变深快照**（与活 Session 隔离）
  // 供 TUI/UI；禁止调用方通过快照写回 Session
```

`RunTurn` 无参形式若保留，等价于「对已入队的用户输入跑一轮」；**推荐**显式 `RunTurnText` / `RunTurnMessage`。

### 3.1 输入队列 / steer（M8 ① 预研契约）

> 对照：opencode 事件溯源 steer/queue（turn 中可注入新指令）、codex InputQueue / RolloutBudget。
> code888 现状：同步单 turn（错误/取消半边已领先，M8 S11-S16 门测全绿）——本小节补「循环编排半边」的方向契约，**不推翻现有同步语义**。

- `RunTurn*` 由「同步单 turn」扩展为 **admit → promote 双阶段**：
  - **admit**：用户输入进入队列（事件轨持久，进程重启可恢复）；此时**未对模型可见**。
  - **promote**：轮到该输入成为「当前 turn 输入」，才构造 user Message 并对模型可见。
  - `RunTurnText/Message` 语义 = admit + promote 队首（队列为空时等价原「立即跑」）；显式 `AdmitTurnText/Message` 只入队，`RunNextQueued` 逐条 promote（FIFO，队首跑完才 pop）。
- **steer**：turn 进行中可 accept 新 steer 输入（并入当前 turn 上下文，或排队下一轮——由 steer 目标指定）；**promote 后才模型可见**。
- **事件轨持久**：admit / promote / steer 均落 session 事件轨（`user_message_queued` / `user_message_promoted` 等；protocol Event 扩类须先改 protocol CONTRACT）。
- **取消/错误语义**：沿用 §6；**队列中未 promote 的输入随 Cancel 保留**（对照 opencode/grok-build 择优：保留供下次 RunTurn* 消费；`RestoreQueuedInputs` 从事件轨重建队列，恢复锚点 = queued 中未被 promoted 引用的项）。
- **本刀不实现**：优先级/抢占调度、跨会话队列（均列 M8 后移候选，须另行对照后显式修订）。

> **Wave 2 刀 5 落地（D31 实现，2026-09-12）**：`code888.runtime.steer`
> （`TSteerBox` 锁守卫有界 FIFO cap 8，满丢最旧 + `DroppedCount` 可观测；
> `TSteerTarget = stCurrent/stNext`）+ `TRuntime.SteerTurnText` / `SteerBox` +
> `TRuntimeCluster.SteerText/SteerBox` + `ITurnHost.DrainSteer`
>（`TRuntimeTurnHost` 经 `THostShared.Steer` 取用）+ turn 轮次边界取用重推理
>（陈旧 ToolCalls 跳过，重定向语义）+ protocol `EK_USER_MESSAGE_STEERED`
>（稳定集；提交即落审计事件，消息本体取用时 `RecordMessage` 落盘，无二次事件）。
> 语义：提交即落 steered 事件（意图 durable）；取消保留未取用；
> 重启（簇重建）丢弃未取用（审计事件保留意图）；空文本拒收
>（`EClusterRuntimeError`）。门测：新 `tests/runtime/test_steer.lpr` 8 用例 +
> protocol 稳定集 +1。对照 codex TurnInputMode（借路由语义，拒 mailbox 跨会话）
> + opencode 保留语义 + grok 取消三态。

## 4. 与 Session 交界（D21）

| 职责 | runtime | session |
|------|---------|---------|
| 持有当前 Session | **是**（Bind 后） | 类型与持久化拥有者 |
| AppendEvent / 落盘 | 调用 session API | 实现 append-only jsonl |
| messages 内存轨 | 经 session 更新 | 可与 Event 重建一致 |
| Create/Load 目录 | 不直接扫盘 | `LoadSession` / 新建 |
| GetState 快照 | 调用并返回 | 提供不可变拷贝语义 |
| Cancel 删树/删盘 | **禁止** | 归档/删除另 API |

**Surface（cli/tui/server）**：只 `BindSession` + `RunTurn*` + `Cancel` + `GetState`；**禁止** Turn 中途直接改 `Session.messages`。

## 5. 不变量

1. 主路径状态推进不能非法跳跃（如 Idle 直接 Executing）；合法表见 ARCHITECTURE  
2. Agent 只看逻辑根；Workspace 拥有 cwd（D15）  
3. Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent（D16）  
4. Cancel Agent ≠ 删除会话目录（D19/D21）  
5. PausedWorkspace 可恢复到 Idle 或 Inferring  
6. Runtime **不** `uses nextpas.core.http`（D18）；只经 `TLLMProvider`  
7. GetState 快照不可变；与后续 Session 变更隔离  
8. 改前读本 CONTRACT  

## 6. 错误契约

- `ToolResult.error` 必须包含阶段（Inferring / Authorizing / Executing）
- `WorkspaceOpFailed` 必须包含恢复建议
- 未 `BindSession` 就 `RunTurn*` → 明确失败（不可静默 nil）
- Provider/工具不可恢复错误 → `Failed` + Event，可携带恢复建议
- **M8 S12**：Provider 异常（`ECore` 子类）→ 状态转 `Failed` + 追加 `session_state(failed)` Event，随后原样抛出
- **M8 S13**：`MaxToolRounds` 步数上限耗尽时，剩余 tool_calls 以 `step limit reached` 错误回填，不再 re-infer
- **M8 S14**：`SetProviderRetryPolicy(maxRetries, initialDelayMs, maxDelayMs)`（默认 2 / 2000 / 30000；0=不重试）
  - 只重试瞬态错误：`lecRateLimited` / `lecTransport`；`lecContextOverflow`、认证、协议坏帧、取消一律不重试（原样走 Failed + 抛出）
  - 延迟：`ELLMError.RetryAfterMs ≥ 0` 优先；否则 `initialDelay * 2^(attempt-1)`，上限 `maxDelayMs`
  - 每次重试追加 `session_state` Event（payload：`state=Inferring, retry_attempt, retry_max, error_code, delay_ms, reason`；经 JsonBuilder 构造，不拼串）
  - 退避等待经 `nextpas.core.thread` 取消令牌；`Cancel` 立即打断等待、不再调用 Provider、状态 `Cancelled`（不落 Failed）
  - 首次推理与工具后 re-infer 共用同一重试路径（`RequestCompletion`），不重复错误处理
- **M8 S15**：`SetCompactionBudget(max)`（默认 1；0=禁用）
  - `lecContextOverflow` 且预算剩余 → 同一 Provider 做摘要（`mrSystem` 压缩指令 + 全历史，无工具），摘要以 `mrSystem` 消息记录，`session.Compact(12)` 截断旧历史，重建消息后重试原请求
  - 摘要失败（Provider 异常 / 空摘要 / fold 失败）→ `Failed` + 原溢出错误抛出
  - 重试仍溢出且预算用尽 → `Failed` + 抛出（有界，不无限循环）
  - 主路径与压缩重试共用 `BuildMessages` 组装，防止两处漂移
- **M8 S16**：`SetAssistantStreamCallback(cb)` — 拉取流时按到达顺序回调每个 `TStreamDelta`（nil=关闭，默认）
  - 覆盖全部 LLM 调用：首次推理、工具后 re-infer、压缩摘要
  - 回调不改变 Fold / 预算 / 重试 / 压缩语义（收集数组仍完整喂 Fold）
- **M8 ③**：`SetDoomLoopThreshold(n)`（默认 0=关）+ max-steps 纯文本收尾
  - **doom-loop 检测**：工具循环内同一 `tool+input`（`MakeApprovalKey`）连续重复达阈值 → 复用 S10 审批问询（`TConfirmCallback('__doom_loop__', reason, ...)`；批准=继续并重置计数 / 拒绝=终止 / 无回调=fail-closed 终止）；终止落 `turn_finished(reason=doom_loop)` 事件，走合法收尾（Completing→Idle）
  - **max-steps 收尾**：`MaxToolRounds` 步数上限（S13）触发时仍回填 `step limit reached` 错误，随后强制纯文本收尾：追加 `mrSystem` 收尾指令 + 一次**无工具**推理输出总结（请求成功但不再执行任何工具），落 `turn_finished(reason=max_steps)` 事件
  - 收尾推理照常扣预算（加权口径）与走 `RequestCompletion`（重试/流观察覆盖）
  - config 键：`runtime.doom_loop_threshold`（`agent.max_rounds`/`runtime.max_steps` 同源为工具步数上限= `SetMaxToolRounds`）
- **M8 ④**：子代理控制面（薄句柄 + 弱注册表）
  - `run_agent` 工具执行时登记 `TSubagentHandle`（**值语义**：id/prompt/state/created·done ts/output/ok——不持 session/provider 引用，会话生命周期累计防循环）
  - `SubagentCount` / `GetSubagent(i)`（值拷贝查询）供 TUI 面板/观测；`ResetSubagents` 重建
  - 状态分离：`ssDone`（Ok）/ `ssFailed`（Ok=False；`SubagentOut` 承载错误文本）/ `ssCancelled`（`SubagentOut = 'run_agent: cancelled'` 精确匹配）
  - 子代理错误文本透传 tool_result（修正 S32 原「错误并入取消」）；三仓对照见 reference-codebases §3.8

## 7. 开发契约

- 补丁只在 runtime 内加字段/方法
- 通用能力反哺 nextpas.core  
- 交界变更同步 session CONTRACT 与 D21  

## 8. 相关文档

| 文档 | 说明 |
|------|------|
| [ARCHITECTURE.md](ARCHITECTURE.md) | FSM 与时序 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | Session / D19 |
| [../protocol/CONTRACT.md](../protocol/CONTRACT.md) | Message / Event / D20 |
| [../provider/CONTRACT.md](../provider/CONTRACT.md) | TLLMProvider / D18 |
| [../design-conventions.md](../design-conventions.md) | D1、D21 |

---

本文件作为 runtime 层稳定契约。
