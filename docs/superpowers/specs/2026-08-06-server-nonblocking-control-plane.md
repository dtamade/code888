# M12 S14 server 非阻塞控制面 — 设计

> 依据 reference-codebases §3.5（Headless/LSP/RPC）。本刀兑现「同连接内长 turn 进行中，控制/查询请求（`turn/cancel`、`state/get`）不被网络读循环阻塞」——读写分离 + 异步响应回投 + cancel 并发打断。

## 1. 问题界定

- **现状（S13）**：`RunJsonRpcLoop` 单线程串行——读帧 → `Handle`（同步）→ 写响应 → 再读。`turn/run` 是阻塞调用 `Rt.RunTurnText`（LLM 秒级）：turn 处理期间读循环**被占住**，同连接的 `turn/cancel`、`state/get`、`create` 全部排队，网络层表现为「连接无响应」。
- **痛点（真实）**：客户端想打断一个跑飞的长 turn（`turn/cancel`）或查询进度（`state/get`），却要等 turn 自己结束——cancel 失去意义（turn 已跑完），进度无法实时观测。
- **契约要求**：CONTRACT §4 `turn/cancel`（M12 S6，幂等取消）+ `state/get`（进度回显）。CONTRACT §1.5 S14 未实现行「同连接内并发请求（当前单连接内串行处理，符合 S1 语义）」——本刀兑现。
- **不变量（目标）**：
  1. 长 turn 进行中，同连接**网络读不阻塞**（能持续收帧/回包）
  2. `turn/cancel` 能**立即并发打断**运行中 turn（对齐 opencode Fiber.interrupt）
  3. `state/get` 读**稳定快照**（与 turn 串行，不读半途状态）
  4. 响应/事件**回投到发起连接**，写侧单写者串行（对齐 grok 每连接 channel）
  5. 跨 session 并行、同 session turn 串行（S13 gate 保持）、等待零空转（性能）
  6. `turn/run` 本身仍**串行执行**（不并发跑两个 turn——LLM 调用非线程安全 + 会话状态有序）

## 2. 三仓对照（S14 视角）

| | codex（exec-server） | opencode（v2 server） | grok-build（leader） |
|--|----------------------|----------------------|----------------------|
| 同连接多请求 | **顺序串行** await（注释明言 preserve initialize/initialized ordering） | HTTP 每请求一 Fiber 天然并发（无 per-connection RPC loop） | 单事件循环 select 分派 + 每连接 reader/writer 分离 task |
| cancel/interrupt | 进程级 terminate（与连接无关） | **Fiber.interrupt(owner)** 真并发打断 | interrupt 事件经单事件循环分派（driver-only） |
| 响应回投 | 单写者 mpsc 通道 → 唯一 writer task | HTTP response + 事件总线（seq 排序） | **id 命名空间重写**（clientId\|origId）→ 每连接 channel try_send → 专属 writer |
| 写侧并发安全 | 单 writer task 独占 | Effect Stream 单写入者 | 每连接 channel 单 writer task |
| 进度查询 | 无（连接内串行无观测） | 事件流实时推送（SSE，非拉取） | load 重放 + live 缓冲 4096 条 |

**code888 选择**：

- **读写分离 + 每连接写队列**：读循环线程收帧派发；响应/事件入「连接写队列」→ 单写者消费写 socket。**借** grok `io::split` + 每连接 channel 单写者；**借** codex 单写者通道思想。Pascal 无 async `select!`，独立 writer 消费队列（blocking recv 无法 poll 写缓冲，须独立 writer）。
- **cancel 立即并发打断**：`turn/cancel` **不过 gate**，收到即 `Rt.Cancel`（core `ICancellationSource` 线程安全，M8 已支持并发打断）。**借** opencode Fiber.interrupt（真打断）；**拒** codex 进程级 terminate（无进程隔离，同进程内即可打断）。
- **state/get 过 gate**（稳定读）：读 Snapshot 与 turn 写有数据竞争，须串行。turn 进行中 state/get 排队——**接受**（三仓中无 turn 进行中实时拉状态需求；进度观测靠事件流实时推送，非轮询）。**拒**无锁读（Rt 非线程安全）。
- **turn/run 异步**：读循环收到 turn → 提交池任务执行 → 响应入写队列。读循环不阻塞。但 turn **仍过 gate 串行**（同 session 只一个在跑）。
- **响应/事件回投**：任务内的事件/响应经「连接写句柄」入队（**弃 threadvar**——异步任务在池线程，threadvar 失效）。连接对象显式传递 + 写锁。

**旗舰理由**：三仓靠 async/事件循环天然并发；code888 是同步阻塞线程模型，用「读循环 + 池任务 + 每连接写队列」复刻同等能力——cancel 真打断、读不阻塞、写侧无竞争，跨 session 并行保持。`Rt.Cancel` 线程安全（core 原语）+ `gate` 串行 turn = 无锁读快路径（state 外的读仍无锁）。

## 3. 设计

### 3.1 连接写队列（复用 core `IChannel`）

