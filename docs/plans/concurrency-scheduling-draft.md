# 并发地基与工具调度预研（DRAFT，未冻结）

> 状态：D37 冻结（2026-09-25）+ E1 前景接线（2026-09-25）+ E2 后台接线（2026-09-25）
> + E3 文件 lane 双门（2026-09-25）。
> 策略单元 `code888.runtime.sched`（纯决策 + 有状态门）+ 路径锁
> `code888.tools.flock`（读共享写独占，写优先防饿死）+
> 门测 `tests/runtime/test_sched.lpr` 15 用例 + `tests/runtime/test_jobs.lpr` +5 +
> `tests/tools/test_tools.lpr` E3 六项 + runtime CONTRACT §3.8 +
> tools CONTRACT §6.1 + design-conventions D37。
> 前景 team 批 + 单 run_agent + 后台 jobs 注册表 + 文件 lane 双门已接线
> （进程共享门与锁表）。并发调度四刀收口。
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

## 5. 验收 SLO（冻结前需量化钉死）

- 同机多会话并发下：工具吞吐、p99 排队延迟、CPU 与内存上限、
  取消正确性四项数字。
- 每个通道的默认并发数、队列深度、超限行为全部有门测覆盖：
  排队、拒绝、取消三条路径。
- 基准走 `nextpas.core.bench`；对照方法沿用 PERFORMANCE §4.1 同机同场景做法。
- 默认无公网 CI 门测（仓规禁止项）。

## 6. 落地顺序

1. 本草案（D37 冻结策略层 + E1 前景接线 + E2 后台接线 + E3 文件 lane 双门：
   `code888.runtime.sched` 纯决策 + 有状态门 + `code888.tools.flock` 路径锁 +
   test_sched 15 用例 + test_jobs +5 + test_tools E3 六项 + 进程共享门与锁表）。
   并发调度四刀收口。
2. 按模块开发：一次一个模块，`tests/<module>` 门测绿再下一模块。
3. 基准证据落 `nextpas.core.bench`，对照方法与 PERFORMANCE 同源。

## 7. 拒绝项（显式）

- 拒绝模型是每个 agent 配一个 OS 线程（线程数随 agent 数线性增长）。
- 单一全局 FIFO 承载全部工具类型。
- 数据路径 v1 引入 io_uring。
- 在 code888 内手写第二套 IO、线程、测试或基准框架。
- 默认公网 LLM 当 CI 门测。
