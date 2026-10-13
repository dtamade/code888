# 并发地基与工具调度预研（DRAFT，未冻结）

> **档案。执行入口只剩 docs/remediation.md + docs/plans/ROADMAP.md，本档不指导开工。**
> T1 注记（2026-10-04，目标 8）：头旧数（test_sched 15/test_jobs +5/bench 四项）已过期，
> 现状为 test_sched 25（21+4：T3 注册表 3 项 + T6 快照 1 项）/test_jobs 20/bench 五阈值 + combo；
> §8“收敛为一个进程级池”措辞已由 C6 实证修正为“管理收敛 + 按长度分离”（见 remediation 目标 8 章 T1）；
> §8/§9 余文备查，执行见 remediation 目标 8 章。


> 状态：D37 冻结（2026-09-25）+ E1 前景接线（2026-09-25）+ E2 后台接线（2026-09-25）
> + E3 文件 lane 双门（2026-09-25）+ 基准实证（2026-09-25）。
> 策略单元 `code888.runtime.sched`（纯决策 + 有状态门）+ 路径锁
> `code888.tools.flock`（读共享写独占，写优先防饿死）+
> 门测 `tests/runtime/test_sched.lpr` 15 用例 + `tests/runtime/test_jobs.lpr` +5 +
> `tests/tools/test_tools.lpr` E3 六项 + runtime CONTRACT §3.8 +
> tools CONTRACT §6.1 + design-conventions D37 + 基准 `bench-sched` 四项关闸。
> 前景 team 批 + 单 run_agent + 后台 jobs 注册表 + 文件 lane 双门已接线
> （进程共享门与锁表）。并发调度四刀收口。
> §8 资源池复用、§9 多会话形状为 2026-09-25 探讨落盘
> （方向未冻结，待单模块排期）。
> §10 连接层：C2 就绪 Accept 已冻结实现（2026-09-25）；C3 accept 背压
> 已冻结实现（2026-09-26 §10.4）；C4 按连接读写就绪已冻结实现
>（2026-09-26 §10.4，写侧归 reactor 出站泵，连接零常驻线程）；C5 帧归属/
> 顺序/生命周期已冻结实现（2026-09-26 §10.4，修 reactor 冻结 + 同连接乱序
> + 泄漏 + 关停崩溃）。
> 原预研方向语义由 D37 承接，本文件保留三仓实证与拒绝项备查。

## 1. 问题

两个决胜点：

1. 请求侧走高级 IO 队列模型，支撑超高客户端并发。固定 worker 数量与核数对齐，
   agent 数量只决定队列深度。拒绝模型是每个 agent 配一个 OS 线程：
   50 个 agent 即 50 个线程起步，栈内存、上下文切换与调度竞争随并发线性增长，
   达到高并发即恶化。
2. 工具与调用走统一调度，保护机器资源。所有工具调用先过准入与排队，
   按资源类型设独立上限与队列深度，超限排队或拒绝可配。

Reactor 负责就绪通知，调度器负责准入与排队，两层职责分开。

## 2. 三仓对照（实证路径）

### 2.1 请求与 IO 并发

| 仓 | 机制 | 实证位置 |
|----|------|----------|
| codex | 异步任务派发 + 阻塞调用隔离到阻塞池；并行工具调用开关按 prompt 携带；持久化锁为单许可信号量 | `codex-rs/core/src/tools/parallel.rs`（`ToolCallRuntime`，逐调用派发）；`codex-rs/core/src/session/turn.rs`（并行开关）；`codex-rs/message-history/src/lib.rs`（阻塞池隔离）；`codex-rs/app-server-transport/src/transport/remote_control/`（单许可持久化锁） |
| opencode | Effect 并发原语按调用点配额：文件指令 8 并发、远端拉取 4 并发、其余按需无界；TUI 控制面走异步队列；事件流走无界队列 | `packages/opencode/src/session/instruction.ts`（8 / 4 配额）；`packages/opencode/src/util/queue.ts`（`AsyncQueue` + 定并发 `work`）；`packages/opencode/src/server/shared/tui-control.ts`（控制面队列）；`packages/opencode/src/server/routes/instance/httpapi/handlers/event.ts`（事件无界队列） |
| grok-build | 统一异步运行时（full 特性），Linux 走 epoll；子代理准入默认 32 并发，超限排队，可配拒绝；连接面三级信号量 | `Cargo.toml` workspace（`tokio full`）；`crates/codegen/xai-grok-tools/src/implementations/grok_build/task/admission.rs`（`DEFAULT_MAX_CONCURRENT = 32`，`Queue / Fail`）；`crates/common/xai-computer-hub-sdk/src/admission.rs`（全局/连接/会话三级）；`xai-grok-agent/src/error.rs`、`xai-grok-shell/src/session/acp_session_impl/spawn.rs`（epoll/kqueue + waker fd 注释） |

io_uring：三家数据路径均无采用。grok-build 仅在沙箱拒绝列表出现相关调用号；
codex 仓内无数据路径采用证据；opencode 侧无对应项。v1 不引入 io_uring，
epoll 覆盖本 workload 主路径。

