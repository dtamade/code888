# focused-gate.md

> code888/runtime — 单元门测试（Phase 0）

## 目标

验证 Agent 状态机（`AgentState`）的合法转移、非法跳跃拒绝、Cancel 语义、`PausedWorkspace` 恢复、`GetState` 只读性，以及 `RunTurn` 不做 IO 的边界。确保 runtime 正确实现「显式 FSM + 只发命令」核心原则（D1 / D15 / D16）。

参考契约：

- [CONTRACT.md](../CONTRACT.md)
- [ARCHITECTURE.md](../ARCHITECTURE.md)
- [../design-conventions.md](../../design-conventions.md)（D1 / D15 / D16）

本门确保：

- `AgentState` 全变体可编译；正向路径不可跳跃
- `RunTurn` / `Cancel` / `GetState` 语义与 CONTRACT §3 一致
- Cancel Agent ≠ 丢树；Cancel Workspace ≠ 丢 Agent
- runtime **只发** `WorkspaceCommand`，不 chdir / 不直接 git / 不做文件 IO

## 前置条件

- 编译工具链可用（FPC / 项目约定编译器）
- 依赖模块（session / protocol / workspace / provider / tools / permission）桩函数可用
- 测试环境隔离：不依赖真实文件系统或 git 仓库
- 已阅读 `CONTRACT.md` §2–§5 与 `ARCHITECTURE.md` §6–§7

---

## 1. 编译测试

**TC-COMPILE-001**：runtime 模块独立编译

| 输入 | 预期 |
|------|------|
| 编译 `code888.runtime.*`（或等价 unit） | 编译成功，无错误 |

**TC-COMPILE-002**：依赖检查

| 输入 | 预期 |
|------|------|
| 移除 `uses code888.protocol`（或实现所依赖的 session/workspace 契约 unit） | 编译失败，报未定义符号 |

**TC-COMPILE-003**：`AgentState` 枚举完整性

| 输入 | 预期 |
|------|------|
| 检查 `AgentState` / `TAgentState` 枚举 | 包含 Idle、Preparing、Inferring、ToolPending、Authorizing、Executing、Observing、Completing、Cancelled、Failed、PausedWorkspace 全部变体（CONTRACT §2） |

---

## 2. 核心功能测试

### 2.1 状态机合法转移

**TC-FUNC-001**：正常 Turn 主路径

| 输入 | 预期 |
|------|------|
| 从 Idle 调用 `RunTurn()`，无工具调用 | Idle → Preparing → Inferring → Completing → Idle（或经 Observing 后 Completing，以实现为准的无工具捷径须仍禁止跳过 Preparing） |

**TC-FUNC-002**：含工具调用的完整正向路径

| 输入 | 预期 |
|------|------|
| Provider 返回 tool_use | 出现 Inferring → ToolPending → Authorizing → Executing → Observing；顺序不可乱 |

**TC-FUNC-003**：Observing 回环 Inferring（多轮工具）

| 输入 | 预期 |
|------|------|
| Observing 后仍有待处理 tool_use / 需继续推理 | state 回到 Inferring，再进入下一轮工具路径 |

**TC-FUNC-004**：Completing 转 Idle

| 输入 | 预期 |
|------|------|
| Turn 正常完成 | Completing 之后 state = Idle |

### 2.2 Cancel 语义

**TC-FUNC-005**：Cancel 标记 Cancelled

| 输入 | 预期 |
|------|------|
| 任意 in-flight 状态调用 `Cancel()` | state = Cancelled；释放 in-flight 资源（Provider 流 / 工具执行句柄等桩被取消） |

**TC-FUNC-006**：Cancel 后可再开 Turn

| 输入 | 预期 |
|------|------|
| `Cancel()` 后再次 `RunTurn()` | 状态机可从合法入口继续（经 Idle 或等价恢复），不残留半开执行上下文 |

### 2.3 PausedWorkspace

**TC-FUNC-007**：Workspace 突变进入 PausedWorkspace

| 输入 | 预期 |
|------|------|
| 推理中收到 worktree 切换 / `WorktreeOpFailed` 等突变事件 | state = PausedWorkspace |

**TC-FUNC-008**：PausedWorkspace 恢复

