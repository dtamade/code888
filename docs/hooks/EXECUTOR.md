# hooks 外部执行器 — 设计与模块审查记录

> 状态：**已落地（2026-08-15）**——CONTRACT §3.2 PREVIEW → 落地；激活条件 1/2 达成。
> 目标：把 CONTRACT §3.2 的 `THookExecutor` 落地为可选投递目标，同时**冻结同步核现状**（#3a）。

## 1. 激活条件 1：模块审查结论（调度单元）

module-registry `hooks` 行允许「可选 `core.async / core.event`」，并注明「引入外部执行器须先改 CONTRACT #3 非阻塞不变量并重新过本表审查」。

本刀审查结论：**调度单元 = `nextpas.core.thread`（同步原语：平台线程 + 同步 channel + future），而非 `core.async`（事件循环）或 `core.event`（同步总线）**。

| 候选基建 | 特性 | 判定 |
|----------|------|------|
| `core.event` | 同步总线，`Post` 带队列但队列满静默丢、无有界等待裁决 | **拒**：非异步、无 gate 有界等待能力 |
| `core.async` | 事件循环驱动，所有等待是**回调式**（condvar/shutdown/timeout 都经 `loop.Post` 回调），主线程无法同步阻塞等 gate 结果 | **拒**：CONTRACT §3.2 gate 需要「投递 + 有界等待裁决」，是同步阻塞语义 |
| **`core.thread`** | 平台线程 `platform_thread_*` + `generic TChannel<T>.ReceiveTimeout`（有界阻塞）+ `generic TFuturePromise<T>.WaitTimeout`（有界等待 result） | **选**：gate 主线程有界等待、observe fire-and-forget、专用单消费者线程保 FIFO 全部可用同步原语直接支撑 |

> 线程初始化：`nextpas.core.thread.init`（Linux = cthreads 安装点，替代 FPC 裸 cthreads），executor `uses` 其门面即可安全启线程。core.tui.task 已走同路径（已验证可链接）。

## 2. 实现形态定案

新增单元 **`code888.hooks.executor`**，提供内置参考实现 `THookExecutorImpl`（不破坏同步核，未设置时行为与现状完全一致，CONTRACT #3a）。

### 接口形状修订（PREVIEW → 落地）

PREVIEW 的 `Post(const Ctx)` / `InvokeGate(const Ctx)` 只传上下文，无法表达「同一次 Fire 内执行哪个回调」。落地修订为**携带回调参数**（`Fire` 负责遍历匹配条目、逐个投递）：

```pascal
type
  THookExecutor = interface
    procedure Post(const ACb: THookCallback; const ACtx: THookContext);
    function  InvokeGate(const ACb: THookGateCallback;
      const ACtx: THookContext; ATimeoutMs: Int64): THookFireResult;
    procedure Shutdown;
  end;

procedure SetExternalExecutor(AExecutor: THookExecutor);   // 单例；nil = 同步核
```

> `ATimeoutMs`（毫秒；`<=0`=执行器实例默认，`CODE888_HOOKS_GATE_TIMEOUT_MS`）为 K105
> 分级超时落点：`Fire` 按条目 `TimeoutSec` 换算传入（`0` 透传执行器默认）；
> 代码签名另有同名默认值（`=CODE888_HOOKS_GATE_TIMEOUT_MS`），调用兼容。

### 内部结构

```
THookExecutorImpl
 ├─ 一个专用消费者线程（保 FIFO #3c；单消费者顺序执行）
 ├─ 一个「有界」FIFO 任务队列（generic TChannel<TExecItem>，容量可配）
 ├─ gate：投递 + 响应槽（互斥锁 + 条件变量，有界等待裁决；超时→hdBlock）
 └─ Shutdown：置终止标志 → 关闭队列 → 排空 → join 消费者线程（#3e）
```

- **observe `Post(Cb, Ctx)`**：把「Cb + Ctx 快照」打包 `TrySend` 进 FIFO **立即返回**（主流程不等待）。**队列满 → 丢弃该条（不阻塞主流程，对齐 core.event 满队列静默丢）**。消费者线程按 FIFO 顺序执行，单回调异常隔离（对齐同步核）。
- **gate `InvokeGate(Cb, Ctx)`**：投递「Cb + Ctx + 响应槽」；主线程 `platform_condvar_timedwait(GateNs)` 有界等待；
  - 得裁决 `hdContinue/hdBlock/hdStop` → 原样返回；
  - **超时 / 队列满（投递失败）/ 执行体抛异常 → `hdBlock`（fail-closed，对齐同步核 deny-wins）**。
  - **超时竞态**：超时返回后消费者可能尚未执行该 gate 项——响应槽用**引用计数**（主线程+消费者各持 1），最后释放者销毁；超时后主线程释放自己那份即返回，消费者稍后写槽并释放，无 use-after-free。
