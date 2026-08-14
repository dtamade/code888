# M12 S13 server 同 sessionId 跨连接串行互斥 — 设计

> 依据 reference-codebases §3.5（Headless/LSP/RPC）。本刀兑现 S12 拒绝清单里「session driver 独占/互斥（S13 待定）」：同 sessionId 跨连接的执行**全局串行**，并保证后到者看到先到者的结果（锁内 reload）。

## 1. 问题界定

- **现状（S12）**：每连接独立 `TAgentServer`（内存 session 池）+ home 磁盘共享。同 sessionId 的两个连接各自 `TRuntime` **并发** `RunTurnText` → 两个推理线程同时跑、同时 `PersistEventLine` 写同一 `events.jsonl`：
  1. 事件流交错 → 磁盘历史乱序；
  2. 双方内存态分叉 → 各持旧快照，A 的结果 B 看不到；
  3. 并发 append 写竞争 → 行交错/丢行。
  S12 靠「幂等 create + 磁盘兜底」保证**不崩不丢**，但不保证**正确串行**。
- **契约要求**：CONTRACT §3.1 daemon「允许多客户端连同一进程」+ 未实现行「同 sessionId 跨连接并发独占/互斥（driver 语义，留 S13）」。
- **不变量**：
  1. 同 sessionId 的 create/turn **全局 FIFO 串行**（不并发跑两个 turn）
  2. **不同 sessionId 完全并行**（S12 并发能力不降——性能）
  3. 等待 = **阻塞等待**（零 CPU 空转——性能）
  4. 后到者在锁内 **reload**：执行前从磁盘重建最新内存态（B 看到 A 的结果）
  5. 事件仍**只回本连接**（S12 不变量保持，零广播成本）
  6. 读路径（state/get、documents、initialize…）**不碰锁**（无锁快路径——性能）

## 2. 三仓对照（S13 视角）

| | codex（exec-server） | opencode（v2 server） | grok-build（leader） |
|--|----------------------|----------------------|----------------------|
| 第二客户端同 session | **拒绝** `-32010`（活跃连接归属，`session_registry.rs`） | **排队 join** 同一 drain（`run-coordinator.ts` run() → Deferred.await done） | **软独占**：普通请求全放行，driver 只约束反向请求（`session_driver` HashMap） |
| 互斥原语 | tokio Mutex(全局 map) + std Mutex(per-session 状态) | Fiber + Deferred（join 合并 + wake 合并为 1 位） | 单事件循环零锁 + 每 session 一个 OS 线程 actor |
| 断连 | 30s TTL 恢复 + 进程环形缓冲按 seq 回放 | run 继续（状态在 SQLite + 总线，连接只是 SSE 消费者） | driver 顺位转移 + load live 缓冲 4096 条 |
| 事件流 | 单订阅者独占 | 全局广播 + location 过滤 | 广播全部订阅者 |
| 取消 | 进程级 terminate（与连接无关） | 全局 fiber interrupt 跨连接传播 | cancel 打 prompt pin + 中断类别注入 |

**code888 选择**：

- **per-session FIFO 串行（排号制门闩）**：跨连接共享 `TSessionGateTable`，acquire/release 围绕 per-session 的 `(Next, Grant)` 计数 + condvar。**借** codex 的 per-session 细粒度（拒全局锁：跨 session 必须零互扰）；**借** opencode 的「等待不拒绝」（D24 编辑器 + CLI 共享 session 是常态，拒绝=UX 差）；**拒** codex 拒绝式（code888 无进程 attach 恢复点——实例即进程内存，无 TTL 可谈）；**拒** opencode 的 join 合并（其合并针对「同一 prompt 的多次 wake」——code888 是请求-响应模型，每次 turn 独立执行，无合并语义）。
- **排号制（ticket）而非等待队列**：acquire 取 `My := Next++`，等待 `Grant >= My`；release `Grant++ + Broadcast`。严格 FIFO、无队列数据结构、无 owner 状态；等待者全部唤醒自查（编辑器连接量级，广播成本可忽略）。**拒**忙轮询（性能：condvar 阻塞，睡眠零空转）。
- **锁内 reload（磁盘为真相）**：执行前 `CountEventLinesOnDisk > 本实例已加载数` → `LoadSession` 重建 entry。**借** codex「恢复点」思想但无 TTL——`PersistEventLine` 即时落盘，磁盘恒为真相，任意时刻恢复都正确；**超越** codex 30s TTL 窗口（超时杀进程、恢复点有窗口性）。**拒** opencode 的 SQLite durable inbox（code888 无 DB 依赖，events.jsonl 已足够）。
- **拒 driver 概念**：grok 的 driver 只约束「反向请求」（driver-only 消息、cron 注入）——code888 **无反向请求通道**（S4 hooks 事件单向推送），driver 语义无载体。**拒 grok 广播事件流**：S12 不变量「每连接事件只回本连接」保持——多连接共享 session 的一致性由「互斥 + 磁盘 + reload」提供，零广播成本（性能）。
- **无锁读路径**：state/get、documents、initialize 等读本连接实例快照（语义 = 当前视图，不保证磁盘最新——契约写明）。**借** grok「主循环单写多读」思想。
- **cancel**：S6 语义不变——运行中 turn 可被 cancel 标记（M8 S14）；排队中的 turn 因同连接消息串行（S1 语义）自然排在其后，cancel 无法插队（CONTRACT 写明）。

**旗舰理由**：per-session 排号门闩是同步语言下的最小互斥原语（两个计数 + 一个 condvar），比三仓的 async 原语更直白；磁盘为真相 + 锁内 reload 让「多连接共享 session」的语义与「单连接顺序 turn」完全一致——扩展面为零，性能上跨 session 零互扰、等待零空转、读路径零锁。