| 输入 | 预期 |
|------|------|
| 突变消除后恢复 | state 回到 Idle 或 Inferring（CONTRACT §4.5） |

### 2.4 GetState

**TC-FUNC-009**：GetState 返回只读快照

| 输入 | 预期 |
|------|------|
| `snapshot := GetState()` | 返回 `SessionSnapshot`；对 snapshot.messages（或等价字段）的写操作不可回写 runtime 内部状态 |

**TC-FUNC-010**：GetState 不暴露物理 worktree 路径

| 输入 | 预期 |
|------|------|
| 检查 snapshot 根路径字段 | 仅逻辑根语义；不持有 worktree 物理路径作为可写 cwd |

### 2.5 输入队列 / 编排收尾（M8 预研契约）

**TC-FUNC-011**：admit→promote 顺序

| 输入 | 预期 |
|------|------|
| 连发两输入后单 RunTurn | 先 promote 先入队的输入；promote 前输入不对模型可见（无推理发生） |

**TC-FUNC-012**：预算阈值提醒触发

| 输入 | 预期 |
|------|------|
| remaining-tokens 低于阈值 | 先发 `budget_warning` 事件，不立即硬断；预算真正耗尽才 `budget_exhausted` |

**TC-FUNC-013**：doom-loop 问询（M8 ③）

| 输入 | 预期 |
|------|------|
| 同一 tool+input 重复触达阈值 | 触发 S10 审批问询（继续/终止/改指令），不无限重试；终止 → 合法收尾状态 |

**TC-FUNC-014**：max-steps 纯文本收尾（M8 ③）

| 输入 | 预期 |
|------|------|
| 步数超过上限 | 强制纯文本总结（不再发起新工具调用），落 `turn_finished` 事件，状态走合法转移 |

---

## 3. 边界测试

**TC-EDGE-001**：禁止跳过 Preparing 直接 Inferring

| 输入 | 预期 |
|------|------|
| 测试夹具尝试 Idle → Inferring（绕过 Preparing） | 状态机拒绝或报非法转移 |

**TC-EDGE-002**：禁止 Inferring 直接 Executing（跳过 ToolPending/Authorizing）

| 输入 | 预期 |
|------|------|
| 夹具强制 Inferring → Executing | 拒绝；必须经 ToolPending → Authorizing（CONTRACT §4.1） |

**TC-EDGE-003**：禁止 ToolPending 直接 Executing

| 输入 | 预期 |
|------|------|
| 夹具 ToolPending → Executing | 拒绝；必须经 Authorizing |

**TC-EDGE-004**：无工具时 Inferring → Completing 合法

| 输入 | 预期 |
|------|------|
| Provider 仅返回 text，无 tool_use | 允许进入 Completing，不强制走工具路径 |

**TC-EDGE-005**：Authorizing 拒绝后的回落

| 输入 | 预期 |
|------|------|
| Permission 裁决 deny | 不进入 Executing；记录拒绝结果（tool_result / 错误）并经 Observing 或等价路径继续，不崩溃 |

**TC-EDGE-006**：Failed 可回到 Idle

| 输入 | 预期 |
|------|------|
| 不可恢复错误进入 Failed 后复位 | 允许回到 Idle，供下一 Turn |

---

## 4.1 调度策略测试（D37，tests/runtime/test_sched.lpr）