### 2.2 工具调度

| 仓 | 机制 | 实证位置 |
|----|------|----------|
| codex | 逐工具调用派发，无单一全局工具队列；关键区用单许可锁串行 | `codex-rs/core/src/tools/parallel.rs`；`codex-rs/app-server-transport/src/transport/remote_control/desired_state.rs`（持久化锁获取） |
| opencode | 按文件路径配单许可锁；无单一全局工具队列；并发配额分散在调用点 | `packages/opencode/src/tool/edit.ts`（按路径锁表）；`packages/opencode/src/session/instruction.ts`（调用点配额） |
| grok-build | 分区限流，无单一全局 FIFO：同路径串行、不同路径并行、独占写等待者优先防饿死；媒体按批次按工具名限流（图片 8、视频 4）；通知有界队列，终端事件优先 | `crates/codegen/xai-grok-tools/src/implementations/editor_infra/file_operation_lock.rs`（按路径 FIFO + 独占防饿死）；`crates/codegen/xai-grok-tools/src/media_gen_limits.rs`（图片 8、视频 4）；`crates/codegen/xai-grok-tools/src/notification/handle.rs`（有界通知队列）；`crates/codegen/xai-grok-tools/src/registry/types.rs`（读多写少） |

### 2.3 对照结论

- 借鉴 grok-build：固定 worker + 有界队列 + 准入排队双模（排队/拒绝可配）；
  分区限流（按资源设上限）；阻塞调用隔离出 reactor。
- 借鉴 codex：阻塞池隔离思想；并行开关随调用携带。
- 借鉴 opencode：调用点配额思想；按路径加锁思想。
- 拒绝：单一全局 FIFO（队头阻塞；资源异构导致同一并发数字管不住；
  取消与优先级语义纠缠）。三家均无单一全局工具队列，此为一致证据。

## 3. code888 选择

### 3.1 请求侧：高级 IO 队列模型

- Reactor 经 `nextpas.core.async` / `event` / `io` facade 落地（epoll 路径），
  code888 只用 facade，不直接碰 OS 线程与 RTL 线程单元。
- 固定 worker + 有界队列：`TInputQueue` 保持零依赖纯容器性质；
  调度状态机放在 runtime；任务增长只增加队列深度。
- 反压语义：默认排队，运维可切拒绝。此双模为超高并发下保稳定的关键。
- 阻塞隔离：进程、文件、压缩等阻塞调用走独立池，占用 reactor 的调用一律改道。

### 3.2 工具侧：全局调度器加分资源通道

三层结构：

1. 全局准入层：全部工具调用先过此层，计数与反压策略在此收敛。
   默认排队，可配拒绝。对应现有 `TInputQueue` admit 语义与
   `TJobRegistry` 有界思路（`kJobMaxJobs = 8`）。
2. 资源通道层：按资源类型设独立上限与队列深度
   （文件通道、进程执行通道、网络与 provider 通道、媒体通道）。
   每个通道有自己的并发数、队列深度与超限行为。
3. 细粒度互斥层：同文件路径串行；写操作走独占等待，含防饿死规则。
   对齐 grok-build 文件锁的 FIFO 加写者优先思想。

> D 章 T5 背压组合语义（冻结，2026-10-04）：同会话 FIFO（`TSessionGateTable`）
> → 全局/通道门（`TSchedGate`，判定序同路径→全局→通道）→ turn 有界等位
> （`GTurnWait`，帽=`TurnCaps.MaxQueued`，过期/关停具名 shed）→ 执行池
> （dispatch 短帧池 / turn 长 turn 池分离，turn 池帽与 `TurnCaps.MaxRunning`
> 同源 `CODE888_TURN_POOL_CAP`）。全局 `144 = turn 排队 128 + 16 余量`
> （判定序全局优先下，全局队列须装下最深单通道排队；K79 跨通道排队不挡
> 运行位已修，工具通道排队不饿死 turn 提交）。重启只重放 `events.jsonl`
> 真相，在飞按取消/重放处理，排队位与门席位一律重建（`kKillRecoveryRestoresQueue`
> 冻结 False）；调度事件（`sched_shed/peak`）只审计不恢复。
> E-T1 三门口径冻结注记（docs-only，行为零改）：门序恒为会话 FIFO（`TSessionGateTable`）→ 全局/通道门（`TSchedGate`，判定序同路径→全局→通道）→ turn 有界等位（`GTurnWait`，帽取 `TurnCaps.MaxQueued` 活值）→ 执行池（dispatch 短帧池 / turn 长池分离）；全局 `144 = turn 排队 128 + 16 余量`，turn 预留仅注记不改判定序、不做配额隔离；租户键二分——引擎侧 `RelayNormalizeTenant` 统计/审计键 vs 外部真桶键，生产 shed 全落本地聚合键，误读真桶即错，真桶 harness 缺席挂账；有界三副本 `O(n)` 冻结（`TRelayOutbox` 128 / `Unacked` 32 / `audit` 256 / `stats` 64，不抽 Ring）；`coord` 悬空（`CoordAdmit/Start/Finish` 无生产调用，`MaxQueued` 含终态不剪，接线另刀）、presence 全量截帽成本（帽 100/标题 72，大 home `[未验证]`，不建分页）、入站 TLS 缺口（仓内无证据 `[不确定]`，不建 TLS/mDNS，公网禁入站）、D 章注记以代码注释为准（P0-2 出站归属不变）。

