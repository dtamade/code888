# hooks CONTRACT.md

> code888/hooks — 钩子契约（Phase 0）

## 1. 模块职责

钩子层提供事件驱动扩展点（PreToolUse / PostToolUse / SessionStart 等），允许插件或外部代码注入自定义行为。

## 2. 公开类型

```pascal
type HookType = enum {
  PreToolUse
  PostToolUse
  SessionStart
  SessionEnd
  BudgetExhausted
  WorkspaceEvent
  PreCompact
  PostCompact
  TurnInterrupt
}

type HookContext = record
  event   : Event   // protocol TEvent 完整事件：Kind≡事件名，Payload≡data
  session : Session // 只读会话引用；可为 nil
end;
```

## 3. 核心钩子契约

```pascal
function RegisterHook(hookType: HookType, callback: HookContext -> void): HookId
function DeregisterHook(id: HookId): void
```

### 3.1 门档与选择器（M10 S4/S5 落地）

> 对照：grok-build GateKind（Observe/Tool/Stop）、codex matcher 别名去重。
> S4 = matcher + 三档门语义；S5 = 来源/信任分层（config 键）。对照记录：docs/reference-codebases.md §3.11。

- **GateKind 三档**：
  - **Observe**（`gkObserve`）：观察型（默认；fire-and-forget，不改主流程）。`RegisterHook` / `RegisterObserveHook` 注册。
  - **Tool**（`gkTool`）：工具门（可 Block 单次工具执行）。须先 `SetToolGateEnabled(True)`；回调返回 `hdBlock` → `Fire` 返回 `hfrBlocked` → 执行体把该 tool_call 替换为 blocked 错误 tool_result，流程继续。
  - **Stop**（`gkStop`）：停门（终止整轮 turn；触发即停，其余回调不再派发）。回调返回 `hdStop` → `Fire` 返回 `hfrStop` → runtime 落 `turn_finished{hook_stop}` 后正常 Completing→Idle 收尾。
- **matcher 语义**：注册时可选匹配器，**注册时预编译**（小写归一，大小写不敏感）；空 matcher = 全量：
  - `gkObserve` 匹配事件 Kind（`AEv.Kind` 小写比较）；
  - `gkTool` 匹配 payload 的 `tool` 字段（经 nextpas.core.json 解析；非 JSON / 缺字段 / 非字符串 → 不匹配）；
  - **`gkStop` 忽略 matcher（全量匹配）**。
- **裁决聚合**：`Fire` 门档先行（按注册序；任一 `hdBlock`/`hdStop` 立即返回，deny-wins fail-closed），observe 后行（仅当门全过）。门回调异常视同 `hdBlock`（fail-closed）。observe 回调异常仍单点隔离（TC-ERR-003）。
- **来源信任分层（S5）**：
  - `SetTrustedSources(['config', ...])` 声明信任来源白名单；`''`（空串）= 内部来源始终信任。
  - `gkTool` 注册须 `SetToolGateEnabled(True)` 且来源受信任；`gkStop` 注册须来源受信任；`gkObserve` 无限制。违反 → `RegisterGateHook` 返回 `0`（拒绝，fail-closed）。
  - 配置转发（runtime.ApplyConfig，注册表非 nil 且 `hooks.tool_gate=true` 时）：`hooks.tool_gate`（bool 总开关）+ `hooks.trusted_sources`（string array）。
- **兼容**：`RegisterHook` 签名不变；`Fire` 由 procedure 变为返回 `THookFireResult` 的 function（现有调用方忽略返回值仍兼容）。

### 3.2 外部执行器（已落地，2026-08-15）

> **状态**：`落地`——实现 + 门测 48 项全绿（test_hooks 24→30→45→46→47→48；落地时 EXEC-* 6 项，现行含 K105/B81/B122/K5.3/S6/P2-86/P2-87/P2-109 增量）；激活条件 1/2 均已满足（module-registry 审查结论与门测见 [EXECUTOR.md](./EXECUTOR.md)）。
> **口径注记**：48 = 实现态执行 `tests/phase1/test_hooks.lpr`（2026-10-15 `grep -c T.Test(` 实测 48；第 48 腿为 P2-109 `GateTimeoutText` 单源腿，见 §3.2 末；“47 项”为 P2-109 落地前计数，本轮纠正）；规范态见 `tests/focused-gate.md`（45 用例设计态）。两者不混算。
> **动机**：同步核（§3.1）的「回调快速返回」君子协定对慢回调（网络审计、跨进程插件协议）不友好；三家对照均有回调外置形态（见下）。
> **定位**：可选投递目标，不改变同步核；未设置时行为与现状完全一致（向后兼容，#3a）。

对照（§0.3 强制；实证核验 2026-08-15，见 reference-codebases §3.11）：

| 仓 | 外部回调形态 | 门裁决 |
|----|--------------|--------|
| codex | command hooks 跨进程（外部目录管理，同步执行外部命令并等待结果） | 同步等待 |
| opencode | 插件事件面（事件投递进插件沙箱，异步） | 无门档分级 |
| grok-build | event 管道 actor 队列（异步派发） | GateKind 门结果 **fail-open** |
| **code888 选择** | 同步核冻结 + 外部执行器**可选**投递 | 门裁决保持 **fail-closed**（拒 grok fail-open）；observe 可 fire-and-forget |