| 用例 | 断言 |
|------|------|
| TC-SCHED-001 defaults frozen | `DefaultSchedLimits` 六通道 + 全局数字与 D37 常量一致 |
| TC-SCHED-002 channel map | 工具→通道矩阵：run_agent 进 agent、image_generate 进媒体、读写进文件、Exec 进执行、Fetch 进网络、todo/question 进元 |
| TC-SCHED-003 admit run | 空闲放行；执行通道未满放行 |
| TC-SCHED-004 agent lane queues | agent 运行满排队；队列未满仍排队 |
| TC-SCHED-005 agent lane rejects | agent 队列满拒绝，原因具名 agent |
| TC-SCHED-006 channel queues/rejects | 执行/网络通道满排队；媒体队列满拒绝，原因具名 |
| TC-SCHED-007 global dominates | 全局满时文件通道排队；全局队列满拒绝，原因具名 global |
| TC-SCHED-008 same path serial | 同路径忙排队；全局队列满拒绝 |
| TC-SCHED-009 fifty agents queue | 50 agent 进 8 跑 42 排，零拒绝（线程数不随 agent 涨） |
| TC-SCHED-010 gate tryenter peak | TryEnter 占位 + 峰值 + Leave 归还 |
| TC-SCHED-011 gate queue wakes | 占满后排队，Leave 广播唤醒到运行 |
| TC-SCHED-012 gate queue full rejects | 队列 0 帽拒绝，原因具名通道 |
| TC-SCHED-013 gate cancel timeout | 已取消/60ms 超时具名拒绝 |
| TC-SCHED-014 gate fifty peak | 50 并发峰值 ≤ agent 帽，排空零残留 |
| TC-SCHED-015 gate shared runtimes | 双 runtime 共门：lane 满排队，文件通道仍可运行 |
| TC-SCHED-016 cross-channel no-block (K79) | agent 排队时 file 运行位空闲直接 run；Enter 快径同理（排队深度≠运行占用） |
| TC-SCHED-017 meta aligned (L6) | meta 8/48 与 agent lane 对齐（C3 瞬时准入防 turn 洪泛误伤） |
| TC-SCHED-018 turn caps frozen (E4/C10) | turn 8/128；通道名 `turn`（运行位跟 turn 池走，排队位跟 C9 最大档走） |
| TC-SCHED-019 turn lane queue/reject | 小帽 2 跑 + 2 排，第 5 个具名拒绝 |
| TC-SCHED-020 turn fits C9 tiers | 默认 8 跑 + 128 排装下 C9 两档（136 ≥ 128，第 137 个才拒绝；全局 144 不先挡 turn） |
| TC-SCHED-021 turn gate tryenter/leave | turn 小帽占位/拒绝具名/Leave 后恢复 |
| TC-SCHED-022 exec admit multiplies RAM (L6) | `(running+1)×memMb ≤ RAM×60%` 纯判定；超预算排队/具名 shed |
| TC-SCHED-023 exec admit falls back to count caps (L6) | 未配帽/未知 RAM 守旧 D37 4/16 计数帽 |
| TC-SCHED-024 exec ram bytes live (L6) | `SchedExecRamBytes` 经 core `os.procinfo` 只读活读 |
| TC-SCHED-025 effective mem admission (E) | 有效 MB 单源（0→512，界内原样，界外透传）+ 拒因快照前缀稳定 |
| TC-SCHED-026 pool registry single source (目标8) | 默认经表建池；直建仅建表失败兜底 |
| TC-SCHED-027 pool same-name recap rebuilds (目标8) | 同名异上限释放旧引用按新上限重建 |
| TC-SCHED-028 pool length class frozen (目标8) | 同名异长度类复用即抛错（fail-closed） |
| TC-SCHED-029 pool snap three metrics (目标8/D-T6) | 快照 started/pending/peak 三指标 |
| TC-SCHED-030 pool registry edge guards (目标8) | 空名抛/负值钳零/Missing 释放 no-op |
| TC-SCHED-031 tool table maps all sides (D-T1) | 全表 SideEffect→通道映射矩阵无遗漏 |
| TC-SCHED-032 filelane exec uses exec lane (D-T1) | exec 工具占 exec 通道位（非 file 桶） |
| TC-SCHED-033 filelane gate full refuses (D-T1) | 通道门满具名拒绝，不进路径锁 |
| TC-SCHED-034 filelane path refusal returns seat (D-T1) | 路径拒绝归还已占通道位，无席位泄漏 |
| TC-SCHED-035 turn pool cap single source (D-T2) | `TurnCaps.MaxRunning` 恒等于 `CODE888_TURN_POOL_CAP` |
| TC-SCHED-036 normalize clamps zero (D-T8) | 运行帽 `<=0` 钳 `1`，排队帽 `<0` 钳 `0` |
| TC-SCHED-037 enter timed measures wait (D-T8) | `EnterTimed` 返回排队等待毫秒数，只观测不改判定 |
| TC-SCHED-038 cancel tombstone (D-T8) | 有界 8192；`Close` 后注册即取消；出生即咨询 |
| TC-SCHED-039 live caps pair (Q-T5) | `RunningCap/QueuedCap` 同锁同源配对读 |
| TC-SCHED-040 sched pool snapshot all (Q-T5) | 门快照 + 通道快照 + 注册表一屏聚合；nil 即零值无抛 |
| TC-SCHED-041 net media lane contention (Q-T5) | net/media 通道争用排队/拒绝具名 |
| TC-SCHED-042 exec single seat (D2-T1) | Exec 经 filelane 占 scExec 后窄槽跳过二次占位，一调用一席位 |
| TC-SCHED-043 nil gate passthrough (D2-T1) | stub 门=nil 纯检直通，不持席位 |
| TC-SCHED-044 filelane budget left pure (D2-T2) | 剩余预算 max(0,total-elapsed) 纯函数 |
| TC-SCHED-045 filelane budget expiry bounded (D2-T2) | 小预算超时具名拒绝，lane 等待有界回填 |
| TC-SCHED-046 turn shed attributed to global (D2-T3) | 工具占满全局时 turn shed 归因 global，统一前缀带码 |
| TC-SCHED-047 unknown tool fail-closed (D2-T4) | 未知工具落 file 桶，不抛不旁路 |
| TC-SCHED-048 live caps follow gate (D2-T6) | `SetLimits` 后活帽跟随，无需重建门 |
| TC-SCHED-049 last wait mirrors enter (D2-T6) | 快径 0，排队超时正值，门读数与 `EnterTimed` 镜像 |
| TC-SCHED-050 refusal prefix stable (D2-T7) | 四通道 + 全局 + exec 超限统一前缀带码与源，旧文面保留 |
| TC-SCHED-051 gate switch isolation (D2-T8) | 换门不串扰，旧门归还即空 |
| TC-SCHED-052 double leave counted (D2-T8) | 双释不抛但计数，drain 后旧行为零残留 |
| TC-SCHED-053 no path zero lock (D2-T8) | 無路径工具只走通道位，路径表零条目 |
| TC-SCHED-054 budget constant frozen (D2-T8) | 30s 总预算常量钉死，三路同源 |
| TC-SCHED-055 sched shed wait faces (G0-4) | EK_SCHED 载荷 wait 零/正 + diag wait 零/正，同源 Lane.GateWaitMs |
| TC-SCHED-056 channel tostr frozen seven plus unknown (K补刀) | 七通道名 + 未知回落 frozen，旧文面保留 |
| TC-SCHED-057 cap state exhaustive (R-G19/R-G20) | 拒因状态枚举全覆盖，无遗漏分支 |
| TC-SCHED-058 sched elapsed clamp (R-G16) | elapsed 负钳零，时钟回拨永不为负 |
| TC-SCHED-059 sched peak single source (E-T2) | peak 载荷与 shed 同函数族并列单源，键零新增 |
| TC-SCHED-060 nil gate budget enforced (E-T6) | nil 门冻结帽 + 零快照纯检：预算内放行无拒因，超预算具名 shed 不直通，不建临时门 |
| TC-JOB-GATE-001 gate slot | 后台启动占 1 席位；WaitJob 落轨后归零 |
| TC-JOB-GATE-002 gate full rejects | 门满具名 agent 拒绝 |
| TC-JOB-GATE-003 table and gate distinct | 表满与门满两道独立拒绝（表优先 job table full） |
| TC-JOB-GATE-004 shared gate registries | 双注册表共门收敛，第三个拒绝具名 |
| TC-JOB-GATE-005 turn file lane | turn ReadFile 经 file 通道位 + 同路径读锁，结果直达，双席位归零 |
| TC-JOB-HB-001 heartbeat tick/hold | running 即 +1（负基线钳零）；done/failed/cancelled 保持（负基线钳零） |
| TC-JOB-HB-002 terminal predicate | running 非终态；done/failed/cancelled 即终态 |
| TC-JOB-BP-001 breakpoint registry（P3-bp） | 空 Id/Key 拒设；同 Id 覆盖不增行；精确 Key+Enabled 命中回条目；禁点/近键/空键皆 miss；清点幂等；计数单源 |
| TC-JOB-BP-002 breakpoint turn wiring（P3-bp-wire） | 拒即暂停具名（非 user denied，不执行）；批即本次放行且不写 ApprovalStore；无确认通道暂停 fail-closed；人工门具名 `__breakpoint__:` |