现有 `Capabilities.Parallel` 保持为通道准入的输入信号之一，
不单独决策全局并发。

### 3.3 与 TUI 性能的关系

TUI 渲染维度已有超越实证（`docs/tui/PERFORMANCE.md` §4.1）。
本草案把同类结构性思路复制到并发侧：帧成本正比于脏行数、滚动正比于视口；
并发成本正比于就绪任务数，不正比于 OS 线程数。

## 4. core facade 映射与反哺候选

正式 `uses` 需在实现时登记 `module-registry.md` 与 `nextpas-core-bridge.md` §4，
此处只列候选，不构成批准依赖：

- 候选：`core.async.semaphore`、`core.async.channel`、`core.async.taskgroup`、
  `core.async.cancellation`、`core.async.timer`、`core.async.timeout`、
  `core.async.mutex`、`core.thread.intf`、`core.sync`。
- 本机 core 树已含上述 `async.*` 单元（以 core 侧注册表为准）。
- 缺口确认与补齐走 worktree 反哺流程（AGENTS 规则 7）：
  先 `git worktree add` 新 worktree，在里面完成加自测，
  安全合回 core main 后清理 worktree。禁止直接改 core main 工作树。
- 约束重申：code888 不自写第二套 IO/线程栈；不回退 RTL 线程模型；
  公开 API 不暴露 RTL `TStream`。

## 5. 验收 SLO（E4/C1 门面证据已落，2026-09-25）

- 同机多会话并发：门测 TC-MS-001（test_agent E4：4 会话 × 2 turn 真并发；
  首 turn 并行进入 + 次 turn 等待 + 释放后完成 + 峰值 ≤8 + 排空零残留）+
  基准 `server.MultiSession.gate-combo` 最差 1.62ms/op → 阈 8100µs
  （5 轮 ×5，证据 /tmp/combo-r[1-5]；bench-check PASS）。
- 每个通道的默认并发数、队列深度、超限行为全部有门测覆盖：
  排队、拒绝、取消三条路径（test_sched 15 + test_jobs +5 + test_tools E3 六项）。
- 基准走 `nextpas.core.bench`；对照方法沿用 PERFORMANCE §4.1/§4.1b 同机同场景做法。
- 默认无公网 CI 门测（仓规禁止项）。
- 口径边界：调度器自身成本（纯决策 + 门 + 路径锁 + 会话组合），
  非端到端 agent 延迟；真实延迟大头仍是 LLM 首 token 与工具执行。

## 6. 落地顺序

1. 本草案（D37 冻结策略层 + E1 前景接线 + E2 后台接线 + E3 文件 lane 双门：
   `code888.runtime.sched` 纯决策 + 有状态门 + `code888.tools.flock` 路径锁 +
   test_sched 15 用例 + test_jobs +5 + test_tools E3 六项 + 进程共享门与锁表 +
   基准 `bench-sched` 四项关闸）。并发调度四刀收口。
2. §8 资源池复用 + §9 多会话形状 + §10 连接层流水线：方向已定，
   按模块开发单模块排期（server transport 先行）。
3. 基准证据落 `nextpas.core.bench`，对照方法与 PERFORMANCE 同源。

## 7. 拒绝项（显式）

- 拒绝模型是每个 agent 配一个 OS 线程（线程数随 agent 数线性增长）。
- 拒绝模型是每个 session 配一个 OS 线程（grok-build `ses-*` 实证：
  每会话 8MB 栈常驻线程，会话数涨线程数涨；见 §9.1）。
- 拒绝 per-view 常驻 worker 线程（grok-build `edit-hl` 每视图一线程，
  无 Drop 回收；见 §9.1）。
- 单一全局 FIFO 承载全部工具类型。
- 无界池（无上限、无闲置回收、无泄漏告警的复用池等于换个地方的泄漏）。
- 数据路径 v1 引入 io_uring（poller 统一封装已覆盖，回落 epoll 足够）。
- 在 code888 内手写第二套 IO、线程、测试或基准框架。
- 默认公网 LLM 当 CI 门测。

## 8. 资源池复用（2026-09-25 探讨落盘，方向未冻结）

门管准入，池管复用。门保证排队有界，池保证高频资源不反复创建销毁。
顺序固定：poller 就绪 → 协议解析 → 门准入 → 从池取资源 → 执行 →
归还池 → 门 Leave。门在池之前，排队者不占池位。

