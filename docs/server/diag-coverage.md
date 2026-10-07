# server 诊断覆盖索引（registry 模块口径对照；语义真源见 server CONTRACT）

> 本文件只留覆盖对照与门测归属，不重定义语义：错误面/载体/快照字段以 `server/CONTRACT.md` 为准，门测数见 ROADMAP §8。

| 模块 | 错误面（registry 口径） | 载体（CONTRACT 真源；门测归属见 ROADMAP §8，本表不复制数） |
|------|--------|------|
| tui | `TRuntimeBridge.LastErrorCode/Text` | 语义见 server CONTRACT；快照 `errors: tui=` |
| tools | `TToolResult.Error`（阶段前缀） | 语义见 server CONTRACT；快照 `errors: tools=` |
| runtime | 具名错误（registry 口径） | 语义见 server CONTRACT；快照 `errors: runtime=` |
| server | JSON-RPC error object (code/message) | 语义见 server CONTRACT；快照 `errors: server=` |
| hooks | `THookRegistry.GateLastError`（门裁决，registry `hooks` 口径） | 语义见 server CONTRACT；快照 `errors: hooks=` |
| runtime/turn | `TTurnRunner.LastError`（机内兜底；`turn` 为 runtime 域内执行面，非独立 registry 模块，术语对齐 registry） | 语义见 server CONTRACT；快照 `errors: turn=` |
| session | `TSessionEventPhase`（registry `session` 口径） | 语义见 server CONTRACT；快照 `errors: session=` |
| 通知 | 类型化通知（registry 口径） | 语义见 server CONTRACT 类型化通知节；快照外纯面 |
| 崩溃 | 崩溃转储与快照清单（registry 口径） | 语义见 server CONTRACT 诊断节 |
| telemetry | 采样与外部上报（registry 口径） | 取舍见 server CONTRACT；OTel 不做，以 CONTRACT 为准 |

## server 可观测覆盖（codeServer888 §7 口径，主源 §9d 行指向本表；语义见 CONTRACT，本节只留指针）

| 观测面 | 指针 | 门测归属 |
|--------|------|----------|
| 送达可算 | 口径与等式见 server CONTRACT | `test_agent` |
| turn 可量 | 统计面见 server CONTRACT | `test_agent`；`test_daemon` |
| SHUT 阶段机 | 关停序列见 server CONTRACT §9.4 | `test_daemon` |
| relay 可审 | 统计与审计面见 server CONTRACT（等式为字节五项 + `dropclosed_frames` 帧列；租户级等式 `tenant_delivery: tenant=/balanced=`（判据与 `TenantDeliveryBalanced` 同形）+ 溢出快照 `overflow: stats_dropped_keys=/audit_dropped_oldest=`（`RelayStatsDroppedKeys`/`RelayAuditDroppedOldest` 自锁共享读，cap 值不动）+ 未知串拒绝记数（`RelayStatsUnknownTransportDrops` + 共享键数读 `RelayStatsKeyCount`，不建空桶）；六环→四类映射见 codeServer888 §13；64 键表溢出 `DroppedKeys` + 256 环溢出 `DroppedOldest` 配对可查；转发分界见 `RelayForwardDecision`） | `test_http` |
| 恢复谓词 | 判定见 server CONTRACT 诊断节 | `test_daemon` |
| 排队可查 | 三信号字段与推进事件见 server CONTRACT §9.4（L3 T1） | `test_agent`；`test_daemon` |
| 取消可查 | 跨端打断与归因见 server CONTRACT §9.4（L3 T2/T3） | `test_agent`；`test_daemon` |
| 门持有超时 | 判定与强制放行见 server CONTRACT §9.4（L3 T6） | `test_agent` |
