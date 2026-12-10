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

// —— R927：内容过滤终态——
//   deltas 最后一条 message_end 为 frContentFilter（单源
//   StreamDeltasContentFiltered）→ 主 turn 在记录/执行前抛 ERuntimeError
//   TURN_CONTENT_FILTER_TEXT，状态 Failed；被过滤正文与工具调用均不落会话、
//   不执行。subagent 同判据 → soFoldError（父级拿工具错误，不执行）。
//   压缩摘要同判据：CompactSummarizeOpts 返回 False（不把过滤残文当摘要
//   写回）；CompactFinishWithText 置 Failed + False（不记录残文）。
//   取消优先：CancelPending 时走既有 Cancelled 路径。
// —— R929：长度截断终态（frLength）——
//   text-only（无工具调用）的 frLength 不是正常完成：主 turn 记录部分 assistant
//   （空响应不记录）后置 Failed 并抛 TURN_TRUNCATED_TEXT；带工具调用的 frLength
//   继续工具循环（完整调用可执行，不完整参数走 R925 可重试工具错误）。subagent
//   同判据 → soFoldError。压缩摘要/收尾遇 frLength 一律不可用（不写回半截摘要）。
//   判据单源 StreamDeltasTruncated（最后一条 message_end 的 FinishReason）。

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
- **取消/错误语义**：沿用 §6；**队列中未 promote 的输入随 Cancel 保留**（对照 opencode/grok-build 择优：保留供下次 RunTurn* 消费；`RestoreQueuedInputs` 从事件轨重建队列，恢复锚点 = queued 中未被 promoted 引用的项；R708：queued侧同id去重 + 空载荷跳过，`RebuildQueuedInputs` fail-closed）。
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
>（`EClusterRuntimeError`）。门测：`tests/runtime/test_steer.lpr` **16 用例**
>（刀 5 基线 8：盒 FIFO/满丢最旧/目标串/取用落盘/空拒收/stNext 排队/轮次重定向/
> 取消保留 + K2 小接口/K2.3 有界 parity/窄面 8+5/H-E 许可门/L6 限额覆盖/
> E 沙箱缺省·引擎 OOM 一次·配额覆盖 8 增量）+ protocol 稳定集 +1。对照 codex TurnInputMode（借路由语义，拒 mailbox 跨会话）
> + opencode 保留语义 + grok 取消三态。

### 3.2 子代理团队（Wave 2 刀 6）

> 对照：codex multi_agents（借成员生存期语义）+ grok coordinator（借共享
> 账户记账）；拒跨会话 mailbox（成员只归属本 team，`SendMessage` 越界/
> 空文本/已结束一律 False）。

- **H8（2026-11-26 全仓审查，并发互杀）**：team 池名必须**按实例唯一**。
  类型注释（T3）写的是 `RegisterPool('team:<id>' 或调用方命名)`，实现却硬编码
  `'team:default'` ⇒ 所有并发 team 共享一个池：A 的 `WaitAll` 会等 B 的任务
  （池级语义）；A 结束 `Shutdown` 关掉共享池 ⇒ B 成员永不执行（team member
  missing）；`ReleasePool` 还会删掉另一活 team 的注册条目。现改为
  `'team:' + PtrUInt(Self)`（与 turn 的 `turn:wave:` 同形，零全局状态），并新增
  只读 `PoolName` 供门测断言。门：`TestTeamsDoNotShareOnePool`（两并发 team ⇒
  注册表池数 +2；**红门实测 +1**）；既有 Q-T2 与 destroy-releases 两门原断言
  硬编码名，已改为按 `Team.PoolName` 断言（契约变更，非放宽）。

- **H7（2026-11-26 全仓审查，真实 provider 必失败）**：子代理工具循环必须把
  **assistant 回合写回子上下文**。旧实现只追加 `mrTool` 消息，从不追加产生
  `tool_use` 的 assistant 回合（全文 `Role := mrAssistant` 出现 0 次）⇒ 第二轮
  请求里只有「带 `tool_call_id` 的 tool 消息」而无与之配对的 assistant
  `tool_calls`，[OI]/Anthropic 兼容接口直接 400。fake 宿主不校验消息配对，
  故既有门测掩盖了它。修法：`AppendAssistantTurn` 幂等回填（同一消息 Id 已在
  末尾则跳过，覆盖 mailbox 重推理轮），三处 `CollectToolUses` 前统一调用。
  门：`TestSubagentSecondRoundHasAssistantTurn`（`fmAlwaysTool` 跑两轮，断言
  第 3 次推理收到的序列里**存在带 tool_use 的 assistant 消息且位于 tool 消息
  之前**；红门实测该断言失败）。负控把 helper 改 no-op 即精确红。
  > 实现踩坑：implementation 段内的过程前置声明必须显式写 `forward`，
  > 否则 FPC 在后续 class 方法处报「constructors must be methods」的误导错误。

- **输入键**（`run_agent` JSON，validator 只校验已知键、附加键直通，故
  schema 文面暂不声明——tools 模块触碰留待刀 15 一并补齐）：
  `fork_turns`（`none` 默认/非法回落 | `all` | `recent:N`，N 上限
  `kForkMaxMsgs = 50`）+ `max_rounds`（>0 生效，否则宿主默认）。
  解析与种子装配为纯函数（`ParseForkTurns` / `BuildSubagentSeedMessages`；
  继承前缀重编 `sactx` 序号 id 防碰撞，末尾 prompt 恒为 `sa0`）。
- **`RunSubagentOpts`**：`RunSubagentText` = 默认 opts 薄包装（行为逐行一致）。
  `Parent` 为 fork 源快照（调用期引用、运行内只读）；`Mailbox` 轮次边界
  取用并重推理（陈旧调用跳过，与刀 5 同重定向语义）；`Cancel` 为成员级
  interrupt（与宿主取消或关系；退避后补轮询截停，不再补一次推理）；
  `AllowConfirm = False` 时 `NeedConfirm` 直接决断拒绝（worker 线程永不弹
  确认，fail-closed）。预算继承 = 共享账户实扣 + `max_rounds` 单成员轮次帽。
  预算耗尽文面恒为 `run_agent: budget exhausted`（叶常量
  `kSubagentBudgetExhausted` 单源：预算门裸文腿 + 推理异常后缀腿同词消费，
  门测 phase1 全串钉住，P2-94）。
  确认缺席文面恒为 `team: confirm unavailable in parallel run`（叶常量
  `kTeamConfirmUnavailable` 单源：直接决断腿 error + 成员宿主 `ConfirmAsk`
  反馈腿同词消费；成员恒 `AllowConfirm = False` 故反馈腿为防御性不可达，
  与直接决断腿同环，门测 team 直接腿全串钉住，P2-93）。
  内部异常文面恒为 `run_agent: internal: <msg>`（叶常量 `kSubagentInternal`
  单源 + 纯函数 `SubagentInternalText`：ECore 非预算腿 + ENextPasError 腿
  同词消费，门测 team 纯面直测钉住，P2-95）。
  工具假返文面恒为 `tool returned false`（叶常量 `kSubagentToolReturnedFalse`
  单源 + 纯函数 `SubagentToolReturnedFalseText`：turn 主路腿 + subagent
  嵌套腿同词消费（turn 经既有 subagent 边，零新依赖边），门测 team 纯面
  直测钉住，P2-96）。
  输入校验文面恒为 `run_agent: invalid input json` / `run_agent: missing prompt`
  （叶常量 `kSubagentInvalidInputJson` / `kSubagentMissingPrompt` 单源 +
  纯函数 `SubagentInvalidInputJsonText` / `SubagentMissingPromptText`：
  `RunSubagentOpts` 解析段双腿同词消费，门测 team 纯面字面双钉住 +
  真路双腿等值双断言钉住，P2-97）。
  韧性异常文面恒为 `run_agent: aborted: <msg>` / `run_agent: context overflow: <msg>`
  （叶常量 `kSubagentAborted` / `kSubagentContextOverflow` 单源 +
  纯函数 `SubagentAbortedText` / `SubagentContextOverflowText`：
  `SubagentResilient` except 块 EAbort 非取消腿 + ELLMError 溢出腿同词消费，
  门测 team 纯面直测钉住，P2-98）。
  裸前缀拼串恒为 `run_agent: <msg>`（叶常量 `kSubagentPrefix` 单源 +
  纯函数 `SubagentPrefixText`：韧性 except 块 ELLMError 非重试腿 +
  流中断重试耗尽腿 + 三处 soFoldError 腿同词消费，门测 team 纯面直测钉住，P2-99）。
  确认理由恒为 `permission policy requires confirmation` /
  `tool capability requires confirmation`（seeds `SubagentConfirmReason`
  单源：turn `PrepareToolCall` 确认分支改单调同值消费（与 seeds 纯函数
  同极性；turn 接口段既有 subagent 边，零新依赖边），门测 phase1 许可腿
  改既有 subagent 边全串等值钉住，P2-100）。
  未知工具前缀恒为 `unknown tool: <name>`（叶常量 `kSubagentUnknownToolPrefix`
  单源 + 纯函数 `SubagentUnknownToolText`：turn 缺席腿 + subagent 缺席腿
  同词消费（turn 经接口段既有 subagent 边，零新依赖边），门测 team 纯面
  直测钉住，P2-101）。
  前置钩拦截前缀恒为 `blocked by pre-tool hook`（叶常量
  `kTurnPreToolBlockedPrefix` 单源：turn pre-hook 拦截分支同词消费，
  门测 phase1 三断言同词钉住（phase1 加 turn uses 边），P2-102）。
  步限前缀恒为 `step limit reached: `（叶常量 `kTurnStepLimitPrefix`
  单源：turn 步限回填分支同词消费，
  门测 phase1 步限腿同词钉住（phase1 既有 turn 边），P2-103）。
  宿主缺席文面恒为 `TTurnRunner: host lacks <intf>`（叶常量
  `kTurnHostLacksPrefix` 单源 + 纯函数 `TurnHostLacksText`：
  构造九路 QueryInterface 守卫同词消费，
  门测 phase1 纯面直测钉住（phase1 既有 turn 边），P2-104）。
  推理宿主缺席文面恒为 `TTurnRunner: host SubHost is nil`（叶常量
  `kTurnSubHostNilText` 单源 + 纯函数 `TurnSubHostNilText`：
  构造 SubHost 空守卫单腿同词消费，
  门测 phase1 纯面直测钉住（phase1 既有 turn 边），P2-108）。
  成员失败前缀恒为 `team member failed: <msg>`（叶常量
  `kSubagentMemberFailedPrefix` 单源 + 纯函数 `SubagentMemberFailedText`：
  team worker except 块 Exception 腿同词消费，
  门测 team 纯面直测钉住，P2-105）。
  成员缺席文面恒为 `team member missing`（叶常量
  `kTurnMemberMissingText` 单源 + 纯函数 `TurnMemberMissingText`：
  ExecuteAgentTeam MemberResult 失败分支单腿同词消费，
  门测 team 纯面直测钉住（test_team 加 turn uses 边一条），P2-106）。
- **`TSubagentTeam`**（core `ThreadPool` 扇出，一次性 Spawn，cap
  `kTeamMaxMembers = 8`）：`Spawn`（空表/超帽/重复=无副作用 False；
  登记簿 `RegisterStart` 主线程有序先行）→ `WaitAll`（<0 无限，与串行
  语义一致；超时 False）→ `Interrupt`（-1=全部，唤醒成员等待）→
  `SendMessage` / `PendingMessages`（晚到留盒可观测）→ `MemberResult`
 （按装配序回填，与完成序无关，确定性）。结果收敛：done / failed /
  cancelled（取消文面恒为 `run_agent: cancelled`，与串行映射同义；
  叶常量 `kSubagentCancelledText` 单源，中断盒归属，子代理七分支 + 主 turn
  比对分支同词消费，门测 team/jobs 五断言同词钉住，P2-91）；
  登记簿经 `RegisterEnd` 落终态（cancelled > done > failed 保持）。
  析构先 `Shutdown`（调用方应先 `WaitAll`，否则阻塞至成员退出）。
- **池默认共享单例**（Q-series Q-T2 + 补刀 B2）：`TeamPoolRegistry` 进程共享单例
  （`initialization` 即建，eager 零竞态；无显式覆盖即默认实例，team 默认经表建池；`SetTeamPoolRegistry` 显式覆盖优先，
  传 nil 清除覆盖恢复默认，不释放调用方对象——注入实例归调用方释放，默认单例归
  sched 单元持有；直建仅建表失败兜底 fail-closed）。