| 池 | 复用什么 | core 现货 / code888 现状 |
|----|----------|--------------------------|
| 执行线程池 | worker 线程 | 现状三处各自建池（daemon 连接池任务、team 批成员、TUI runtimeport）；方向是收敛为进程级固定池，worker 数与核数对齐，lane 只定席位不定池 |
| 连接池 | LLM Provider HTTP/TLS 连接、MCP 服务端连接 | 借 grok-build 两层 MCP 池（agent 级常驻 + session 级复用，代际切换）；core 现货 `http.pool`、`net.async.pool`；Provider 出站走 keepalive，MCP 按级复用，免每 turn 握手 |
| 内存块池 | 帧缓冲、消息数组、patch 缓冲、JSON 临时区 | core 现货 `mem.blockpool`、`io.mapped.slab_pool`、`intern.pool`；热路径（渲染行、结果截断、补丁解析）用块池，归还即复用 |
| 文档对象池 | JSON 文档、tool 结果结构 | `tools.truncate`/`assemble` 每调用建文档；小对象池加高水位，超限直接释放不囤积 |
| 上下文池 | TurnRunner 装配期临时对象（工具表视图、权限上下文快照） | `TSession` 本体是数据不池化；只池化执行期临时装配物，用完清零归还 |

边界：池只复用无状态或可清零资源。会话状态、权限裁决、落轨事件永不池化。
每个池设上限、闲置回收、泄漏告警（照搬 core `db.pool.obs`/`pool.leak` 思路）。
观测三指标：峰值、命中率、排空残留。

## 9. 多会话形状（2026-09-25 探讨落盘，方向未冻结）

会话是数据，不是线程。`TSession` 为纯数据对象加持久化；
执行时 `TRuntime.BindSession` 绑定当前会话，跑完解绑；turn 线程是调用方的，
不属于会话。会话数量只决定排队深度和数据量，不决定线程数。

- 同会话串行已有现货：`code888.server.gate` 的 `TSessionGateTable`
  （同 sessionId 全局 FIFO 排号，跨 sessionId 完全并行，condvar 阻塞零空转）。
- 跨会话共享三件套：`SharedSchedGate`（agent lane 全局 16/144，C10 由 64 上调，旧值 64 仅历史行）、
  `SharedPathLockTable`（同路径互斥）、文件 lane D37 数字，全部进程级收敛。
- 缺件：server gate（同会话 FIFO）与 sched 门（跨会话全局准入）的组合语义
  + N 会话并发门测（同会话串行、跨会话并行、峰值恒定）。

### 9.1 grok-build 线程实证（2026-09-25 本机，PID 1126852）

912 线程构成：`tokio-rt-worker` 354（主运行时 worker 上限 8 +
各 runtime 常驻阻塞池每池 16，`keep-alive = MAX` 闲置不退）；
`edit-hl` 307（每 AgentView 一高亮 worker，无 Drop 回收）；
`notify-rs` 172（86 组文件监听，每组 2 线程）+ `fsnotify-watche` 30；
`subagent-worker` 20（子代理 runtime 4 worker + 16 阻塞池）；
`ses-*` 约 50（每 session 一个 8MB 栈 OS 线程，
`spawn.rs:2616`，`SESSION_THREAD_STACK_SIZE = 8MB`）；
VmRSS 约 3GB。32 并发准入只管住任务，没管住任务底下的线程——
准入在任务层，线程跟会话走，此为其漏点。code888 门在建池前，
team 用完即释，无 per-view 线程，正好堵住三漏。

## 10. 连接层流水线（2026-09-25 探讨落盘 + poller 缝合详勘；C2 就绪 Accept 已冻结）

C2 落地后 daemon `ServeAcceptLoop` 默认走 `RunAcceptPollerLoop` 就绪驱动，
poller 不可用时回退旧 50ms 轮询（`RunAcceptPollLoop` 原语义）。
C1 固定池上限（`GConnMaxWorkers`，默认 0 自适应）保持：连接任务仍与连接 1:1，
线程恒定靠池上限 + 按需启动（空闲不预创建）。
四层流水线，每层职责单一：

1. 就绪层（poller）：一个 reactor 线程跑 core `TPoller`
   （`nextpas.core.io.poller`：Linux io_uring 优先回落 epoll，
   macOS kqueue，Windows IOCP），所有连接 accept/read/write 就绪事件进来，
   线程恒为 1。
2. 协议层（无线程）：就绪即解析帧，纯函数；帧完整进队列，不完整等下一次就绪。
3. 调度层（D37 门）：完整请求先过 `SharedSchedGate` 与 session gate；
   同会话 FIFO，跨会话抢全局席位；超限排队或具名拒绝。
4. 执行层（固定 worker）：turn 在 worker 上跑，跑完归还；worker 数与核数对齐恒定。

线程总数恒定（1 reactor + N worker），与连接数、会话数、agent 数全部脱钩。
code888 只用 core facade，不碰原生调用；缺口走 worktree 反哺。

### 10.1 三仓 accept 对照（实证路径）