接口形状（落地版：`Post`/`InvokeGate` 携带回调参数——PREVIEW 只传 Ctx 无法表达「执行哪个回调」，`Fire` 负责遍历匹配条目、逐个投递）：

```pascal
type THookExecutor = interface
  // observe 回调投递：立即返回；执行器须保证同一次 Fire 内按注册序执行（FIFO）
  procedure Post(const ACb: THookCallback; const ACtx: THookContext);
  // 门（Tool/Stop）回调：投递并等待裁决，等待须有界；超时/异常/投递失败 → hfrBlocked
  // ATimeoutMs：毫秒；>0 按此等待，<=0 走执行器实例默认（生产 5000ms）
  function  InvokeGate(const ACb: THookGateCallback;
    const ACtx: THookContext; ATimeoutMs: Int64): THookFireResult;
  // 优雅关闭：排空后返回；调用方须在 runtime 销毁前调用
  procedure Shutdown;
end;

// 可选注册（单例）：nil/未设置 = 同步核（现状）
procedure SetExternalExecutor(AExecutor: THookExecutor);
```

- **超时分级（K105）**：`RegisterGateHook` 默认 `5s`（负值→5；`0`=显式走执行器默认，测试用）；
  `RegisterStopGateHook` 非正→`600s`；`GateTimeoutSecOf` 可查注册值；
  外部路径 `TimeoutSec<=0` 按执行器默认等待，`GateLastError` 记
  `timed out after executor-default timeout (GATE_EXIT_CODE=2)`（不断言具体毫秒）；
  具体值按注册记 `timed out after <ms>ms (GATE_EXIT_CODE=2)`。
- **observe 限流**：外部路径同类型 `10ms` 窗内只裁决门、丢弃 observe 投递（紧循环合法丢弃，门测以 `15ms` 间隔绕过）。
- **失败文案口径**：`GateLastError` 的 `timed out after` 前缀为 fail-closed 统一文案，
  不区分决策阻断（`hdBlock`）与真实超时/异常/投递失败——三者同归 `hfrBlocked`，
  调用方按拒绝处理即可，无需区分。
- **确认错误文面单源（P2-86/P2-87）**：`ConfirmDenyMessage`（B69/B81：拒因形）+
  `ConfirmCallbackFailedText`（确认回调失败形，turn 双分支 + 子代理单分支三消费；
  B87/B88 确认梯子终端分支由 phase1 RunCase 钉住字面）+
  `NeedsConfirmText`（无回调待确认形，turn 单分支 + 子代理单分支双消费；
  B87/B88 确认梯子无回调分支由 phase1 RunCase 钉住字面）——纯函数唯一文本环，
  生产/门测同词消费，改词即红；phase1 门测期望经既有 hooks 边拼串，
  turn/subagent 经既有 hooks 边直调，零新依赖边。
- **门超时/拦截文面单源（P2-109）**：`GateTimeoutText`（超时形，外部显式腿 +
  同步核超时腿双消费）+ `GateBlockedTimeoutText`（拦截形，同步核 hdBlock
  腿消费 = 前缀 + 超时纯函数同词）——叶常量 `kGateTimeoutPrefix` /
  `kGateBlockedPrefix` 唯一文本环，生产三腿同词消费，门测 hooks 纯面直测
  一腿钉住，改词即红；执行器默认腿分属它文不动；零新依赖边。

不变量 #3a-#3e 已并入 §4 #3（2026-08-15 落地修订）。内置参考实现 `THookExecutorImpl`（`code888.hooks.executor`）：专用消费者线程保 FIFO + 有界任务队列 + gate 有界等待裁决（超时/异常/投递失败 → `hfrBlocked` fail-closed）+ Shutdown 排空后 join。设计详文见 [EXECUTOR.md](./EXECUTOR.md)。B21 加固：构造容量 `<1` 抛错、构造超时 `≤0` 回落默认、荒谬等待（溢出域）不投递直接拒绝。

激活条件（实现本小节时须全部满足，2026-08-15 已达成）：

1. ✅ **module-registry 审查**：调度单元 = `nextpas.core.thread`（同步原语：平台线程 + 同步 channel + 有界等待），**非** `core.async`（事件循环，等待皆回调式，主线程无法同步等 gate 结果）；registry hooks 行已更新。
2. ✅ 本小节「PREVIEW → 落地」：CONTRACT 版本升格（本文件）+ ROADMAP §8 登记 + 门测 6 项（EXEC-ORDER / EXEC-GATE block+stop / EXEC-TIMEOUT / EXEC-DISPATCH / EXEC-SHUTDOWN）（2026-08-15 落地口径；现行 45 项全绿，见 focused-gate 计数口径）。

### 3.3 中断事件（M10 S6 落地）