- **有界等待助手**（Q-series Q-T5）：`TeamWaitBounded(ATeam, ATimeoutMs)`
 （`WaitAll` 薄包装；`<0` 钳 `kSchedTurnEnterTimeoutMs=30s` 有界；nil team 即 False；
  生产批路替换记后继 Q-T5b）。
- **turn 接线**：纯 `run_agent` 批（>1）自动 team 扇出；混合批/单条保持
  串行。`PrepareToolCall` 为执行前置单源（Decide→确认→Invoke 存在性→
  pre-hook→schema 校验，自 `RunOneToolCall` 逐行迁入，串行仅换调用不换
  语义）；前置在 turn 线程逐条先行（含交互式确认，安全），成员内确认
  fail-closed——与串行单 `run_agent`（turn 线程可确认）语义差异在此，
  属并行固有约束。装配失败（超帽）逐条串行回落（确认经 store 幂等）。
  存在性门以窄槽为主路：胖桥缺席但窄槽在位时放行（窄路不消费胖 `Invoke`；
  胖桥 REMOVAL_IN t18b 删除后窄槽独立发货；E-series 窄槽门测钉住）。
  未知工具仍具名失败（`tool invoke not found`；P2-92 起 turn 缺席分支
  改消费 subagent 包装 `SubagentInvokeNotFoundPart` 单源（与 subagent 窄槽
  缺席腿同值同形；turn 接口段既有 subagent 边，零新依赖边），门测 team
  纯面等值一腿（同一 `TToolCall` 双调包装逐字节等 + 词/阶段字面双钉住；
  缺席腿真路不可达——FoundSpec/缺席腿双查全局表，旧槽判空落盘但后段回落
  真执行、窄槽即命中放行，论证见门测注记）。
- **线程安全契约**：provider 须线程安全（内置 HTTP 系按调用隔离）；
  session 加锁（`NextId`/`AppendEvent`/`RecordMessage`）；登记簿加锁；
  预算/重试事件/审批读写经 team 锁；stream observer 并发回调由 TUI 桥
  锁串行（`TRuntimeBridge.AppendStreamDelta`）。`run_agent` 的
  `AgentCap.Parallel = False` 元数据暂未翻转（tools 模块触碰，同上留待后刀）。
- 门测：`tests/runtime/test_team.lpr` **28 用例**（纯函数 3 + opts 5 +
  调度 10（基线 5：装配验证/并行重叠/等待超时/中断/发送 + D-T6 池三指标 +
  D-T8 先到取消 + Q-T2 默认共享 + Q-T5 有界等待 + 销毁释条目） + turn 接线 2 + K5.3 登记簿锤炼 1 + E-series T-E2 OOM 双路 5：
  嵌套窄槽 MB==512 / 嵌套胖槽回落 MB==512 / 嵌套 hook-before-truncate /
  turn 主路 MB==512 / turn hook-before-tool_result + D2-T1 turn 窄槽单占位 1；
  并行重叠以 300ms 睡眠/550ms 线证明）。
- **纯种子叶拆分**：`code888.runtime.subagent.seeds` 拥有纯实现
 （`ParseForkTurns` / `BuildSubagentSeedMessages` / `DefaultSubagentRunOpts` /
  `PlanAuditPayload` / `SubagentConfirmReason` / `SubagentInvokeNotFoundPart` /
  `SubagentDenyText` + `kForkMaxMsgs` / `kForkDefaultRecent`）；
  `code888.runtime.subagent` 仅保留类型别名（含 `sfNone/sfRecent/sfAll` 透传）+
  `inline` 薄转发，签名与行为不变；`kTeamMaxMembers` 留父单元（team 装配用）。

### 3.3 后台任务（Wave 2 刀 7，D32）

> 对照：opencode BackgroundJob（借 started/running/done/failed 状态机，
> 拒其内存态结果）+ grok TasksPane（借“结果回注”语义；托盘 UI 挂 Wave 4）。

- **前台转后台**：`run_agent` 输入键 `background:true`（严格布尔判定，
  缺省/异型=前台；`InputWantsBackground` 单源）→ `TJobRegistry.StartJob`
  （单成员 team 即跑 + `job_started` 落轨），调用点立即得
  `JobStartedText` 回执（`job <id> started in background…`）。
  登记由 jobs 侧 team `Spawn` 承担（成员进子代理登记簿可观测），turn
  不再重复登记。纯 `run_agent` 批（>1）内后台项分流 jobs、前景项进 team。
- **结果回注**：`DrainFinished` 回收全部新完成项为一条 tool 消息（合成
  id `job:<id>` 命名空间；调用方 `RecordMessage`），turn 在首轮推理前与
  工具循环轮次边界取用并重推理（与刀 5 同语义）；`WaitJob`/`PromoteJob`
  取回时兼落轨。回注一次（`FRecorded` 位幂等；`Wait` 已记则 `Drain` 跳过）。
- **完成语义**：done / failed / cancelled（取消文面恒为
  `run_agent: cancelled`）；`job_finished` 载荷 `{id, ok, state, output}`，
  output 截帽 `kJobEventMaxChars = 4000`（全量经 `Wait`/`Promote` 取）。
- **有界**：`kJobMaxJobs = 8`；`StartJob` 先淘汰已落轨的最旧完成项；
  无可淘汰即 `job table full` 拒绝（fail 可见）；未落轨完成项永不淘汰。
- **取消**：`CancelJob(id)` 幂等（无此 id=False）；`TRuntime.Cancel`
 （turn 取消）**不波及**后台任务——后台 survive，经托管面显式取消。
- **线程**：注册表锁守卫；锁序恒为注册表锁 → session 锁；`WaitJob`
  锁外等待（成员回填只取 team 锁）；析构先中断再 `Shutdown`（调用方应
  先等待，否则阻塞至成员退出）。
- 门测：`tests/runtime/test_jobs.lpr` **37 用例**（2026-10-17 合流树实跑 37/0/0，见 round-835-merged-suites.log；2026-10-15 复验 37/0/0，见 round-717-full.log；D32 九项 + E2 四项 + E3 一项 +
  截帽/turn 接线四项 + K6.4 两项 + D-T4 门拒绝审计一项 + R-G26 终态恰一次一项 +
  M-P2L1 心跳纯函数一项 + P2-4 宿主节拍收割一项 + P2-5 状态快照一项 + J-T1 三项（cancel prev 三值/WaitAny 首终态/extend 钳制）+ J-T2 一项（cancel session 静默因）+ P2-17 断点 tool 名宽一项 + P2-57 断点启停文面一项 + P2-125 输入校验单源一项 + R717 追料三文案单源一项 + P3-bp 断点纯 registry 一项 + P3-bptui 命中/列表两项 + P3-bp-wire 断点 turn 接线一项；构成明细见 §3.8 E3 门测块）；protocol 稳定集 +2（`job_started/finished`，§2.9.1 登记）。
- **输入校验文面单源（P2-125）**：
  `JobValidateInput` 校验三腿（非对象/缺 prompt/空 prompt）+ `StartJob` 表满双腿
  （预检腿 + 占位竞态腿）+ `Team.Spawn` 落子失败一腿共六处手写收敛；
  叶常量 `kJobInputMustBeObjectText` / `kJobMissingPromptText` /
  `kJobPromptEmptyText` / `kJobTableFullText` / `kJobSpawnFailedText` 唯一文本环 +
  纯函数 `JobInputMustBeObjectText` / `JobMissingPromptText` /
  `JobPromptEmptyText` / `JobTableFullText` / `JobSpawnFailedText`
  六腿同词消费（同单元内，零新依赖边），门测 jobs 纯面直测一腿钉住
  （真路校验三腿等值），改词即红；wire 零变。
- **追料三文案单源（R717，2026-10-15）**：
  `ExtendJob` 未知/终态/拒收三腿各一处手写收敛；
  叶常量 `kJobUnknownPrefix` / `kJobFinishedPrefix` /
  `kJobExtendRefusedPrefix` 唯一文本环 +
  纯函数 `JobUnknownText` / `JobFinishedText` /
  `JobExtendRefusedText` 三腿同词消费（同单元内，零新依赖边），
  门测 jobs 直测两腿（`test_jobs` 36→37：三纯面全串钉住 + 未知/终态双真路等值；
  拒收腿需 SendMessage 假失败面只钉纯面；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
- **心跳（M-P2L1）**：`JobHeartbeatTick` 纯函数（running 即 +1，终态保持，
  负基线钳零）+ `JobStateIsTerminal` 纯判定（done/failed/cancelled 即终态）；
  调用方节拍驱动，不持线程/计时器。
- **状态快照（P2-5）**：`TJobRegistry.Snapshot` 单锁整表值拷贝（行 = Id/State/
  Beat/Recorded；只读不收割不落轨，收割语义恒归 Tick/Wait/Drain；空表即空数组，
  不抛）+ 簇/端口薄透出（`TRuntimeCluster.BackgroundJobSnapshots`/
  `TRuntimeJobsPort.Snapshots`，`FCJobReg=nil` 即空数组）；宿主节拍驱动与观测
  面板共用；状态串单源 `JobStateToStr`（P2-8 起 interface 导出，落轨载荷与
  server 只读面同值 `running/done/failed/cancelled`）+ 空表词单源 `JobsEmptyNoteText`（行渲染空数组与桥异常/桩空表同词，P2-66）。对照：codex SessionTask（借状态快照语义）/ opencode list（借值拷贝
  行形）/ grok TasksPane（借面板只读）。
- **宿主节拍收割（P2-4）**：`TJobRegistry.Tick`（无前台 turn 时的完成/心跳推进：
  全表 running 即 `FBeat` 心跳 +1，终态即 `RecordLocked` 落轨一次；只落轨不组
  `job:` 消息——回注仍由 `DrainFinished` 做，`FRecorded` 幂等保证终态恰一次；
  返回收割到的终态数；`ASession=nil` 即只推心跳不落轨，不抛）+
  `BeatById` 心跳只读（值拷贝查询，无此 id=False；`FBeat` 与 `FIds` 同伸缩，
  `StartJob` 置零/`DeleteLocked` 跟随移位）；透出 `TRuntimeJobsPort.Tick/BeatOf`
  → `TRuntimeCluster.TickBackgroundJobs/BackgroundJobBeat`（簇薄转发，`FCJobReg=nil`
  即 0/False）。对照：codex SessionTask（借受权启动语义）/ opencode BackgroundJob
  （借终态恰一次）/ grok BackgroundTasks（借窄控面 + 快照只读）。
- **断点（P3-bp，`code888.runtime.breakpoint` 纯叶 + P3-bp-wire turn 接线 + P3-bpui1 server 管理面）**：`TBreakpointRegistry`（设/覆/清/列表/命中/计数；键 = `MakeApprovalKey` 精确匹配 + P2-17 tool-name-only 宽匹配（裸 tool 名条目命中该 tool 全调用，exact 优先；子串/通配不做；名键单源 `BreakpointNameKeyOf`）；空 Id/Key 拒；命中不写 ApprovalStore、不记 deny；启停显示词单源 `BreakpointEnabledStateText`（ListNote 与面板行同词，P2-57）+ 空表词单源 `BreakpointEmptyNoteText`（ListNote 空表与跟随行文/桩空表/泵缺席/解析空判同词，P2-65））。接线：`TTurnRunner.PrepareToolCall` 在 Decision.Allowed 之后、ApprovalHas 之前命中检查→`ConfirmAsk('__breakpoint__:'+Id)` 人工门；批准即本次一次性放行（跳过常规确认、不写 store，下次同 key 仍命中）；拒绝即 `'breakpoint paused: <tool>'`（与 'user denied' 区分；暂停前缀单源 `kTurnBreakpointPausedPrefix`，turn 双分支同词消费，门测 jobs 三断言同词钉住，P2-84；拒绝文面 turn 双分支经 hooks `ConfirmDenyMessage`、subagent 双分支经 seeds `SubagentDenyText` 单源消费——B69/B81 文面镜像同源，零新依赖边，P2-84拒绝即暂停 fail-closed；无通道分支文面后缀单源 `kTurnNoConfirmChannelSuffix`（暂停分支与门测 jobs 无通道腿同词消费，P2-85）；命中确认理由单源 `kTurnBreakpointHitReasonPrefix` + 纯函数 `TurnBreakpointHitReasonText`（PrepareToolCall 断点 ConfirmAsk 理由腿同词消费，门测 jobs 拒腿理由断言同词钉住，P2-107）。装配：`TRuntime.SetBreakpoints`→簇→runner 全量替换（默认空）。管理面（server CONTRACT §9.5）：`code888.server.breakpoint` 纯表（会话域内存真源，`TBreakpointTable` 锁包装，`code888/breakpoint/set|clear|list` 经 `TAgentServer`，key 服务端 `BreakpointServerKeyOf` 单源生成（input 缺席/空即名键，P2-18），忙态 `IsHeld` 拒，64 封顶 shed，`ReloadEntry` 换血后 `ReinstallBreakpoints` 回装；caps `Breakpoint` 保持 False 直到逐次确认闭环；P3-bpui2 逐次命中确认（server 单模块，runtime 零改动）：`code888/breakpoint/decide` 首决/后到 superseded/无在飞 expired + `ServerBreakpointConfirm` 前缀分流等决 + `breakpoint-hit` 事件 + daemon 段共享表，caps 翻 True）。对照：借 grok pause/resume 词义，拒其 goal 级状态 + codex/opencode 无复用（codex skill 请教 gpt-6.1-sol xhigh；用户面裁决全文见 server CONTRACT §9.5）。
- **跨模块说明**：`EK_JOB_*` 常量与稳定集注册落在 protocol 模块（2 行
  additive，系 protocol CONTRACT §2.9.1 明示的扩类流程；knife 5 的
  `user_message_steered` 表行一并补齐）。