| 仓 | 模型 | 实证位置 |
|----|------|----------|
| codex app-server | 双循环：processor loop（JSON-RPC 分发）+ outbound loop（慢写逐连接 writer）；连接状态经 `OutboundControlEvent`（Opened/Closed/DisconnectAll）协调，不共享可变状态 | `codex-rs/app-server/src/lib.rs:163`（双循环注释） |
| opencode | 平台事件运行时：Bun/Node `node:http` `createServer` + Effect 层 `HttpApiApp`；监听经 Effect `listenEffect`，无手写 accept 循环 | `packages/opencode/src/server/server.ts:8,73-94`（`createServer` + `listen`） |
| grok-build leader | 单事件循环 `tokio::select!`（biased）：cancel 令牌 + `listener.accept()` + 事件通道 + 响应通道四路复用；每连接 `spawn_client_handler` 独立 task | `xai-grok-shell/src/leader/server.rs:1544`（select! 四路） |

借鉴：codex 双循环读写分离（code888 已有 writer 线程 + 出站队列同形）；
grok select! 四路复用思想（cancel + accept + 事件 + 响应单循环）。
拒绝：手写平台 accept 循环的反模式长期化（opencode 证明平台层可托底，
但 code888 无 async 栈，故取 core poller 中间路线，不手写 epoll）。

### 10.2 core 缝合点详勘（facade 现货，无需反哺；C2 取 readiness 一侧）

- `platform_poller_*`（`nextpas.core.platform.io` + `.base`，C2 实际缝合面）：
  readiness 模型（`create→enable_wake→add[peReadable]→wait(-1)→drain_wake→
  wake→close`；`TPlatformPollEntry{UserData}` 回传；后端 epoll/kqueue/IOCP
  由 core 封装）。listener 条目 `UserData=nil`，wake 条目 `Pointer(1)`；
  `wait` EINTR(=4) 重试；`enable_wake` 的 eventfd 具水平语义（wake 早于
  wait 不丢失）。`TPoller.AsyncAccept` 完成回调一侧为候选（§10.3 初稿），
  C2 未取：readiness + 批量 `TryAccept` 与现有 `ITcpListenerRuntime`
  非阻塞语义直接衔接，TCP/UDS 同为 `TTcpListener` 类，路径统一。
- `ITcpSocketRuntime.NativeSocketHandle`（`nextpas.core.net.intf`）：
  listener 原生句柄可取出，供 `platform_poller_add` 挂接，无需新 facade。
- `ITcpListenerRuntime.TryAccept`（`nextpas.core.net.intf`）：
  就绪后批量取连接手段（C2 单轮上限 64，level-triggered 未清空立即再触发）。
- `TTcpServerOptions.MaxConns`（`nextpas.core.net.server.base`）：
  后端无关在途准入（>0 在 accept 侧准入，超限关闭 + `AcceptFailed` 哨兵），
  code888 C1 的固定池上限与之同形（门在池前 vs 准入在 accept 侧，
  两层可叠加）。
- `ITcpServerObserver.Accepted/AcceptFailed`（`nextpas.core.net.server.intf`）：
  观测钩子现货，poller 适配层可直接发射，无需自造事件。

### 10.3 poller 适配层（C2 已冻结：readiness 实现，单模块 server）

缝合面：`NativeSocketHandle` 取 listener fd → `platform_poller_add`
挂接 `peReadable` → `platform_poller_wait(-1)` 阻塞 → 就绪后批量
`TryAccept` 取连接 → 交 C1 固定池任务（`SubmitAcceptedConn` →
`ServeConnDirect` 复用，单轮上限 64；`Args` 堆分配）。
关停：`control/shutdown` 置 `GStopEvent` + `WakeAcceptPoller` 唤醒 →
循环见 `StopEv` 退出 → 存量连接 `GPool.Shutdown` 等结束（现有语义不变）。
`GAcceptPollerValid` 为 false 时唤醒为无操作（循环未建或已拆）。
回退：建 poller / 使能 wake / 挂接任一步失败 → `RunAcceptPollLoop`
（旧 50ms 轮询原语义）；`QueryInterface` 取不到运行时接口同理回退。
门测锚点：TC-MS-004（突发 16 连接走 poller 路径全服务 + shutdown 排空）。
core 侧零反哺（facade 全现货）。

### 10.4 连接层下一刀设计（C3 accept 背压 + C4 按连接读就绪；设计冻结，实现分两刀）

#### 三仓对照增量（accept / 读写就绪 / 背压 / 上限 / 关停）

