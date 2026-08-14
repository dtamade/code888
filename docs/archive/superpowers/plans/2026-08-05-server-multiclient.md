# M12 S12 多客户端并发 实现计划

> 依据 `2026-08-05-server-multiclient.md`

## 前置验证（已做）
- threadvar 每线程隔离 ✓（两 worker 各自独立）
- 线程池 worker 复用残留 threadvar ✓（必须任务入口重置）→ 设计 §3.2 确认

## Task 1 — RED
- test_daemon.lpr 增补多连接并发门测：
  - 并发 create：两连接（线程池）同时各自 create 不同 session，各自收到自己的响应（事件不回串）
  - 慢连接不阻塞：连接 A 占住，连接 B 正常 create/turn
  - 池复用 worker：顺序两连接各自正常（threadvar 重置）
- 保持 S11 三测试通过

## Task 2 — GREEN
- daemon.pas：`GDaemonConn`/`GAgentNotifier` 全局 var → threadvar
- `RunAgentDaemon`：Accept 循环 + `ThreadPool(0)` + 每连接 Submit（record 封装 Conn+Home，SubmitDirect 或闭包 Submit）
- `ServeAgentConnection` 任务入口重置 GDaemonConn（threadvar）

## Task 3 — Mutation
- 去 threadvar（改回全局 var）→ 并发门测红；恢复
- 去任务入口重置 → 池复用门测红；恢复

## Task 4 — 文档 + 全量 + 提交
- CONTRACT/ROADMAP S12 状态；全量；提交 `feat(server): multi-client daemon (M12 S12)`
