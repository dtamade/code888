# 目标 8 T9 内存三池 profiling 决议（2026-10-04）

> T9 profiling 门控结论（二选一）：热则建池，冷则书面 defer。盲建为红线。

## 1. 热点证据

- `bench_turn_real` 头注（`benchmarks/turn/bench_turn_real.lpr:1-16`）：fake 基准少算一整层，
  真实 44 核 / 256 并发约 44（turn）+ 44（feeder）= 88 线程。线程成本在执行池与
  feeder，不在内存分配。
- `bench-check.sh:118-128`：turn/reactor 快体只钉读数开销（`turn.Feeder.live-read` +
  `turn.AsyncPending.snapshot`），重型波形秒级波动不进门。分配热点无 bench 行。
- 全仓 `GetMem`/`AllocMem` 手写分配：src 侧热路径（帧缓冲 `TConnSink` 字符串帧、
  消息数组 `TMessageArray` 值拷贝、`tools.truncate` 截断拷贝、JSON `JsonBuilder`）
  均为短生命周期小对象，经 FPC 堆与 core 管道复用，无可量化的分配瓶颈证据。
- core 现货已确认：`mem.blockpool`（`concurrent`/`growable` 变体）、`intern.pool`、
  `io.mapped.slab_pool` 均存在。但 code888 侧无调用点热点数据支撑其接入。

## 2. 决议：defer（不建池）

- 内存块池 / 文档对象池 / 上下文池三池：本目标内不建。理由：零热点证据 + 线程成本
  主矛盾在池与 feeder（T2/T3/T4 已收敛），盲建小对象池属过度设计（违反 G5 根因）。
- `http.pool`：core `http.pool.intf` 头注显式禁新消费者（`test_http_source_contracts`
  锁定，单 owner 拓扑），本仓走 defer 分支 B（T8 同决议，不自建第二套池）。
- 重入条件：某 bench 行出现可量分配热点（分配计数占比主导 + 阈值红）时另立单模块刀，
  优先复用 core 现货（`mem.blockpool` 等），`module-registry` + bridge §4 先登记再实现。