| 仓 | accept / 连接模型 | 背压与上限 | 关停 | 实证 |
|----|-------------------|-----------|------|------|
| codex app-server | 双循环：processor loop 管分发 + outbound loop 管慢写路由；`OutboundControlEvent::Opened/Closed/DisconnectAll` 同步连接名册 | 逐连接 `mpsc::Sender` 写队列（`CHANNEL_CAPACITY=128`，WS 32K）；入队满 Request 回 `-32001 Overloaded`；慢连接 `try_send` 失败即踢 | `shutdown_token.cancel()` + 发 `DisconnectAll` | `codex-rs/app-server/src/lib.rs:162-182,848-900,950-954`；`app-server-transport/.../unix_socket.rs:53-56,76`、`websocket.rs:161-163,214-222`；`mod.rs:229-240`、`transport.rs:158-162` |
| opencode | 无手写 accept 循环：`node:http createServer` + Effect `listenEffect` 托管 | 背压在业务层（`AsyncQueue`、`Queue.unbounded` + `offerUnsafe` 可丢压）；配额只限业务并发（文件指令 8 / 远端拉取 4） | `gracefulShutdownTimeout "1s"` + `stop(close?)` 双模；WS `Set + closing` 拒新客 | `packages/opencode/src/server/server.ts:8,73-94,172-219`；`src/util/queue.ts:1,21`；`src/session/instruction.ts:162-163`；`src/server/shared/tui-control.ts:11-12`；`.../handlers/event.ts:31-32` |
| grok-build leader | 单 `biased` 循环四路复用（cancel + `listener.accept()` + 事件 + 响应）；每连接 `spawn_client_handler` 独立 task | 准入在 call 层三级信号量（session→conn→global 单 deadline 顺序获取）+ task 配额叠加；过载统一 `-32016 tool_busy/retryable` | cancel 优先（biased 首路）；`Disconnected` 事件回收 | `crates/codegen/xai-grok-shell/src/leader/server.rs:1541-1544,1579-1584,2330,2461`；`crates/common/xai-computer-hub-sdk/src/admission.rs:3,32-36`、`server.rs:2319`；`task/admission.rs:7,12` |

借鉴：codex 读写分离 + 逐连接写队列 + 入队满具名过载（code888 已有 writer 线程 +
`TConnSink(256)` 同形；C3 补 accept 侧具名 shedding）；opencode 关停双模 + TCP 层保持薄
（背压归业务 lane，C3 的 D37 lane 选择同理）；grok 三级叠加（session→conn→global
顺序获取 + 单一过载码，C3 的 ConnGate + SchedGate + session gate 三层同形）。
排除：codex 的无限 `tokio::spawn`（accept 无准入）；opencode 的无界队列 + 可丢压
`offerUnsafe`；grok 的 accept 无准入 + 全 `unbounded` 通道（唯一有界 4096）；v1 io_uring；
手写 epoll（只走 core facade）。

#### core 缝合点增量（C2 之外的新现货）

- `TTcpServerOptions.MaxConns: UInt32` + `TcpServerMaxConnsEnabled`
  （`nextpas.core.net.server.base`）：0 = 不限（老行为）；>0 时 accept 侧准入，
  后端直接关超限连接 + 继续 accept + 发射 `AcceptFailed`
  （码 `NET_SERVER_MAXCONNS_REJECT = -20001`）。
- `ITcpServerConnGate.TryEnter/Leave/ActiveCount` + `TTcpServerConnGate.Create(AMax)`
  （同上文件）：在途计数门；accept 循环单线程串行 `TryEnter`，在飞收尾 `Leave` 归还；
  接口持有，server 释放后在飞连接仍可安全 `Leave`。
- `ITcpServerObserver.Accepted/AcceptFailed`（`nextpas.core.net.server.intf`）：
  观测钩子现货。code888 daemon 为手写循环（非 core server 后端），C3 先用本地计数，
  observer 接线后继。
- `ITcpStreamRuntime.TryRead/TryWrite`（`nextpas.core.net.intf`）：per-conn 非阻塞读写现货；
  `ITcpListenerRuntime.TryAccept` 为 C2 已用手段。
- 池（`nextpas.core.thread.intf/pool`）：`ThreadPool(0)` 自适应 + 惰性启动 +
  `SubmitDirect` + `Shutdown` 等存量；C1 已接。
- 门（`code888.runtime.sched`）：`SharedSchedGate.TryEnter(scMeta, 1, Reason)` 非阻塞 +
  `Leave`；全局 16/144（C10 由 64 上调），meta 通道 8/48（L6 与 agent 对齐，旧值 16/64 与 8/32 仅历史行）。

#### C3：accept 接 D37 + MaxConns 叠加（2026-09-26 已冻结实现）

接线点：`RunAcceptPollerLoop` 批量循环与 `RunAcceptPollLoop` 单路经新
`TrySubmitAcceptedConn` 单源收敛（`SubmitAcceptedConn` 保持无门提交单源，
MaxConns=0 直通沿用）。

顺序（单 accept 线程串行）：`ConnGate.TryEnter` → `SchedGate.TryEnter(scMeta, 1)` →
提交；任一步失败 → 关闭连接 + 归还已占位 + 计数。`ConnGate` 按连接生命周期持有
（`ServeConnDirect` 收尾 `Leave`，接口持有防悬垂）；`SchedGate` 为瞬时准入
（提交后即 `Leave`，只占提交瞬间）——连接生命期的执行资源由 turn 时的
agent/file 等 lane（E1–E3）与 session gate 继续约束，不双重占用。

lane 选择：`scMeta`（8/32，内存快路径宽松档）。连接在握手前无工具身份，
进 agent lane（8/48，`run_agent` 旗舰 lane）名不副实，进 net lane（4/16，
fetch 工具配额）挪用业务配额；全局 16/144 照常生效，机器保护不减（旧值 64 仅历史行）。