## 3. 设计

### 3.1 `code888.server.gate`（新单元）

```pascal
TSessionGate = record
  Mut: INativeMutex;    // 保护 Next/Grant（fast path 用户态无竞争 ~100ns）
  Cond: ICondVar;
  Next: Int64;          // 取号计数
  Grant: Int64;         // 放行计数
end;
PSessionGate = ^TSessionGate;

TSessionGateTable = class
  FItems: array of record Id: string; G: TSessionGate; end;
  FLock: ISpinLock;     // 保护 items（短临界：查/建）
  function GateOf(const AId: string): PSessionGate;  // 线性查或建（会话量级小）
  procedure Acquire(const AId: string);  // 排号等待：My:=Next++; while Grant<My do Cond.Wait
  procedure Release(const AId: string);  // Grant++; 持锁内 Cond.Broadcast
end;
```

- 条目**懒建、永不删**（daemon 生命周期内 session 级，避免 ABA/条目回收复杂度）。
- **性能**：无竞争快路径 = GateOf（自旋锁短临界）+ 一次互斥锁对 + 整数自增 ≈ 200ns 无系统调用；有等待者才进内核（futex sleep/wake）。跨 session 完全并行（不同条目）。
- 每连接一个 `TAgentServer` **共享同一个 GateTable 实例**（daemon 建一个传入）。

### 3.2 TAgentServer 改造

- `Create(AHome, AWriteFn, AGates: TSessionGateTable = nil)`——nil = 不互斥（兼容旧调用点/单服务器单线程语义）；daemon / cli 建表传入。
- `FEntries` 条目加 `LoadedEvents: Integer`（本实例已从磁盘加载的事件数；`CreateOrGet` 时记录 `Sess.EventCount`）。
- **create 分支**（`code888/session/create`）：`Gates.Acquire(SessId)` → `CreateOrGet`（磁盘载入/幂等建）→ `Release`——并发 create 同 session 的写盘竞争（meta 写）串行化。
- **turn 分支**（`code888/turn/run`）：`Acquire` → `try` → **reload 判定** `CountEventLinesOnDisk(FHome, Sess.WorkspaceKey, SessId) > LoadedEvents` → `ReloadEntry`（重建 Sess/Rt/Hooks，重注册 S4 hooks + tools）→ `SetProvider + RunTurnText` → `finally Release`。
- `ReloadEntry` 从 `CreateOrGet` 抽出公共绑定逻辑（hooks 注册 + `ApplyEntryTools` + `BindSession`），杜绝复制。
- **state/get、documents、initialize、turn/cancel 不 acquire**（读路径 + cancel 语义不变）。

### 3.3 reload 判定数据源

`meta.json` 的 `EventCount` **不可用**：`PersistEventLine` 只 append `events.jsonl`，meta 仅加载时写——跨连接 turn 后 meta 滞后，会漏判。用 `CountEventLinesOnDisk`（数 `events.jsonl` 真实行数，公开 API）。代价：每次 turn 前一次小读盘（文件随会话增长；相对 turn 的 LLM 秒级可忽略；无竞争顺序 turn 读盘 ≈ 自身已加载数 → 不 reload，但读盘成本仍在——CONTRACT 记录后续优化：meta 增量计数 / 事件计数缓存）。

### 3.4 测试策略（RED）

- **test_agent 门测（单元级，可注入 provider + 控时序）**：`TestSameSessionSerialized`——
  - 共享 GateTable + 两个 `TAgentServer`（各自线程，`IThreadPool` Submit）
  - `TBlockProvider`（测试本地：`ChatCompletion` 首轮阻塞在 `IEvent.Wait`，可释放）
  - 时序：A 线程 create s-shared + turn（阻塞在 provider）→ 主线程确认 B（另一线程）create s-shared + turn **未完成**（`WaitAllTimeout` 短超时返回 False = B 在等锁）→ 释放 provider → A 完成 → B 完成
  - 断言：B 完成时 A 已完成（顺序）；B 的响应消息数 = 2（A 的 1 条 + B 的 1 条，reload 后 B 看到 A 的结果）；磁盘事件行数 = 2 个 turn 之和（无交错丢失）
- **test_daemon e2e（回归）**：同 session 两连接顺序 turn，第二连接响应消息数累积（reload 可见性在 e2e 层的可观测形式）。
- **mutation**：去 `Acquire/Release`（或去 reload）→ 串行门测红（并发交错/断言失败）。

## 4. 拒绝清单

- **拒** codex 拒绝式独占（`-32010`）+ 30s TTL：无进程 attach 恢复点，拒绝伤害编辑器+CLI 共享场景
- **拒** opencode join 合并 + SQLite durable inbox：合并语义无载体（请求-响应模型）；无 DB 依赖
- **拒** grok driver 概念 + 广播：无反向请求通道；S12「事件只回本连接」不变量保持
- **拒** 忙轮询等待（condvar 阻塞）；**拒** 全局大锁（跨 session 并行必须保持）
- **拒** reload 用 meta.json（滞后失真），用 `CountEventLinesOnDisk` 真相源

## 5. 与 core 边界

- `nextpas.core.sync` 门面：`Mutex`（INativeMutex）/ `CondVar` / `SpinLock`（锁表保护）；`IEvent`（测试 TBlockProvider）
- `nextpas.core.thread`（测试线程池）+ `nextpas.core.thread.init`（test_agent 若新用线程需补）
- 无新增 core 依赖；门闩逻辑自写（排号制 = 两个计数 + condvar，属 code888 并发语义，非通用底层能力）