### 3.4 插话与取消三态（Wave 2 刀 8）

> 对照：grok turn.rs（借取消三态语义）。

- **插话**（`TRuntime.Interject` → 簇 `InterjectText`）：独立中断盒
  （复用 `TSteerBox` 有界 FIFO 形；空文本拒收）+ `user_message_interjected`
  审计事件（`{id, target:interrupt, text}`）。steer 是轮次边界重定向；
  插话还在批首/批间抢占——`ExecuteBatch` 串行循环每调用前
  取用：命中即落盘用户消息，剩余调用全部标 `interrupted by user interject`
  错误（叶常量 `kSteerInterjectInterrupted` 单源，中断盒归属，turn 批首/批间
  双分支同词消费，门测批中腿同词钉住，P2-89；附 post-hook），不再执行，调用方照常组 tool 消息 + 重推理。
  team 路径只在起跑前边界拦截（在途 team 跑满全程，不可抢占）；
  在途单工具/单成员执行不可抢占（批粒度，诚实边界）。
- **取消三态**（`TTurnCancelPreference`，protocol 共享枚举；默认
  `cpAlwaysStop` = 现行语义零变化）：`cpAlwaysContinue` 时 `Cancel` /
  `RequestCancel` 均为无操作；`cpAsk` 经确认通道
  （`__cancel__` / `cancel current turn`，批准=停）——无通道时
  fail-closed=停。成员/team/jobs 经既有 `CancelPendingNow` 轮询感知
  宿主取消（传播矩阵：stop  fan-out 中止，continue 全员无感）。
- **取消保留部分输出（R-B82 MC2b，2026-11-22；已实现）**：取消收尾时请求
  机器把已累积 deltas 走 `FoldStreamDeltasPartial` 折成安全前缀（只保留
  text/thinking、按流顺序、工具调用一律不入历史、空白/空前缀不落），
  `TakeResult` 仍返 False（compact/subagent 同步契约不变）；turn 机器在
  `TakeResult=False + CancelPending` 时把带 `Cancelled=True` 的消息
  `RecordMessage` 落会话。空前缀不补造空回答，`session_state
  {state:Cancelled,reason:user_cancel}` 仍是持久轮次终态。**模型输入保留**
  该消息（五仓共识，用户 2026-11-22 裁决；原「过滤」撤销），已提交工具
  结果不重发、不伪造悬空结果。门测 `test_runtime` 24/0/0（推送流半截 +
  RequestCancel + 事件 payload `cancelled:true` + 下一轮 provider 请求含文本
  与标记）；NC 撤折叠/撤落消息各自精确红。
- 门测：`tests/runtime/test_interject.lpr` **7 用例**（批中/批首抢占/
  空拒收 + ask 拒绝放行/批准停止/continue 无视/显式 stop）；
  protocol 稳定集 +1。

### 3.4.1 活动视图（MC3，2026-11-23）

> 目标契约见 server CONTRACT §9.44；本段是 runtime 模块已实现面（第一切片）。

- **纯状态机** `code888.runtime.activity`：零 IO/零锁/零线程。`TActivityState`
  维护当前 turn 的有界内容：`TurnId`（每 turn 由 `Session.NextId('turn')` 生成）、
  `Attempt`（外层请求重试序号）、`Seq`（本 turn live 版本，仅用于缺口/重复检测，
  不与持久 event seq 比较）、`State`/`Closed`/`Cancelled`/`Truncated`。
- **块身份**：`a<attempt>b<n>`（text/thinking，按流顺序、kind 切换即新块）与
  `a<attempt>t<n>`（tool）；同 attempt 内稳定，**不与持久 message/block 身份混用**。
- **有界**：单块 64KiB、整轮 256KiB、最多 128 块；超限用 `UTF8SafeTruncate`
  （UTF-8 边界安全）并置 `Truncated=True`（显式，不冒充全文）。活动视图不是
  持久事实；最终内容仍以消息/事件为准。
- **事件**：`aekBegin/aekAttempt/aekBlockBegin/aekBlockAppend/aekBlockEnd/aekEnd`；
  每个事件带 `TurnId/Attempt/Seq/BlockId/BlockKind`；`aekAttempt` 表示新 attempt
  已开始（客户端据此重置该 turn 的 live 块）；`aekEnd` 带 `State/Cancelled/Truncated`。
- **接线**（`runtime.ops`）：`TOpsShared` 持活动状态与锁；`TRequestOpsPart.Observe`
  对每条 delta 先更新活动视图（**无 raw observer 也维护**，供快照读取），再调
  raw delta observer。`TRuntime.ActivitySnapshot` 返回深拷贝；`SetActivityObserver`
  接收批量事件（锁外派发，**观察者不得阻塞/回卷已提交事实**）。turn 开始
  （`DoPrepare`）、attempt 变化（`RequestMachine.DoBuild`，可选 `IActivityHost` QI）、
  终态（`TTurnMachine.StopNow` 单点，含异常路径）自动维护；换绑会话清空。
- **R-B82 关系**：活动视图中的半截内容**不自动持久化**；只有取消路径按 R-B82
  落带 `Cancelled` 标记的 assistant 消息，活动快照随即关闭。
- **门测**：`test_activity` 5/0/0（块/版本、attempt 重置、终态后迟到 delta 拒绝、
  UTF-8 上限安全、快照独立）；`test_runtime` 24→**25/0/0**（推送流中途
  `ActivitySnapshot` 立即看到 `half answer`、终态 Closed/Idle、observer begin/end
  各一次；R-B82 取消路径同时断言活动视图 Cancelled）。**未做**：server 投影/
  订阅/出站与预算门属后续切片，不据 runtime 快照门声称端到端活动推送完成。

### 3.5 预算化压缩（Wave 3 刀 9，D34）

> 对照：opencode compaction（借 `tail/preserve/prune` 三旋钮）+
> codex 预算（借 token 预算自动触发）——实现不 `uses` 对照仓。

- **旋钮**（`TCompactKnobs`，protocol 共享；默认 `TailTurns=5 /
  PreserveRecent=10 / PruneToolResults=True / TokenBudget=0=关 /
  AutoCompact=True`）：`PlanCompaction` 纯函数定 `KeepFrom`——尾部第 N
  个 user 消息起保留（轮次不足全保留；零 user 消息全可压；
  `TailTurns<=0` 全可压）与 `PreserveRecent` 取并（min）；
  `EstimateMessageTokens` 按 4 字符 1 token 粗估
  （文本/思考/tool-use 输入/tool-result 文+错）。
- **双路径**：溢出应急走既有 `CompactSucceed`（全量摘要 + `Compact(12)`，
  M8 S15 语义逐行保持）+ pre-hook 否决位 + D34 决策事件；
  新 `CompactBudgeted` 走旋钮规划 + 剪枝（`PruneSummaryInput` 剔 tool
  结果体、掏空整条丢弃；`Prune=False` 原样）+ 同摘要单源
  `CompactSummarize`；`KeepFrom<=0`（无可压）直接 False 不扰动。
- **自动触发**：`RequestCompletion` 循环顶（首轮/重推理统一入口）——
  未重建且 `AutoDue`（预算>0 且估算超限）时 `SucceedAuto` 先行压缩续跑，
  不消耗溢出预算；估算回落后自然终止。
- **分流**：`TCompactDeps.CompactProvider`（nil=主 provider；knife 12
  填路由）——两条路径摘要调用共用，`SetCompactionProvider` 装配。
- **hooks**：`htPreCompact` 否决→跳过并落 `ok=false` 决策（fail-closed
  可观测）；`htPostCompact` 纯通知。
- **D34 决策事件**：复用 `EK_META_COMPACTED`（`reason` 区分
  auto/overflow；载 `tail_turns/preserve_recent/prune/est_tokens/
  kept/compressed/summary_chars/ok`）；`kept` 取压缩后实测
  （与 session 机械事件一致，轨重放截断正确）。
- 门测：`tests/runtime/test_compact.lpr` **22 用例**（规划×5/估算/
  默认旋钮 + 自动触发/默认关/否决/后钩 + 溢出旋钮/分流 + 剪枝开/关 +
  摘要中取消 + F05a 阈值/checklist/事务事件）。

### 3.5a F05a 压缩事务/后清单/模型阈值（2026-12-09）

- **事务事件**：`compaction_start`（reason/head/tail/est_tokens/knobs）→
  `compaction_summary`（summary_chars）→ `meta_compacted`（终裁决）→
  `compaction_end`（ok/stage/kept/compressed/checklist）；两条路径
  （pre-hook 否决 stage=pre_hook；摘要失败 stage=summary；成功 checklist）。
  新增 kind additive，相位均归 `compact`（旧会话/未登记 kind 兼容）。
- **后清单**：`CompactChecklistText` 纯函数从摘要输入提取
  `root_instructions/plan/memory/skills` 存在性，并明示
  `git_status=recheck before edits` 与 `recent_files=...`；结果进
  `compaction_end` 载荷，不追加消息、不改 kept 计数。
- **模型目录阈值**：`CompactionThresholdTokens(context, percent)` +
  `ApplyCompactionModelThreshold`（`agent.compaction_threshold_percent`
  显式且未显式 `agent.compaction_token_budget` 时，按 catalog
  `ContextTokens × %` 设自动触发预算；未知模型/无 catalog 不覆盖）。
- **配置旋钮**：`agent.compaction_tail_turns/preserve_recent/
  prune_tool_results/token_budget/auto/threshold_percent`（项目层可收紧，
  schema 94 键）；`ApplyRuntimeConfig` 仅显式键覆盖默认。
- **失败分类**：`TCompactFailStage`（plan/pre_hook/summary/apply/internal）
  进 `compaction_end`；异常路径不改变既有返回语义。
- **遗留**：后台预取/缓存对齐未实现（摘要仍在 turn 线程同步；不阻塞 UI
  的预取属 0.4 性能切片）。
- 门测：`test_compact` 22/0/0；`test_config` 73/0/0（knobs 注入 +
  catalog threshold）；`test-phase1` 244/0/0（schema 94/closed 10）。

### 3.6 Plan 闭环（Wave 4 刀 14，D35）

> 对照：opencode plan mode（借只读 + plans 落笔例外）+
> codex Guardian（借高风险设防义；拒本地策略表，走第二模型）——
> 实现不 `uses` 对照仓。

- **plan 只读**：`TSubagentRunOpts.PlanMode`（JSON `mode:"plan"` 优先；
  team 成员各自输入自带）→ 工具循环裁决后执行纯门（预批准不豁免）。
- **plan_exit 审计**：`TOOL_PLAN_EXIT` 确认决断沿 `TOOL_PLAN` 轨记
  `plan_approved/plan_denied`（名区分；turn/子代理两处）。
- **D35 第二模型复核**：`TProviderCommandReviewer`（provider 直连独立
  reviewer prompt 单回合；4KB 截帽；空回/异常 False）→
  `cluster.SetProvider` 落定即绑 env 通道（keeper 保活）；
  `TRuntimeEnv` 默认开（`tools.review_high_risk` TOML 可配关；
  `SetToolContext` 全量替换模板时调用方自带）。