- **复用 `nextpas.core.sync.IChannel`**（`CreateChannel`，有界环形缓冲 + mutex + 双 condvar，Send/Recv/Close/IsClosed 完备）——**不手写 FIFO**（core 已有，§0.2.1 复用精神；比自写队列更成熟）。
- `IChannel` 运载 `Pointer` 不拥有/释放负载 → 帧用**堆分配 record**（`PFrame = ^TFrame; TFrame = record S: string; end;`，string 内建引用计数，消费端 Dispose 释放），薄封装复用。
- 每连接一个 channel：异步 turn / 事件推送（池任务线程）→ `Send(PFrame)` 入队；**独立 writer 线程** `Recv` 出队写 socket（grok 式读写分离；Pascal 阻塞 recv 无法让读循环同时消费写缓冲）。`Close` 时未发帧丢弃。
- **性能**：入队 = channel 有界（cap 固定）无竞争 ~1 次互斥锁（帧级，<1μs 量级，远小于 turn 秒级）；缓冲满时 `Send` 阻塞（背压）——帧为响应/事件，量级小，cap 足够。

### 3.2 传输层改造（`code888.server.transport`）

- `RunJsonRpcLoop` 拆出「读侧」：`TransportReadLoop(AIo, AHandler, ASink)` —— 读帧 → `Handle`，Handle 产生的响应/事件**入 sink**（不直接写）；**turn/run 提交池任务**（异步，任务内调 `Rt.RunTurnText`，完成后响应入 sink）。
- 保留串行模式（`TransportWriteFrame` 直写）供 cli stdio / 测试内存传输用（stdio 单连接单线程无异步需求，S14 只动 daemon）。

### 3.3 `TAgentServer.Handle` 拆分

- **同步分支**（读循环线程执行，快）：`initialize` / `shutdown` / `exit` / `code888/documents` / `code888/session/create` / `code888/state/get`（过 gate 稳定读）→ 响应入 sink。
- **异步分支**（池任务线程执行）：`code888/turn/run`——过 gate → reload 判定 → `Rt.RunTurnText` → 响应入 sink。**事件推送**在任务线程执行，经 sink（弃 threadvar GDaemonConn）。
- **cancel**（读循环线程执行，不过 gate）：`Rt.Cancel` 并发打断 + 响应入 sink。
- `GAgentNotifier`/`GDaemonConn` threadvar **退役**：连接对象显式存于 `TAgentServer` 实例（`FConn: TConnSink`），事件经 `FConn.Enqueue` 回投。

### 3.4 gate 语义调整

- `turn/run`：过 gate（串行，同 session 单 turn）
- `turn/cancel`：**不过 gate**（并发打断——target 是运行中 turn，排队无意义）
- `state/get`：**过 gate**（稳定读；turn 进行中排队）
- `create`：过 gate（磁盘写竞争串行，S13 不变）

### 3.5 生命周期

- 连接关闭：sink 标记 `FClosed` → 池任务/异步 turn 检测到后丢弃未发帧；writer 线程退出；`TAgentServer.Free` 安全。
- turn 在池任务跑时连接断开：任务仍跑完（状态落盘，S13 语义），响应投 sink 时 FClosed 丢弃。

### 3.6 测试策略（RED）

- **test_agent 门测（单元级）**：`TestNonBlockingCancel`——
  - `TBlockProvider`（`ChatCompletion` 阻塞在 `IEvent`）
  - 单连接：create → turn（阻塞）→ **未等 turn 完成** 发 `turn/cancel` → cancel 响应**立即返回**（不等 turn）→ 释放 provider → turn 完成
  - 断言：cancel 响应时间 << turn 完成时间（非阻塞）；turn 最终被取消（state=Cancelled 或 asCancelled 事件）
- **test_daemon e2e**：同连接 turn 进行中发 cancel，cancel 响应先回（乱序完成，按 id 关联）。
- **mutation**：去 cancel 并发路径（改回串行）→ 非阻塞门测红（cancel 被 turn 阻塞）。
- **性能冒烟**：Python 客户端 turn 进行中（用慢 provider/大输入）发 N 个 state/get，测「读循环未阻塞」——cancel/state 响应延迟不随 turn 时长增长。

## 4. 拒绝清单

- **拒** codex 服务端纯串行（cancel 会被 turn 阻塞，失去打断语义）
- **拒** 无锁 `state/get`（Rt 非线程安全——turn 写 FState/FSession 与读 Snapshot 竞争）
- **拒** 复用 threadvar 回投响应（异步任务在池线程，threadvar 失效——连接对象须显式传递）
- **拒** 单读循环 poll 写缓冲（Pascal 阻塞 recv 无法 select；独立 writer 更贴 grok）
- **拒** turn 并发执行（LLM 调用非线程安全 + 会话有序性；gate 串行保持）
- **拒** grok id 命名空间重写（同连接内无需跨连接路由；S12 已拒跨连接转发）
- **拒** 手写帧 FIFO（core `IChannel` 已有，复用；`PFrame` 薄封装管字符串）

## 5. 与 core 边界

- `nextpas.core.sync`：`IChannel`/`CreateChannel`（连接写队列，复用）+ `Event`（TBlockProvider）+ `Mutex`/`CondVar`
- `nextpas.core.thread`：池任务（异步 turn）+ writer 线程
- `nextpas.core.async.cancellation`：`ICancellationSource`（`Rt.Cancel` 并发打断）
- 无新增 core 依赖；写队列复用 core `IChannel`（`PFrame` 薄封装管字符串生命周期）

## 6. 性能目标（量化基线）

- turn 进行中，cancel/state 响应延迟 **O(1)**（不随 turn 时长增长）——当前串行模型为 O(turn 时长)
- 写队列入队：无竞争 ~1 次互斥锁（帧级，<1μs 量级，远小于 turn 秒级）
- 跨 session 并行保持（gate 逐 session，无全局锁）
- 读循环吞吐：turn 提交后立即回读，连接吞吐不因单 turn 阻塞
