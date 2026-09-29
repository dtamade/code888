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