accept 线程永不阻塞：只用 `TryEnter`，不用 `Enter`；`queue` 与 `reject` 统一按
shedding 处理（关闭 + 计数，`Reason` 进 diag）。握手前无 JSON-RPC 通道可回错误帧，
计数器 + `DiagSnapshot` 行承载信号（对标 codex `-32001` / grok `-32016` 的具名思想，
通道以后置观测代替前置回帧）。

注入：`SetConnMaxConns(AMax)`（负值归零，调用期解引，下次建循环生效；
默认 0 = 不限，TC-MS-004 在默认下照常 16 全过）。计数：
`TAcceptStats{Accepted, ShedSched, ShedConns}` + diag 行。

门测：TC-MS-005（D37 占满 shed：全局 16 位占满后新连接 EOF + 计数 + 释放恢复；
`sdQueue` 不进 accept，只认 `sdRun`）+ TC-MS-006（MaxConns=3：shutdown 连接
先建占 1 位，2 业务服务，第 3 业务超限关闭 + 计数；关全业务端后 shutdown
关停排空）+ 注入边界（负值归零/显式可持/零恢复不限）。TC-MS-002/003/004
在默认下保持绿（默认全直通）。
实现注记：门测客户端 `ClientSend/ClientRecv` 写 RST/读 EOF 容忍（超限关闭
竞态：写成功读 EOF 为常态，写抛错为变体）；`net.sync` 直引（`net` 伞包
`ITcp*Runtime` 兼容别名已标 deprecated）。

#### C4：按连接读写就绪（2026-09-26 已冻结实现）

单 poller 注册多 fd：listener（`UserData=nil`，C2 现状）+ 每个已接连接 fd
（`UserData` = per-conn 上下文指针）。reactor 线程分发：listener 就绪 → 批量
accept（≤64，C2 语义不变）；连接可读 → `TryRead` 进 per-conn 帧缓冲，完整帧经
`TryReadFrame` 成帧后交池任务做协议分发（reactor 永不 inline 跑 turn，
保持 1 reactor + N worker），不完整等下一次就绪，EOF/错 → 摘除 + 关闭。

写侧归 reactor 出站泵（相对初稿“写侧不动”有偏离，见实现注记）：per-conn
保留 `TConnSink(256)` 只作帧/turn 任务线程→reactor 的出站 handoff，不再建
writer 线程；`ReactorPumpConn` 非阻塞 `TryWrite` 刷余量 + 队列（`RecvFrameTimeout(_,0)`
轮询），写不下 → `Pending` 余量 + `platform_poller_modify` 挂可写兴趣，
写就绪/唤醒续刷，刷空撤兴趣；帧任务与 `TurnTaskProc` 结束经 `WakeAcceptPoller`
唤醒扫全部在挂（关停中也先刷，shutdown 响应不丢）；摘除先尽力刷再收尾。
连接零常驻线程，空闲连接零 worker 占用。

per-conn 状态表：fd → 上下文（帧缓冲 + stream 引用 + 出站余量 + 可写兴趣位 +
计数）；关闭时摘除；wake 与 shutdown 语义沿用 C2（`StopEv` + `WakeAcceptPoller`
+ `GPool.Shutdown` 等存量）。

池队列满时的读背压：暂 deregister 该 fd 可读（停读该连接，不丢已缓冲字节），
队列疏通后重挂；备选为直接关闭慢连接（codex 踢慢者同形，C4 默认取停读）。

门测：TC-MS-007（8 空闲连接 + 4 活跃突发：活跃全服务 + `GetStartedWorkerCount`
≤上限 + `GReactorFrames` 计数 + 关停排空）。`RunJsonRpcLoop` 的阻塞 `ConnRead`
只动 daemon 路径，测试直连保持同步语义。

实现注记（根因）：初版 C4 沿旧路每连接 writer 线程进 C1 固定池（`Attach` 内
`SubmitDirect WriterThread`），writer 常驻阻塞 `RecvFrame` 永不退出；12 连接
writer 先占满 8 worker，帧任务在队列后饿死——TC-MS-007 红（成帧提交后帧任务
永不进入，`timeout` 杀）。改写侧归 reactor 后池 worker 只跑短帧任务与 turn
任务，门测 514ms 过。教训：固定池内不许进驻常驻阻塞型任务（writer/读循环），
只进有界任务；常驻等待归 poller（就绪）或条件变量（队列）。

#### C5：帧归属/顺序/生命周期（2026-09-26 已冻结实现）

承接 C2→C3→C4 后对 reactor 面的复核，一次收四个缺陷（A 最严重）。