---

## 4. 错误处理测试

**TC-ERR-001**：ToolResult.error 含阶段 Executing

| 输入 | 预期 |
|------|------|
| 工具执行失败 | `ToolResult.error` 含 `Executing`（或 `[Executing]` 前缀），满足 CONTRACT §5 |

**TC-ERR-002**：阶段 Authorizing / Inferring 可表达

| 输入 | 预期 |
|------|------|
| 授权失败 / 推理失败 | error 可含 `Authorizing` 或 `Inferring`；规范样例不得为无阶段纯自然语言 |

**TC-ERR-003**：WorkspaceOpFailed 含恢复建议

| 输入 | 预期 |
|------|------|
| Workspace 操作失败导致暂停 | 错误/事件携带操作名与恢复建议（CONTRACT §5） |

**TC-ERR-004**：Cancel 不做自动 Apply/Remove

| 输入 | 预期 |
|------|------|
| `Cancel()` | 不自动发出 Apply / RemoveWorktree；仅标记 Cancelled 与释放 in-flight |

---

## 5. 不变量测试

**TC-INV-001**：正向工具路径不可跳跃

| 验证方式 | 预期 |
|----------|------|
| 枚举合法邻接表 + 夹具 | Inferring → ToolPending → Authorizing → Executing 只能顺序推进（CONTRACT §4.1） |

