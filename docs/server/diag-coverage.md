# K17 LastError 全模块覆盖表（registry 模块清单）

| 模块 | 错误面 | 载体 |
|------|--------|------|
| tui | TRuntimeBridge.LastErrorCode/Text | DiagSnapshot `errors: tui=` |
| tools | TToolResult.Error（阶段前缀） | DiagSnapshot `errors: tools=` |
| runtime | ESessionOpFailed/ERuntimeError（具名） | DiagSnapshot `errors: runtime=` |
| server | JSON-RPC error object (code/message) | DiagSnapshot `errors: server=` |
| hooks | THookRegistry.GateLastError（门裁决） | DiagSnapshot `errors: hooks=` + 门测 |
| turn | TTurnRunner.LastError（机内兜底） | DiagSnapshot `errors: turn=` + 门测 |
| session | TSessionEventPhase（ClassifySessionEventPhase） | DiagSnapshot `errors: session=` + 相位冻结门测 |
| 通知 | TDiagNotificationKind 五值 + Send 五面锁步 | DiagSnapshot 外纯面 + TestK17NotificationTyped |
| 崩溃 | CrashDumpText/Path/Write + crashes/<id>.txt | TestK66DumpText/Write/Traversal |
| telemetry | Mixpanel/Sentry/OTel/unified-log/sampling_log | OTel 不做（快照书面）；其余四件 defer（见 K18 保持/裁决） |

## server 可观测覆盖（codeServer888 §7 口径，主源 §9d 行指向本表）

| 观测面 | 载体 / 口径 | 门测 |
|--------|-------------|------|
| 送达可算 | 每连接 `Enqueued = Flushed + DropClosed + PumpLost + SlowDrop + DetachLost`；租户级 `TenantDeliveryBalanced` 纯算零 IO；摘除孤儿余量经 `DetachOrphanLostBytes` 全记 | `test_agent` 租户等式 + 孤儿余量纯算 |
| turn 可量 | 租户级 `TurnStats`（Submitted/Completed/Running/QueueDepth/延迟）+ 池 `PoolPending`/`PoolStarted` + `server.signals` 排队三信号 + `TSessionGateTable.QueueDepth` 在队深度 | `test_agent` 锁步 + 排队信号；`test_daemon` C7–C9 读数 |
| SHUT 阶段机 | `ServeAcceptLoop` 三池（dispatch/turn/async-pump）经 `PoolShutdownBounded` 走 core `IThreadPool.ShutdownTimeout` 有界关停；`PoolReleaseBounded` + 永生表 + 套件末 `abandoned pools reaped bounded (SHUT)`；关停序列见 server CONTRACT §9.4 关停行 | `test_daemon` SHUT 两命名（含 slow-pool 回收直驱） |
| relay 可审 | `server.relay.stats`（键=`(transport 落定值, tenant)`，64 键封顶溢出记数；握手耗时/重连/isReplay/shed + 均时）+ `server.relay.audit`（connect/disconnect/reconnect/route/dedup/shed 六形，256 条环形；hub DB 90d 归外部存储） | `test_http` stats/audit 纯面 + refused redial + hub route 双端 + reconnect 时序 |
| 恢复谓词 | `server.diag.KillRecoveryAction`（已落盘重放 / 在飞取消标记 / 未准入丢弃，`kKillRecoveryRestoresQueue=False`） | `test_daemon` 恢复谓词 |