**A reactor 非阻塞释放（C4 引入）** —— C4 的 `ReactorDetachConn` 在 reactor
线程直调 `Server.Free`，而 `TAgentServer.Destroy` 等 `FInFlight` 归零：带一个
在飞 turn 的连接被摘除（EOF/错/关停）时，reactor 冻在 `Free` 里等整个 turn
跑完——**一个长 turn 冻结整个 epoll 事件循环**，正打「epoll 精妙机器」那一点。
改 `TAgentServer.FreeDeferred`：置 `FFreeRequested` **绝不等待**；无在飞当场
释放，有在飞则由**最后一个 `ReleaseInFlight` 的任务**（在池 worker 上）释放。
drain 任务整段 `RetainInFlight`；turn **提交时** `RetainInFlight` 覆盖「已提交
未开始」窗口（否则连接在 turn 起跑前摘除 → turn 用已释放 Server）。三仓对照：
codex `ConnectionRpcGate`（关停闸门非排序器）、grok 关停 drain 不阻塞事件循环
→ 借鉴「释放不阻塞 reactor」；**拒绝**把 `Free` 丢给池 worker（长 turn 占住
worker 数分钟，正是 C4 根因的同型陷阱）。

**B 同连接 FIFO 保序** —— C4 每帧一 `SubmitDirect` 并发分发 → 同连接多帧乱序
（`turn`+`cancel` 语义错：cancel 可能先于 turn 到达）。改每连接**有界 Inbox(64)
+ 唯一 drain 任务**：reactor 入队时空闲→活动跃迁提交 drain，有 drain 在跑则
只入队由其续取；出队顺序=到达顺序，跨连接仍并发；Inbox 满（慢消费）→ shed
该连接 + `GShedInbox` 计数。三仓对照：codex 按资源键（Thread/Process）排序、
**明确放弃连接级顺序**；grok hub SDK per-session 有界 inbox(64) + 单 dispatch
（Cancel inline 优先）最强；opencode HTTP 无帧无连接队列。**拒绝**「同连接串行
执行」——三家均不做，code888 的 frame handler 短（turn 已异步交 TurnTaskProc），
drain 内串行成本低；同 session 跨连接串行仍由 `TSessionGateTable` 承担。

**C Args 泄漏** —— FIFO 化后帧以字符串直接入 Inbox，每帧不再 `New(Args)`（含
payload 字符串）；关停竞态下 `SubmitDirect` 静默丢弃导致的大泄漏消除。残留：
关停丢弃时 drain 引用有界不释放（已注记，上界=连接数）。

**D 关停 poller_remove 崩溃（C4 遗留）** —— `RunAcceptPollerLoop` 先
`platform_poller_close`，`ServeAcceptLoop` 随后 `DetachAll` 仍在**已关** poller
上 `remove` → 访问违规（C4 门测因关停时连接表已空而未暴露）。加
`GReactorPollerOpen` 标志，摘除据此跳过 `remove`（fd 随 poller 关闭消失）。

门测：TC-MS-008（test_daemon：单连接单次 write 拼包连发 8 帧，响应到达顺序 =
发送顺序）+ TC-MS-008a（test_agent：FreeDeferred 有在飞时非阻塞且不释放、最后
`ReleaseInFlight` 触发实际释放）。

#### C6：turn 执行池分离（2026-09-26 已冻结实现）

**问题** —— C1 单池同时承载短帧分发（读帧→成帧→分发，须低延迟）与长 turn
（`RunTurnAsync` 同步跑完整 LLM+工具，IO-bound 却占一个 worker 干等）。agent
lane 准入 `kSchedAgentMaxRunning=8` → 多个长 turn 占满整池，读帧/控制请求
（连 `cancel`）的 drain 任务排队；小核机（池=cores）下 8 个长 turn 直接死锁。

**三仓对照（148 次调用实证，无一家同步 thread-per-turn）**：
- codex：每 turn `tokio::spawn`；`turn/start` handler 微秒级返回（塞 channel +
  回 turn_id），故 `turn/interrupt` 立即打断在跑的 turn；每 thread 一个
  submission loop task。
- opencode：turn 为 fiber（`Effect.forkIn`），等 LLM 时挂起不占线程，abort 靠
  `Fiber.interrupt`；**短板**=任何同步阻塞（同步 fs、flock 轮询）卡住整个事件
  循环——正是本门测用慢 fake 复现的形态。
- grok-build：五层解耦（leader 独立子进程 + TUI 专用读线程 + 三层 spawn +
  `biased select!` 把 cancel/quit 排在洪水之上 + `queue_depth` 埋点）；运行期
  worker `min(cores,8)`。

**修（线程模型下的等效止血 = 池分离）** —— `GConnMaxWorkers` 管短帧/连接任务
（dispatch 池），新增 `GTurnMaxWorkers`（默认 0=自适应）管长 turn（turn 池）；
关停先 dispatch 后 turn 再 DetachAll。fake provider 加可选 `SetDelayMs`（默认 0
不变）复现 LLM IO 等待。

**方向修正** —— §8 原写「三处建池收敛为一个进程级池」，本刀实测表明该方向**反
了**：长 task（turn）与短分发（帧）挤一个池正是饥饿根源，三仓的先例都是**分离**
而非收敛。收敛若要做，只能在「同长度任务」之间做（如连接任务之间），跨长度必分离。

门测：TC-MS-009（两池各 2 + 慢 fake 400ms/turn，A/B 占满 turn 池时 C 的
`session/create` 仍 <250ms；单池回退实测**挂死**=真门）。
