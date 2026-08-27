# K105 设计：三仓竞技·单槽复用与零分配护城河 + 钩子 fail-closed 超时分级

> 日期 2026-08-28 · 基于 K104 · 竞技标的：grok-build xai-grok-status-line/hooks/shared、codex hooks/status_indicator_widget、opencode dialog-status/plugin
> 战胜策略：单槽复用 + 零分配 + 事件驱动 1 帧 + fail-closed 安全差 + bench 硬门槛

## 1. 目标与验收
- **性能**：TSingleSlotRunner 从同步占位切常驻消费者线程，Pump 100 次 <5ms 0 阻塞 UI；bench statusproc.strip 1M ops <20ms（≥50MB/s），空闲零 DiffInto（DirtyRows 位图+memcmp，check_idle_cpu <0.1%）；打字帧 2.08µs /全屏 67.5µs /10万行视口 153µs 保持 62×/2.1×/100× 优势
- **高级感**：command 段空隐藏/错误态 cmd_err=… 视觉一致，COLUMNS/LINES 宽感知，turn 快照到达下 tick 1 帧内刷新（16ms cadence 内，busy 时 dirty 保留）
- **复用度**：statusproc 与 hooks.executor 共用 generic TSingleSlotRunner<T>，少一套线程池，多一套可观测 dispatch_span
- **稳定性**：10s/5s/600s NewProcessGroup kill_group，64KiB MaxOutput 截断，连续 3 次失败门，FStop+Close+Wait 排空，hidden/off 不 launch
- **完整性**：D2/D4 已兑现，D1/D3/D5/D6 维持挂账；hooks 超时分级（Tool 5s / Stop 600s）与 fail-closed 形成可测安全差（grok fail-open 对照）

## 2. 架构
```
nextpas.core (ICommand/TChannel/TPlatformThreadRecord/Timeout/MaxOutput/NewProcessGroup)
        ▲
code888.hooks.runner ── generic TSingleSlotRunner<T> ── FDirty/FNextDue/FBusy + 常驻消费者线程
        ▲                         ▲
code888.hooks ── gkObserve/gkTool/gkStop ── Fire 快照 + fail-closed + 超时分级(5s/600s)
code888.tui.statusproc ── TStatusCmdRunner 薄封装 ── Strip/FirstLine 零分配 + COLUMNS/LINES + RequestRefresh
code888.tui.loop ── OnTick 16ms Pump + PollSnapshot → RequestRefresh
```

## 3. 组件与接口
- TSingleSlotRunner<T>: Configure(AInterval), RequestRefresh, Pump(ANow,Active), ConsumeDisplay, Shutdown; 内部 FChannel(4), FThread, FStop/FBusy/FDirty/FNextDue/FDisplayDirty; FExec: function(const T):T; Spawn 起常驻线程（Receive→Exec→Finish），Pump 仅置 FDirty+TrySend
- code888.hooks: RegisterGateHook(ACallback, ATimeoutSec=5), RegisterStopGateHook wrapper 600; Fire 内 InvokeGate 经 Command.Timeout(ATimeout).NewProcessGroup.MaxOutput 统一杀组
- code888.tui.statusproc: FRunner: TSingleSlotRunner<string> 薄封装，RequestRefresh 透传，Strip/FirstLine 零分配保持

## 4. 数据流
- launch → Runner.Configure(10) + UpdateViewport; loop 16ms → Pump(Now,Active) 置 dirty; 线程 Receive → StatusCmdExecute(...,COLUMNS/LINES) → FinishRun → FDisplayDirty; 下 tick ConsumeDisplay → ApplyStatusCommandOutput → TuiStatusLineItems 空跳过; runtime PollSnapshot → RequestRefresh → 下 tick 1 帧内刷新（busy 保留）
- hooks.Fire: 快照 Copy → for spec { if !Matches skip; if GateKind=Tool && !ToolGateEnabled skip; result:=InvokeGate(spec,Timeout) → hfrBlocked/hfrContinue/hfrStop }, Stop 全量跑聚合

## 5. 错误处理
- 超时 10s/5s/600s kill_group，64KiB 截断，空输出+非零 → cmd_err=exit N|timed out|killed by signal|failed，剥离后空 → 空段跳过，连续 3 次失败才画，hidden/off 不 launch
- InvokeGate 抛错/超时/投递失败 → hfrBlocked fail-closed（与 grok fail-open 对照），observe 异常隔离，Shutdown FStop+Close+Wait 排空

## 6. 测试
- test_runner 4 项 + 常驻线程 0 阻塞断言（Pump 100 次 <5ms）
- test_statusproc 15 项 + bench strip 1M ops <20ms + 空闲零 DiffInto
- test_hooks 6 项 + 超时分级 2 项（Tool 5s / Stop 600s, GATE_EXIT_CODE=2）+ fail-closed 2 项
- 全量 make test 37 套件 + bench-check + check-modules 63 + docs-check

## 7. 不做
- D1 stdin JSON、D3 BASH_ENV 移除、D5 watchdog 四态机、D6 来源限制 维持挂账
- hooks.executor 全量迁 runner 留后续刀（本刀 statusproc 先切常驻线程）

## 8. 风险与回滚
- 视口 0 值不注入，dirty 合并保证单槽背压，零分配保持 CSI/OSC 全剥离等价（BEL/ST），超时期 kill_group 含孙进程