- 门测：`tests/runtime/test_plan.lpr` **5 用例**（缺省关/写拒/对照行/
  只读行/键形；D35 门与 verdict 见 tools 侧 +9）。

### 3.7 Explore 分级（Wave 4 刀 15）

- `tier:"explore"`（`mode:"explore"` 同效；`TSubagentRunOpts.ExploreTier`；
  team 成员输入自带）→ 工具循环同位置 `ExploreAllowsTool` 门
  （只读行，比 plan 更严；plan/todo/question 落笔与 plans/ 例外一律拒）。
- 门测：`tests/runtime/test_plan.lpr` **+2**（分级拒写/分级只读行）。

### 3.8 并发调度（D37 冻结 + E1/E2/E3 执行接线，2026-09-25）

> 方向草案见 [`../plans/concurrency-scheduling-draft.md`](../plans/concurrency-scheduling-draft.md)。
> 本节为冻结语义：策略单元 `code888.runtime.sched`
> （纯决策 + 有状态门；全局准入 + 七通道上限（含 turn 提交通道） + 映射 + 排队/拒绝/取消；
> 前景 team 批 + 单 run_agent + 后台 jobs 注册表已接线；
> D2：exec 单占位 + 共享 deadline 30s + 统一拒因前缀 + wait-ms 观测）。

- **D37 默认**（`DefaultSchedLimits`，调用方可覆盖单字段调优）：
  全局 `16` 运行 / `144` 排队（C10 由 64 上调，见下 E2）；agent 旗舰 lane `8/48`
  （单批 8 全跑，与 `kTeamMaxMembers` 同值；50 agents 进 8 跑 + 42 排）；
  文件 `8/32`；执行 `4/16`（`Exec` 工具归本通道，L6 codeServer888 §6b 映射）；网络 `4/16`；媒体 `2/8`；元操作 `8/48`（L6 codeServer888 §6b 修订刀：与 agent lane 对齐，防 turn 洪泛误伤 C3 瞬时准入）。
- **判定序**（`SchedDecide`）：同路径忙 → 全局满 → 通道满 → 运行；
  任一满位走队列位判定：有位排队（`sdQueue`），队列满拒绝（`sdReject`，
  fail-closed 具名，`SchedRejectReason` 落 tool_result/error，不静默丢）。
- **通道映射**（`SchedChannelOfSpec` 真身优先）：注册表显式 `TToolSpec.Lane`
  为人工 truth（`DeclarePhase3Lanes` 单源，19 工具全声明），经
  `ToolLaneToChannel` 1:1 翻译；`tlInherit`（测试探针/未知）回落
  `SchedChannelOf` 启发（名例外 + `SideEffect` 主判 + class 回落）；
  写类与读类同文件通道互斥面（同路径串行由 `ASamePathBusy` 门控），
  权限裁决仍只认 permission（D6 不变）。
- **通道名冻结**（`SchedChannelToStr` 七通道逐字 `agent/file/exec/net/media/meta/turn` + 越界 `unknown`；`SchedChannelCapsOf` 未知落 file 帽；门测 `TestChannelToStrFrozen` 互指钉住）。
- **`Capabilities.Parallel`** 同时是批内 wave 的输入（见下 T-22 段）：为 True
  且只读且非 exec/agent 通道才可与他调用共享 wave；通道准入仍由 D37/活帽
  决定，两者不互相替代。
- **线程纪律**：agent 数只定队列深度，不定线程数；
  每个 agent 配一个 OS 线程为拒绝模型（50 即 50 线程起步）。
- **E1 有状态门**（`TSchedGate`）：mutex + condvar + 运行/排队/峰值计数；
  `TryEnter` 非阻塞占位（运行位空闲即占，不被跨通道排队者拖住——排队深度≠
  运行占用，排队者占的只是等位；K79 前旧条件把跨通道排队计入，turn 排队时
  meta 新到者被迫排队，C9 实测 accept shed 风暴）；
  `Enter` 阻塞准入（运行槽位够即占位返回，不先看排队；<0 无限；取消/超时
  具名拒绝，无队列残留）；
  `Leave` 归还运行位并广播；`Snapshot`/`SnapshotChannel` 观测峰值。
  进程共享默认门（`SharedSchedGate`，D37 限额）：机器资源保护须全局，
  per-runtime 门拦不住跨会话并发；测试用自建实例隔离。
- **活帽配对读面 + 一屏聚合**（Q-series Q-T5）：`RunningCap/QueuedCap` 同锁同源
  （供调用方取代冻结常量，替换记后继 Q-T5b）；`SchedPoolSnapshotAll`
 （门 Snapshot + 通道 SnapshotChannel + 注册表 `TPoolSnap` 打包一记录，只读传入实例）。
- **E1 前景接线**：team 批建池前整批占位（`FgN` 个 agent lane 运行位；
  拒绝逐条具名落错 + hook，不走串行回落；超静态帽走既有串行回落）；
  单 `run_agent` 占 1 位（turn 线程同步跑成员，不另起池但计全局）；
  等待经 turn 取消令牌可打断；`Leave` 在 `finally` 归还。
  注入链：`TRuntime.SetSchedGate` → `TRuntimeCluster.SetSchedGate` →
  `TRuntimeTurnHost.SetSchedGate` → `ITeamHost.SchedGate`（调用期解引，
  nil 回落共享门；桩返回 nil）。
- **E2 后台接线**（`TJobRegistry`）：每在表任务占 1 个 agent lane 席位。
  `StartJob` 序：校验 → 表满预检（锁内只读，表满即 `job table full`，
  不耗门席位）→ 门 `TryEnter` 非阻塞占位（门满具名 agent 拒绝，不排队，
  turn 线程不等后台）→ 建 team → 装配（失败归还席位）。
  席位释放：完成落轨即释（`RecordLocked`，D32 回注即完成）+
  淘汰/析构兜底（`DeleteLocked`/Destroy 幂等）。
  席位按任务存门引用（`FGates`），换门不串扰；`SetSchedGate` 同步换
  turn + Jobs 两门。表满与门满为两道独立拒绝（表优先，语义稳定）。
- **E4 turn 提交通道**（`scTurn`，C10）：daemon turn 提交经 D37 准入。
  运行 `8`（= turn 池上限 `POOL_CAP`，同值收敛）/ 排队 `128`（= C9 最大档
  `TIER_B` 整档可候：8+128=136 ≥ 128，C9 两档零拒绝；超出具名 shed）。
  冻结口径：运行位跟 turn 池走，排队位跟 C9 最大档走，两处单源有主，
  改任一处门测 `TestTurnDefaultFitsC9Tiers` 即红。
  全局排队 `144`（C10 由 64 上调：判定序全局优先，任一通道排队都同时占
  全局排队位，故全局排队必须装下最深单通道排队 128 + 16 余量；既有通道
  行为远小于新帽，门测照旧）。
  接线：`AgentHandlerDaemon` 提交前 `SharedSchedGate.TryEnter` 命中即交；
  `sdQueue` 则 `Enter` 有界等 `kSchedTurnEnterTimeoutMs=30s`（等在连接帧
  任务上，不占 turn worker，无死锁）；满/超时具名 shed（`TurnStatShed`
  计数，`-32002` + `turn_shed/retryable`，不提交、不占位、不计 Submitted）。
  席位释放：同步路 `TurnTaskProc` finally（与 `TurnStatDone` 同分流条件）；
  异步路由 `DaemonTurnDone`（机器终态回调，与 `TurnStatDone` 同点）。
  两条路恰一次。门测：`test_sched` +4（帽冻结/小帽排队拒绝/默认装下 C9/
  门占位释放）+ `test_daemon` C10 洪泛（160 进/容量 136/shed 区间 1..24，F3 对齐洪泛后连读三轮 136/24）。
- **E3 文件 lane 双门**（`TTurnRunner.AcquireFileLane/ReleaseFileLane`）：
  file 通道工具先占通道位（`SchedGate.Enter` file 通道，turn 取消可打断），
  再取同路径锁（`PathLocks.Acquire`，读共享写独占，turn 取消可打断）；
  任一拒绝归还已占位，具名错 part（esExecuting）+ hook，不进 Invoke。
  无路径工具只走通道位；通道拒绝不进路径锁；路径拒绝归还通道位。
  注入链追加 `SetPathLocks`（Runtime→Cluster→TurnHost→`ITeamHost.PathLocks`，
  调用期解引，nil 回落共享表；测试桩 nil）。
- **T-22 并行批 wave（能力驱动，2026-10-26）**：`ExecuteBatch` 先按
  「能力 × 资源键 × 批内序」分层（`runtime.turn.filelane` 的
  `ToolWaveItemOf`/`ToolWavePlan` 纯函数），wave 内并行、wave 间串行；
  wave 恒为连续区间，任一 wave k 的全部调用都排在 k+1 之前。
  - **可并行判定**：`Capabilities.Parallel=True` 且 `IsReadOnly=True` 且通道
    非 `exec`/`agent`；其余（写/exec/agent/未知工具）各自独占一 wave，天然
    成为前后屏障。`Capabilities.Parallel` 由元数据升级为调度契约。
  - **资源键**：通道帽取活门 `RunningCap`（file 8 / net 4 / media 2 / meta 8）
    + 全局运行帽 16；file 通道同路径键冲突（读读共享；任一侧写独占，与
    `FileLaneAcquire` 锁模式同源），不同路径互不阻塞。
  - **执行**：权限/确认/前置 hook/参数校验仍在 turn 线程逐条完成（失败落
    具名 part）；worker 只执行 Invoke，经 `FileLaneAcquire` 占通道/路径席位
    （同路径锁跨 wave/跨会话仍生效）；每 wave 只 `InjectToolContext` 一次。
  - **配额分层**：exec 进程预算（4/16 + RAM×60%）只约束 exec 通道；并行
    只读 file/net/meta 调用直接走窄 invoke，不占进程槽（否则 8 路读被
    exec 4 帽误伤）。
  - **确定序**：结果 part、post hook、`sched_shed`/`sched_peak` 审计全部在
    turn 线程按批内序提交，worker 完成序不影响 `events.jsonl`（同一输入两次
    运行的 `source|kind|payload` 序列逐字节相等，时间戳除外；门测
    `turn event order deterministic`）。
  - **取消/插话**：取消令牌在 turn 线程逐槽装入；插话在 wave 边界取用
    （并行 wave 需整波完成后才响应 steer，剩余调用落 `interrupted`）。
  - **池**：首次出现多调用 wave 时惰性建池（worker 上限=全局运行帽 16），
    经 `TeamPoolRegistry`（`plcTurn`）具名登记；名字含 runner 地址以隔离
    ——`WaitAll` 是池级语义，跨 runner 共享会让一个 turn 等另一个 turn 的
    任务。纯串行会话零线程成本；runner 析构 `Shutdown` 并 `ReleasePool`。
  - **排除项**：LSP 两工具 `Parallel=False`（`TLspManager` 服务器表无互斥）；
    GitStatus/GitDiff `Parallel=False`（libgit2 同句柄非线程安全，tools
    CONTRACT §6）。实际可并行集合为 ReadFile/ListDir/Grep/Glob/skill。
  - **门测**：`tests/runtime/test_parallel.lpr` 8 例（纯规划分组/路径屏障/
    通道-全局帽/规划开销/三只读墙钟/读写独占/同路径写串行/事件序确定），
    `make test-runtime` 聚合绿。
- **L6 exec 内存乘法准入**（T4，2026-10-04 落地）：纯函数 `SchedExecAdmit/
  SchedExecAdmitReason`（`code888.runtime.sched`，O(1)，可直测）——
  `(running+1)×memMb ≤ RAM×60%`（除法形，无溢出；RAM 经 core `os.procinfo.
  ProcessContainerMemLimitBytes` 只读复用，`SchedExecRamBytes` 单源封装，
  未知/不限哨兵 ≤0 时守旧计数帽）；超预算 → 排队位有余 `sdQueue`，
  否则 `sdReject`（超限排队再 shed，沿 D37 具名 shed，拒因 `sched exec shed:
  (running+1)xNMB exceeds RAMx60%`）；预算内仍守 D37 计数硬顶 4/16
  （预算宽松不放飞）。接线：窄 exec 调用槽（turn 主路 + subagent 嵌套路）
  在窄 invoke 前纯判定 + `SchedGate.TryEnter(scExec)` 非阻塞占位，
  拒因落 `tool_result/error`（fail-closed 可重试），占槽 `finally` 归还
  （永不等待——深度 1 纪律只禁阻塞重入，`TryEnter` 非阻塞故持
  filelane/scAgent 槽亦安全；嵌套路走进程共享门，per-runtime 门拦不住
  跨会话并发）。stub 宿主门=nil 时纯判定守旧 + 跳过占位（`test_steer/
  subagent_fake/TK78` 桩语义）。