**TC-INV-002**：Cancel Agent ≠ 丢树

| 输入 | 预期 |
|------|------|
| `Cancel()` 后查询 workspace / session 桩 | worktree 绑定与 session 仍在（D16 / CONTRACT §4.4） |

**TC-INV-003**：Cancel Workspace ≠ 丢 Agent

| 输入 | 预期 |
|------|------|
| 仅取消 workspace 操作 | Agent 状态机不被强制销毁；可进入 PausedWorkspace 或保持可恢复 |

**TC-INV-004**：Agent 只看逻辑根

| 验证方式 | 预期 |
|----------|------|
| 代码/行为审查 | runtime 不 chdir；路径语义经逻辑根 + WorkspaceCommand（CONTRACT §4.3） |

**TC-INV-005**：只发 WorkspaceCommand

| 验证方式 | 预期 |
|----------|------|
| 交互记录 | 与 workspace 的变更路径仅 `WorkspaceCommand`，无直接 libgit2 / 文件系统 API |

**TC-INV-006**：GetState 只读

| 输入 | 预期 |
|------|------|
| 修改 GetState 返回值 | 不影响后续 `GetState()` 与内部 FSM（ARCHITECTURE §7.3） |

---

## 6. 依赖约束测试

**TC-DEP-001**：无直接文件系统 IO

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | runtime 单元无业务文件读写 / AssignFile 作为 RunTurn 职责 |

**TC-DEP-002**：无直接 git / chdir

| 验证方式 | 预期 |
|----------|------|
| 代码审查 | 无 libgit2、无 chdir；worktree 变更只发命令 |

**TC-DEP-003**：允许依赖方向（含禁 core.http）

| 验证方式 | 预期 |
|----------|------|
| module-registry + uses | 允许 protocol + workspace（及经其的 permission/tools/provider **接口**）；**禁止** runtime 直接 `uses` nextpas.core.**fs / git / http / tui**；LLM 只经 `TLLMProvider`（D18） |

**TC-DEP-004**：状态机逻辑不散落

| 验证方式 | 预期 |
|----------|------|
| 设计/符号审查 | AgentState 推进逻辑集中在 runtime；tools/workspace 不私自改 AgentState |

---

## 测试矩阵

| 测试类别 | 用例 ID 前缀 | 用例数 | 优先级 |
|----------|--------------|--------|--------|
| 编译测试 | TC-COMPILE | 3 | P0 |
| 核心功能 | TC-FUNC | 14 | P0 |
| 边界测试 | TC-EDGE | 6 | P1 |
| 错误处理 | TC-ERR | 4 | P0 |
| 不变量 | TC-INV | 6 | P0 |
| 依赖约束 | TC-DEP | 4 | P1 |
| 调度策略 | TC-SCHED | 60 | P0 |
| **合计** | — | **97** | — |

