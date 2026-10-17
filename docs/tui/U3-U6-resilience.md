# U3 启动消毒 + U6 终端 doctor 与崩溃恢复（Wave 10）

> 范围：`docs/remediation.md` §7 U3 + U6。本刀纯面已落，本轮接生产路径
> （loop 启动窗粘贴消毒 + Guard 归档 RestoreSeq + FixCommands 文本面）；
> CONTRACT、cli/server 文件一律不动（见 §5）。

## 1. 对照短表

| # | 对照源 | 借鉴 | 拒绝 / 留后刀 | 落点 |
|---|--------|------|---------------|------|
| 1 | grok `event_loop.rs filter_startup_typeahead` | 截断一则：首个 `Esc` 起至尾全计丢弃，纯字节判定 | 拒绝照搬 live 排空钩子：core `TTerminal` 持有 stdin 且无启动排空公开面（仅 `BackendPendingForTest` 测试口），本层无字节可排 | `LoopFilterStartupTypeahead`（`src/code888.tui.loop.services.pas`） |
| 2 | grok `terminal/*` | 分级一则：tmux DCS 缺失 > SSH OSC52 受限 > 颜色钳制 > tmux 传统键鼠 | 拒绝品牌硬编码：只复用 T7 既有 `TTermCaps` 字段 + tmux/SSH 两位，不读环境 | `TuiTermDoctorDiagnose`（`src/code888.tui.terminal.pas`） |
| 3 | grok `diagnostics` | 只改持久文件一则：4 issue 各对等一项 tmux 持久配置 | 本刀 fix 零执行（dry-run）：`Diagnose + Fixable` 即交付，写文件须作者确认，见 §3 | `TuiTermDoctorFixable` |
| 4 | grok `crash-handler` | 信号安全一则：只产预计算恢复序列 + 下次启动重放归档 | 拒常驻监控（沿 `server.diag` 转储义）：`TUI` 侧无后台看门 | `TuiTermRestoreSeq` |
| 5 | cli `doctor` 现状 | 只做 env 自检（`cli.format DoctorRowText`），终端面此前空白 | 本刀补终端面；cli 装配留后刀（本刀不碰 cli 文件） | 本刀 + 后刀装配 |

CSI/X10/XT 噪声表（`LoopIsNoiseSeq`，小表三行）：
`ESC [ M`（X10 鼠标）、`ESC [ <`（SGR 鼠标扩展）、
`ESC [ 数字…t`（XTWINOPS 窗操作如 `8;…t / 18t / 20t`，须 `t` 收尾，
合法 SGR `…m` 收尾永不误判）。

## 2. loop 调用接线结论（本刀已接生产路径：evPaste 窗 + evKey 首键窗）

调用链（两条，同源纯面）：
- 粘贴：`TuiAppLoop.OnInit` 记 `FStartupMs := ElapsedMs`
→ `HandleEvent` 的 `evPaste` 分支经 `LoopStartupPasteFiltered`
（`src/code888.tui.loop.pas`，与单测同源）判窗 + 判噪声
→ 首 3 字节命中 `LoopIsNoiseSeq`（X10 `ESC [ M` / SGR-mouse `ESC [ <`
前缀）时剥离该 3 字节、余部经 `PasteTerminalText` 落位（R27 起路由单点在
会话：编辑页在场进页 buffer，否则 composer）；窗外
（`ElapsedMs - FStartupMs > 1500ms`）或非噪声或短串（`< 3` 字节）
原样粘贴、零行为变化。
- 首键：`OnInit` 同步清 `FStartupKeyDone := False`
→ `HandleEvent` 的 `evKey` 分支入口（`KeyOp` 之前、禁改 keyroute）在一次闩
未置位时检查：窗内（`ElapsedMs - FStartupMs <= 1500ms`）+ 裸 `Esc`
（`Code = kcEsc` 且无修饰）+ 裸态（`State.Recent.Open = False`、
`State.Modal.Root = ''`、`ConfirmOpen / CompletionOpen / ReviewOpen /
PickerRenameMode / PickerMoveMode` 全假）
→ 按 core 解析重构单字节 `[27]` 实调 `LoopFilterStartupTypeahead`
（此前 loop 内零调用；首个 `Esc` 起全丢语义，返回 1 即吞键）
→ `LoopRecordResizeError` 记因
（`resize 0x0: startup ghost Esc swallowed`，走 resize 同道、无新字段）
并跳过 `ApplyEvent`；吞/放均置位一次闩，后续键直通。
与 arm/Esc 段互斥：吞键发生在 `KeyOp` 之前，幽灵 `Esc` 永不进入 arm 判据；
用户真实 `Esc`（窗外 / 次键 / 覆层开）照常下沉。

`evKey` 其余不动：core 已把 stdin 字节解析为 `TEvent` 再下发，本层无字节
可滤。