- **Shutdown**：置终止标志 → 关闭 FIFO（唤醒消费者）→ join 消费者线程 → 返回。须在**无在途 Fire 的静态时刻**调用（契约 #3e owner 责任）；`SetExternalExecutor(nil)` 或 `Shutdown` 后 `TrySend` 失败 → observe 丢弃、gate `hdBlock`（#3e fail-closed 兜底）。
- **构造校验（B21）**：容量 `<1` 构造期抛错（无缓冲 `TrySend` 需握手等待，违 #3b 投递即返）；构造超时 `≤0` 回落默认 5000ms。
- **荒谬超时（B21）**：`InvokeGate` 等待 `>High(Int64) div 1000000`ms（毫秒转纳秒必溢出）→ 不投递直接 `hdBlock`（fail-closed）。

### 并发边界（对应 #3d 跨线程只读）

- `HookContext` 的 `Event` 在投递时取**不可变共享快照**（`Ctx^ := ACtx`；
  `TEvent.Payload` 为不可变 string，managed 引用计数共享即跨线程安全，
  非逐字节堆深拷贝——措辞以此为准）；主线程的 `AEv` 在 `Fire` 返回后释放不影响执行器。
- `Session` 是只读引用（CONTRACT 已约定）；消费者线程按 `Session` 只读面访问。**契约要求**：无法保证只读安全时，回调实现方不得投递含 `Session` 的上下文（#3d 原样保留，内置实现不越权）。

### 附：命令门（K105 `InvokeGateCommand`，执行器扩展面）

- `THookExecutorImpl.InvokeGateCommand(ACmd, ATimeoutSec)`：经
  `Command('/bin/sh').Arg('-c').Arg(ACmd).Timeout(...).NewProcessGroup.MaxOutput(64KiB)`
  执行外部命令并统一杀组；超时/异常/投递失败 → `hfrBlocked`（fail-closed）。
  退出码 `GATE_EXIT_CODE=2` 恒为拒绝信号；`0 + 非空 StdOut` 方为放行，
  其余一律 `hfrBlocked`（`GateLastError` 记 `timed out after ...` 前缀）。
  门测：`TestGateInvokeCommandTimeout`（K105）。同步核无此面，纯执行器扩展。

## 3. Fire 分发改写（接线，不重构同步核）

`THookRegistry.Fire` 保持同步核为默认路径。**设置外部执行器后**，`Fire` 走外部分发：

```
Fire(AType, AEv, ASession):
  if FExternalExecutor = nil:
      → 现有同步核（gate 先行 / observe 后行 / 快照 / 异常隔离）【不动】
  else:
      Ctx := (AEv, ASession)
      for gate in matched gate entries:
          D := Executor.InvokeGate(gate.GateCb, Ctx)；  // 有界等待
          if D in {hdBlock, hdStop}: return hfrBlocked/hfrStop  // deny-wins
      for observe in matched observe entries:
          Executor.Post(observe.Cb, Ctx)                 // 投递即返，FIFO
      return hfrContinue
```

- matcher 匹配逻辑（`Matches`）仍同步在注册表内执行（纯内存，不阻塞主流程，且决定投递目标）。
- 快照语义保留：`Fire` 外部路径同样对当前条目快照后再投递，回调内 Register/Deregister 不破坏本轮遍历（对齐 TC-ERR-003）。
- `SetExternalExecutor` 单例；非 nil 时覆盖同步核；nil→恢复同步核。线程安全：设置/清除须在无并发 Fire 的静态时刻（生命周期归 owner，契约 #3e）。

## 4. CONTRACT #3 不变量修订草案（激活条件 2）

现 #3 原文：

> 钩子调用不可阻塞主流程：调度器（Fire）只做纯内存注册表遍历（无 IO/网络/LLM/工具执行/等待）；回调须快速返回，阻塞由回调注册方负责……

修订为（覆盖外部执行器路径）：

