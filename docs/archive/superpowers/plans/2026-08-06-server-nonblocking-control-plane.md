# M12 S14 server 非阻塞控制面 — 实施计划

> 见 spec `2026-08-06-server-nonblocking-control-plane.md`。目标：长 turn 进行中控制/查询请求不被阻塞 + cancel 并发打断 + 连接读写分离。

## 阶段

### P0 前置确认（无代码）
- [x] 三仓调查（codex 串行 / opencode Fiber.interrupt / grok 读写分离+channel）
- [x] 确认 `Rt.Cancel` 用 core `ICancellationSource`（线程安全，M8 并发打断已支持）
- [x] 确认 `Rt.GetState`/`FSession` 非线程安全 → state/get 过 gate
- [x] core `IChannel`（`CreateChannel`）可用作连接写队列（PFrame 薄封装）

### P1 连接写队列（复用 core `IChannel`）
- [ ] `PFrame`（`record S: string`）堆分配薄封装 + core `CreateChannel`（有界）做连接写队列
- [ ] 单元自测（内存 writer）：并发入队 → 顺序写出、FIFO、Close 丢弃

### P2 transport 读/写分离（daemon）
- [ ] `TransportReadLoop`：读帧 → Handle（同步快请求）+ turn 提交池任务（异步）
- [ ] 连接对象显式传 `TAgentServer`（弃 threadvar GDaemonConn 依赖）
- [ ] cli stdio / 测试内存传输**保持串行直写**（不动，低风险）

### P3 Handle 拆分（agent）
- [ ] 同步快分支：initialize/shutdown/exit/documents/create/state/get（入 sink）
- [ ] 异步分支：turn/run（池任务，事件入 sink）
- [ ] cancel 并发分支：不过 gate，`Rt.Cancel` + 快速响应
- [ ] `GAgentNotifier`/`GDaemonConn` threadvar 退役 → `FConn` 显式回投
- [ ] gate 语义：turn/state 过 gate；cancel 不过

### P4 生命周期
- [ ] 连接关闭 → sink FClosed → 异步任务/未发帧处理
- [ ] `TAgentServer.Free` / writer 线程退出安全

### P5 门测（RED）
- [ ] test_agent `TestNonBlockingCancel`（TBlockProvider：turn 阻塞 → cancel 立即回 → 释放 → turn 取消）
- [ ] test_daemon e2e：turn 进行中 cancel 先回（乱序完成按 id 关联）
- [ ] mutation：去 cancel 并发路径 → 非阻塞门测红
- [ ] 全量 make test 回归

### P6 性能冒烟
- [ ] Python 客户端 turn 进行中发 N 个 state/get/cancel → 响应延迟 O(1)
- [ ] 对比串行模型基线

### P7 收尾
- [ ] CONTRACT §1.5 S14 行 + 未实现行更新
- [ ] ROADMAP M12（S1-S14 DONE）
- [ ] changelog / 提交 `feat(server): non-blocking control plane (M12 S14)`

## 风险
- turn 异步后事件推送线程变化（threadvar 失效）——用显式 `FConn` 回投解决
- runtime 跨线程：仅 cancel 并发（core token 安全）；state/get 过 gate；其余不跨线程
- 写队列背压：帧级短临界，turn 秒级远大于写成本；FClosed 丢弃兜底