- 门测：`tests/runtime/test_sched.lpr` **64 用例**（2026-10-17 合流树实跑 64/0/0，见 round-835-merged-suites.log；R-G16/R-G19/R-G20/K补刀/E-T2/E-T6 增量后由 60 → 64）
 （D37 九项：默认钉死 + 映射矩阵 + 放行 + agent 通道排队/拒绝 +
  通道排队/拒绝 + 全局优先 + 同路径串行 + 50 agent 进 8 跑 42 排；
  E1 六项：占位峰值 + 排队唤醒 + 队列满具名拒绝 + 取消/超时 +
  50 并发峰值 + 双 runtime 共享门；K79 一项：跨通道排队不挡运行位；
  L6 四项：meta 8/48 对齐 + exec 乘法准入 + 计数帽回落 + RAM 活读；
  E-effective 一项：有效 MB 准入 + 快照拒绝；E4 四项：turn 帽冻结 + 小帽排队拒绝 +
  默认装下 C9 两档 + 门占位释放；
  目标8五项：池注册表单源 + 同名复用重建 + 长度类冻结 + 快照三指标 + 注册表边缘守卫；
  D 章八项：全表映射矩阵（D-T1）+ exec 通道占位（D-T1）+ 门满拒绝（D-T1）+
  路径拒绝归还席位（D-T1）+
  池帽单源（D-T2）+ 限额钳制（D-T8）+ 计时准入（D-T8）+ 取消 tombstone（D-T8）；
  Q-T5 三项：活帽配对 + 一屏聚合 + net/media 竞争；
  D2 十三项：单占位 + nil 门直通 + 预算纯面 + 预算超时 + 饥饿归因 + 未知回落 +
  活帽跟随 + 等待镜像 + 拒因前缀 + 换门隔离 + 双释计数 + 零路径锁 + 预算冻结 +
  G0-4 shed 等待双面（payload wait 零/正 + diag wait 零/正同源）；
  R-G16/R-G19/R-G20/K补刀四项：计时钳零 + 拒因状态全覆盖 + 通道名七加未知冻结 + 小帽排队拒绝；
  E-T2 一项：peak 并列单源（与 shed 同函数族，键零新增）；
  E-T6 一项：nil 门冻结纯检（冻结帽 + 零快照，预算内放行超预算具名 shed，不建临时门）；
  `tests/runtime/test_jobs.lpr` **37 用例**（2026-10-17 合流树实跑 37/0/0；D32 九项：key 严格判定 +
  启动/等待/超时/取消/转前台/回注幂等/表满/未知；E2 四项：占位/落轨释 +
  门满具名 + 表门两道独立 + 双注册表共享门；E3 一项：turn 文件 lane
  双门贯通读 + 双席位归零；截帽/turn 接线四项 + K6.4 两项；
  D 章一项：门拒绝落 `sched_shed` 审计（D-T4）；
  R-G26 一项：终态恰一次/进度可丢；M-P2L1 一项：心跳纯函数 tick/hold/钳零；
  P2-4 一项：宿主节拍收割（running 心跳/nil 只推心跳/终态恰一次）；
  P2-5 一项：状态快照（空表空数组/running 行未记/Beat 可见/终态已记）；
  J-T1 三项：cancel prev 三值/WaitAny 首终态/extend 钳制；
  J-T2 一项：cancel session 静默因；P2-17 一项：断点 tool 名宽；
  P2-57 一项：断点启停文面；P2-125 一项：输入校验单源；
  P3-bp 一项：断点纯 registry 设覆清列命中计数；P3-bptui 两项：
  命中名形 + 列表行文快照；
  P3-bp-wire 一项：断点 turn 接线拒暂停/批放行不写 store/无通道 fail-closed）。

### 3.8.4 系统提示与项目指令注入（T-21，2026-10-26；插入 §3.8 与 §3.8.2 之间，只增不改旧节）

> 单源单元：`src/code888.context.prompt.pas`。门测：`tests/runtime/test_context_prompt.lpr`。

- **装配单源**：`AssembleSystemText(RootDir, Cwd, Settings)` → `TContextAssembly`
  （`Text/Files/ProjectBytes/Truncated`）。稳定系统提示 = `ContextBasePrompt`
  （角色/工具规范/安全边界，无时间/会话变量，逐字节确定）；项目指令段按
  `ContextInstructionDirs` 的 root→cwd 链逐层追加，越根即止（cwd 不在 root
  内时只取 root）。
- **文件优先级**：同目录 `CODE888.override.md` 存在即取代 `AGENTS.md`
  （空 override 也是显式覆盖）；缺文件层跳过，不打断链。
- **注入点（唯一）**：`TRuntimeRequestHost.ChatComplete` 与
  `TRuntimeSubagentHost.ChatComplete` 在调用 provider 前，用
  `PrependSystemText(FOps.GetSystemText, AMessages)` 前置**恰好一条**
  `mrSystem` 消息；空串时零拷贝直通。TUI / CLI `analyze` / server(daemon)
  共用同一 runtime 宿主边界，因此三入口逐字节一致；provider 各族既有
  `mrSystem` 映射不动（`AReq.System` 通路保持原语义）。内部工具调用
  （安全复核 / optimize / compaction）绕过 `ChatComplete`，刻意不注入。
- **配置键**：`context.project_instructions`（默认 `true`；`false` = 零注入）
  与 `context.max_bytes`（0–1048576，默认 65536；0 = 不限）由
  `TRuntimeCluster.ApplyConfig` 单点消费到 `TOpsShared.SetContextPrompt`。
- **预算**：按**字节**约束项目指令段（core 无 tokenizer，CONTRACT 明确以
  字节近似 token 预算）；超限按 UTF-8 安全边界裁剪并追加显式标记
  `[code888: project instructions truncated to N bytes by context.max_bytes]`；
  单文件读入硬帽 4 MiB，超帽只读前缀并标 `[code888: file truncated at N bytes]`。
- **缓存**：`TOpsShared` 持 `TContextPromptCache`；命中路径只 `stat`
  （设置/root/cwd 相同 + 每文件 path/size/mtime(ns) 相同），不读盘；内容
  hash 在读取时记录供标识/诊断。`BindSession` 与设置变更即失效。
- **性能（实测）**：500 次命中 37 ms ≈ **0.074 ms/次**（门线 ≤0.5 ms）；
  3 文件装配 50 次 7 ms ≈ **0.14 ms/次**（门线 ≤5 ms）。
- **门测**：13 例（base 稳定性 / 目录链 / root→cwd 装配序 / override /
  越根 / 关闭零注入 / 预算标记与多字节边界 / 缓存失效与命中成本 / 装配
  延迟 / runtime 注入单源 / 配置关 / 配置预算 / 每轮重复注入）。



> 详见 [`../remediation.md`](../remediation.md) D 章（T1–T8）。

- **T1 全通道接线**：非 agent 工具按 `PrepareToolCall` 已解析的真身
  `ASpec` 经 `SchedChannelOfSpec`（显式 lane 优先）定通道后占位；
  该 `ASpec` 由调用方透传给 `FileLaneAcquire`（与权限/确认/校验同一对象，
  lane 内无二次查表，单源防漂移）；file 保持双门
  （通道位 + 同路径锁），exec/net/media/meta 为单门；未知工具 fail-closed
  落 file 桶。`Capabilities.Parallel` 仍只作输入信号。
- **T2 池帽单源**：`TurnCaps.MaxRunning` 恒等于 version 护栏
  `CODE888_TURN_POOL_CAP`（= daemon turn 池 workers，经
  `TurnPoolCapEffective`）；dispatch 短帧走 C3 `scMeta` 瞬时准入，不另设新帽。
- **T3 有界等待统一**：agent 单/批 + 工具全通道 + 路径锁等待一律
  `kSchedTurnEnterTimeoutMs=30s`（取消令牌可打断）；超时/取消具名拒绝并
  归还已占位。后台 jobs 仍 `TryEnter` 非阻塞（turn 线程不等后台）。
- **T4 调度审计落盘**：拒绝即 `EK_SCHED_SHED`（载荷
  `{channel, reason, running, queued, peak, waitMs}`；`waitMs` 为加法键，
  旧端忽略，`EnterTimed` 可归因只观测不改判定），占位成功且通道峰值刷新即
  `EK_SCHED_PEAK`（载荷 `{channel, peak, running}`，经 `BuildSchedPeakPayload`
  与 shed 同函数族并列单源，不复用 shed 函数）；工具拒绝 part 同形不同源三键
  （code/retryable/source，不新颁码）；`turn_finished reason` 冻结
  （max_steps/doom_loop/hook_stop + other 越界兜底）；只审计不恢复
  （`meta.json` 不加调度键，重启席位重建）；diag `sched:` 行
  （`DiagSchedLine` 纯构造 + `DiagSnapshot` 门侧实时行）。
- **T8 三仓增量**：`EnterTimed` 排队等待可归因（只观测不改判定）；
  `NormalizeSchedLimits` 运行帽 `<=0` 钳 `1`（限额可调不可关）；
  `TCancelTombstones`（有界 8192，`Close` 后注册即取消）由 team 持有：
  `Interrupt(-1)` 关闭 + 取消已出生源，各槽出生即咨询（FMu 同锁）。
  窗口口径冻结（E-T5）：tombstone 单 team 内保证 + 跨批不覆盖，不建簇级新表。
- 门测增量：`test_sched` +7（全表映射 + exec 通道拒绝/放行 + file 双门取消 +
  池帽单源 + 钳制 + 计时等待 + tombstone），`test_jobs` +1（门拒绝审计），
  `test_team` +2（池三指标 + 先到取消）+ peak 审计断言，`test_daemon` +2
  （sched 行 + 池帽有效），`test_version` +1（护栏 pin）。

### 3.8.2 sched 尾文面单源（R825，2026-10-16；§3.8.1 后追加，只增不改旧节）

> 范围：sched 尾文面八腿手写（`SchedCapStateTail` 三态裸腿 + `SchedExecAdmitReason` 前缀形两腿共 `'sched limit reached'`；`SchedCapStateTail` 三处 + `SchedExecAdmitReason` 一处共 `'sched queue full: '` 前缀四腿；改词须多改）。收敛：立本单元 `kSchedLimitReachedText`/`kSchedQueueFullPrefix` 两叶常量唯一文本环（同单元内，零新依赖边），八腿同词消费 + 门测 sched 直测（`test_sched` 58→59：两常量全串钉住 + 裸三态/前缀三态/exec 两拒因真路同词等值；failing-first 红转绿）；既有 full-string 断言保持绿即字节级回归证；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 R818–R824 各模块文面单源先例（本刀只收 sched 尾文面残留，不断言新语义，不另立对照）。

- **门测**：`test_sched` 59/0/0。

### 3.8.3 预算耗尽文面单源（R826，2026-10-16；§3.8.2 后追加，只增不改旧节）

> 范围：`'budget exhausted'` 三腿手写跨单元（`TRuntimeSubagentHost.BudgetDeduct` + `TRuntimeTurnHost.DeductBudget` 双宿主各一腿 + `runtime.compact` 收尾 `CompactFinishWithText` 一腿；改词须三改）。收敛：叶单元 `runtime.budget` 立 `kBudgetExhaustedReason` 单叶常量唯一文本环（双宿主与 compact 均已 `uses runtime.budget`，零新依赖边），三腿同词消费 + 门测双套件直测（`test_team` 39→40：常量全串钉住 + 双宿主真路载荷等值；`test_compact` 16→17：compact 收尾真路载荷等值，兼首覆盖 `CompactFinishWithText` step-limit 路；failing-first 红转绿）；既有 full-string 断言保持绿即字节级回归证；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 R818–R825 各模块文面单源先例（本刀只收预算耗尽文面残留，不断言新语义，不另立对照）。

- **门测**：`test_team` 40/0/0 + `test_compact` 17/0/0。

### 3.8 八方法 + 五端口（runtime-caller-migrate 落地）