> **R717 追料三文案单源（2026-10-15）**：`test_jobs` 36→37（+1 `extend texts single-source`：三纯面全串钉住 + 未知/终态双真路等值；首跑即绿；wire 零变）。
>
> **R825 sched 尾文面单源（2026-10-16）**：`test_sched` 58→59（+1 `R825 sched tail text single-source`：两叶常量全串钉住 + SchedCapStateTail 裸三态/前缀三态真路 + SchedExecAdmitReason 两拒因真路同词等值；failing-first 红转绿；wire 零变）。
>
> **R826 预算耗尽文面单源（2026-10-16）**：`test_team` 39→40 + `test_compact` 16→17（+2：`kBudgetExhaustedReason` 常量全串钉住 + Subagent/Turn 双宿主真路载荷等值 + compact 收尾 `CompactFinishWithText` 真路载荷等值（兼首覆盖 step-limit 路，新 stub host 12 面）；failing-first 红转绿（3+1 unknown identifier）；wire 零变）。
>
> **R830 turn 门禁文面单源（2026-10-16）**：`test_phase1` 218→219（+1 `R830 turn guard text single-source`：双常量全串钉住 + 同步面/机器面各 provider 缺省/非法态两腿（`RunTurnText` + `RunTurnMachine` 泵缺省仍达机器腿；非法态经新增门测友元钩子 `TRuntimeTestHook.SetStateOrd` 薄转发簇 `SetStateOrd` 注入 `asInferring`）；failing-first 红转绿（6 unknown identifier + 1 no member）；wire 零变）。
>
> **R832 hook kind 文面单源（2026-10-16）**：`test_phase1` 219→220 + `test_compact` 17→18（+2：9 叶常量全串钉住（phase1）+ 三条真路（session 生命周期 / cancel 中断——`turn_interrupt` 生产路径首覆盖 / 工具轮 tool_use+tool_result）+ 真实自动压缩路径 pre/post_compact 两 kind 真路（此前全仓零覆盖）；failing-first 红转绿（14+2 unknown identifier）；wire 零变：runtime 六单元 27 处手写 kind 字面量改 `code888.hooks` 常量引用，test_team/test_provider 按字面断言的既有腿保持绿即字节级回归证）。**R833 补刀加固**：pre/post 分型捕获拦两常量同时互调位（mutation 换位实证 17/1 红 → 原文恢复 18/0/0；round-833-mutation-red.log / round-833-testcompact-restored*.log）。

> **口径注记**：合计 92 = 本门测**规范用例数**（设计态）；实现态执行 = `tests/runtime/test_*.lpr` 11 个 lpr + `test_runner`（tui 跑器复用位，runtime 归并计）共 12 个二进制（2026-10-15 `grep -c T.Test(` 复验：checkpoint_wire 6 / compact 16 / coord 4 / interject 7 / jobs 37 / plan 7 / retry 10 / sched 58 / steer 17 / team 39 / workflow 10 / runner 12；2026-10-15 实跑 12 套件全绿 6+16+4+7+37+7+10+58+17+39+10+12=223/0/0，见 round-655-verify.log + round-717-full.log；2026-10-16 R825 复验 sched 58→59（round-825-sched.log），合计 224/0/0；2026-10-16 R826 复验 compact 16→17 + team 39→40（round-826-compact.log + round-826-team.log），合计 226/0/0；2026-10-16 R832 复验 compact 17→18（round-832-testcompact.log + 稳定性复跑 round-832-testcompact-rerun.log）+ team 40/0/0 回归（round-832-test_team.log），合计 227/0/0；2026-10-16 R833 补刀复验 compact 18/0/0（分型捕获加固后计数不变；round-833-testcompact-restored*.log）；旧11套件210为runner归并前口径；明细以注册段为准；实测以 `make test-runtime` 为准）。两者不混算。

### 覆盖对照（CONTRACT / ARCHITECTURE）