- **#3a** 未设置外部执行器（默认）：`Fire` 纯内存同步遍历（现状冻结）。
- **#3b** 设置后：observe 经 `Post` 投递即返（主流程不等待）；门经 `InvokeGate` 投递 + **有界等待**，超时/异常/投递失败 → `hdBlock`（fail-closed）。
- **#3c** 执行器保证同一次 `Fire` 内回调按注册序执行（FIFO）。
- **#3d** 投递跨线程时 `Event` 为不可变快照；`Session` 只读访问线程安全由投递方保证，否则不得投含 session 的上下文。
- **#3e** `SetExternalExecutor(nil)` 或执行器 `Shutdown` 后不得再触发；owner 须在 runtime 销毁前 `Shutdown`。

「不可阻塞主流程」的边界随 #3b 明确：**observe 永不阻塞主流程**；**gate 允许有界等待（本就有裁决语义），超时上限 fail-closed**——不违反「回调须快速返回」对 observe 的约束，gate 的有界等待是 CONTRACT §3.2 明确定义的例外。

## 5. 门测清单（激活条件 2）

新增 EXEC-*（并入 `tests/phase1/test_hooks.lpr` test-hooks 目标；落地时 5 项，文件名单源 `test_hooks.lpr`，无独立 `test_hooks_executor.pas`）：

| 用例 | 覆盖 |
|------|------|
| EXEC-ORDER | observe 同一次 Fire 内按注册序执行（FIFO） |
| EXEC-GATE-FAILCLOSED | gate 返回 Block/Stop → Fire 返回 hfrBlocked/hfrStop |
| EXEC-TIMEOUT | gate 超时（不响应）→ Fire 返回 hfrBlocked（fail-closed 有界） |
| EXEC-DISPATCH-FAILURE | 投递失败（队列满/Shutdown 后）→ gate = hfrBlocked、observe 丢弃不崩 |
| EXEC-SHUTDOWN | Shutdown 排空 + 之后不再投递 + join 干净返回 |
| EXEC-CAPACITY（B21） | 容量 `<1` 构造期抛错（fail-fast） |
| EXEC-GATE-OVERFLOW（B21） | 荒谬超时不投递直接 `hfrBlocked`（fail-closed） |
| EXEC-TIMEOUT-DEFAULT（B21） | 构造超时 `≤0` 回落默认 5000ms |
| K105/B81/B122/K5.3/S6 | 超时分级 5s/600s + 命令门 + 拒文/载荷单源 + burst FIFO + 中断门（见 focused-gate 覆盖对照） |

## 6. 试点接线

内置实现 + `SetExternalExecutor` 即可开箱启用；**默认不注入**（同步核现状，向后兼容）。试点场景：测试中验证 runtime 五触发点经外部执行器仍正确消费 `hfrBlocked/hfrStop`（复用 `TestRuntimePreToolBlocked/Stop` 语义，换执行器路径）。

## 7. 三仓对照补充

CONTRACT §3.2 对照表已定 code888 选择（同步核冻结 + 可选执行器、门 fail-closed、observes fire-and-forget）。实现阶段新增判定：**调度单元选型**——codex 命令钩子同步 await 外部命令（同步阻塞等待）、opencode 插件异步投递、grok-build actor 队列异步派发门 fail-open；code888 取**同步阻塞有界等待 gate（类 codex 同步等待）+ observe 异步 fire-and-forget（类 opencode/grok 异步投递）+ 门 fail-closed** 的组合，且全部基于 `core.thread` 同步原语（不引入第二套调度器）。

## 8. 验收

- ✅ `make check-modules`（54 单元全绿，executor 依赖方向合规：hooks→core.thread）。
- ✅ `make test-hooks` 48 绿（实现态执行口径；落地时 30 = 原 24 + EXEC-* 6 项；45 为规范/设计态计数，两口径见 hooks CONTRACT §3.2 口径注记）；全量 13 目标/33 套件绿（2026-08-15 落地口径，现行以 gen-test-count 为准）。
- ✅ `make docs-check` 绿。
- ✅ ROADMAP §8 登记；CONTRACT §3.2「PREVIEW → 落地」版本升格；module-registry hooks 行更新（调度单元=core.thread）。

### 实现要点备忘（复现/审查用）

- 门测线程安全：EXEC 用例的 `GLog` 用 `TPlatformMutex` 保护（worker 线程与主线程并发访问 FPC string 数组非线程安全，首跑 AV 已修）。
- 生命周期：测试用接口变量持有执行器（`Impl := nil` 触发引用计数归零自动 Free），避免 `TInterfacedObject` 与显式 `Free` 的 double-free。
- 线程驱动：程序 uses 首部须 `nextpas.core.thread.init`（Linux=cthreads），否则 Runtime error 232。