> 映射与迁移清单见 [`bridge-migration.md`](bridge-migration.md) §7–§8。

- 主面（`TRuntime`，长期稳定）：`BindSession` / `SetProvider` / `SetTools` /
  `RunTurnText` / `RunTurnMessage` / `GetState` / `Cancel` / `RequestCancel` /
  `RunTurnMachine`（K74 异步：带泵面起机器跑首段即返回；nil = 泵面缺席走同步） /
  `SetTurnSegment`（K74 续跑段包裹） / `SetTurnAllowed`（H-E 关停期许可谓词，
  nil = 永许；阈值与 server 泵门同源，runtime 仍零 `uses server`）。
- 五端口（`TRuntime.Queue/Steer/Jobs/Subagents/Assembly` 借用视图，调用方不得
  Free）：`Queue.Count/AdmitText/AdmitMessage/RunNext/Restore`、
  `Steer.SteerText/Box/Interject/SetCancelPreference/CancelPreference`、
  `Jobs.Count/At/Wait/Cancel/Promote`、`Subagents.Count/At/Reset`、
  `Assembly` 装配八面 + 压缩/检查点/预算/重试/环境/回调/工具装配/会话元
  （`CurrentSessionId`→`SessionId`、`SetSandboxMode`→`SetSandboxBwrap`，其余同名）。
- 生产调用方（cli/tui/server/tests）一律走主面 + 五端口；§3.1–§3.7 历史刀注中的
  旧门面名为落地记录。`Bridge*` 垫片已删除；`deprecated` 垫片保留一轮
  （`REMOVAL_IN next-round`），调用方迁完即删。

### 3.9 Workflow 编排域（K11，默认关）

> 裁决见 [`workflow-script-ruling.md`](workflow-script-ruling.md)（取拒脚本
> DSL=数据驱动编排；三仓对照强制已写）。对照 grok-build
> `crates/codegen/xai-workflow`（借 journal/host/parallel/pause/validate/护栏，
> 拒 Rhai 引擎）+ codex（借无脚本装配）+ opencode（借分级思想，拒 fiber 调度）。

- **开关**：`WorkflowEnabled=False` 默认关（`SetWorkflowEnabled` 显式开）；
  关时 workflow 面不可装配，老 jobs/subagent 路零行为变化（D32 不退化）。
- **确定性子集**：编排即数据（`TWorkflowMeta{Name,Description,Phases[]}`），
  无解释器、无 wall-clock；`WorkflowValidateMeta/ScriptText` 先行（禁
  `eval/sleep/exit/timestamp` 等价物 + `now(/gettick/datetime/wall-clock`）。
- **host 请求通道**（CONTRACT 名冻结，`WorkflowHostKindToStr` 单源）：
  `SpawnAgent/ReserveAgentCalls/Phase/Log/Telemetry/BudgetQuery/
  RenderTemplate/ScratchFile/GitDiffSince`（`ScratchFile` 含写读，
  `ReleaseAgentCalls` 为 Reserve 配对内部种）。
- **parallel() 预算预留**：`ParallelSpawn` 先 `ReserveAgentCalls(N)` 再逐个
  `SpawnAgent`；N=0 空转 True，N>`CODE888_WORKFLOW_MAX_PARALLEL` 拒；
  任一失败即 False（已 Reserve 不自动释放，显式 `ReleaseAgentCalls`）。
- **journal**（`TWorkflowJournal` 锁守卫内存 + 调用方 `AppendEvent` 落轨）：
  条目 `seq/kind/hash/value`（`hash=Fnv1a64Hex(kind+value)`）；
  `Record`（超 `CODE888_WORKFLOW_JOURNAL_MAX_BYTES=64MiB` 拒）、
  `Replay`（seq 越界/kind 失配/hash 失配即 False=分叉）、
  `Covers`（jobs 落轨 `job_started/finished` + 8 通道 + pause 种即 True）、
  `Prune(keep)`（仅留尾部，seq 重编，返回裁掉数）。
  落轨载荷 `WorkflowJournalToEventPayload`（`kind=workflow_journal`）。
- **pause/await_user**：`Pause(kind,msg)/AwaitUser(msg)` 置位 + 落 `pause` 条；
  置位期间全部 host 调用拒（False，含 `ReleaseAgentCalls` 配对种；R706）；`Resume` 清位。
- **常量护栏**（单源 `code888.version`）：`CODE888_WORKFLOW_MAX_PHASES=64` /
  `CODE888_WORKFLOW_MAX_PARALLEL=8`（=team/jobs/sched agent 上限，拒 grok
  1024）/ `CODE888_WORKFLOW_MAX_HOST_CALLS=10000` / journal 64MiB。
  超帽一律 False（fail-closed 具名，`WorkflowValidateMeta` 先行拒 Phase 数）。
- **Jobs 兼容**：`TJobRegistry` 落轨 `job_started/finished` 即 journal 条目
  （`JobJournalCovers` 认领，执行语义零改，D32）；workflow 超 800 行才拆
  host/journal/run（当前单文件，不拆）。
- 门测：`tests/runtime/test_workflow.lpr`（开关默认关 + 通道名 + validate 禁令 +
  journal record/replay/covers/prune + parallel 预留 + pause + 三护栏 + jobs 认领 +
  P2-154 校验文本单源 1（`test_workflow` 9→10：拦截句纯函数确定 + 前缀/整句全串钉住 + 真路八腿等值）+ R706 pause 拒 Release 1（`test_workflow` 10→11：置位拒 Release + 预留不变 + 恢复后放行；首跑红转绿））。

### 3.9.1 Workflow 校验文本单源（P2-154，2026-10-12；§3.9 后追加，只增不改旧节）

> 范围：workflow 校验八腿手写（ValidateScript banned 五腿 + ValidateMeta 缺名/超帽/缺标题三腿；禁令子串匹配腿为匹配非生产，保持字面直比另刀再议；host 名/journal/护栏分属它环不动）。收敛：立叶常量四件唯一文本环（banned 前缀单件 + 缺名/超帽/缺标题三整句）+ 纯函数 `WorkflowBannedText`（纯字面转调 inline，同单元内零新依赖边），八腿同词消费 + 门测 workflow 纯面直测一腿（`test_workflow` 9→10：纯函数确定 + 前缀/整句全串钉住 + 真路八腿等值；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 P2-151/152/153 导出错误三元/残留六件/share 名称理由单源先例（本刀只收 workflow 校验残留，不断言新语义，不另立对照）。

- **门测**：`test_workflow` 11/0/0。

### 3.9.2 Pause 拒 Release 单源（R706，2026-10-15；§3.9 后追加，只增不改旧节）

> 范围：workflow `ReleaseAgentCalls` pause 豁免一腿（Reserve/Log/Spawn 诸腿已有 `FPaused` 守卫分属它腿不动）。收敛：补 `if FPaused then Exit(False)` 三行守卫（同单元零新依赖边）+ 门测 workflow 纯面直测一腿（`test_workflow` 10→11：置位拒 Release + 预留不变 + 恢复后放行；首跑红转绿）；wire 零变 + 钉住腿（改语义即红）；回归即门。
> 对照：沿 P2-154 workflow 校验文本单源先例（本刀只收 pause 漏腿，不断言新语义，不另立对照）。

### 3.9.3 T-31 工作流产品面：规格文件 / CLI / TUI（2026-10-27；§3.9.2 后追加，只增不改旧节）

> 范围：把 K11 编排域接到产品面，不解释器、不脚本：规格 = 仓库内声明式
> JSON，执行 = 每 phase 一次顺序 `TRuntime.RunTurnText`。三仓对照见
> `docs/reference-codebases.md` 与 T-31 Plan 节。

- **规格位置/形状**：`<repo>/.code888/workflows/<name>.json`
  （`name` 必填、`description` 可选、`phases[]` 每项 `title` 必填 / `detail` 可选）。
  发现按文件名升序；坏 JSON/缺名/超帽/空 phases 报 `! <file> invalid: <原因>`，
  list 不因此失败（rc 0）。name 只接受纯文件 stem（拒路径分隔/`..`）。
- **执行**（`TWorkflowRunner`）：phase 顺序执行，每 phase 走一次
  `RunTurnText`；`workflow.max_steps` >0 时为 phase 数**绝对上限**（0 = 不额外
  限步），引擎硬顶 64。规格 phase 数超过生效上限时在任何 provider 调用/消息/
  事件之前 fail-fast（rc 1），**绝不截断**已声明 phase。journal 事件 `run_started,
  Phase, step_finished, …, run_finished/run_failed/run_cancelled` 追加为
  `EK_WORKFLOW_JOURNAL`。
- **取消**：步边界检查取消位；mid-phase turn 失败且取消位已置 → `run_cancelled`
  （不写 `run_failed`）；末 phase 完成后再看一次取消位（Esc 落在末 phase 内
  仍以用户取消为准）。
- **CLI**：`workflow list`（name 升序，`name phases=N path`；`--format plain|json`；
  拒位置参数）、`workflow run <name> [--file <path>] [--session <id>]
  [--provider <p>]`（默认会话 `workflow-<name>`；`--file` 逃生口）、
  `workflow status [<name>] [--session <id>]`（只读，缺会话输出
  `no workflow runs`，不建会话）。`--format jsonl` → 1。`workflow.enabled=false`
  时 `run` 具名 rc 1，零 provider/消息/事件副作用；`list/status` 仍可读。
- **TUI `/workflow`**：`/workflow`、`/workflow list`（规格列）、
  `/workflow status [name]`（只读回显）、`/workflow run <name>`（异步，与 turn
  共用忙态/Esc 取消）。窄口 `IWorkflowPort`（新增独立端口，`IRunPort` 签名不动）；
  桥在构造时冻结 `workflow.enabled/max_steps`。完成回执由 loop 每拍
  `TakeWorkflowResult` 取走，行文与 `workflow status` 同词；窄口缺席回
  `workflow unavailable`。
- **门测**：`test_workflow` 22/0/0（规格解析/发现排序/runner 顺序/上限 fail-fast/
  phase 失败/步边界与 mid-phase 取消/无 phase/phase prompt/会话状态/命名过滤）+
  `test_phase1` T-31 CLI 解析与真二进制 e2e + `test_app` `/workflow` 分派 +
  `test_loop` 真 loop 效果/桥开闸与关闸 + `test_slash` 命令表 21。

### 3.9.4 T-32 rewind 产品接线：配置键 / CLI / TUI（2026-10-29；§3.9.3 后追加，只增不改旧节）

> 范围：把既有 `TCheckpointManager.RollbackTurns` 接到生产入口，回滚语义
> 零改（只追加 `checkpoint_rolled_back` marker + 内存 fold，不重写
> `events.jsonl`）。运行层 journal/续跑见 §3.9.5（后续刀）。

- **配置**：`session.checkpoint_per_prompt`（默认 `false`）由
  `TRuntimeCluster.ApplyConfig` 消费；无配置分支显式置 `False`，确保
  「缺省关 = 零行为变化」。每 prompt 落点仍在 `RunTurn` 顶部（用户消息
  admit 后、工具生效前）。
- **CLI**：`session rewind --session <id> --to <n>`。`--to` = 保留前 n 个
  user turn（0 = 全丢）；内部 `Drop := Total - ToTurn` 交
  `RollbackTurns(Drop)`。成功 plain `rewound … fs_restored=0 git_restored=0`，
  `--format json` 给出 `session/to_turn/dropped/kept/checkpoint_id/
  fs_restored/git_restored`。退出码：0 成功；1 用法/未知会话/越界/无可
  回滚；2 会话损坏或回滚失败。`--format jsonl` → 1。
- **TUI**：`/rewind`（无参回显 user-turn 数）与 `/rewind <n>`（保留前 n）。
  窄口 `IRewindPort`（`RewindUserTurns`/`RewindToTurn`）独立于 `IRunPort`；
  `TRuntimeBridge` 双实现。忙/无会话/越界/无可回滚 → `False` + 原因，
  经 `SetCopyHint` 回显；成功后 `SetMirror` 刷新快照。
- **诚实边界**：生产 CLI 与 TUI 桥当前都以 `nil` checkpoint host 建
  manager → 轨迹回滚，`fs_restored=false`、`git_restored=false`。文件
  快照/git 联合恢复仍归 host 装配面（非本刀）。