| 来源条款 | 覆盖用例 |
|----------|----------|
| CONTRACT §2 `AgentState` 全变体 | TC-COMPILE-003, TC-FUNC-001..008, TC-EDGE-006 |
| CONTRACT §3 `RunTurn` / `Cancel` / `GetState` | TC-FUNC-001..010, TC-ERR-004 |
| CONTRACT §4.1 不可跳跃 | TC-FUNC-002, TC-EDGE-001..003, TC-INV-001 |
| CONTRACT §4.3 逻辑根 / 不 chdir | TC-INV-004, TC-DEP-002, TC-FUNC-010 |
| CONTRACT §4.4 Cancel ≠ 丢树 | TC-FUNC-005/006, TC-INV-002/003, TC-ERR-004 |
| CONTRACT §4.5 PausedWorkspace 可恢复 | TC-FUNC-007/008 |
| CONTRACT §5 错误含阶段 / 恢复建议 | TC-ERR-001..003 |
| ARCHITECTURE §4 Turn 数据流 | TC-FUNC-001..004, TC-EDGE-004/005 |
| ARCHITECTURE §6 状态图 | TC-FUNC-*, TC-EDGE-*, TC-INV-001 |
| ARCHITECTURE §7.2 只发命令 / 不做 IO | TC-INV-005, TC-DEP-001..003 |
| ARCHITECTURE §7.3 GetState 只读 | TC-FUNC-009/010, TC-INV-006 |
| D1 显式 FSM / D15 / D16 | TC-INV-001..005, TC-DEP-004 |
| **D21** BindSession / RunTurnText·Message / 深快照 / Cancel 不删盘 | TC-FUNC-001..010, TC-INV-002/003/006 |
| **D18** 不直连 http；只经 TLLMProvider | **TC-DEP-003**（禁 core.http） |
| CONTRACT §6 M8 S14 有界重试 | TC-ERR-005..010（phase1） |
| CONTRACT §3.8 D37 调度策略 | TC-SCHED-001..009（test_sched：默认/映射/放行/agent 通道/通道/全局/同路径/50 agent） |
| CONTRACT §3.8 E1 门与接线 | TC-SCHED-010..015（test_sched：占位峰值/排队唤醒/队列满具名/取消超时/50 并发峰值/共享门） |
| CONTRACT §3.8 K79 跨通道 | TC-SCHED-016（test_sched：排队深度≠运行占用，跨通道排队不挡运行位） |
| CONTRACT §3.8 L6/E4 通道 | TC-SCHED-017..021（test_sched：meta 对齐 + turn 冻结/小帽/装下 C9/门占位释放） |
| CONTRACT §3.8 L6 exec 乘法/E-effective | TC-SCHED-022..025（test_sched：RAM 乘法准入/计数帽回落/活读 + 有效 MB 准入） |
| CONTRACT §3.8 目标8池单源 | TC-SCHED-026..030（test_sched：注册表单源/同名重建/长度冻结/三指标/边缘守卫） |
| CONTRACT §3.8.1 D 章 T1/T2/T8 | TC-SCHED-031..038（test_sched：全表映射/exec 占位/门满拒绝/路径归还 + 池帽单源 + 钳制/计时/tombstone） |
| CONTRACT §3.8 Q-T5 活帽/聚合 | TC-SCHED-039..041（test_sched：活帽配对/一屏聚合/net-media 竞争） |
| CONTRACT §3.8 D2 残留收口 | TC-SCHED-042..054（test_sched：单占位/nil 门/预算纯面/预算超时/饥饿归因/未知回落/活帽跟随/等待镜像/拒因前缀/换门隔离/双释计数/零路径锁/预算冻结） + TC-SCHED-055（G0-4 shed 等待双面） + TC-SCHED-056（K补刀通道名冻结） + TC-SCHED-057（R-G19/R-G20 拒因全覆盖） + TC-SCHED-058（R-G16 计时钳零） + TC-SCHED-059（E-T2 peak 并列单源） + TC-SCHED-060（E-T6 nil 门冻结纯检） |
| CONTRACT §3.8 E2 后台接线 | TC-JOB-GATE-001..004（test_jobs：占位落轨释/门满具名/表门两道/双注册表共享门） |
| CONTRACT §3.8 E3 文件 lane | TC-JOB-GATE-005（test_jobs：turn 双门贯通读+双席位归零） |

### M8 S14 重试门测（tests/phase1，独立注册）