> 对照：codex 中断钩子（中断前落 transcript、输入带 session/turn/permission-mode、超时归一）。
> 本仓只借事件语义，不抄其 command/MCP 双 handler（执行面复用 §3.2 现有 executor）。

- **事件**：`htTurnInterrupt`（Kind `turn_interrupt`，枚举末尾追加，序号 8 冻结）。
- **触发点**：`TRuntime.Cancel` / `TRuntime.RequestCancel` 偏好门通过后、取消生效前；
  无绑定会话时不触发（无只读上下文可传）。
- **载荷**：`HookPayloadTurnInterrupt` 单源（`session_id` + `source='cancel'|'request_cancel'`；
  runtime 无 turn-id 字符串面，不自造——来源字段即区分）。
- **observe-only**：裁决忽略，取消必行（用户取消不可被 veto 困住）；
  门回调仍走既有超时分级（默认 5s，可按注册覆盖），超时 fail-closed。
- **落盘**：`Cancel` 路径 Fire 前先 `FlushPersist`（钩子看到已落盘 transcript，
  既有取消后 Flush 保留）；`RequestCancel` 线程安全路径不 Flush（由 turn 侧承担）。

## 4. 不变量

1. 钩子必须在特定阶段前执行（PreToolUse 在执行前）
2. 任何层改动必须先读此 CONTRACT
3. 钩子调用不可阻塞主流程（外部执行器路径见 #3a-#3e）：
   - **#3a** 未设置外部执行器（默认）：`Fire` 只做纯内存同步遍历（无 IO/网络/LLM/工具执行/等待；现状冻结）。
   - **#3b** 设置后：observe 经 `Post` 投递即返（主流程不等待）；门经 `InvokeGate` 投递 + **有界等待**裁决，超时/异常/投递失败 → `hfrBlocked`（fail-closed，与 §3.1 门语义一致）。
   - **#3c** 执行器须保证同一次 `Fire` 内回调按注册序执行（FIFO），否则违反 §4.2 顺序契约。
   - **#3d** 跨线程只读性：`HookContext` 含只读 `Session` 引用，投递跨线程时实现方须保证其只读访问线程安全（Event 快照投递或 session 只读面）；无法保证时禁止投递含 `session` 的上下文。
   - **#3e** 生命周期：`SetExternalExecutor(nil)` 或执行器 `Shutdown` 后不得再触发；owner 须在 runtime 销毁前 `Shutdown`（防悬垂投递）。
   - 同步核回调仍须快速返回；observe 阻塞由回调注册方负责（与 runtime 观察者同一契约模型）。
4. 核心能力若在 nextpas.core 更合适，必须反哺

## 5. 开发契约

- 任何改动前必须先读此 CONTRACT
- 补丁只能在现有模块里加字段/方法，绝不跨模块塞逻辑
- 钩子实现必须通过 protocol 传递 Event

## 6. hook kind 文面单源（2026-10-16，R832）

`THookType` 是九值封闭枚举，其 **kind 字符串** 是并行的对外文面：经
`TRuntimeEnv.FireHook` 落 `TEvent.Kind`（外部执行器跨进程解析的 wire 契约），
同时是 matcher 的过滤键（`tests/phase1/test_hooks.lpr` 按 kind 匹配）。此前
9 种 kind 在 runtime 六单元里手写 27 处（turn 13 / filelane 2 / runtime 4 /
compact 5 / hosts 2 / subagent 1），改词须多改。

收敛：本单元接口 const 块立 9 叶常量（与 `THookType` 同域共处，零新依赖边）：

| 常量 | 值 |
|---|---|
| `kHookKindToolUse` | `tool_use` |
| `kHookKindToolResult` | `tool_result` |
| `kHookKindOomKilled` | `oom_killed` |
| `kHookKindSessionStart` | `session_start` |
| `kHookKindSessionEnd` | `session_end` |
| `kHookKindTurnInterrupt` | `turn_interrupt` |
| `kHookKindPreCompact` | `pre_compact` |
| `kHookKindPostCompact` | `post_compact` |
| `kHookKindBudgetExhausted` | `budget_exhausted` |

- 六消费单元均已 `uses code888.hooks`：**零新依赖边**；`htWorkspaceEvent` 的
  kind 是动态事件名（`WorkspaceEventKindToStr`），不列常量。
- `server.schema` 的 `eventKinds` 列表（5 处同值）不在本轮：schema 未 `uses hooks`，
  且该列表是被门测钉住的公开 API 契约，留后续轮次评估。
- 测试：`test_phase1` `R832 hook kind text single-source`（9 常量全串 + session
  生命周期 / cancel 中断 / 工具轮三真路，其中 `turn_interrupt` 生产路径首覆盖）；
  `test_compact` `R832 compact hook kinds single-source`（真实自动压缩路径断言
  `pre_compact` / `post_compact` 两 kind 等值——此前两 kind 全仓零覆盖）。
- wire 零变：27 处仅将字面量替换为常量引用；既有按字面断言的
  `test_phase1` / `test_team` 腿保持绿即字节级回归证（改词即红）。

---

本文件作为 hooks 层稳定契约。后续所有模块契约都必须与此对齐。