- **门测**：`test_phase1` 225/0/0（T-32 真二进制 e2e：两 turn → rewind 1 →
  `msgs=2`，等值/越界/缺 `--to`/jsonl/未知会话各 1）+ `test_checkpoint_wire`
  7/0/0（配置键消费）+ `test_slash` 12/0/0 + `test_app` 37/0/0。

### 3.9.5 T-32 运行层 journal：崩溃续跑与显式恢复（2026-10-29；§3.9.4 后追加，只增不改旧节）

> 范围：为「进程被 kill -9」留下可恢复线索——turn 准入前落 intent、收尾落
> 终态；恢复动作只在用户显式命令下执行。会话内容真源仍是 `events.jsonl`；
> journal 只是恢复提示，不是账本。三仓对照：借 codex 的 turn 边界 +
> grok 的显式恢复入口（恢复由用户发起，不自动重放）；拒 opencode 运行态
> SQLite（D19：追加式 JSONL，可删可忽略）。实现不 `uses` 对照仓。

- **位置/形状**：`<PersistDir>/.run/journal.jsonl`，追加式 JSONL，一行一条：
  `{"v":1,"seq":N,"kind":"turn_intent|turn_done|turn_failed|turn_abandoned|turn_resumed",
  "turn":"tN","key":"…","session":"…","prompt":"…","state":"…","messages":N,
  "prompt_cut":false,"hash":"…"}`。`seq` 会话内单调递增（跨进程按文件尾续号）；
  `turn` = `t<seq>`；`key` = `Fnv1a64HexStr(session + #10 + turn + #10 + prompt)`
  （幂等键单源 `RunJournalKeyOf`）；`hash` = `Fnv1a64HexStr(kind + #10 + 语义值)`
  （intent 取 prompt，终态取 state），坏行/伪造行在扫描时跳过。
- **耐久**：每行一次 `Write`（kill -9 后仍在页缓存，可被恢复扫描读到）；
  每 32 条合并一次 `Sync`（掉电兜底）。进程内 `INativeMutex` + 跨进程
  `IFile.Lock(flkExclusive)` 串行化 seq/claim；文件惰性创建，旧会话零迁移、
  扫描零副作用。prompt 上限 65536 字节，超出截断并置 `prompt_cut`。
- **写点**：`TTurnRunner.Run`/`RunMachine` 在 turn 准入前 `BeginTurn`（intent）；
  `TTurnMachine.StopNow` 在终态统一落 `turn_done`/`turn_failed`（`FFinished`
  幂等；异常路径同样经过）。journal 失败永不挡 turn（降级为无恢复线索）。
- **CLI**：`session recover --session <id> [--retry <turn> | --abandon <turn>]`。
  缺省列表（plain 行 `tN  messages=N  latest=0|1  prompt_cut=0|1  prompt=…`；
  `--format json` 信封 `{"session","unfinished":[{turn,seq,messages,prompt_cut,
  latest,prompt}]}`）；无未收尾 → `no unfinished turns: <id>`。
  `--abandon <turn>` 追加 `turn_abandoned`（幂等：二次调用 rc 1，零重复事件）。
  `--retry <turn>` 仅接受 journal 最后一条 intent（`latest=1`；否则 rc 1 提示先
  `session rewind`），`prompt_cut=1` 拒跑（不猜补）；先 `ClaimResume` 落
  `turn_resumed`（同 key 只一次）→ `DropResumePartial` 把 intent 水位之后的
  残留消息折叠为 `resume_partial` marker（不重写历史）→ 独立子进程
  `code888 --local -r <id> analyze <prompt>`（继承 stdio；json 模式透传
  `--format json`），父进程回传子进程退出码（非正常退出 → 2）。
  退出码：0 成功；1 用法/未知会话/无此未收尾 turn/门禁拒绝；2 会话损坏或
  journal 读写失败。`--format jsonl` → 1。
- **提示**：本地 analyze（`-c/-r/-s` 载入会话后）扫描 journal，有未收尾即向
  stderr 打一行 `note: session <id> has N unfinished turn(s); run 'code888
  session recover --session <id>' to inspect`；daemon/RPC 路径不打。默认
  不自动重放（恢复是用户决定）。
- **演练钩子**：`CODE888_RUN_JOURNAL_HOLD_MS=<ms>`（仅门测/演练；生产不设）
  在 intent 落盘后休眠，用于制造 kill -9 窗口。
- **诚实边界**：journal 缺失/坏行 = 无未完成工作（fail-open 提示）；终态写入
  前崩溃的 turn 会持续显示未完成，直到 `--retry`/`--abandon`；`--retry` 只
  覆盖「最后一条 intent」，其后已有新 turn 时须先 rewind（不猜测交错历史）。
- **门测**：`test_journal` 11/0/0（生命周期/失败终态/放弃与认领幂等/坏行容忍/
  键稳定/prompt 截断/跨重开 seq/latest 标记/空 PersistDir/1000 条扫描
  ≤2000 ms）+ `test_phase1` **226/0/0**（T-32 真二进制 e2e：kill -9 → list →
  retry → notice → abandon 幂等 → 门禁拒绝各码）。

## 4. 与 Session 交界（D21）

| 职责 | runtime | session |
|------|---------|---------|
| 持有当前 Session | **是**（Bind 后） | 类型与持久化拥有者 |
| AppendEvent / 落盘 | 调用 session API | 实现 append-only jsonl |
| messages 内存轨 | 经 session 更新 | 可与 Event 重建一致 |
| Create/Load 目录 | 不直接扫盘 | `LoadSession` / 新建 |
| GetState 快照 | 调用并返回 | 提供不可变拷贝语义 |
| Cancel 删树/删盘 | **禁止** | 归档/删除另 API |

**Surface（cli/tui/server）**：只 `BindSession` + `RunTurn*` + `Cancel` + `GetState` + 五端口（§3.8）；**禁止** Turn 中途直接改 `Session.messages`。

## 5. 不变量

1. 主路径状态推进不能非法跳跃（如 Idle 直接 Executing）；合法表见 ARCHITECTURE  
2. Agent 只看逻辑根；Workspace 拥有 cwd（D15）  
3. Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent（D16）  
4. Cancel Agent ≠ 删除会话目录（D19/D21）  
5. PausedWorkspace 可恢复到 Idle 或 Inferring  
6. Runtime **不** `uses nextpas.core.http`（D18）；只经 `TLLMProvider`  
7. GetState 快照不可变；与后续 Session 变更隔离  
8. 改前读本 CONTRACT  
9. **turn 相位迁移合法表（R-A1，2026-11-09；四家对照门化）**：`TTurnPhase`
   = `(tmPrepare, tmInfer, tmAfterInfer, tmTools, tmDone)` 是唯一显式状态机
   （`code888.runtime.turn.pas` `TTurnMachine.StepBody` 的 `case FPhase of` 驱动），
   每个相位恰一个 `Do*` 落点；**合法出边**（真源 = `scripts/check_turn_phase_contract.py --dump`）：

   | 所属方法（当前相位） | 合法目标 | 语义 |
   |---|---|---|
   | `DoPrepare` (tmPrepare) | `tmInfer` | 准备完 → 唯一挂起点 |
   | `DoInfer` (tmInfer) | `tmAfterInfer` / `tmDone` | 流成→折叠记账 / 失败收尾 |
   | `DoAfterInfer` (tmAfterInfer) | `tmTools` / `tmDone` | 有工具→执行 / 无工具收尾 |
   | `DoTools` (tmTools) | `tmInfer` / `tmDone` | 再推理一轮 / 预算·轮次尽收尾 |
   | `DoFinish` (tmDone) | **∅** | 终态无出边（`turn/end` 必落同义） |

   **不变量**：① 任意 `FPhase :=` 目标必须在上表内、且必须在枚举内；
   ② `case FPhase of` 必须五相全覆盖；③ `tmDone` 不得有出边；
   ④ 上表与源码双向对账（源码有表无 / 表有源码无均红）。
   **门**：`make check-turn-phase-contract`（`scripts/check_turn_phase_contract.py`），
   失败优先 + 负控见当轮提交说明。对照：deepseek-harness 以 `Phase` union +
   集中 `setPhase()` 类型收口、opencode 以 `Outcome` tagged enum 收口；
   本仓已有显式 FSM，缺的是「迁移合法表被门证明」，故用静态契约门补齐
   （别人靠类型，我们靠门），不重构运行时。改任一 `FPhase :=` 必须先改本表。

## 6. 错误契约

### 已执行工具结果归一化（I01a-d3）

串行 RunOneToolCall 与并行 ExecuteWaveSlot 共享同一执行后归一化：成功设置 call id；Invoke=False / Ok=False 仍按旧阶段/错误/缺失错误 fallback 构造模型错误正文，并保留工具实际返回的 owned FileChanges。前置权限/pre-hook/schema/lane 拒绝保持无快照；截断只改正文；Part/message_appended 与 session 恢复保存同一 owned 值。runtime 无文件重读、无事实重建，不改现有 wire/config/API。

五仓选择（2026-12-11，源码已打开）：codex `core/src/tools/handlers/apply_patch.rs` 的错误分支仍传 committed_delta，采用；grok-build `implementations/codex/apply_patch/tool.rs` 的 ApplicationError 与 output.rs 文件结果分离，保留错误分类而让本仓已应用事实独立拥有；opencode `acp/permission.ts::withCompletedDiffs` 以metadata投影且拒脚本事后归因，采用结果透传边界；deepseek-harness `tools/src/presentation.ts::DiffResultView` 的完成态显示与正文分离，采用；t3code `provider-opencode/src/server/toolItems.ts` 的 failed状态与完成metadata可并存，采用。每项均通过本仓 protocol/types 消费，零对照仓编译依赖。

验证从真实 RunTurnText→生产 ApplyPatch/WriteFile→结果消息/事件→释放runtime/session→LoadSession：部分失败、履约True+结果失败、False空错fallback、成功、连续覆盖、dry-run、拒绝与输出截断。两个失败适配器仅改变生产工具的Boolean/错误文本，长正文适配器仅扩模型正文；事实和写盘都来自真实工具。下一债务 d4 多目标路径锁独立推进，ACP diff保持后继。


- `ToolResult.error` 必须包含阶段（Inferring / Authorizing / Executing）
- `WorkspaceOpFailed` 必须包含恢复建议
- 未 `BindSession` 就 `RunTurn*` → 明确失败（不可静默 nil）
- Provider/工具不可恢复错误 → `Failed` + Event，可携带恢复建议
- **M8 S12**：Provider 异常（`ECore` 子类）→ 状态转 `Failed` + 追加 `session_state(failed)` Event，随后原样抛出
- **M8 S13**：`MaxToolRounds` 步数上限耗尽时，剩余 tool_calls 以 `step limit reached` 错误回填，不再 re-infer
- **M8 S14**：`SetProviderRetryPolicy(maxRetries, initialDelayMs, maxDelayMs)`（默认 2 / 2000 / 30000；0=不重试）
  - 只重试瞬态错误：`lecRateLimited` / `lecTransport`；`lecContextOverflow`、认证、协议坏帧、取消一律不重试（原样走 Failed + 抛出）
  - **R918 收敛**：`ErrorRetryable` 是**单一纯类型谓词**（`E.Code = lecRateLimited | lecTransport`），与 `BuildPolicy.RetryOn` / `LLMStatusIsRetryable` / core `IsRetryable` 同口径；旧实现「类型 OR `RetryAfterMs>=0` OR message 含 `timeout`/`timed out`」是 fail-open——401 body 写 `upstream timed out` 会被静默重试（`provider.pas` 把响应体拼进 message），与三仓对照 §3.36 及本条冲突，已删净。`RetryAfterMs` 只在下一行决定等待时长，**不是可重试资格**（`docs/remediation.md:189` 的「Retry-After 优先」= 等待时长优先）。门测 `test_retry` 两条负控（终端码+timeout 文面 / 终端码+retry-after hint 均须 False）钉死。
  - 延迟：`ELLMError.RetryAfterMs ≥ 0` 优先；否则 `initialDelay * 2^(attempt-1)`，上限 `maxDelayMs`
  - 每次重试追加 `session_state` Event（payload：`state=Inferring, retry_attempt, retry_max, error_code, delay_ms, reason`；经 JsonBuilder 构造，不拼串）
  - 退避等待经 `nextpas.core.thread` 取消令牌；`Cancel` 立即打断等待、不再调用 Provider、状态 `Cancelled`（不落 Failed）
  - 首次推理与工具后 re-infer 共用同一重试路径（`RequestCompletion`），不重复错误处理
  - 重试分层（K5.2 两层分治；文案 `RetryNoteText` 与倒计时 `RetryRemainNow` 单源均为
    `code888.runtime.retry`，门面 `code888.runtime` 同名转发已删，调用方直引）：
    流侧（provider 适配器头前/流中断重试，K70）= 指数退避 + 10s 同帽
    （`LLMStreamRetryDelayMs/LLMRetryBackoffMs`，退避与 Retry-After 提示同帽
    `kLLMRetryCapMs = CODE888_LLM_RETRY_CAP_MS = 10000`）；turn 侧（runtime 异常配置退避）=
    `RetryAfterMs ≥ 0` 优先否则 `initialDelay * 2^(attempt-1)` 上限 `maxDelayMs`
    （`TRuntimeRetry.RetryDelayMs/BackoffMs`，默认 30000，走取消令牌可打断等待）；
    tui 倒计时经 `runtime.retry.RetryRemainNow` 秒域投影（K2.4b）。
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
| [workflow-script-ruling.md](workflow-script-ruling.md) | K11 脚本三选一裁决（拒脚本 DSL） |