| 用例 | 断言 |
|------|------|
| runtime retry rate limited (S14) | 429 重试 1 次后成功；CallCount=2；end Idle |
| runtime retry transport (S14) | transport 重试 1 次后成功；CallCount=2；end Idle |
| runtime retry context overflow no (S14) | context overflow 不重试；CallCount=1；Failed + 抛出 |
| runtime retry event retry-after (S14) | 事件含 state/attempt/max/error_code/delay_ms=RetryAfter/reason（JsonBuilder 转义） |
| runtime retry backoff cap event (S14) | 指数退避 + 封顶：attempt1 delay=initial、attempt2 delay=capped |
| runtime retry cancel during backoff (S14) | 等待中 Cancel → 不再调用 provider；状态 Cancelled（不落 Failed） |
| runtime retry re-infer (S14) | 工具后 re-infer 走同一重试路径：tool round + 重试 + 成功 = 3 次调用 |
| runtime retry exhausted (S14) | 1 初始 + maxRetries 次重试后 Failed + Event + 原错误抛出 |
| runtime compaction disabled (S15) | budget=0：overflow 立即 Failed，无摘要调用 |
| runtime compaction succeeds (S15) | overflow → 摘要 → 重试成功：3 次调用、mrSystem 摘要、meta_compacted、Idle |
| runtime compaction exhausted (S15) | 重试仍 overflow 且预算用尽：Failed + 抛出，无第 4 次调用 |
| runtime compaction summary fails (S15) | 摘要调用失败：Failed + 原错误抛出，无重试 |
| runtime stream observer main (S16) | 主路径按序收到 text delta + message_end |
| runtime stream observer re-infer (S16) | 工具轮与 re-infer 轮 delta 均被观察 |
| runtime stream observer compaction (S16) | 压缩摘要调用 delta 也被观察 |

---

本文件作为 runtime 模块的 focused gate 测试规范。所有 P0 用例必须通过后方可进入下一阶段。


## I01a-d3 执行后错误与文件事实

`build/bin/test_phase1 --filter="runtime file facts"` 从真实 RunTurnText→生产 ApplyPatch/WriteFile→规范结果→message_appended→销毁 runtime/session→LoadSession：部分失败、fulfilled Boolean + 失败结果、False 空错误fallback、成功、连续覆盖、dry-run、权限拒绝、真实输出截断八项。元数据来自实际写盘；两个窄调用适配器仅改变 Boolean/错误文本，长正文适配器仅扩模型正文。恢复前再次修改工作文件，证明快照来自持久事件。负控清掉 NormalizeInvokedToolResult 的快照回填须点名三条错误路径失败。

受影响回归：test_phase1 全套（工具loop/审批/错误/事件）、test_runtime、test_parallel（共享私有归一化被波次worker调用）、test_acp。没有新增 CLI/config/公开API，继续保持文件事实协议与 provider wire 分离。


## I01a-d4 全目标锁与根身份（R23）

`test_parallel --filter="R23 runtime patch locks"` 通过双真实RunTurnText→权限→lane→生产ApplyPatch/ReadFile。Invoke适配器只暂停holder并委托实际工具；锁表等待计数作为竞争已到达的屏障见证。覆盖第二目标、纯删除、相对/绝对别名、不同根同名、反序、已部分取锁时取消、真实并行读与Invoke异常；释放后检查磁盘/结果/通道席位/路径清槽。finally先释放屏障并join，drain失败fail-fast，避免释放仍被worker引用的夹具。

`test_sched --filter="R23 full lane"` 直驱同一FileLanePaths/ToolWaveItemOf/FileLaneAcquireBudget，覆盖全目标排序去重/后目标冲突/原文件名前导空格、后锁超时和拒绝hook异常后的部分归还/重试/重复Release、坏patch拒绝。共11新增门。旧首+++提取两条真runtime负控与遗漏根连接的绝对别名负控必须各红；恢复源码hash一致后跑runtime模块、phase1、ACP与server agent直接消费者。

完整项目门结果继续对应R21冻结提交，后继局部增量采用最小充分回归。无新配置；lane低层相对路径调用方补显式绝对LogicalRoot，绝对键调用与无路径工具保持兼容。