core 排空钩子最终结论（无生产面，故走首键窗；二选一证据）：
- `TApp.DrainCompletionsStep`（`core/src/nextpas.core.tui.app.pas:63`）是任务
完成队列排空，与输入无关。
- `TTerminal` 输入侧仅三测试缝：`InjectInputBytesForTest /
PollQueuedEventForTest / BackendPendingForTest`
（`core/src/nextpas.core.tui.terminal.pas:239-247`；
`BackendPendingForTest` 窥的是输出 pending，非输入），`PasteText` 只读无
公开 setter。生产可调的排空/窥视面不存在（测试缝禁进生产）。
- 弃因（排空方案）：无生产字节可排，`OnInit` 末尾排空不可实现；纯面签名
不变，留待 core 开输入排空钩子后直接调用。
- 弃因（`IsNoiseSeq` 键面分支）：X10/SGR 鼠标幽灵经 core 解析为 `evMouse`、
XTWINOPS 消耗为能力应答，永不到达 `evKey`；键面只认裸 `Esc`。
- `gsEmpty` 书面说明：首键前无 `Ctrl+G`，`FGlobalSearch.Phase` 恒初值
`gsEmpty`（`src/code888.tui.session.nodemodal.pas:419`），故只查可观测覆层。
- `launch.pas` 不动：装配点无自然调用点（`Lp.Run` 拥有循环、无字节可递），
不满足 ≤5 行条件。

门测诚实声明：`Terminal.PasteText` 只读不可注入，粘贴门测经真对象锚点
（`FireInit` 定 `FStartupMs`）+ 与 `evPaste` 同一函数
（`StartupPasteForTest` / `LoopStartupPasteFiltered`）直驱；
`HandleEvent` 粘贴调用点以上式为准（代码走读证据：`loop.pas` 的 `evPaste`
分支仅此一行映射，无第二粘贴入口）。
首键窗门测走真入口 `FireInit → FireEvent`（`TLoopEventCracker` 只开可见性，
不重实现分派；`MakeLoopSession` 为 test_loop 既有 harness，无需复用
test_session 的 `MakeTreeSession`）：`ElapsedMs` 为真实时钟，窗内断言即时
可达；窗外/次键语义经一次闩关闭行为覆盖（`test_session` harness 未用，
此处诚实声明）。

## 3. fix 范围声明

- `TuiTermDoctorFixable` 仅对 4 concrete issue 为真，各对等一项
  tmux 持久配置：`tdiTmuxNoDCS ↔ allow-passthrough`、
  `tdiTrueColorClamp ↔ terminal-overrides 真彩`、
  `tdiMouseMode ↔ mouse on`、`tdiOsc52Blocked ↔ set-clipboard`。
- `TuiTermDoctorFixCommands` 回各 issue 对等的命令文本（每 issue 一条，
  见上映射；`tdiNone` 回空数组）——dry-run 文本，不写任何文件。
- `tdiNone` 必 false = 不碰 live server 契约（门测锁定）。
- 恢复接线：`TTuiTerminalGuard.Leave` 在 `FEntered` 为真时先归档
  `FRestore := TuiTermRestoreSeq` 再翻标志（`RestoreText` 只读探针；
  `Done` 经 `Leave` 同路）。`launch.pas` 不动（其 `Guard.Leave` 调用已
  触发新行为）；发射到终端由 core teardown 负责，本层不双写。
- 本刀无任何文件写：无 fix 执行面、无 cli 装配、无常驻监控；
  后刀写 `~/.tmux.conf` 类持久配置前须作者确认（本声明留后刀，需作者
  确认后方可执行）。

## 4. 验收证据

- `build/bin/test_loop`：**57 passed, 0 failed**（U3 纯面 ×2 + 粘贴接线 ×2 +
  本刀首键窗 ×3：`startup ghost esc swallowed once`、
  `startup ghost first-key passthrough`、`startup ghost picker guard`，
  真入口 `FireInit → FireEvent` 直驱）。
- `build/bin/test_terminal`：**12 passed, 0 failed**（U6 纯面 ×2 + 本刀接线 ×4：
  `guard leave archives restore`、`guard leave without enter archives
  nothing`、`fix commands peers`、`fix commands none empty`）。
- `make check-modules`：绿（exit 0）。
- 编译 flags：
  `-MObjFPC -Sh -O1 -gl -Sg -FUbuild/lib -FEbuild/bin -Fusrc -Fu<core>/src -Fi<core>/src`；
  core 取 pinned
 （`/home/dtamade/projects/nextPas-pin-e9e1bb4f/core/src`；`make check-core`
  红系先天环境偏离，与本刀无关）。
- 日志：`/tmp/grok-goal-65aff363b286/implementer/c-resil-compile.log`、
  `/tmp/grok-goal-65aff363b286/implementer/c-resil-test.log`；
  本刀：`/tmp/grok-goal-65aff363b286/implementer/g-startup-compile.log`、
  `/tmp/grok-goal-65aff363b286/implementer/g-startup-test.log`。

## 5. fold/fork同步行（D-T6指针-only，不展实现）

- S41退出双保险：`TLoopFoldSync.Sync` diff指纹只写变更 + `efQuit`前最后落盘（见 `TREE.md` §3.4 S41独立节 + CONTRACT §26）。
- 换绑拒写：`Restore`先于同tick `Sync`，旧会话 `Sync`拒写由代码保证（见 focused-gate TC-FOLD-CRASH-001）。
- 空槽不落盘：空槽先验槽长再 `ForkSessionEx`，空即False且不落盘（见 CONTRACT §26 D-T3句 + focused-gate TC-FORK-002）。
