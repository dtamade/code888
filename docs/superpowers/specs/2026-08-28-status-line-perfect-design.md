# K104 设计：状态行完美化（性能·高级感·复用·稳定性·完整性）

> 日期 2026-08-28 · 基于 K103 (command 型状态行) · 方案 B（先抽复用原语，再叠 D2/D4）
> 三家对照：grok-build `type=command` 唯一有（含 COLUMNS/LINES 注入与事件驱动刷新）、codex 内置探针（GIT 加固、无 COLUMNS/LINES）、opencode 无

## 1. 目标与验收
- **性能**：`StatusStripEscapes` 零分配重写（单次 SetLength + PChar 写入），`StatusFirstLine` 零拷扫描；`Pump` 10k 空转 <5ms；`make bench-check` 不退化（StripEscapes 1M ops <20ms）
- **高级感**：`command` 段空隐藏/错误态 `cmd_err=…` 视觉一致；`COLUMNS`/`LINES` 注入后宽度感知脚本自适应；事件驱动后 turn 结束 1 帧内刷新（16ms cadence 内）
- **复用度**：抽 `TSingleSlotRunner<T>` 复用层，`statusproc` 与 `hooks.executor` 单槽槽逻辑收敛（本刀 statusproc 先迁，hooks 后续跟进）
- **稳定性**：10s 超时 kill_group、64KiB 截断、连续 3 次失败门、Shutdown 排空、FStop 竞态、隐藏≠烧进程的确定性压测
- **完整性**：兑现 D2（COLUMNS/LINES 注入）+ D4（事件驱动即刷），D1/D3/D5/D6 维持挂账诚实记录

## 2. 架构
```
config(status_line_command/refresh + viewport W/H)
  └─ launch ── Configure ──▶ TStatusCmdRunner（领域层）
                               │  薄封装 TSingleSlotRunner<string>（复用层）
                               │   ├─ TChannel<Boolean> + TPlatformThreadRecord
                               │   ├─ FStop/FBusy/FDirty + FNextEarliest
                               │   └─ 回调 StatusCmdExecute(…Columns/Lines)
                               ▼
runtime turn_finished/tool_result ──RequestRefresh()──▶ Pump(Now,Active,Dirty)
loop OnTick 16ms ──▶ Pump(Now,Active) ──▶ ConsumeDisplay ──▶ ApplyStatusCommandOutput
渲染 ──▶ TuiStatusLineItems slCommand: CommandSeg（空跳过，失败3门在 runner 内）
```
- 分层：nextpas.core（ICommand/TChannel/TPlatformThreadRecord）不动；复用层 `code888.hooks.runner` 新单元只依赖 core；领域层 `code888.tui.statusproc` 保留失败门/端锚/首行语义
- 依赖方向：statusproc → runner → core；hooks.executor 后续可迁 runner（本刀一刀一闭环）

## 3. 组件与接口
- `TSingleSlotRunner<T>` (`code888.hooks.runner.pas`): `Configure(AIntervalSec)`, `RequestRefresh`, `Pump(ANow, AActive)`, `ConsumeDisplay(out T):Boolean`, `Shutdown`; 内部 FChannel/FThread/FStop/FBusy/FDirty/FNextEarliest; 回调 `TExecFunc = function(const Payload:T):T of object`（status 场景 String→String）
- `TStatusCmdRunner` 瘦身：存 `FRunner: TSingleSlotRunner<string>`, `FConfig{Cmd,Root,Interval,Cols,Lines}`, `FLastGood, FFailStreak, FDisplay, FDirtyDisplay`; 暴露 `Configure`, `UpdateViewport(W,H)`, `RequestRefresh`, `Pump`, `ConsumeDisplay`; `FinishRun` 由 runner 回调内调
- `StatusStripEscapes/StatusFirstLine` 重写零分配：单次 SetLength + PChar 写入，FirstLine 扫描 LF 早退
- `StatusCmdExecute` 签名增 `AColumns,ALines: Integer`，仅当>0 时 `EnvAdd('COLUMNS'/'LINES')`

## 4. 数据流
- launch 读 `status_line_command/refresh` + viewport → Runner.Configure；loop OnTick 每 16ms 调 `Pump(Now, slmBuiltin && has slCommand)`；runtime 在 `turn_finished` 后调 `RequestRefresh` → 下一 tick 立即 launch（若 busy 则 dirty 保留至空闲）；worker 完成 → FinishRun 剥转义→首行→失败门计数→FDisplay 变更才置 DirtyDisplay；session.PumpStatusCommand 消费 ConsumeDisplay → ApplyStatusCommandOutput → FState.Status.CommandSeg → 渲染空跳过
- COLUMNS/LINES 取 TTuiState.ViewColumns/ViewRows 真源，UpdateViewport 在 loop 重绘前同步

## 5. 错误处理
- 超时 10s kill_group SIGKILL、64KiB MaxOutput 截断、空输出+非零退出→`cmd_err=exit N/timed out/failed`、strip 后空→空段跳过不画；连续 3 次失败才画错误段
- UpdateViewport(0,0) 不注入；Configure('',…,1..86400) 钳制；Shutdown 置 FStop + Channel.Send(True) + Thread.Join 排空；Pump 在 !Active 时仅收结果不 launch
- ICommand 异常→FDisplay:='[status line: failed]' + Inc(FailStreak)

## 6. 测试
- 复用层单测 test_runner 4 项（单槽互斥、dirty 合并、stop 排空、active 门）
- 领域层 test_statusproc 扩展 4 项（COLUMNS/LINES 注入探针、RequestRefresh 无视间隔、StripEscapes 零分配等价、FirstLine 截断）
- 集成 test_session 2 项（RequestRefresh 在 turn_finished 后 1 tick 内刷新、UpdateViewport 透传）、test_app 1 项（command 段宽脚本自适应渲染）
- 全量 make test 37 套件、make bench-check（StripEscapes 1M ops <20ms）、check-modules 依赖 runner→core 方向、docs-check

## 7. 不做
- D1 stdin JSON payload、D3 BASH_ENV/ENV 移除、D5 watchdog/Superseded 状态机、D6 来源限制 维持挂账
- hooks.executor 迁 runner 留后续刀（本刀只让 statusproc 先迁）

## 8. 风险与回滚
- 视口尺寸未就绪时 0 值不注入，零回归；RequestRefresh 受 busy 单槽互斥保护，不会并发启动；零分配重写保持 StripEscapes 语义等价（CSI/OSC 全量剥离含 BEL/ST）