### 3.10 turn.filelane 文件 lane 叶拆分（E3 双门单源）

- `TTurnFileLane`（GateHeld/GateChannel/PathsHeld/PathCount/PathMode；
  GateChannel 为实际占位通道，file=双门其余=单门，Release 据此归还——
  通道与占位一一对应）+ `FileLaneAcquire`/`FileLaneRelease`
  实现单源 = `code888.runtime.turn.filelane`（turn 协议叶；仅 `nextpas.core.*` +
  `protocol/sched/flock/patch/registry/truncate/hooks`，永不反指 `runtime.turn`）；
  `TTurnRunner` 仅 `FFileLane` 聚合态 + `inline` 薄转发（`AcquireFileLane/ReleaseFileLane`）+ `TurnFileLaneHookFire` plain-proc 钩子桥（`TProcSegment` 同形）；
  `RunOneToolCall` 调用序不变（权限/确认 → lane）。
- 保留/拆分：双门语义逐字一致（file 通道位 + 同路径锁；拒绝具名 `esExecuting` +
  hook；路径拒绝归还通道位）；门测定点不变（`test_sched` E3 + `test_coord`）。

### 3.11 turn 门禁文面单源（R830，2026-10-16；§3.10 后追加，只增不改旧节）

> 范围：turn 两条入口腿的硬错文面共四手写（`code888.runtime` `DoRunTurnMachine` 与 `RunOneTurn` 各 `'RunTurn requires SetProvider'`×1 + `'illegal turn from state '`×1）。收敛：文本环上移本单元接口常量 `RT_REQUIRES_PROVIDER_TEXT`/`RT_ILLEGAL_TURN_PREFIX`（与 `CCompactionPrompt` 同接口 const 块，零新依赖边），四腿同词消费 + 门测 `test_phase1` 218→219（+1 `R830 turn guard text single-source`：双常量全串钉住 + 两入口面各跑 provider 缺省/非法态两腿——四腿逐腿真路：同步面 `RunTurnText` + 机器面 `RunTurnMachine`（泵缺省仍达机器腿）；非法态经新增门测友元钩子 `TRuntimeTestHook.SetStateOrd`（薄转发簇 `SetStateOrd`，零逻辑）注入 `asInferring`，逐腿断言同词且非法腿带所注入状态字；failing-first：先加门测报 6 unknown identifier + 1 no member 红，后加双常量+钩子+四腿接线转绿）；wire 零变 + 钉住腿（改词即红）；回归即门。
> 对照：沿 §3.8.2 同法（本刀只立门禁文面常量 + 环上移，不断言新语义，不另立对照）。

- **门测**：`test_phase1` 219/0/0（复跑 219/0/0 零 flake）。

---

### 3.12 执行段宿主作用域（MC1.0；2026-11-19）

> 手机协同 owner 提取的通用前置。此切片已通过四个 focused 门、两组负控及固定 core/隔离应用环境的全量验证；server 尚未消费新接缝，不因此宣称 HTTP 会话或 WS 中断已修复。验证命令与条件见 `progress.md` R-B85-MC1.1。

- 新增 `TProcSegmentScope = function(AOwner, AData: Pointer): IInterface`，由 `TRuntime.SetTurnSegmentScope` 经 cluster 到 runner。factory 返回宿主自己的引用计数 guard；runtime 不解释 TLS、不 `uses server`、不另起线程。
- 同步 turn、异步首段及每个续跑段取得自己的 guard；guard 在原执行线程、该段机器执行票归还后释放。factory/owner/data 在机器建立时快照，不在完成后从可已释放或改装的 runner 再取 leave 回调，也不在退出时解引裸 turn data。
- factory 必须自身异常安全；返回 guard 后其析构必须不抛异常，并可强持有宿主 owner/operation。运行体异常或首段立即完成仍须还执行票并释放该段 guard。完成回调可撤销后续 factory 或释放原 turn data，不能使当前 guard 的退出失效。
- 旧 `SetTurnSegment` 保持 enter-only 的旧行为及签名；设置新 scope factory 与旧回调互斥，nil 表示不启用。新功能必须显式装配，不静默改变所有旧消费者的作用域行为。
- 验收：`tests/runtime/test_steer.lpr` 的 MC1.0 四门覆盖同步成功/异常、真实泵续跑及单 worker 复用、首段异常即时完成并撤 setter/释放 turn data。HTTP 作用域红门单独保留，恢复后仍需 server 模块修复。
- 对照：五仓来源沿用 `codeServer888.md` §6e.2。借鉴 Codex 共享执行所有权与按连接发送边界、opencode/dsh 的明确资源生存期、t3code 平台/连接运行层分离；grok 的连接内序号不用于宿主身份。具体 guard 是 Pascal 引用计数接缝，不照搬对照仓接口或引入编译依赖。

### 3.13 F03 回合结果代数（2026-12-09）

> 纯函数单元 `code888.runtime.outcome`；不改现有 retry 决策/退避实现，只显式化结果事实。

- **`TTurnOutcome`**：`Completed / Retry / RecoverFull / Compacted / OutputLimit / Failed`（Failed 为诚实兜底；空输入不冒充 Completed）。优先级：OutputLimit > Compacted > RecoverFull > Retry > Failed > Completed。
- **`TRetryClass`**：`rate-limit / provider-internal / transport / truncated`；`RetryClassOfCode` 映射 `lecRateLimited/lecTransport/lecProtocolMalformed/lecContextOverflow/lecOther`，`RetryClassOfFinishReason(frLength)=truncated`；`RetryClassTransient` 仅 rate-limit/transport/truncated 默认 transient（provider-internal 由上层策略决定）。
- **事件**：`turn_outcome`（phase `turn_end`）由 `runtime.state.AppendTurnFinished` 在同域 `turn_finished` 后追加，载荷 `reason/outcome`；`max_steps`/`doom_loop`/`hook_stop` 映射 Failed。
- **边界**：≤4 次重试与现有有界 jitter 保持（`runtime.retry` 单源）；一次 full rebuild / 一次 overflow compaction 的既有行为不二次改写；工具幂等账本归 F02。
- 门测：`tests/runtime/test_outcome.lpr` 3/0/0（矩阵优先级、错误/截断分类、事件映射）。

### 3.14 F04 inbox/steer 安全边界（2026-12-09）

> 输入队列/steer 的 durable 语义已有事件轨（queued/promoted/steered/interjected）；本节显式化交付边界与恢复规则。

- **交付边界**：`InboxDeliveryAllowed` 仅在「工具体之间、无在飞工具、非压缩、非取消、非移动」时为真；mid-tool 永不交付。队列项在边界未到时不丢弃，留在 durable 队列。
- **durable ACK**：`EK_USER_MESSAGE_PROMOTED` 即消费 ACK（带 queue_id/msg_id）；`RebuildQueuedInputs` 以 promoted 去重，kill -9 后只恢复未消费项。压缩/移动事件夹在 queued/promoted 之间不吞输入。
- **steer**：`TSteerBox` 有界 FIFO（cap 8），满时丢最旧并计数；`stCurrent` 下一轮次边界可见、`stNext` 走 admit；提交/插话事件落轨（意图 durable），取消保留未取用、重启丢弃未取用（只看在途 turn）。
- **不重复工具副作用**：kill -9 的副作用账本归 F02/JOURNAL；inbox 恢复只重建输入，不重放已 promote 的 turn/tool。
- 门测：`tests/runtime/test_inbox.lpr` 5/0/0（20 FIFO + 20 ACK、压缩/移动夹事件恢复、promote 去重、边界谓词、有界 steer 淘汰）。

### 3.15 F06b 上下文不可变快照（2026-12-09）

> 0.3.0 切片：请求级快照/hash/epoch；0.4 再做内容寻址 delta/world-state diff。
- `TContextSnapshot`：`Text`（渲染后最终字符串，按值只读）、`SourceHash`（FNV-1a64(Text + 文件 path/size/mtime/included)）、`Epoch`、`Files`、`ProjectBytes`、`Truncated`、`MaxBytes`。
- `TContextPromptCache.Snapshot` 返回最近一次 `Resolve` 的快照；内容/设置/根/cwd 无变化时二次请求 `Text` 与 `SourceHash` 逐字节相同、`Epoch` 不变；文件变化/设置变化/会话换绑 `Invalidate` → `Epoch+1`。
- `ReinjectAfterCompaction`：压缩后重注入接口，`Epoch+1` 且 `Text/SourceHash` 保持（同内容新请求代）；消费方用快照文本，不二次拼装/读盘。
- 预算 `MaxBytes` 进快照；禁用时 `Text=''` 但 hash 仍计算（可观测）。
- 门测：`test_context_prompt` 13/0/0（快照文本/hash/预算、无变更字节相同、失效/重注入 epoch、内容变化 hash、禁用空文本）。

本文件作为 runtime 层稳定契约。


### 3.16 I01a-d4 全目标文件lane（R23）

- 实际权限/确认通过后，串行与并行worker先取得本次Invoke的执行上下文快照，以同一个LogicalRoot交给FileLaneAcquire；工具执行仍持原快照。完整目标取tools.patch.PatchTargetPaths（删除取OldPath），单目标保留实际工具path原始文本（含文件名前导空格），ListDir空path取根。提取错误明确esExecuting拒绝，零Invoke。
- FileLanePaths统一准入/wave资源身份：相对路径以绝对LogicalRoot连接，绝对路径保留；core PathNormalize/PathToSlash后对齐锁表Trim边界，再由core StringsUnique按字节序排序去重。同一目标点段/相对绝对合一，不同根同名分离。此键为词法身份；符号链接/硬链接和外部进程写入不在本轮锁隔离保证内，工具IsPathSafe继续独立检查。
- TTurnFileLane只持PathsHeld集合/PathCount/PathMode、GateHeld/GateChannel/GateWaitMs；集合在取锁前分配，PathCount只在成功授锁后递增。全目标持齐才Invoke；一个开始时刻和剩余预算覆盖门与全部路径，取消/拒绝/异常逆序归还已持锁再还门位，重复Release幂等。调用方保留表/门生命周期，禁止复制持有中的lane或重入Acquire。
- FileLaneAcquire/Budget和ToolWaveItemOf新增末尾可选LogicalRoot参数；低层旧绝对键调用可省，相对键必须提供绝对根。同步/worker生产调用均明确传入。低层读取者将PathHeld改为PathsHeld/PathCount，将TToolWaveItem.Path改为Paths；持有中的lane保持单owner。工具层不再叠取锁；写工具仍串行wave，读共享/写独占、通道帽与现有门文面保持。
- 验收：真实双runtime生产ApplyPatch holder屏障下，第二目标及纯删除竞争方必须进入同表等待且零Invoke；释放后真实写盘结果/最终tool_result与清槽验证。相对绝对/不同根/反序去重、取消/超时部分释放、异常/坏patch拒绝与并行读面按直接门覆盖。
- 五仓：codex ApplyPatchAction全目标绝对PathUri、opencode file-mutation共享host字节排序去重全事务锁、deepseek planPatch根与canonical targetKey，采用全目标/身份/有序所有权；grok file_operation_lock取消授锁回滚采用，无关路径保持并行；t3code toolItems上游file_change投影边界执行锁N/A。源码/版本与已打开证据单源tools CONTRACT §16；无参考仓编译依赖，通用排序/IO/锁均core复用。
