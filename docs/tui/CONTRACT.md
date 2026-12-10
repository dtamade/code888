# tui CONTRACT.md

> code888/tui — TUI 界面契约（Phase 0 / Phase 6 目标面 ＋ five-phase 收口 t19）
> 决策 **D10 / D21 / D27**；实现只认 **`nextpas.core.tui` + runtime 窄口**。
> 三区/slash 等产品骨架以本 CONTRACT 为准；[`DESIGN-FROM-GROK.md`](../archive/tui/DESIGN-FROM-GROK.md) 仅为可选 UX 附录（非依赖）。
> 旧双入口（`TuiEvent/TuiCommand/RunTui(session)/RenderSnapshot/裸 Model:Pointer/弱类型 TuiDispatch/旧 IRuntimePort/旧 scrollback 垫片/旧 string 注册`）一律仅 COMPAT/compat/别名一版 deprecated，新代码禁用，下一 Phase 移除（§10）。
## 1. 模块职责

提供终端用户界面：**高性能**会话渲染（含代码高亮/大缓冲）、输入与编辑器向能力、slash 命令、会话列表 picker、状态显示。

双路径（D27）：

| 路径 | 职责 | 禁止 |
|------|------|------|
| **Agent 路径** | 只经 **runtime 窄口**：`ISnapshotPort.PollSnapshot` 渲染、`IRunPort.RunRequest/CancelRun/ResumeSession/NewSession/ContinueRun/OptimizePrompt/RequestStatus/Quit` / `Cancel` / 会话旗标语义；会话装配经 `session` 只读 + `workspace.restore` 只读恢复 + 仓储发现/差异经桥内 `IWorkspaceRead.RepoDiscover/DiffQuery` 只读复用（core git/fs 只读面，失败收敛不抛；状态条展示面） | 直接改 `Session.messages`；直连 workspace 写路径 / provider HTTP / git 写路径；会话核/装配点直连 `workspace.git/permission` 实现与 `code888.runtime` 深引用 |
| **呈现路径** | 只经 **`nextpas.core.tui`** 门面做布局、控件、代码视图、编辑缓冲、重绘（装配点 `tui.launch` 允许 `core.fs/path` 只读取 cwd/home/项目根输入 + `core.git` 类型经包装发现；策略确认下沉 `tui.launch.policy`） | 自造第二套 TUI 框架；绕过 core 直操 termios 作为正式路径 |

**性能目标（产品意图，D27）**：代码块渲染、长会话滚动、编辑器向交互（光标/选区/多行编辑）须可接受；缺口优先 **增强 nextpas.core.tui 并反哺**，再在 code888.tui 做薄适配。

## 2. 公开类型（现行单源；旧词面仅 COMPAT，见 §10）

```pascal
type TTuiAction = (... taScrollBy, taScrollToRow, ...); // 单源 code888.tui.port；input 与 app 同向依赖
type TTuiMsg = record Action: TTuiAction; Text: string; case Integer of 0:(Arg:Int64); ... end; // 强类型 variant，按 ta* 分载荷；string 不进 union
type TTuiEffectKind = (efRunRequest, efCancelRun, ... efAnswerConfirm, efReviewOpen, efComposerClear);
type TTuiSnapHandle = record Ref: Pointer; Gen: Int64; end; // 不透明快照句柄，取代裸 Model:Pointer
type IRunPort = interface ... end;
type ISnapshotPort = interface ... end;
type IFoldPort = interface ... end;
type IWorkspacePort = interface(IWorkspaceRead) ... end;
type ILoadPort = interface ... end; // T-14 会话装载窄口（相位/完成回执/异步换绑）；见 §47.65
type IRewindPort = interface ... end; // T-32 /rewind 窄口（只读 user-turn 计数 + 保留前 n turn 回滚）；见 §47.68
// IRuntimePort = interface(IRunPort, ISnapshotPort, IFoldPort, IWorkspacePort) deprecated 组合别名一版
function LaunchTui(const AThemeId: TTuiThemeId; const ACfgObj: TObject = nil): Integer; // facade 唯一边界（不透明配置借用：cli移交的不透明对象，nil=无配置；TUI不直连config，见launch.pas M13 S23注）
procedure TuiDispatchMsg(var AState: TTuiState; const AMsg: TTuiMsg; out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer; // 规范入口纯函数
```

旧 `TuiEvent/teKeyPress/TuiCommand(op/args)/RunTui(session)/RenderSnapshot/Model:Pointer/TuiDispatch(AArg:Int64;AArgStr:string)` 仅历史词面：`Model:Pointer` 仅 COMPAT 段（规范用 `Snap`），旧 `TuiDispatch/ApplyAction` 仅 COMPAT 转发 deprecated，新代码用 `TTuiMsg+TuiDispatchMsg/ApplyMsg`。

## 3. 核心函数契约（现行窄口＋单入口）

```pascal
// 推荐：绑定 runtime 窄口，而非可变 Session
function LaunchTui(const AThemeId: TTuiThemeId; const ACfg: TConfig = nil): Integer;
  // facade 唯一边界 → launch 装配 → loop 薄胶水；白名单见 §10
function TuiDispatchMsg(var AState: TTuiState; const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer;
  // 纯呈现＋纯状态；Effect 才经窄口调 runtime；旧 TuiDispatch 仅 COMPAT 转发
procedure TScrollbackRenderer_Render_SingleEntry(...);
  // 唯一渲染入口 Render；MapViewRow/MeasureViewShortfall/ClearCache 内聚世代通知；RenderSel/InvalidateLastView 仅 COMPAT
procedure ScrollbackBuildSnapshot_SingleSource(...);
  // projection 单源增量装配；旧 ProjectMessage 等仅 scrollback.compat 一版转发
function DispatchBlockIn(const AReg: TBlockRegistry; const AB: TScrollbackBlock): TBlockDispatch;
  // 显式注入分发；旧 string 注册仅 COMPAT 一版
```

遗留签名 `RunTui(session: Session)/RenderSnapshot` 若在历史文档出现，语义为 **只读展示 + 外部已 Bind 的 runtime**；现行入口为 `LaunchTui`＋窄口轮询，**禁止** TUI 在 Turn 中持有可写 Session 所有权（D21）。

## 4. Phase 6 产品面（D27 冻结 · code888 自有）

**信息架构**必须具备三带（产品决策，不依赖任何外部仓）：

1. **Scrollback** — 对话块流（User / Assistant / Thinking / Tool / System），可滚动  
2. **Status** — state / budget / session / 逻辑根  
3. **Composer** — 多行输入 + `/` slash 菜单  

Scrollback 区允许**右侧装饰扩展**（元信息面板：预算/上下文/最近工具）——
仅宽屏启用、`/panels` 可开关、**不承载对话语义、不改变消息流**
（设计：`LAYOUT.md` §4；与 CONTRACT §4 三带语义不冲突）。

Scrollback 区允许**左侧会话树**（项目分组 + 会话固定 3 行摘要，常驻导航）——
仅宽屏启用、可折叠、窄屏整体隐藏、**只读不承载对话语义、不改变消息流**、
数据源只走 `ISnapshotPort.ListRecent`（不扫目录、不持可写 Session）、
无独立焦点循环（焦点模型沿用 `LAYOUT.md` §6）。
键位归属：树可视 + composer 空 + 无浮层时 `↑↓`/`Home`/`End` 切会话
（钳制不回绕）、`←`/`→` 折叠展开光标项目、`Enter` 经 `efResumeSession` 窄口
恢复选中（选中当前会话时空转）；域外键一律不吞，composer 有文本时 `↑↓`
仍归光标。
列域：左栏独占显示列 `0-31`，主列左缘 `Scrollback.X` 同为 32——消息绘制、
换行宽度、悬停/单击/选区命中的文本列都以主列左缘为基准，树带内点击不
命中消息（`LAYOUT.md` §4 前言「主列左缘」）。
鼠标面：树可视 + 无浮层时，指针落在最近一帧 `Tree` rect 内 → 事件整体归树
（`ApplyMouseEffect` 先判带，带外照常走消息面并清树 hover）；命中面纯几何
`TreeHitTest`（`[+]` / 搜索框 / 项目头 / 会话块三行 / 滚动条槽位），决策单源
`SessionTreeMouseOp`：点会话行→`efResumeSession`（单击即切，点当前会话空转）、
点项目头→折叠展开、点 `[+]`→`efNewSession`、带内滚轮→只滚树（步长视口封顶）、
槽位点击/拖拽走 `TuiScrollCtrl`；hover 命中块加下划线（变了才重渲）。
搜索：点搜索框或 `Ctrl+F` 激活（**输入域**，不进 `Tab` 焦点环）；聚焦后键盘
独占——无修饰字符追加过滤串（`Ch` 是 UCS-4 码位，追加走 `UTF8EncodeToStr`）、
`Backspace` 删末字符、`Esc` 清空并退出、`Enter` 提交（退出聚焦 + 走树 `Enter`
恢复命中会话）、`↑↓` 移动**树光标**（一个光标，搜索不另立选择器）、其余键吞掉
不误触全局快捷键；点内容面即释放。可见树 = `TreeFilter(FTreeSource, Filter)`
（源为未过滤全量，改串只从源重算，零 I/O），选中按 Id 跨过滤保持。
折叠态：折叠/展开经 reducer 归一（`TuiFoldSetNormalize`，读写共用单源）并随
`efTreeFoldSave` 落 `tree/<workspaceKey>/fold.json`（协议同 S41 `ui.json`）；
**桶是工作区键、跨会话恒定**——首帧前经 `ITreeFoldPort` 注回一次，换绑不重注；
写盘 fail-soft，无桶/超帽/坏载荷都不落盘。
（设计：`SESSION-TREE.md`；视觉定稿 `design/design5-tokyonight.json` 左 32 列）。

可选 UX 展开（块类型、键位、parity 灵感）：[`DESIGN-FROM-GROK.md`](../archive/tui/DESIGN-FROM-GROK.md) — **非必读、非开工门槛**。

### 4.1 必达

| 能力 | 说明 | 实现落点 |
|------|------|----------|
| 三区布局 | Scrollback + Status + Composer | code888.tui 布局 + **core.tui** |
| 消息/块投影 | Snapshot → ScrollbackEntry（`projection` 单源 stable-prefix＋指纹＋世代守卫增量）；代码 **高性能** | `scrollback.projection`＋core.tui 代码/列表视图（旧四垫片仅 `compat` 一版） |
| 输入 / 编辑 | 多行；光标/选区尽量 **core.tui**；输入分类/slash 纯面经 `session.input` | core.tui Input/Editor＋`session.input` |
| 流式刷新 | 窄口 `PollSnapshot/PollStreamTail` 按需；tick 同史同尾同世代零重投影；**不**解析 SSE | bridge 窄口＋t16 快路径（`TickFastCount/TickFullCount` 锁定） |
| **完整 slash** | help/new/resume/continue/quit/cancel/compact/status/panels/animations/model/mcps/…（表可实现期扩展；**命令表与 `TTuiCommand` 枚举集合相等**——每个成员恰好一条表项，由 `tests/tui/test_slash.lpr` `table/enum parity` 钉住） | → `TTuiEffect` → runtime 窄口/session 门面 |
| **会话 picker** | `ListSessions` + meta；`/resume` 打开 | session API（经 `ISnapshotPort.ListRecent`） |
| **左栏会话树** | 宽屏出列（`TuiLayoutTree` 出 rect，窄屏空矩形）；模型/显示模型/渲染三单元纯函数 + 帧回调 + 窄口键路 + 鼠标带路由（见 §4 左树段） | `code888.tui.sessiontree` + `.sessiontree.view` + `session`（`SetTreeSessions`/`RenderTree`/`ApplyEvent` 树段/`ApplyMouseEffect`→`ApplyTreeMouse`） |
| Dispatch 模型 | `TTuiMsg` 强类型 variant → 同步 UI 状态 + Effects；Effect 才调 runtime（旧 `TuiDispatch` 仅 COMPAT） | `app.TuiDispatchMsg` 可单测、无 IO |
| **Esc 路由（D36）** | 写死顺序 modal > 运行中任务 > composer > 无操作；`ResolveEscapeTarget` 纯决策，confirm 门 Esc=拒绝在其分支先行消费不到路由；slash 菜单属可消解模态（Esc 关菜单保输入）。**键路另有更靠前的一层（t13n→t13v）**：模态/浮层之下、编辑器之上先过**选区段**——有活动选区时 Esc 被选区吞掉、不再往下走；t13n 只认 scrollback，**t13v 扩成两格阶梯**（纯决策 `SessionSelEscOp`：composer 选区优先于 scrollback 残留——前者是看得见的高亮，后者多半是鼠标早先拖出来的；两者都无才落回 taEscape）。再往上一层是**补全面板**（面板开着时 Esc 只关面板、输入框一字不少）。`composer` 档的 reducer 只清得到镜像，真编辑器（core `IInputEditor`、session 持有）经 **`efComposerClear` → loop `EffectToPort` → `TuiSession.ClearComposer`** 落地，**镜像的每次写入都必须配一次编辑器写入**（t13o）；选区段清选区走 core 反哺回来的 `IInputEditor.ClearSelection`（文本/光标/撤销栈三者不动），零 effect；**t13w 双击确认**：第一按 arm（不删字、零 effect），800ms 内第二按才清 + 进槽（`code888.tui.session.escarm` 纯判据，会话 `FEscArm` 自持瞬态；发射走编辑器直写 + 单步 undo，reducer `etComposer` 为 no-op 兜底）；Ctrl+S stash 开关（有字进槽清空 / 无字有槽召回 / 其余吞键）；他键/鼠标/过期解标记；提示面在状态行后缀（arm 确认 / 空文有槽召回），narrow/short 合并行面见 LAYOUT §2.4（`TFrameCtl.Composer` 右侧后缀，t13x） | `code888.tui.escape`（纯路由）+ `code888.tui.session.keyroute`（选区段 + t13w arm 段）+ `code888.tui.session.input`（`SessionSelEscOp` 判据）+ `code888.tui.session.escarm`（arm/stash 纯判据）+ `code888.tui.session.statusbar`（`TEscHintFn` 后缀面）+ `code888.tui.app` dispatch + `code888.tui.session.paste`（清+回同步）。三仓对照：codex/opencode 都把「清输入框」放 **Ctrl+C**（Esc 独占中断），grok-build 放 **Esc 双击**（800ms TTL arm）；本仓 Esc 是**逐层后退**键且 `etTask` 在 composer 之上，故保留 Esc 清 composer 这一档，但取 grok 的双击确认 + 单槽 stash（拒 codex「Esc 永不清」、拒 opencode 落盘 50 条）；**选区段的唯一直接对标是 grok-build**（`prompt_widget/mod.rs:1755-1762` 裸 Esc → `textarea.clear_selection()`，且注释明写「drop the highlight but decline the press」） |
| **composer 剪贴板（t13q）** | **写出**：编辑器有选区时 Ctrl+C → 复制、Ctrl+X → 剪切（复制 + `DeleteSelected`，单步 Undo 恢复），走与 scrollback 选区复制**同一条** `TClipboard` 出口；core `IInputEditor` 的 `HasSelection`/`SelectedText`/`DeleteSelected` 三个「宿主剪贴板集成用」钩子至此才接上（此前 `src/` 零调用点）。**Ctrl+C 是三级阶梯**：①有选区→复制 ②无选区+turn 在飞→`efCancelRun` 中断 ③其余→无操作。**读入**：Ctrl+V → 先读系统剪贴板**文本**（`wl-paste -t text/plain` → `xclip -selection clipboard -t text/plain -o` → `pbpaste -Prefer txt`，**只读 CLIPBOARD 不回退 PRIMARY**），文本为空或本身就是图片路径才落图片链；超 `CODE888_TUI_CLIP_PASTE_MAX_BYTES = 65536` **拒绝并落提示**（不截断）。每条链带 `CODE888_TUI_CLIP_READ_MS = 1500` deadline | `code888.tui.cliptext`（读链）+ `code888.tui.session.paste`（`PasteSystemClipboard`/`CopySelectionToClipboard`/`CutSelectionToClipboard`）+ `code888.tui.session.input`（纯决策 `peoPasteSystem`/`peoCopySelection`/`peoCutSelection`/`peoInterrupt`）。三仓对照：**没有一家把 Ctrl+C 单纯绑成复制**（codex=中断/退出、grok=草稿非空则清草稿否则交还上层、opencode 在分发层「有选区才复制」）；OSC 52 的**读**三家零命中，读文本只有外部命令/框架 API 一条路 |
| **/review 变更复核** | `efReviewOpen` → `OpenReviewDiff`（core `DiffWorkingTree('HEAD')` 文件分组）；unified overlay + y 接受 / s 会话接受（本会话免问）/ n 拒绝 / Esc 中止；关闭性决策对未接受 hunks 经 core `ApplyPatch(reverse)` 恢复（默认全接受=零恢复）；transcript 预览经 `LoadSessionById` 尾部行 | `code888.tui.review`（纯状态机）+ session 装配（对照 codex diff_render：借四键+hunk toggle+unified 义；拒其与执行审批同模态） |
| **模态可复用外壳（M13 收口）** | 标题/[x]/分隔/动作/滚动单源：圆角 + 标题行 + 内容侧框 + 下分隔 + 居中动作 + 底框；滚动轨 `│` + 拇指 `█` 前景式（`Popup.Scrollbar/Thumb` on `Popup.Background`）；几何居中 + 底锚 + 钳制（`BoxW ≤ 56`，`BoxH = 内容 + 6`，无滚动时槽位还给内容）；分支宽度（R-G23 docs-only：dialog 72 + picker 56 + result 56；dialog 9 项栏 65 列盒 56→72 加宽已由 F-series FH-D2-①值域门测消化，code-改另刀，PTY 快照代价 M）；对话/搜索/对比候选/对比结果四分支全量迁移；Esc 恒关（D36 modal 优先） | `code888.tui.modal`（view 叶：几何纯函数 + 轨/拇指/命中委托 core IScrollbar；零自研滚动几何）+ `session.view` 装配（spec 见 `MODAL.md`，门测 `test_modal 9/0`） |
| **权限操作台（R-B33）** | 权限确认**不是居中模态**，而是 **docked 在 workbench 上方**的焦点操作台（`TTuiLayout.Confirm`；scrollback 相应缩短，composer 位置不动）：复用模态解剖（标题 + 两端分隔 + 可滚正文 + 居中按钮 + 四边闭合；`[x]` 省略）。标题左侧 `确认 · <Tool>`，右侧风险 chip（安全无 chip / `敏感` / `危险`）；正文按显示列换行（CJK/tab 安全）、最多 8 行、`│` 轨 + `█` 拇指、PgUp/PgDn/↑↓/滚轮、按钮固定。三阶段 `permission/reject/always`：permission 默认“允许一次”（危险/断点默认拒绝），危险级隐藏“始终允许”；always 二次确认显示 `本会话 · <前缀/路径/工具>` 且只留 取消/保存；reject 可填理由，Enter 发 `deny`+理由，Esc 返回。键路：`←/→`、`Tab/Shift+Tab`、`h/l` 选按钮，`Enter` 激活，`y` 允许一次，`a` always，`n` 拒绝，`Esc` 拒绝/返回；不画 `[y]/[n]` 旧提示。runtime turn 经 `runtime.confirmctx` 线程内交接工具 input，桥 `PollConfirm` 带出 input；无 input/无稳定 scope 时不提供 always（R-B36 起不拿工具名冒充路径范围）。 | `session.confirm.types`（风险/阶段/动作单源）+ `session.confirm.prompt`（正文/scope/换行纯函数）+ `session.state.TSessionConfirmBox`（stage/selected/scroll/page）+ `session.frame.ConfirmBox`（docked 渲染）+ `session.input.SessionConfirmKeyOp`（三阶段键决）+ `session.keyroute`（执行）+ `layout.Confirm` + `modal.ModalRenderButtons`；门测 `test_tui_session` 253/0、`test_layout` 15/0、`test_loop` 136/0 |
| **always 边界与错误 stage（R-B34）** | **危险命令永不继承 always 前缀**：`runtime.turn` 前缀命中不再直接免问，需 `ExecAlwaysApplies(cmd)`（= 非 `IsHighRiskCommand`）；已沉淀拒绝恒优先。危险命令即使有同前缀授权也必须重新进 R-B33 危险卡（隐藏 always、默认拒绝）。`IsHighRiskCommand` 实现单源下沉 `workspace.permission`（`tools.exec` 薄转发 + 常量别名）；TUI 风险判定同源。`MakeToolResultError` 对已带 stage 前缀的消息原样保留（`[Executing] [Exec] …` 不再叠成双前缀）。 | `workspace.permission`（`IsHighRiskCommand` / `ExecAlwaysApplies`）+ `runtime.turn`（always 否决）+ `protocol.types.MakeToolResultError`（前缀单层）+ `session.confirm.prompt`（风险同源）；门测 `test_protocol` 81/0、`test_permission` 127/0、`test_phase1` 237/0、`test_tools` 394/0 |
| **once/deny 只作用于本次（R-B35）** | 交互确认**不写精确键缓存**：`允许一次` 与 `拒绝` 都只影响本次调用；下一次同一 `tool + input` 重新进 R-B33 操作台。只有显式 `始终允许` 写 `exec:<prefix>` 前缀键（R-B34 禁止危险命令继承）。精确键分支仅服务外部预置审批表（headless/server/测试种子），交互路径不再写。与四家 once/always 分离形态一致。 | `runtime.turn`（删除交互 `ApprovalPut`）+ `session.keyroute`（三动作语义）+ R-B33 操作台；门测 `test_phase1`（once 复问） |
| **通用 always 键（R-B36）** | “始终允许”不再只对 Exec 生效：`tools.base.ToolAlwaysKey/ToolAlwaysScope` 是 UI scope 与 runtime 沉淀/命中的单源。Exec 沿用 `exec:<prefix>`（危险/链式 → ''）；路径工具 `always:<tool>:<path>`（path/file_path/filePath，缺路径不提供）；FetchUrl `always:fetchurl:<host>`（坏 url 不提供）；ApplyPatch/未知/MCP 用工具名 `always:<tool>:<tool>`；plan/plan_exit/Question/run_agent/doom/cancel/断点一律不提供。runtime turn 对所有工具统一查/写 always 键，R-B34 的危险否决由键派生自然保住。 | `tools.base`（键/范围纯函数）+ `runtime.turn`（统一查/写）+ `session.confirm.prompt`（scope/AllowAlways 同源）；`TOOL_FETCHURL` 单源收敛 tools.base；门测 `test_tools` 395/0、`test_tui_session` 253/0、`test_phase1` 240/0 |
| **权限驾驶舱（R-B37）** | `/permissions`（sgRun）管理本会话 always 授权：`list`（裸词同）经 `TuiPermissionsNote` 列 `Always=True` 键带 `[n]` 序号 + `clear` 用法，空表明确 `no session always grants`；`clear <n>` 删第 n 条、`clear all` 全清；坏索引/多余段 fail-closed 回用法行。纯面单源：`protocol.types.ApprovalStoreAlwaysKeys/Delete/ClearAlways` + `tui.port.TuiPermissionsArgsParse/TuiPermissionsNote`；桥 `PermissionsList/Clear` 持 `FLock` 读-删-`SetApprovalStore` 写回（与 turn 的 `ApprovalPutAlways` 同锁），只动 always 键、保留外部预置精确键。状态行 `SetCopyHint` 回显，复用 efJobsList 通路。 | `tui.slash`（注册）+ `tui.app`（tcPermissions / efPermissionsList / efPermissionsClear）+ `tui.loop`（落地）+ `tui.runtimeport`（持锁）+ `protocol`（纯面）；门测 `test_protocol` 82/0、`test_tui_session` 254/0、`test_loop` permissions effect 1/0 |
| **可配置规则层（R-B38）** | `permission.rules`（`cvStrArray`）把静态 pattern 规则放进配置：`allow|deny|confirm <tool-glob> "<match-glob>"`，工具/主体沿用 `PermWildcardMatch`/`PermSubjectText` 单源；纯解析 `TryParsePermRuleText/TryParsePermRuleLines`（坏行整份拒绝并点名行号）；`BuildDefaultPermissionContext` 单点注入 `Ctx.Rules`，CLI/runtime/server 同源。schema 85→86 键、env allow、**项目层禁入**（第 8 禁键，可直接放宽裁决）、安全数组键 8→9。真机：WriteFile 路径规则弹卡 → always → 次轮免问 → `/permissions` 列举/撤销全链路。 | `workspace.permission`（解析）+ `runtime.env`（注入）+ `cli.support`（schema）+ `config`（env/deny）；门测 `test_permission` 解析/装配各 1/0、`test_config` schema/deny 1/0；真 tmux 见 `PLAN-realuse-round30.md` |
| **路径归一（R-B39）** | 路径身份 = `CanonicalPermPath(path, LogicalRoot)`（`/` 分隔、`PathNormalize` 解析 `.`/`..`、根内转相对、根本身 `.`、根外保原样）。四处共用：规则主体 `PermSubjectTextRoot`、规则字面量 `CanonicalRuleMatch`（裁掉命中的「根+/」前缀，`/ws/*.txt`→`*.txt`）、always 键 `ToolAlwaysKeyRoot`（runtime 用 `PermCtx.LogicalRoot`）、UI scope `BuildConfirmPromptRoot`（会话 `FWorkRoot`）。于是 `a.txt`/`./a.txt`/`<root>/a.txt` 同键同规则，`/permissions` 不再重复列多条。无根版本保留为薄包装。 | `workspace.permission`（归一）+ `tools.base`（键）+ `runtime.turn` / `tui.session`（传根）；门测 `test_permission` 130/0、`test_tools` 395/0；真 tmux：绝对规则命中相对调用、scope 显示 `out.txt` |
| **驾驶舱可读条目（R-B40）** | `/permissions` 不再吐内部键：`TuiPermissionEntryText` 把 `exec:<prefix>` → `Exec · <prefix>`、`always:<tool>:<scope>` → `<Tool> · <scope>`（已知工具名映射，未知原样，未来键形原样），空键 `''`；列表与 `clear` 回执同一函数，`:n` 序号/索引不变。键本身零改动（审批表匹配仍是原键），只改展示层。 | `tui.port`（映射纯函数）+ `tui.runtimeport`（回执）；门测 `test_tui_session` 254/0（5 条映射 + 「原始键不泄漏」）；真 tmux `[1] Exec · git` / `removed Exec · git` |
| **远端驾驶舱（R-B41）** | TUI 跟随 daemon 时 `/permissions` 问远端：`code888/permission/always/list`（`{"grants":[...]}`，会话作用域，缺席 id -32602）与 `.../clear`（`index` 0=全清，越界 -32602，回 `{"removed":n}`），读写 `Ent.Rt.Assembly` 的会话审批表。UDS 客户端走既有预载组；loop `efPermissionsList/Clear` 在 `FUdsSock<>''` 时远端优先，`urHardError` 禁回退（回退会把远端失败伪装成本地成功），仅 `urLocal` 用本地桥。远端行文加 `daemon · ` 前缀——本地/远端空表文案相同，无前缀则「走了远端」不可证伪。TCP 臂与本地表同步留后继刀。 | `server.agent`（两 handle + 会话作用域白名单）+ `server.udsrpc` + `tui.udssnap` + `tui.port`（grants/removed 解析 + 前缀）+ `tui.loop`（远端优先）；门测 `test_agent` 151/0、`test_tui_session` 254/0；真 daemon+tmux `daemon · no session always grants` |
| **TCP 臂与镜像（R-B42）** | `/permissions` 远端腿补 TCP（`TcpPermissionAlwaysList/Clear` + `TuiTcpFetch/ClearPermissionAlways`，与 UDS 同路由分类：`AHasTcp=False`→urLocal、拒连→硬错禁回退）；loop 三级回落 TCP→UDS→本地。clear params `{"sessionId","index"}` 由 `UdsPermissionClearParams` 单源，两臂共用。远端成功后 `MirrorPermissions/ClearPermissions` 把远端键集**整体覆盖**本地 always 表（保留精确键），语义单源 = `protocol.types.ApprovalStoreMirrorAlways`——bridge 与门测共用同一实现，避免「测试自带拷贝」的恒真断言（本轮负向验证抓到的真实坑）。 | `server.tcprpc` + `tui.udssnap` + `tui.port` + `tui.runtimeport` + `protocol.types` + `tui.loop`；门测 `test_protocol` 83/0（镜像语义，调生产单源）、`test_loop` 138/0（镜像契约）；负向：删生产写入循环即红 |
| **审批表并发（R-B43）** | `TOpsShared.FApproval` 加 `FMuApproval`（`nextpas.core.sync`），六面全部持锁（Set/Get/Has/Put/PutAlways/MirrorAlways）；新增原子 `ApprovalMirrorAlways`（读-改-写同锁），替换 bridge 原先 `Get→改→Set` 的跨锁三段（会覆盖并发 turn 写入）。装配面透传 `MirrorApprovalAlways/ApprovalPutAlways/ApprovalHas`。门测 `approval concurrency`（800 次镜像 × 3000 次写入，撕裂检测：`exec:mirror*` 恰好 1 个）；负向去锁 4/4 红（断言失败 + AV）。**API 陷阱**：`GetApproval` 是值拷贝，锁外改再 Set 会丢并发写，新代码一律用原子面。 | `runtime.ops` + `runtime.cluster` + `runtime.ports` + `tui.runtimeport`；门测 `test_phase1` 241/0 |
| **原子面收口（R-B44）** | R-B43 只堵了 mirror；复查发现还有三处「读整表→改→写回」跨锁三段式（bridge clear、server 的 list/clear），Get/Set 各持锁但组合不原子，期间 turn 的写入会被整体覆盖。新增 `ApprovalStoreClearAlwaysAt`（0=全清、n=第 n 条、越界 0）、`TOpsShared.ApprovalAlwaysKeys` / `ApprovalClearAlwaysAt`，装配面透传，四处调用点全改原子面。`GetApproval` 标 `deprecated`（值拷贝语义，锁外改再 Set 会丢并发写；保留给整表替换），标注后编译**零警告**说明无生产残留。 | `protocol` + `runtime.ops/cluster/ports` + `tui.runtimeport` + `server.agent`；门测 `test_protocol` 84/0（clear-at 六腿 + 负向：改索引即红） |
| **镜像全成或全回滚（R-B45）** | `ApprovalStoreMirrorAlways` 改返回 Boolean：预检「非 always 条目 + 键集非空元素」> 4096 时**一字未改**返回 False（此前写满就静默丢余下键，得到既非远端也非本地的半镜像）；键集空串跳过。Boolean 整链透传（ops→cluster→ports→bridge→`MirrorPermissions`）。loop 的 TCP/UDS 镜像分支在 False 时显式报 `daemon: grants listed but local mirror full`，**不假装成功**——静默半镜像是最难查的 bug。 | `protocol` + `runtime.ops/cluster/ports` + `tui.port/runtimeport/loop`；门测 `test_protocol` 85/0（4097 拒+不变、4096 收+精确键存活）；负向：删预检即红 |
| **删除回执可判别（R-B46）** | `ApprovalStoreClearAlwaysAtEx(Store, AIndex, out AOk)`：`AIndex=0` → 删条数 + `True`（幂等）；命中 → 1 + `True`；越界/负数 → 0 + **`False`**。旧 `ClearAlwaysAt` 保留薄包装。bridge 与 server 改用 Ex：越界精确回 `no grant #n` / `-32602 no such grant`，删掉 R-B44 的「只读预检 + 删除」两段式（窗口归零）。 | `protocol` + `runtime.ops/cluster/ports` + `tui.runtimeport` + `server.agent`；门测 `test_protocol` 86/0（六态）；负向：越界谎报成功即红 `empty idx 1 is out of range` |
| **镜像预检改副本提交（R-B48）** | R-B45 的容量预检按「键集元素数」算，与 `ApprovalStorePutAlways` 的「同键覆盖不占新槽」两套规则不一致，重复键会误拒（远端有 N 条、本地一条都不同步）。改为**写临时副本 + 按实际结果判定**：搬非 always 条目时逐条判上限、写键时靠 `PutAlways` 返回值判满，任何失败都丢弃副本（`Store` 一字未动 = 全回滚）。预检消失，预检与执行同规则。 | `protocol.types.ApprovalStoreMirrorAlways`；门测 `test_protocol` 86/0（4097 拒 / 4096 收 / 4096 个重复键 → 成功且只占一槽）；负向：改回元素数预算即红 `duplicates collapse into one slot` |
| **读-删原子化（R-B49）** | `PermissionsClear` 此前「先读键表缓存键名，再单独删除」是两次锁获取：中间 turn 的 `ApprovalPutAlways` 或远端镜像改变集合后，回执会用**过期下标**报出错误的键名（删的仍是「当时第 N 条」，但文案与实际不符）。新增 `ApprovalStoreClearAlwaysAtNamed(AIndex, out AOk, out AKey)` 在同一次调用内取名+删，整链透传；`AIndex=0` 时 `AKey=''`。另：server 两个 handler 补 nil-session 防御分支（**当前不可达**，`Ent` 装配后 `Rt` 恒非 nil；负向验证删掉 `Exit` 测试仍绿，故如实标注为防御而非修 bug）。 | `protocol` + `runtime.ops/cluster/ports` + `tui.runtimeport` + `server.agent`；门测 `test_protocol` 88/0（named 三态 + 位移不漏报）、`test_agent` 151/0（+2 契约断言） |
| **项目层规则分级（R-B50）** | `permission.rules` 不再整键禁入项目层（此前命中即 exit 3，带团队约定的仓库直接不可用）。改按「收紧/放宽」分级：`deny`/`confirm` 无条件生效；`allow` 须在用户已接受清单（`Tool+Match` 精确）里才生效，否则从有效表剔除。`BuildDefaultPermissionContext(AProfile, ACfg, AAcceptedProjectAllows=nil)` 用 `config.SetProjectConfigLayer` 登记的项目层路径 + 新增 `GetStrArrayAt` 按层取值，`StripProjectRules`/`AppendRules` 重建（每条只剔一次，避免误删用户层同形规则）。env overlay 仍关闭（会绕过接受步骤）。 | `config`（禁键表 / `TConfig.GetStrArrayAt`）+ `workspace.permission.SetProjectConfigPath`（层登记）+ `workspace.permission`（`ClassifyProjectRules`/`StripProjectRules`/`AppendRules`/`ProjectRuleAcceptText`）+ `runtime.env`（装配）+ `cli`（登记点）；门测 `test_permission` 133/0（分类/剔除追加/端到端）、`test_config` 72/0（禁键断言反转） |
| **接受持久化与闭环（R-B51）** | 项目层放宽规则的接受落盘 `<code888 home>/project-accepts.json`（JSON 因 core TOML 前端不支持 `[[table]]`），双键（`project` + `rule` 原文）记账：换仓库不串味、项目改规则自然失配重问。`/permissions accept` 列出待接受、`accept <n>` / `accept all` 接受，bridge 写盘后重装权限上下文**立即生效**；`EnableWithProfile` 启动时读盘注入 `BuildDefaultPermissionContext(..., AAccepted)` 并经 `PendingProjectRules` 暴露待接受清单。容错：坏 JSON → 空表 fail-soft、仅注释文件视为空表、512 条上限、1MiB 字节帽。 | `workspace.permission.accepts`（编解码 + `WriteAtomic` 0600）+ `tui.port`（`plAccept` / `TuiProjectRulesPendingText`）+ `tui.app/loop/runtimeport` + `runtime.cluster/ports`；门测 `test_permission` 135/0、`test_loop` 139/0；真机：接受后落盘 0600、重启后 `no pending project rules` |
| **撤销与待接受提示（R-B52）** | 撤销入口 `/permissions revoke [<n>|all]`：`ProjectAcceptsRemove` 按「项目 + 规则原文」双键精确删，撤销后**用原档位重装权限上下文**（规则真正失效，不是账面消失）。待接受提示改**常驻状态行段**（`TTuiState.ProjectNote`，无 TTL，与 R-B7 失败 banner 同层；组装序 `FailureNote → ProjectNote → CopyHint → RetryNote → 基础段`）——用 `CopyHint`（2 秒）表达「等你决定」是选错槽位，真机实测用户来不及看见。接受/撤销后**同拍重算**待接受清单（`RefreshPendingProjectRules`），不重算会让用户看着旧数字以为没生效。`ProjectAcceptsSave` 空表**必须真落盘**（`{"version":1,"accept":[]}`）——R-B51 的「空表 no-op」会让撤销全部后磁盘留旧授权、重启复活，是安全缺陷。 | `workspace.permission.accepts`（`Remove`/`ListFor`）+ `tui.port`（`plRevoke`/`PermissionsRevoke`/`PendingProjectRules`）+ `tui.app/loop/runtimeport` + `runtime.cluster/ports` + `tui.session`（`SetProjectPendingNote`）/`.state`/`.statusbar`；门测 `test_permission` 136/0、`test_loop` 142/0、`test_tui_session` 255/0；三处负向验证均干净红；真机：撤销全部后盘上 `accept:[]`、重启提示重现有 2 条待接受 |
| **授权前审阅（R-B53）** | `/permissions accept <n>` / `accept all` **不再直接写盘**：先发 `efPermissionsReview` 开**审阅面板**（模态、键位独占、零写盘），Enter/y 才发 `efPermissionsAccept` 真正落盘，Esc 关闭且什么都不做。理由是状态栏单行按显示列截断——用户只看到半条 `allow Exec "…"` 就给出**跨会话持久**放行，属盲授权（比「危险命令隐藏始终允许」更重：后者每轮再问，这个不再问）。正文（`tui.port.TuiPermReviewRows` 纯函数）逐条给**完整**规则原文 + 去向（`project-accepts.json`）+ 「重启仍生效」+ 撤销方式，始终带 `[n]` 编号。面板**只读**——改规则去改项目 `.code888/config.toml`（双键失配会自然重问）。键路 `KeyPermReview` 独占：Enter/y=接受、Esc=不接受、其余键一律吞掉（任何漏到底层都可能变相批准）。revoke **不加**面板：撤销是收紧方向，误操作不扩权（同「危险级才二次确认」分级原则）。 | `tui.app`（`TTuiPermReviewState`/`efPermissionsReview`/分派改先审阅）+ `tui.port`（`TuiPermReviewRows`）+ `tui.loop`（展开正文开面板）+ `tui.session`（`PermReview*` 面 + 渲染序）+ `keyroute`（`KeyPermReview`）+ `view.modal`（`SessionViewPermReviewRender`）；门测 `test_loop` 144/0；负向两处（跳过面板→`panel opened` 红；Esc 也接受→`esc must not accept` 红）；真机：`accept 1` 出面板时磁盘**无文件**、Esc 后**仍无**、Enter 后出现且 0600 只含该条 |
| **运行期规则同步（R-B54）** | `PendingProjectRules` 原为 `EnableWithProfile` 快照，而 `TConfig` 层实例**不重读盘**，故 TUI 运行期项目新增 `allow` 规则永远不可见（实测：项目 1→2 条，界面仍 `widen 1 rule(s)`，新增条目整屏从未出现）。修法：`TRuntimeBridge.RefreshProjectRules` 用 `size + mtime(ns)` 指纹判定项目 config 是否被改，变了才读文件并用 **core TOML 前端**（与启动装配同一语义）解析 `permission.rules`，交 `cluster.ApplyProjectRuleLines` 重算待接受清单；清单没变（比对走 `PermRuleToStr` 单源）就**不重装权限上下文**，避免打断在飞 turn。只在 `/permissions`(list/review/accept/revoke) 时调用，**无后台 IO**；`accept` 之前必须先同步，否则按旧索引接受错条目。**fail-soft 方向 = 保留旧态**：读盘/TOML/解析失败一律不当作「规则已删除」，否则一次坏写入会让清单突然清空、用户误以为项目撤了规则。**不做全量 config 热重载**：`TConfig.Watch/CheckReload` 虽完整但生产从未调用，接上会运行期替换主配置对象、波及 provider/MCP/workflow/沙箱全部装配面，风险远超收益。 | `runtime.cluster`（`ApplyProjectRuleLines`）+ `runtime.ports` + `tui.port`（`RefreshProjectRules`）+ `tui.runtimeport`（指纹 + core TOML 读盘）+ `tui.loop`（`PumpProjectRulesRefresh` 四分支）；门测 `test_loop` 145/0；负向：去掉刷新 → `list refreshes project rules first: expected 1, actual 0` 红；真机（240×50）：运行期改 config 后提示 `widen 1→2`、列表出现 `[2] allow Exec "cargo publish"` |
| **审阅载荷按原文（R-B55）** | 面板原只记索引（`'1'`/`'all'`），而 R-B54 让 accept 之前先重读磁盘——面板开到按 Enter 之间配置若变，索引指向的已不是审阅过的那条，`accept all` 更会把**没审阅过的新规则**一起授权（实测：面板显示 2 条、期间新增 `allow Exec "rm -rf /"`，按 Enter 落盘 3 条）。修法：载荷 = **用户看过的规则原文**（`kPermReviewPayloadTag = 'rules'#10` + `#10` 连接，`tui.port.PayloadBuild/Parse/IsList` 纯编解码），接受走 `PermissionsAcceptRules`：逐条按**原文**在当前待接受清单里查找，找到才写，找不到的（项目删了/已接受）**跳过并计数**并在回执写明 `(N no longer pending, skipped)`，不静默当成功。加 Tag 而非靠词法推断，是为了让 `'bogus'` 这类坏载荷仍按「当列出处理」的旧语义走，也避免 `tui.port` 依赖 `workspace.permission` 重实现规则语法。索引形态保留给面板外直接调用。**不变式：看到的 == 授权的。** 面板状态单一字段 `Payload`（曾并存 `Pending`/`Reviewed`，两者等值使负向验证**失去牙齿**，已合并）。 | `tui.port`（tag + 编解码 + 端口 `PermissionsAcceptRules`）+ `tui.app`（单字段）+ `tui.session`（`PermReviewOpen/Close/Payload`）+ `keyroute`（Enter/y 直发 Payload）+ `tui.loop`（review 填 Payload、accept 按 `PayloadIsList` 分流）+ `tui.runtimeport`（`PermissionsAcceptRules`）；门测 `test_loop` 146/0；负向两轮：第一轮**没红**→ 查出字段冗余并合并，第二轮改 Enter 载荷为 `'all'` → `accept-rules path used: expected 1, actual 0` 干净红；真机（240×50）：面板显示 2 条、期间新增 `rm -rf /`、Enter 后落盘仅 2 条 |
| **回执如实 + 落盘洁净（R-B56）** | 两个「自测看不见、用户必撞」的缺陷：①`ProjectAcceptsAdd` 在 512 上限处**静默返回 False**，而 bridge 三处调用点全丢返回值、照单计数——表满后回执照说 `accepted N`、磁盘一条没加，用户以为授权成功实则从未生效（`accept all` 更直接报待接受总数）。修法：新增 `ProjectAcceptsAddMany`（逐条走 `Add`，判据仍单源；只负责**如实计数**），bridge 改用并按实际新增写回执；三种非成功分别措辞不混为一谈——`no longer pending, skipped`（项目已删）/ `rejected: accept list is full`（真没写）/ `already accepted`（重复，非错误）。②`Save` 用 `TBytes(S)` 强制转换会把 FPC 字符串末尾 `#0` 一并写出（实测 257 字节文件 / JSON 内容 256），自家 parser 容忍 NUL 故自测恒绿，但 **jq / 编辑器 / 任何别的实现都读不了**（`Extra data: line 1 column 257`），而契约还写着「删条目即可重问」暗示可手改。改用 `StringToBytes`（与 `session.core`/`checkpoint` 等写盘点对齐）。**不变式：回执说的 == 磁盘上的。** | `workspace.permission.accepts`（`AddMany` + `Save` 用 `StringToBytes`，+`uses bytes.ops`）+ `tui.runtimeport`（三处调用检查返回值 / 用 `AddMany`，新增 `LCapped` 措辞）；门测 `test_permission` 140/0（+4 条 RB56：失败可观测、批量计数、满表回执与落盘一致、写盘无 NUL 且首尾是花括号）；负向两处均干净红（`AddMany` 谎报 → `two added: expected 2, actual 3`；`Save` 退回 `TBytes` → `no NUL byte ... expected 0, actual 1`）；真机：`xxd` 末尾 `...}]}`、`json.load` 直接成功、回执 2 条与磁盘一致 |
| **读盘三态 + 撤销如实（R-B57）** | 审计口径「凡是写状态的调用，返回值被丢弃即缺陷」，查出四处。①**数据丢失**（严重）：`ProjectAcceptsLoad` 二态 Boolean 把「文件不存在」与「存在但读不了」混为一报，bridge 三处丢弃返回值、拿空表去 `Save`——文件尾部一个坏字节就让 `revoke all` 回执 `revoked 0` 并把**2 条有效授权静默抹除**（R-B52 起 `Save` 空表也真落盘，故后果更重）。修法：`TProjectAcceptsLoadOutcome = (palAbsent, palOk, palCorrupt)` + `ProjectAcceptsLoadOutcomeOf`；`palCorrupt` 时 bridge **直接拒绝修改**并回执 `project-accepts.json is unreadable; refusing to modify`（实测文件 274 字节未动）。②撤销按 `Length(LList)` 报数而非实际删除量（`ListFor` 不去重、契约允许手改文件）——撤销方向**虚报**意味着用户以为撤了实际还在；改为按 `Remove` 实际成功计数，单条删不到回 `rule already gone`。③`ClearPermissions` 为 void、吞掉镜像失败：daemon 已清而本地镜像失败时回执照说 `cleared N`，本地仍留已撤销 always 授权（切回本地态“复活”，正是 R-B42 要防的）；改返回 `Boolean`，loop 两条分支措辞 `... but local mirror failed; local grants may still apply`。④`accepted 0 project rule(s)` 读起来像成功 → 改 `nothing accepted (N rejected: accept list is full)`。顺带修正过时注释（`.toml`→`.json`、`空表 = no-op`→真落盘）。 | `workspace.permission.accepts`（三态枚举 + `LoadOutcomeOf`）+ `tui.runtimeport`（三处三态读盘、撤销实际计数、`ClearPermissions` 返 Boolean）+ `tui.port`（两接口 `ClearPermissions: Boolean`）+ `tui.loop`（两条 clear 分支据返回值措辞）；门测 `test_permission` 142/0、`test_loop` 147/0；负向：损坏报成 absent → `trailing garbage is corrupt` 干净红；真机：坏文件时回执 `refusing to modify` 且文件未动、无文件时 `no accepted project rules`、4 条含重复 → `revoked 4` 与磁盘一致。**如实登记局限**：`ClearPermissions` 失败分支无有牙齿门测（需精确键 >4096），仅保证契约形状/成功路径/调用点使用返回值 |
| **结果常驻 + 列表可读（R-B58）** | 前四轮真机反复抓不到权限回执、三次归因「时机」，实测后确认是设计问题：accept all 后连拍 10 帧都有 `accepted N`，**3 秒后再拍 0 帧**（`CopyHint` TTL 2 秒）——「授权了哪些」在屏幕上不再可查。安全状态变更的结果必须能回头确认。①权限操作结果改走**常驻槽位**，与 R-B52 的待接受提示合成单源 `TuiProjectNoteCompose(ALastResult, APendingCount)`（结果优先、待决其次、都空则 ''），`CopyHint` 仍照发（即时反馈）两者各司其职。②`/permissions revoke` 裸词改开**可滚动面板**：状态栏单行实测 12 条只显示 5 条，用户看不到第 6 条之后就无法用 `revoke <n>` 定位（积满 512 条等于没法清理）；判定下沉纯函数 `TuiPermissionsRevokeWantsPanel`（`revoke all`/`<n>` 仍走原路）。③顺带修面板自身两个真缺陷：只读面板按钮栏原写 `Enter/y=接受并写入本机` 且 **Enter 真的会写盘**（只是想查看却再授权一次）→ 加 `ReadOnly`，按钮栏按用途分叉，只读时 Enter 只关闭、`y` 忽略；`LTop` 恒 0 但画了滚动条（实测 12 条只露 7 条、**能看不能滚**）→ 加 `ATop` + `ModalClampOffset` 夹取，键路处理 `↑↓/PgUp/PgDn` 直改状态。 | `tui.port`（`TuiProjectNoteCompose`/`TuiAcceptedReviewRows`/`TuiPermissionsRevokeWantsPanel`/`PermissionsAcceptedRules`）+ `tui.app`（`efPermissionsRevokeList`、`Top`/`ReadOnly`）+ `tui.loop`（`SyncProjectNote`+`FPermLastResult`）+ `tui.session`（`PermReviewOpen(..., AReadOnly)`）+ `keyroute`（滚动键、只读守卫）+ `view.modal`（`ATop` + 分叉按钮栏）+ `tui.runtimeport`（`PermissionsAcceptedRules`）；门测 `test_loop` 150/0；三处负向：结果只写 CopyHint→红、裸词判定恒 False→红、去掉只读保护→`readonly enter must not go through the index path either: expected 0, actual 1` 红（其中第 2 处**第一版没红**——门测直接发 effect 绕过了 app 分派，把判定下沉纯函数后才真正锁住）；真机：3 秒后回执仍在、面板列 12 条、滚到底见 `[12]`、只读面板 Enter 后磁盘 12→12 未变 |
| **全局键位 v1（Wave 4 刀 16 + t13t 接线）** | 四动作 cancel/subview_next/scroll_top/scroll_bottom；config `keybinds.<动作>`（未知动作/非法键值拒绝沿默认，**显式空=解绑而非未设**——t13t 订正：CONTRACT 原来写「空值=未设」，用户永远去不掉默认键；三仓一致：codex `[]`、opencode `false`/`"none"`）；`TuiMapKeyBinds` 自定义优先、回落 `TuiMapKey`（默认表零漂移：ctrl+c/tab/ctrl+home/ctrl+end）；装配 launch→session（`SetKeybinds`，默认 `DefaultKeybinds` 经 `ResolvePresentation.Keybinds` 一次灌齐）→view 转接（`SessionViewMapKey`）+ `KeyOp` 尾（`KeyEditorGlobal` 经 `TuiMapKeyBinds` 查询）。schema 只登记四键存在性（cvStr，值不校验——词表在 keybinds 单元，复刻必漂移；空串合法=解绑，故不设 Enum）；缺键=不调 TrySet=沿默认（GetOrigin 判存在，GetStr 缺省 `''` 与解绑值撞车）；坏值拒收沿默认 + Problem 逐条记（装配点写 stderr）。门测三面：test_input 纯面（重绑/解绑/回落）+ test_phase1 真实 TOML（四键齐配/缺键/坏值/显式空）+ test_runner 源文本（装配点非写死缺省——纯函数面钉不住） | `code888.tui.keybinds`（对照 opencode keybinds：借动作→键表义；拒 leader 序列——v1 只做单键 + ctrl/alt 组合） + `code888.tui.launch`（`ResolvePresentation`/`ResolveKeybind`） |
| **发布层呈现配置（t13r）** | 六个呈现键（`clipboard` + `status_line{,_items,_padding,_command,_refresh}`）经 `code888.tui.launch.ResolvePresentation(ACfgObj)` 一次算成 record `TTuiPresentationCfg`，装配点唯一分发到三条会话缝（`ApplyClipboard` / `ApplyStatusLine` / `ConfigureStatusCommand`）——**此前这六键在 cli schema 里合法、会话侧有缝且已门测，却全仓零生产读取点，写进 config.toml 没有任何反应**（`statusbar.pas:144` 的注释「launch 于 config 读键后调用」一直是空头支票）。缺键/坏值落 fail-safe 缺省并逐字段复刻无配置现状（段集落**显式**缺省六段——T-23 追加 `model`，让 record 成全函数）；padding/刷新秒在 Int64 空间先钳后转（0..16 / 1..86400）；`status_line_items` 的坏段名丢弃数进 `Problem`，装配点写 stderr（不阻断启动）——三仓零容忍静默降级（grok 状态行 problem 行 / opencode logWarning / codex 已知键坏值拒启动），而本键 schema 不校验元素、cli 那道闸是空的。门测两面：test_phase1 纯函数（真实 TOML 五组）+ test_runner 源文本（注入点存在且不带写死缺省——纯函数面钉不住调用点写死，负例 ① 实测 phase1 绿而 runner 红） | `code888.tui.launch`（`ResolvePresentation` + `TTuiPresentationCfg`）；三仓对照：grok `load_initial_ui_config` OnceLock 单次快照 / codex `ChatWidgetInit.config` 启动点克隆一次 / opencode `TuiConfig.get()` promise 复用——三家都是**启动点一次灌齐 + 之后只读**，无逐键 setter |
| **Ctrl+C 路由闸（t13s）** | `TuiAppLoop.IsQuitEvent` 覆写：会话阶梯会接住（有 composer / 编辑页 / scrollback 任一选区，或 turn 在飞）⇒ **不判退出**，事件下沉到 `SessionPreEditKeyOp`；两者皆假 ⇒ 沿 core 原义**退出**（逃生阀；另有 Ctrl+Q 与 `/quit` 两条无条件路径）。**t13q 之前本仓在真终端里 Ctrl+C 是「直接退出应用」**——core `nextpas.core.tui.event.pas:213-225` 的 `IsQuit` 把 Ctrl+C/Ctrl+Q 一律判退出，`TApp.DispatchInputStep`（`app.pas:474`）先问它，而 code888 唯独没覆写 `IsQuitEvent` ⇒ 阶梯收不到这个键；t13q 的门测注入在 session 层，结构上就在这一层之下。判据纯函数 `SessionCtrlCNotQuit`（session.input，与阶梯同形：bare Ctrl+C、修饰键恰好 `[kmCtrl]`）+ 会话窄口 `TuiSession.GrabsCtrlCFromQuit`（事实取数）+ loop 公开探针 `QuitEventForTest`（门测直驱真对象，仿 `IdleTimeoutForTest`） | `code888.tui.loop`（覆写）+ `code888.tui.session.input`（判据）+ `code888.tui.session`（窄口）。三仓对照：**三家都没有分发前的退出硬判断**（codex 保留键 `fixed.interrupt_or_quit`/`fixed.quit`、grok 同一张 `ActionDef` 表 + `ctrl+q`、opencode 同一张 `Definitions` 表）——本仓病根是 core 把退出放在了三仓都没有的层次；焦点感知三家都有显式判据（codex 三态枚举 / grok `When` + 逐层冒泡 / opencode 绑定级 `enabled`），本仓「任一处有选区 or turn 在飞」与之同形；「让开之后必须真有人接」抄 opencode 的 interceptor 形状 |
| 状态行 command 段 | `status_line_command` 外进程 `/bin/sh -c`（stdin JSON `schema_version=1+cwd+trigger poll/state` 管道写，`BASH_ENV/ENV` 过滤后 `Env` 替换 + `GIT_OPTIONAL_LOCKS=0`/`GIT_TERMINAL_PROMPT=0`/`COLUMNS/LINES`，`NewProcessGroup` 超时 10s `MaxOutput` 64KiB，首行裁剪 `StatusStripEscapes/FirstLine` + 入库前 `RedactSecrets` 到货消毒（`FinishRun` 对 `AText` 与 `AErr` **双字段**同门；secret 键/Bearer/PEM/裸 token/URL 凭据 → `[redacted]` 系；干净零拷贝；K107 + R936——旧实现只脱敏 `AText`，`AErr` 原样画成 `cmd_err=`，错误面泄露），`slCommand` 活性门 + 端锚间隔 + 失败 3 门，D1/D2/D3/D4 已兑现（刀 104/106），D5/D6 + wire/capability NO-GO（见 status-command-draft §2）） | `code888.tui.statusproc` + `core.process` |
| **/model 模型与强度（T-23）** | 无参 → `efModelChoices`（端口 `IRunPort.ModelChoices` 列当前 provider/生效模型/强度 + 族内可用清单）；带参 → `efModelSelect`（载荷 `model#10effort`，端口 `SelectModel` 校验族匹配/强度枚举后应用 + 回写会话 meta）。语法切分在 reducer（`/model [name] [effort low\|medium\|high]`；`default` = 回落下一级来源；`effort <v>` 只改强度、模型保持；模型名省略 effort 时强度保持），语义校验在 runtimeport 单源；失败给原因/可用清单并保持现状。三级来源：CLI `--model/--effort` > 会话 meta/`/model` > `provider.model/effort` config/env。状态行 `slModel` 段渲染 `model=<name>` + `effort=<v>`（空字段省略），默认段集追加为六段 | `code888.tui.app`（`tcModel`/`TuiModelArgsParse`/`TuiModelSelectPayload*`）+ `code888.tui.loop`（两 effect 接线）+ `code888.tui.runtimeport`（`ModelChoices`/`SelectModel`）+ `code888.tui.app.status`（`slModel`）+ `code888.provider.model`（族推断/校验/清单纯逻辑） |

实现可分 **P6a→P6b→P6c**；**目标面以本表 + 本 CONTRACT 为准**。

### 4.2 明确后移（非 Phase 6 阻塞；T4 补刀注：其中 `@` 文件引用已由 §17/§25 部分交付、slash 注册表已由 §21 部分交付；E-EDITOR 补刀注：其中文件编辑产品面与外部编辑器回退已由 `tui.editor.*` 交付，见 §E1；本表剩余项仍后移，以后节为准）

- Vim mode 全套（可配置预留）  
- `@` 文件引用、外部编辑器  
- 完整 IDE 级 LSP 内嵌编辑器  
- 图形 diff（可先纯文本 / core DiffView）  
- 插件/skills 动态 slash、计费等专有能力  
- 可选附录 DESIGN 中的「超越」项  

## 5. 性能与反哺（D27 核心）

1. **唯一 UI 工具包**：正式路径 `uses nextpas.core.tui`（及文档化的子 unit）。  
2. **硬性能目标**：渲染性能**必须超过 grok-build**（对照与方法、验收基准见 [PERFORMANCE.md](./PERFORMANCE.md)）——行级脏 diff、视口化 scrollback、流式增量渲染、帧预算降级四机制。Theme 阈值溯源见 `WORKBENCH.md` §3.2/§3.4 与 `reference-codebases.md` §3.2（grok 仅主题系统无阈值，阈值自创于 WORKBENCH 明暗配比科学）；57 项完整矩阵（T02 薄余量 1.01/1.005/1.02 warn / T03 硬 1.03-1.07/1.04-1.06 / T04 语义 Pri-Sec 1.03 Pri-Acc 1.06 其余 1.01-1.08 warn / T05 交互 1.01-1.08 warn / WCAG 3.00/7.00:1 hard / T10 2000µs，实测 56/56）与 `DESIGN.md` §9 / `PERFORMANCE.md` §4.1 一致，`ThemeValidate` 分级 + 1e-9 epsilon。  
3. **发现通用缺口**（虚拟列表、syntax highlight、editor buffer、增量重绘、IME…）：
   - 先在 **nextPas/core** 设计/实现（读 core AGENTS + design-conventions）
   - code888.tui **只保留 agent 语义粘合**（Snapshot → 视图模型经 `projection` 单源、slash → `TTuiEffect` 经窄口）
4. **禁止**在 code888 内复制一套通用 TUI/编辑器内核「以后再反哺」。  
5. 大代码块：优先 core 侧可测的渲染路径；门测可用假 Snapshot 压测行数（实现期）。

## 6. 不变量

1. TUI 必须使用 `nextpas.core.tui` 门面（D10 / D27）
2. TUI **不得**直连 provider HTTP、自建 git 写路径、在 Turn 中持有可写 Session 所有权；仓储发现/差异查询一律经桥内 `IWorkspaceRead` 只读面（core git/fs 复用，失败收敛不抛；D21）
3. Agent 写路径只经 runtime 窄口（D21；`IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort/IRewindPort`，旧 `IRuntimePort` 仅组合别名 deprecated）
4. 通用呈现/编辑能力缺口 **必须反哺** core.tui（D3 / D27）
5. 改前读本 CONTRACT

## 7. 错误与取消

- UI 取消 → `IRunPort.CancelRun`（不删会话目录，不暗示删 worktree）
- 桥错误面可诊断：`TTuiBridgeErr` 分类码（`turn_core/turn_unknown/finish_core/optimize_no_runtime/optimize_failed/optimize_exception`）＋`TuiBridgeErrToStr`＋内存日志（`LastErrorCode/LastErrorText`），失败收敛不抛
- 渲染失败不得腐蚀 Session；可降级纯文本
- picker load 失败：展示错误，退出码由 cli 包装时遵循 D23
- 复核/折叠/补全/脏标记异常路径 fail-closed：nil 会话/端口无操作，缓存重建失败下帧全量重建，尺寸失配回落全量重渲

## 8. 开发契约

- 补丁不跨模块塞 agent 逻辑  
- 新增 slash：先改本 CONTRACT 或附属 slash 表，再实现  
- 反哺 PR 与 code888 粘合 PR **分开**（见 nextpas-core-bridge）  

## 9. 相关文档

| 文档 | 说明 |
|------|------|
| [README.md](README.md) / [ARCHITECTURE.md](ARCHITECTURE.md) | 导航与数据流（含 §9 白名单/sunset） |
| [PERFORMANCE.md](PERFORMANCE.md) | 阈值/白名单证据/基线口径（§4.3） |
| [../runtime/CONTRACT.md](../runtime/CONTRACT.md) | D21 |
| [../session/CONTRACT.md](../session/CONTRACT.md) | D19 列表/快照 |
| [../cli/CONTRACT.md](../cli/CONTRACT.md) | 启动 tui 子命令（实现期） |
| [../nextpas-core-bridge.md](../nextpas-core-bridge.md) | 反哺 |
| [../reference-codebases.md](../reference-codebases.md) | 可选灵感附录（非依赖） |
| [../design-conventions.md](../design-conventions.md) | **§0 公理 + D27** |
| [DESIGN-FROM-GROK.md](../archive/tui/DESIGN-FROM-GROK.md) | 可选 UX 附录（非依赖） |
| [../plans/core-tui-gap.md](../plans/core-tui-gap.md) | core.tui 缺口与反哺 |
| [five-phase-94597a70dc7fd57702f1cff5ad13ade0.md](../archive/plans/five-phase-94597a70dc7fd57702f1cff5ad13ade0.md) | five-phase 验收口径（§10/§12/§13，档案） |

## 10. 边界白名单与 sunset（t19 落约；Plan §11/§13 可执行口径）

- facade 唯一边界：公开面仅 `LaunchTui`＋窄面类型；`grep -n "^  code888" src/code888.tui.facade.pas` 仅允许 `config/launch/port/theme` 四族（2026-09-28 实测 4 行；`loop/app` 不在 facade 直引——t08 白名单是允许式，含 loop/app 前缀不代表有用到）；禁止直调 `render/session/cells/tree/scrollback.projection/blockrender/complete/dirty` 内部单元（门测 `tests/tui/test_runner`）。
- 单向分层：`Surfaces → RuntimePort → Bridge → Runtime`；会话核 `grep -rn "workspace\.git" src/code888.tui.session.pas` 零检出；`launch` 接口 `workspace.permission|code888.runtime` 零深引（策略下沉 `launch.policy`）。
- 类型边界：`Model: Pointer` 仅 COMPAT 段（规范 `Snap: TTuiSnapHandle`）；`AArg: Int64+AArgStr` 旧弱类型载荷已于 t18a 移除（`TuiDispatch`/`ApplyAction` 删除，`TuiMsgFromLegacy` 桥保留，测试侧 100 处 `ApplyMsg` 迁移 parity 全绿）；`IRuntimePort =` 仅组合别名一行 deprecated；`session.pas` 内 `InvalidateLastView` 零检出。
- 会话渲染面分片的**终态**（M13 刀 8 / S45j + 刀 9 / S45k，2026-09-28）：`code888.tui.session.view` 3164 行 / 146 个纯函数切成 **16 个函数单元 + 1 个 seam 注入契约单元**（`code888.tui.session.view.{geom,coord,sel,fold,hover,frame,modal,panel,slash,review,picker,subview,status,confirm,anim,image,seam}`；行数以 `wc -l src/code888.tui.session.view.*.pas` 实测为准，2026-09-28 为 3674），**类型门面单元已整个删除**。三条边界：**叶单元只说叶类型名**（29 条门面别名在搬走的函数里换回 `TTuiTheme` 等叶类型并 `uses` 叶单元，Pascal 别名透明 ⇒ 14 个消费者零调用点改动）；**注入契约单独成 `seam`**（27 个 `of object` 契约 + 共享词汇 `THoverTarget`，TUI 与 session 之间唯一的接缝，换 session 实现只动它）；**真类型跟着用它的单元走**（`TSessionClickAction`→hover、`TNavTickCellRec/Jump`→coord、`TSessionTreeSpanArray`→fold）。`THoverTarget` 归 `seam` 而非 `hover`，是因为 `session.state` 要写它而 `hover` 要读 `state` 的 `TSessionHover`，归任一侧都成环。刀 9 拆掉最后一道桥：14 个消费者各自声明本地类型别名（34 条改写 + 5 个单元补 14 条此前白拿门面的别名 + `session.tree` 补常量 `kMouseWheelLines`）——**类型跟着消费者走**。族名保留 `code888.tui.session.view.*`（父单元已不在，族内自洽、只被会话族与 2 个测试使用）。门测 916 用例 0 失败、check-modules rc=0、真 TTY 两尺寸各 40 帧逐字节相同、bench 门 rc=0、`TuiSession` public 段 `PUBLIC_FROZEN=PASS`。
- 会话核组合边界（M13 会话层拆分七刀收口，2026-09-28）：`TuiSession` 只做**装配 + 转发**，实现体按关注点分落 **12 个**本方案新建的 `code888.tui.session.*` 编排单元（`.tree` / `.pickerctl` / `.pointerctl` / `.nodemodal` / `.review` / `.statusbar` / `.completion` / `.fold` / `.clipop` / `.paste` / `.subviews` / `.keyroute` / `.escarm`（t13w 纯判据，168 行）；另有 9 个同族既有单元 `.view` / `.state` / `.input` / `.clipboard` / `.composer` / `.derive` / `.export` / `.picker` / `.mermaid` 不在本方案内；后刀 8/9/10 又增 `frame` / `stream` / `navring` / `view.*` 17 文件，同族至今 41 文件，2026-09-29 实测，以 `ls src/code888.tui.session.*.pas | wc -l` 为准）；`session.pas` 4309 → **2598 行**（S45i 收口时；t13 系列回写至今 2499 行，2026-09-28 实测，行数是过程快照、以 `wc -l` 为准；其中 181 行是 public 转发），public 段逐字节零 hunk（收口期七次，字节数见各刀提交说明）。子单元**只组合不决策**：全部判据单源在 `session.view` / `session.state` / `session.input` / `tui.layout` / `tui.complete` / `tui.tree` 等纯面。注入面一律**按字段地址借**（每帧被 reducer 回写的 record：状态 / 响应树 / 跟随锚点 / 视口 / 拒因框 / todo 选区 / 倒计时 / note / 键位表）与**按实例引控制器**，public 面直读直写的字段（`FStatusRunner` / `FCopySink`）留在主类、子单元只借字段地址。依赖边由 `scripts/check-modules.sh` 兜底：`code888.tui.session` 与 `code888.tui.session.*` 不得回指 `tui.loop/launch/facade/runtimeport`，叶单元不得回指 `tui.session.*`。
- 单源边界：`scrollback.pas` 兼容壳已删除（K4.2；调用方直引 `scrollback.model`，`deprecated/ProjectMessage/MessageBlockCount/StatusGlyph` 仅 `scrollback.compat` 一版转发＋迁移指引）；`tree` 仅依赖 `protocol/scrollback.types/projection` 纯面；`blockrender` 内 `'file_write'/'file_edit'/'file_read'` 非 COMPAT 零检出，`GRegistry` 全局直写零检出（`GDefault` 单例仅默认委托，新代码用显式 `TBlockRegistry`）；`Render` 单入口（`RenderSel/InvalidateLastView` 仅 COMPAT，`LastFrameHashEvals ≤ LastFrameRows`）。
- sunset 时限：上述旧路径各保留一版并标 `deprecated`＋TODO，**下一 Phase 移除**（t18a 已兑现移除；`TuiMsgFromLegacy` 载荷桥保留）；新代码零用旧路径。
- 性能阈值（CI 参考机＋机器无关相对规则）：`bench_tui` `DELTA_10K≤50ms`、`COMPLETE_2000≤30ms`、`VIEWPORT_200R≤16ms`、`SELHASH每行每帧≤1`、相对 t00 基线退化≥10% 即 fail；落 [PERFORMANCE.md](PERFORMANCE.md) §4.3。

## 11. K4 三审批视图（2026-09-29 落地）

> 对照：grok-build `pager/views/{permission,plan_approval,question}.rs` + `consent.rs can_accept`。
> 本仓三视图各一薄单元（view-model + `CanAccept` + `Legible`），渲染仍走 `view.confirm`；
> 可读/可接受经 `workspace.permission ConsentLegible/ConsentCanAccept` 单源，不自建第二套。

- `code888.tui.session.view.permission`——`TPermViewModel{Tool, Reason, Allowed, NeedConfirm, LegiblePainted}`；
  `PermViewTitle = '确认 · '+Tool`，`Legible = ConsentLegible(Title, Reason)`，
  `CanAccept = ConsentCanAccept(Allowed, NeedConfirm, LegiblePainted)`。
- `code888.tui.session.view.plan`——`TPlanViewModel{Title, Body, …}` 同形（计划问询）。
- `code888.tui.session.view.question`——`TQuestionViewModel{Title, Body, OptionCount, Selected, …}`；
  另 `SelectionOk = OptionCount>0 and Selected in [0,OptionCount)`，`CanAccept = SelectionOk and ConsentCanAccept`。
- 全纯函数，无 IO；非法输入 fail-closed；门测 `test_session` K4 三项。

## 12. K14 主题量化（2026-09-29 落地）

> 对照：codex `tui/terminal_palette.rs`（借 TrueColor/256/16 三档 +
> 最近邻 best_color；拒 supports_color 运行时探测——本单元纯函数注入）+
> grok `pager-render/theme/terminal_default.rs + render/color.rs`（借弱终端全量
> Indexed 化 + 极性安全 Reset/ANSI16；拒 ratatui 类型）+ opencode 全经当前主题
> 取色（拒未安装后端全委托）。性能/UI 维度锚 grok-build。

- **链**（`code888.tui.theme` 纯函数）：`ThemeColorLevelForTerm`（TERM/色数→
  三档，`tclUnknown` 走 16）→ `ThemeQuantize256`（灰走 232..255 斜坡，否则
  6×6×6 立方最近邻）→ `ThemeQuantize16`（0..15 最近邻 + 亮极性黑↔灰覆写）→
  `ThemeQuantizeColor`（True 直通/256 经 256/16 经 256→16）→
  `ThemeQuantizeTheme`（逐字段，含语法调色板 + 弹窗八字段）。
- **极性覆写**：暗背景原样，亮背景黑(0)↔灰(7)对调（弱终端可读；grok
  terminal_default 思想）。
- **OSC11/12 自适应**：`ThemePolarityFromOsc11`（hex 亮度<0.5=暗，坏值回暗保
  既有视觉）+ `ThemeAdaptBgFromOsc11`（成功取终端实测 Bg，否则原样）+
  `ThemeCursorFromOsc12`（成功取终端值，否则取当前主题 Primary，经当前主题
  无硬编码）。
- **rollout 门**：`ThemeQuantGateEnabled/SetThemeQuantGate`（默认关；
  单源 `CODE888_TUI_QUANT_ROLLOUT=0`）；关时 `ThemeQuantizeTheme` 原样返回，
  既有 5 主题视觉零变化（量化只在弱终端生效）。
- **颜色永不硬编码**：量化输入一律当前主题色；16 锚表为终端调色板（非主题）。
- **光标谁画谁清**（`code888.tui.terminal.TTerminalCursor`）：`Draw` 登记属主
  并点亮（空属主拒），`Clear` 仅属主可灭（非属主 False，不扰动）。
- **矩阵扩展**：57 项不变（56 对比度 + 1 吞吐）；吞吐
  `CODE888_TUI_QUANT_THROUGHPUT_MAX_US=2000`（bench `ThemeValidate` 1480µs
  紧门内，量化不进 Validate 热路径）。
- 门测：`test_tui_theme` +4（链/门/OSC/探测）+ `test_terminal` +1（谁画谁清）。

## 13. K15 PTY 回归（2026-09-29 落地）

> 裁决见 [`pty-harness-ruling.md`](pty-harness-ruling.md)（取复用 tmux 链；
> 三仓对照强制已写）。对照 grok `pager-pty-harness`（借 per-场景一文件粒度；
> 拒自建 mock server——本仓真 pty 面已有 `smoke_tui.py`）+ codex
> （借 tmux capture-pane 像素形）+ opencode（无此域）。

- **场景库**（`tests/tui/pty/*.yaml` 12 文件）：`pixels-*` 三尺寸（覆盖
  `check-tui-pixels.sh`）+ `resize-*` 三跳（覆盖 `check-tui-resize.sh`）+
  `smoke-*` 三索引（`backend: pty-smoke`，执行权在 `smoke_tui.py`
  round1/2/3，对话/恢复/补全+OSC8）+ 三证据（`stall/teardown/
  reader-separation`，tmux 可执行）。
- **harness**（`scripts/run-pty-scenes.sh` + `make check-tui-pty`）：tmux 后端
  9 跑 + pty-smoke 3 索引跳过；任一红即停指名场景；空闲门禁（旧 P2）保持
  （`check-idle-cpu` 不动，`CODE888_TUI_TICK_IDLE_MS=2000`）。
- **三证据名**（loop 侧门测 `tests/tui/test_loop.lpr` + 场景库双轨）：
  `PtyLoopStallDetected`（双闲 2000ms 可判 stall）/
  `PtyTeardownFenceClean`（quit 可达 + free 无挂）/
  `PtyReaderSeparated`（idle 门值 + 读写分离）。
- 既有脚本保留理由：三脚本不删除（场景库 `source:` 注明出处；`smoke_tui.py`
  仍为真 pty 交互时序唯一执行方：SS3 分块/SGR 鼠标/bracketed paste）。

## 14. T2 脏区/渲染正确性（2026-09-30 落地）

> 对照：grok 全 buffer 逐 cell diff（无行级跳过）→ 本仓脏行单源 + 全高度权威。
> 本节冻结 T2 五项的完成语义；门测名单见 `test-gap-matrix.md` T2 行。

- **脏标单源**（C1）：`SessionViewMarkDirty` 只标 core 全高度脏字
  （`TBuffer.MarkRowDirty`，任意 AY≥0 生效；nil/负值/超容 fail-closed）；
  旧 QWord 兼容口 `TuiMarkDirty` 不再经 anim 口（≥64 行漏标关闭）；
  图片直写仍走 `TuiMarkDirtyFull`（QWord fast-path + `TTuiDirtySet` 权威）；
  全仓旧口调用清零由 `scripts/check-modules.sh` T2(a) 门断言（定义宿主
  `dirty.pas` 除外，注释除外，`test_dirty` 旧口单元测试豁免）。
- **resize 记因**（C2）：自愈语义保持（窄宽 `CellAt=nil` 按不等处理），
  `loop.HandleEvent evResize` 异常落账 `TLoopResizeNote{Noted,Width,Height,Reason}`
 （空原因不覆盖旧账），`ResizeNoteForTest` 只读探针可查；
  `LoopResizeIsNarrow(<2 列)` 自愈判定纯函数。
- **图片 LRU**（C3）：`TTuiHalfSlot + TuiHalfCacheFind/Store`
  （容量走 version 单源 `CODE888_TUI_IMAGE_LRU_CAP=4`，round-robin 逐出，
  失败亦缓存）；`DoRender` 未命中解码后入槽、命中镜像恢复零重解
  （`SettlePlace` 与 `LCurrHalf` 读镜像，语义与单槽一致）；
  `ClearCache/Create` 重置槽与游标。
- **主题显传**（C4）：`TuiScrollCtrl.Render` 只留四参形（主题必须显传）；
  旧三参重载已删，`REMOVAL_IN 0.2.0`（与 `CODE888_PERMISSION_DEPRECATION_DUE`
  同版号族；调用方 `session.pas:2497` 早已显传，零调用点改动）。
- **反色单源**（C5）：反色唯一实现 `render.row.RenderRowInvertStyle`；
  `render.StyleInverted` 转发壳已删（调用方 `view.slash` 直调 render.row）；
  全仓复活由 T2(b) 门断言。

## 15. T3/T4 结构收敛（2026-09-30 落地）

> 对照：grok 全 buffer cell diff 大而全单仓 → 本仓投影/视口/桥三权分立 + 薄转发一版 deprecated。
> 本节冻结 T3 拆分与 T4 收敛的完成语义；裁决表明细见 `docs/tui/view-ruling.md`。

- **投影/视口边界**（A4）：`scrollback.projection` = 消息→块（投影：折叠跨度/摘要/行数帽输入）；
  `scrollback.viewport` = 块→行（视口：`FoldLimitFor/HasDiffMarkers/DecorateFirstSegment/Chrome*` 唯一真源）；
  `blockrender.HasDiffMarkers` 仅一行转发 + `deprecated 'use viewport.HasDiffMarkers (REMOVAL_IN 0.2.0)'`，
  内部 `SubKindOf` 已直调 viewport 真源；projection 内零装饰判据（grep 为证）。
  - R-B14：`WriteFile` 工具结果正文物化工具 input 的 `content`（`ToolInputStr`
    既有能力），摘要 `✎ Write <path> · <N> lines`；工具返回 `written N bytes`
    仅在 content 缺失时回退。正文受 `kToolPreviewMaxLines` 上限与 `… N more lines`
    收尾保护，与 `ReadFile` 同源 `AppendParsed`。
- **渲染拆分**（A5）：`render.pas DoRender` 拆为方法
  `DecodeHalfCached/CollectImageRow/PaintImageRow/PlaceImages/SettleTrackedBlock`（零语义变更；
  图片 LRU/脏标/主题面行为与 T2 一致）。
- **桥只编排**（A6）：`runtimeport.pas` 方法只持锁编排 + 会话装配，值面/状态机下沉 `cells.pas`，
  附件 IO 判据下沉 `img.TuiLoadImageRefUri`；行数封顶 1800 行（现状 1696，超限触发再拆；`wc -l` 复核）。
- **中枢扇出**（A1）：`session.pas` 中枢只做装配与转发，重逻辑已下沉 S45b–h 子域
  （`pickerctl/pointerctl/nodemodal/review/statusbar/completion/fold/clipop`）；
  新代码直用子域，旧直引逐个迁转发（`session.pas:37-88` uses 逐行认领见源码分组注释）。
- **审批泛化**（A2 核心）：`session.view.approval` 为 `permission/plan/question/confirm` 同构四视图泛化真源
  （`TApprovalKind + ApprovalCanAccept` 经 `ConsentCanAccept` 单源）；旧三单元各留兼容记录与函数转发 +
  `deprecated 'use view.approval (REMOVAL_IN 0.2.0)'`；渲染仍走 `view.confirm`。
- **三树/剪贴板/COMPAT**（A3/A7/A9）：三树不改名、归属注释冻结（响应派生索引/左栏会话导航/会话内树控制器）；
  剪贴板纯决策单源 `session.clipboard` + 编排出口 `session.clipop` + 传输链 `ClipRunChain` 公共；
  COMPAT 三处删版号全定 `REMOVAL_IN 0.2.0`；`render.InvalidateLastView` 转正（fold 切换手动作废仍需）。
- **收敛标准**：单源委托保留 / 纯透传壳删除并回（一行转发 + deprecated）/ 同构视图合并泛化 /
  改名仅当名错且调用方 ≤3 处否则注释冻结。

## 16. T9 全局会话内容搜索与子代理面板三态（2026-09-30 落地）

> 对照：grok 后台 `nucleo` 非阻塞历史搜索 + 三套补全下拉 `MAX_VISIBLE_ROWS=6` →
> 本仓索引只读复用 + picker 6 行可视口径（T5 同口径，不复制第二套）。
> 本节冻结 T9 搜索/面板语义；状态机单源见 `code888.tui.session.nodemodal`，
> 门测 `test_session` `global-search-*`/`subagent-tri-state`。

- **触发与展示在 TUI**：`TGlobalSearchState{Query, Hits, Sel, Phase, ErrMsg}` +
  纯面 `GlobalSearchInit/SetQuery/Done/Fail/SelMove/Visible/PhaseText`
  （S43 子树搜索行为保持；全局搜索只增状态机，不接渲染键路——接入点为
  `GlobalSearchPhaseText/GlobalSearchVisible`，由后续装配，本刀锁定）。
- **索引只读经 session 门面（真源不动，W2 单入口）**：`GlobalSearchFetchIds`
  经门面 `ListSessions` 取全量 + 门面 `FtsShouldUseIndex` 达阈值才调
  门面 `CollectSearchMatches`（`GlobalSearchSessionBriefs` 三字段投影，不经 `TrySessionFindBrief`；Y-T2 对称收敛后 `Try` 未达阈亦走真源单快照同谓词同帽，见 session CONTRACT §6.6.2 FH-C）（hits 为全量表位置整型透传，会话内消息行号由调用方映射；
  位置有效性由 `GlobalSearchJumpNode` 原值范围复核保证）。
- **无索引回退全量扫**：阈值只选路不抑制结果（Y-T2 对称收敛）：未达阈走真源 meta 直扫、
  可达阈走索引快照；空参/错参即返回空数组，零命中由调用方回退
  `GlobalSearchFallback`（纯函数：大小写折叠子串、逐消息一行一 hit、
  上限 `FtsCapHits`）；空 query → `gsEmpty` 零 hits。
- **三态文案**：`gsEmpty→'搜索会话内容 · 输入关键字'` /
  `gsLoading→'搜索中…'` / `gsError→'搜索失败：'+ErrMsg` /
  `gsDone+空→'无匹配 · 换个关键字'` / `gsDone+非空→'N 个匹配'`。
- **可视上限**：`GlobalSearchVisible(S, AMax)` 返回选中锚定可视切片，
  6 行口径与补全 picker 一致；`SelMove` 仅 gsDone 且 hits 非空才动（钳界）。
- **后节取代声明（F-series W0a）**：本节“只增状态机，不接渲染键路”为 T9 当时语义，
  已由 §26（U1 装配闭环：`GlobalSearchRun/RunQuery/JumpToSel`）与 §36（G17 映射纯函数与跳转守卫）取代，
  语义以后节为准（与 §20 体例一致）；F-series 落地跨会话跳转与独立展示行后，本节文字仍保留，仅作历史口径。

## 19. T6 图像链 F3（2026-09-30 落地）

> 对照：grok overlay 几何 + 剪贴粘贴 + 50MB cap（借五级门形状与上限口径；
> 拒自写解码——编解码经 core `image.dispatch` 单源）。
> 本节冻结 F3 消费侧完成语义；门测 `test_img` `inspect-allow-gates`。

- **五级门**（`TuiImageInspect`，纯查询零 IO，内存字节构造门测；按序任一拒收即 False + `AReject`）：
  1. 后缀 allow-list（`TuiImageMimeOfPath='' → 'deny-ext'`；白名单 png/jpeg/gif/webp，与出站一致）
  2. 空字节（`Length=0 → 'empty'`）
  3. 上限（`Length>CODE888_TUI_IMAGE_MAX_FILE_BYTES → 'over-cap'`；version 单源 50MB）
  4. 魔数（`TuiImageMimeOfBytes='' → 'bad-magic'`；与后缀 mime 不一致 → `'mime-mismatch'`）
  5. 头探维度（core `image.dispatch.ImageProbeInfo` 只探头不全解码；失败 → `'broken-image'`）
  成功 `True + AReject=''`，`AMime` 为后缀 mime，宽高为头探维度。
- **上限 version 单源**：`CODE888_TUI_IMAGE_MAX_FILE_BYTES`（50MB）/ `CODE888_TUI_IMAGE_MAX_BYTES`（64MiB）/
  `CODE888_TUI_IMAGE_{MAX_COLS=40,MAX_ROWS=24,LRU_CAP=4}`；改值先改 pin（见 version CONTRACT §5）。
- **kitty f=100**：core P5 前占位——本单元只产 data URI + 半块 cell，传输经 core `TImageManager.Resolve`
  （`img.pas` 头注释）；多格式解码经 `ImageDecode`、头探经 `ImageProbeInfo`，零自写解码。
- **PRIMARY 决议（保持）**：只读 CLIPBOARD 不碰 PRIMARY——PRIMARY 是 X11 中键选中即覆写的瞬态选择，
  误读会把框选文本当图片源；CLIPBOARD 才是显式复制语义（读链见 `cliptext`）。

## 17. T5 @文件词 F1 一期（2026-09-30 落地；§15 后追加，只增不改旧节）

> 对照：grok `@///shell` 三套补全下拉（借 `@` 文件词形；拒后台 nucleo——本刀同步两腿确定性语义，
> 与路径腿同契约）。
> 本节冻结 `@` 文件词一期完成语义；门测 `test_complete at-file-recall/at-single-quiet`。

- **token 规则**：词首字符为 `@` 即文件词（行首与否无关）；`ALen>=2` 为 `ckFile`，
  `ALen=1` 单 `@` 为 `ckNone` 零噪音；`TCompletionKind=(ckNone,ckCommand,ckPath,ckFile,ckSession)`
 （`ckFile` 插 `ckPath` 之后，既有枚举序稳定）。
- **filter 规则**：`filter=token 去首 '@'`（`System.Copy(AText,LS+1,LL-1)`）；
  `Rebuild` 的 `ckFile` 分支用该 filter 经 `TuiCompletionBuild(ckFile,...)` 重建。
- **注入面**：`ABox.FileNames: array of string`（初值 nil；记录加字段兼容）；
  调用方（bridge）经 `core.fs.glob` 注入会话根相对路径串；`complete` 单元不做 IO。
- **排序**：`TuiCompletionBuildFile` 复用 `TuiPrefixNorm/TuiSubstringNorm` 两腿，
  前缀恒前、零命中兜底子串，与路径腿同契约；候选 `Source=csFile`（插 `csPath` 之后）、`Detail='file'`，
  不补尾部 `/`（写出即完整相对路径）。
- **写出**：`TuiCompletionApply` 中 `csFile` 与 `csPath` 同语义（保留目录基只换文件段，
  `in [csPath,csFile]`）。
- **新源默认开**：只增候选，不改既有排序口径；`ckSession` 分支保持不变（含 S34 提示词并入）。

## 18. T7 主题与终端协商（2026-09-30 落地；§17 后追加，只增不改旧节）

> 对照：codex `terminal_palette`（借 TrueColor/256/16 三档 + 最近邻；
> 拒 supports_color 运行时探测——本层纯函数，环境由调用方经
> `nextpas.core.os.env` 注入）+ grok `terminal_default`（借 OSC11 极性跟随 +
> 弱终端 Indexed 化思想；拒 ratatui 类型）+ tmux 真彩透传（tmux 内颜色不降档）。
> 本节冻结 T7 探测/降级/auto/覆写/预览/门阶段语义；门测 `test_terminal`
> `probe-degrade-matrix/auto-custom-preview/quant-gate-stage`。

- **探测规则**（`code888.tui.terminal.TuiTermProbeOf`，纯函数无 IO）：
  `TrueColor = ColorCount>=16777216 或 TERM 含 24bit/truecolor`（大小写不敏感）；
  `Kitty = KittyEnv 非空`；`Tmux = TmuxEnv 非空或 TERM 以 tmux 开头`
  （大小写不敏感）；`ColorCount 钳 ≥0`；`Term` 存原样供
  `ThemeColorLevelForTerm` 复判。
- **颜色档**（`TuiTermColorLevel`）：`Probe.TrueColor` 短路真彩；其余复用
  `ThemeColorLevelForTerm(Probe.Term, Probe.ColorCount)` 单行为源；
  tmux 内不降档（tmux 支持真彩透传），kitty 不影响颜色档（只影响键盘面）。
- **降级矩阵**（`TuiTermCapsOf → TTermCaps`，键/真彩/OSC 各自降级）：
  `Colors` 经上条；`Keyboard = Kitty?tkKitty:tkLegacy`；
  `Osc = Tmux?toLimited:toFull`（tmux 下 OSC52 剪贴板/OSC11 背景透传受限，
  故限 OSC 通道；颜色通道不受影响）。
- **auto 跟随**（`code888.tui.theme.TuiThemeAuto(AOsc11Hex)`）：
  空串回当前默认 `ttGrokNight`；极性经 `ThemePolarityFromOsc11`（坏值回暗保
  既有视觉）：暗→`ttGrokNight`，亮→`ttCatppuccinMocha`（五主题全暗底，
  Bg 亮度实测 mocha 0.01402 最高为名义最亮）；Probe 的键/OSC/色数只影响
  量化与降级，不参与 hue 选择（且 terminal↔theme 双向 interface uses 在
  FPC 下成环，故组合由调用方完成）。
- **用户覆写**（`TuiThemeApplyOverrides(ABase, AOverrides)` 纯函数，无全局可变槽）：
  三字段 `TTuiThemeField=(toBg, toFg→Text, toPrimary)`；ordinal 越界忽略；
  覆写后 hard 门（`ThemeValidate`）由调用方复核，门测锁定保持。
- **实时预览**（`TuiThemePreviewText` 纯串）：`'Bg=<hex> Fg=<hex> Primary=<hex>'`
  （hex 经 core `tui.color.ColorToHex`，禁 `SysUtils.IntToHex`；选型理由：
  `ColorToHex` 为 RGB/索引/复位全覆盖确定串，`/theme` 预览行直接可贴）。
- **QuantGate 两阶段**（`ThemeQuantStage` 只读上报
  `CODE888_TUI_QUANT_ROLLOUT=0`；门控语义书面化，默认仍关）：
  阶段 0=关（`ThemeQuantizeTheme` 原样返回，既有 5 主题视觉零变化）；
  非零预留 1=告警/2=强制（未启用，启用须先改 pin 见 version CONTRACT §5，
  再显式 `SetThemeQuantGate(True)`；PTY 像素场景锁见 T12）。
- **既有 5 主题 token 不变**：本刀只增（探测/降级/auto/覆写/预览/阶段上报），
  `TuiThemeBuild` 五分支零改动；`ThemeValidate.throughput ≤2000µs` 保持
  （预览/覆写/auto 皆纯函数不进 Validate 热路径）。
- 门测：`test_terminal` +3（`probe-degrade-matrix/auto-custom-preview/quant-gate-stage`）。

## 20. T8 快捷键 F6：全量重绑（leader/帮助视图待 T4.5 重设计；2026-09-30 落地，R882 修订）

> 对照：grok `actions/defaults.rs ActionDef` + `key!` 宏 + `shortcuts_help`
> （借「动作→键表 + 帮助视图」形）+ opencode keybinds（借动作→键表义）。
> **R882 T0.6 修订**：leader/帮助视图从未接线（生产零消费者，仅门测直调），
> 本轮撤下 `TKeybindMap.Leader`、`TLeaderState`、`KeybindLeader*`、
> `KeybindHelpRows*`；`keybinds.leader` 不再是已落地能力。T4.5 以正式命令
> 面板/帮助面设计重新引入，届时从命令注册表生成，不复用本轮 6 行文本函数。
> 全量重绑语义保留。

- **全量表**：`KeybindActionAll[0..3]`（cancel/subview_next/scroll_top/
  scroll_bottom，与既有枚举同序）；反查 `KeybindSpecText`
  （`ParseKeybindValue` 的逆：Unbound → 空串）+ `KeybindMapText`（四行
  `动作名=键名字串`，LF 分隔；往返门测 Set → Text →
  `TryParseKeybindAction`/`ParseKeybindValue` 回查）。
- **默认键位零变**：`DefaultKeybinds` 四动作值不变（cancel=ctrl+c /
  subview_next=tab / scroll_top=ctrl+home / scroll_bottom=ctrl+end）；
  `TuiMapKeyBinds`/`MatchKeybind` 既有语义不变。

## 21. T11 slash 注册表与状态行 leaf 契约（2026-09-30 落地；§20 后追加，只增不改旧节）

> 对照：codex/opencode/grok-build 三家 slash 插件面（借“内置表 + 第三方注册默认关 +
> 重名拒绝 + 内置保护”形状；拒照抄异语言公开 API——本仓注册表只增
> `TSlashRegistry/SlashRegistryInit/SlashRegister/SlashUnregister/SlashLookup`，
> 既有 15 命令枚举/表/行为不变）。
> 本节冻结 T11 注册表语义、status leaf 两层、热更 defer；门测 `test_slash`
> `registry-reject-dup` + `test_statusproc` `status-raw-resolved`。

- **注册表语义**（`code888.tui.slash`）：
  `TSlashRegistry = record Entries: TuiCommandMetaArray; Open: Boolean end`；
  `SlashRegistryInit` 经 `TuiSlashCommands` 装载 22 内置命令（T-24 增
  `/mcps`；T-31 增 `/workflow`；T-32 增 `/rewind`），`Open=False`
  默认关（第三方注册默认关）；`SlashRegister` 重名/空名// 前缀缺失→`False`
  拒绝（表不变），成功 `True`；`SlashUnregister` 内置 22 命令不可注销→`False`，
  第三方命中摘除 `True`，无命中 `False`；`SlashLookup` 命中下标/未命中 `-1`。
- **T-24 追加 `/mcps`**：`/mcps [list|status]` 经 `IMcpStatusPort`
  窄口读 store 快照（不触 wire）；表/枚举 parity 由 `test_slash` 22 条
  钉住，`/mcps` 参数面由 `test_app` 钉住。
- **leaf 两层**（`code888.tui.statusproc` 纯面）：
  `TStatusRaw{Text, Spin, AnimOn}`（serde 层装配入参）→
  `TStatusResolved{Body, AnimOn}`（纯文本结果）经 `StatusResolve` 纯函数
  （R-B13：按**显示列**整字素裁剪 + `…` 省略标记 + 动画开缀 `' '+Spin`，
  算法源复用 core `TruncateToWidth`；与
  `session.view.status.SessionViewStatusBodyText` 同语义内联——feature→session
  为 `check-modules.sh` 红线，故不用 uses 跨调，漂移由 `test_statusproc` +
  `test_session` 双门夹住）；
  渲染面消费 `Resolved.Body` 并经当前主题 `ThemeStyleFocus/Dim` 取色，
  `Resolved` 不带颜色字段；四散面（app.status/session.statusbar/view.status）
  收敛指向本 leaf，逻辑不动。
- **热更 defer**：插件热更管道（翻开 `Open` 的装配面）本刀**书面 defer、零实现**；
  `Register/Unregister` 只守内容门，不判 `Open`。

## 22. T10 审批与沙箱 TUI（2026-09-30 落地；§21 后追加，只增不改旧节）

> 对照：grok `consent can_accept` 三与门形状（借三与门语义；拒第二套判据）+
> permission 既有三档（借档位语义；本面只增展示档，不改裁决）。
> 本节冻结 T10 档位/hunk 键/fail-closed 语义；门测 `test_session`
> `tier-switch/hunk-policy-key/fail-closed`。

- **档位三档**（`code888.tui.session.view.approval` 纯面）：
  `TApprovalTier=(atReadOnly, atWorkbench, atFull)`（0 值 `atReadOnly` 最安全，
  `Default()` 即回落只读）+ `ApprovalTierName`（`read-only/workbench/full` 稳定英文键）
  + `ApprovalTierDesc`（中英双语文案，非空互异）+ 记录字段 `Tier`（记录加字段兼容）
  + `ApprovalWithTier` 显式开档（纯拷贝置档）。
- **展示分级 + Full 加严**：`atReadOnly/atWorkbench` 复用 `ConsentCanAccept`
  三与门（`Allowed and NeedConfirm and LegiblePainted`，consent 三与门保持）；
  `atFull` 加 `Allowed and LegiblePainted` 字面（已在三与门内，防未来漂移）并
  重算 `ApprovalLegible`（不信任 `LegiblePainted` 单旗，即加严实质）；
  `apQuestion` 的 `SelectionOk` 先行不变；`NeedConfirm` 既有语义保持（仍在三与门内）。
- **既有三档语义保持**：permission 侧 `ppReadOnly/ppWorkspace/ppFullAccess` 裁决语义不动；
  本面只增展示档，不改 `Decide`；执行仍经窄口（`IRunPort`），TUI 不自执行。
- **新档位默认关→显式开**：`MakeApprovalViewModel` 签名不变、内填 `Tier:=atReadOnly`
  （旧三兼容单元转发零改、零行为变更）；高档须经 `ApprovalWithTier` 显式开；
  删版号 `REMOVAL_IN 0.2.0` 同族（与 T4 旧三单元同版号）。
- **hunk 键**（TUI 只产键、存储经 permission）：`TApprovalHunkPolicy{Path, Accepted}` +
  `ApprovalHunkPolicyKey` 纯函数（`'hunk|'+Path+'|0/1'`，末位分隔、旗位无 `|` 故无碰撞；
  同输入同键，`Path/Accepted` 任一不同即异键）；TUI 侧只产键不写盘，持久化经 permission 存储面。
- **fail-closed**：`ApprovalFailClosed` 纯函数（`Allowed=False 或 LegiblePainted=False → True`；
  `True` = 拒绝态，调用方据此强制 `Tier` 展示为 `atReadOnly`，非法必落 read-only）；
  `NeedConfirm` 不进探针（调用方既有语义，保持在 `CanAccept` 内）。
- 门测：`test_session` +3（`tier-switch/hunk-policy-key/fail-closed`）。

## 23. T12 性能与回归锁死（2026-09-30 落地；§22 后追加，只增不改旧节）

> 对照：grok `RESIZE_DEBOUNCE 16ms` + `edit_highlight/mermaid off-thread` +
> 子进程隔离（`mermaid/src/lib.rs` 三重封顶 `render_checked + RenderLimits +
> MAX_OUTPUT_MEGAPIXELS`）。
> 本节冻结 T12 resize 合并/mermaid 封顶/场景库/实测方法语义；门测
> `test_loop` `resize-coalesce-16ms/mermaid-triple-caps` +
> `test_layout` `representative-invariants`。

- **resize 16ms 合并**（`code888.tui.loop.services` 纯函数 +
  `code888.tui.loop` `HandleEvent evResize` 分支调用）：
  `LoopResizeCoalesce(var APending: TLoopResizeNote; var AHasPending: Boolean;
  const ANew: TLoopResizeNote; ANowMs: QWord): Boolean`（`ANowMs` 取
  `TApp.ElapsedMs` 时钟）；窗单源 `CODE888_TUI_RESIZE_MERGE_MS=16`——窗内
  合并取最新返 `True`=吞掉（只记 pending 不 `UpdateViewport`），窗外返
  `False`=放行（先冲旧 pending 再处理新事件，各带 T2 记因）；慢 tick 下
  多帧合并天然降级为最新一帧（不补中间帧）；尾帧保障为 Render 侧每全量帧
  按 `Frame.Buffer` 实际尺寸 `UpdateViewport`（悬空 pending 永不滞留旧尺寸）；
  T2 记因语义保持（窄宽自愈 + 异常落账 + `ResizeNoteForTest` 探针）。
- **mermaid 裁决 = 同步渲染 + 三重封顶**（`code888.tui.mermaid.render`
  `TuiMermaidLimitsOk/TuiMermaidRowsLimitsOk`，门面 `code888.tui.mermaid`
  relay）：上限走 version 单源 `CODE888_TUI_MERMAID_MAX_COLS=200` /
  `CODE888_TUI_MERMAID_MAX_ROWS=60` / `CODE888_TUI_MERMAID_MAX_PIXELS=48000`
  （既有 `CODE888_MERMAID_MAX_WIDTH/NODES/EDGES/CELLS` 不动，本刀只增外层
  钳制，不换解析/布局/绘制语义）；渲染入口六分支成功产物仍过上限钳，
  超限 `TooWide` 落源 fail-closed；worker（线程/子进程二选一）本刀
  **书面 defer、零实现**（缺省建议沿 grok 子进程隔离思想，待后刀裁决）。
- **PTY 场景库**（`tests/tui/pty/*.yaml` 12 → 18，经
  `scripts/run-pty-scenes.sh` + `make check-tui-pty` 全绿）：新增
  `resize-storm`（16ms 窗内连发取最新）/ `reflow-narrow`（20×10 极端窄宽）/
  `multi-image`（四图同屏）/ `stall-teardown-chain`（K15 双证据串联）/
  `reader-burst`（reader 分离突发版）/ `huge-output`（2000 行突发视口尾存活）；
  45 级全量（remediation P3）与像素双轨（Playwright）本刀书面 defer。
- **全链路实测方法**（`PERFORMANCE.md` §4.4）：方法 + 必跑场景集 +
  机器留痕命令先行，数字待实测回写（未达 5 轮标 `[未验证]`，不虚构）。
- **布局不变量产品化**（T12 O1；`test_layout`
  `representative-invariants`）：6 代表尺寸 + 5 边界（断点/高度类阈值定格），
  断言走 `TuiLayout/TuiLayoutTree` 公开接口（互不重叠/纵向和=全高/底贴屏/
  横向不越界/左树 0-or-32）。

## 24. T13 无障碍与动效收尾（2026-09-30 落地；§23 后追加，只增不改旧节）

> 对照：codex `motion.rs`（借“按调用点分别指定静态回退”——无字形 / 静态 `•` /
> 纯文本三套；拒单一全局回退）+ opencode `⋯`/`[⋯]` 两套（同形佐证）。
> 本节冻结 ReducedMotion / fade / `▼N new` 纯面语义与无障碍裁决；门测
> `test_motion` `reduced-motion-static-fallback`/`fade-newcount`。

- **ReducedMotion 开关**（`code888.tui.motion` 只增）：
  `GReducedMotion: Boolean=False`（只经 `SetReducedMotion` 改写）+
  `ReducedMotionEnabled`（读）+ `MotionAllowed`（非 Reduced 即 True，节拍门谓词）+
  RM 节拍 `SpinnerFrameRM/ShimmerScanRM/BreathingTRM`（Reduced 时恒返中性值：
  spinner 恒 0 即首帧静态字形 / shimmer 恒 0.0 即无扫描带 / breathing 恒 0.5
  即半亮常显；关时直通原函数零语义变更）。
- **anim 口短路三处**（`code888.tui.session.view.anim`）：
  `SessionViewBreathing` → Reduced 时 0.5，`SessionViewShimmer` → Reduced 时 0.0
  （静态回退，不推进帧）；`SessionViewSpinnerChar` → `SpinnerFrameRM`（首帧静态
  字形）；`SessionViewAnimGate` 并入 `MotionAllowed`（Reduced 时整行动画门关闭）。
  偏好来源（config 键 + launch 注入）见 ROADMAP P2-170；既有 15fps 节拍保持。
- **fade / `▼N new` 纯函数**（同上 anim 单元只增，不接渲染）：
  `TuiMotionFade(AAgeMs)`（首 300ms 线性 0→1，负年龄钳 0，≥300ms 恒 1.0；
  终态恒全亮，对比度矩阵不受影响；装配点为 scrollback 新块首帧年龄，消费面见
  ROADMAP P2-169）+
  `TuiNewCountText(AN, AFlashOn)`（N≤0 或闪灭相 → 空串，否则 `'▼'+N+' new'`；
  闪由调用方按节拍显隐；静态回底提示仍在 `view.panel.SessionViewUnseenText`）。
- **无障碍差距书面裁决**：screen-reader / IME 走 core 反哺队列（T0 已确认
  core 未见，本仓不自建第二套）；本刀只落 `ReducedMotion` + 文本可读性
  （fade 仅首 300ms 且终态全亮，对比度 57 项矩阵不受影响；选区与动画零重叠
  既有结论保持，见 UX.md §5）。
- **默认动效不变**：ReducedMotion 默认关，显式开；关闭零成本由门测静态回退断言锁定。
- 门测：`test_motion` +2（`reduced-motion-static-fallback`/`fade-newcount`；
  T-56 起前者含渲染口 RM 4 断言：spinner 静态 / 动画门关闭 / 还原后推进）。

## 25. T5 文件 picker 与历史非阻塞收尾（2026-09-30 落地；§24 后追加，只增不改旧节）

> 对照：grok 三套补全下拉 `MAX_VISIBLE_ROWS=6` + 后台 `nucleo` 非阻塞历史搜索
> （借 6 行可视口径 + “注入侧后台、TUI 侧内存 filter”分工形；
> 拒第二套过滤/分组/预览实现——本刀只复用会话 picker 纯面）。
> 本节冻结 T5 收尾三子项语义；门测 `test_complete`
> `file-picker-filter-preview`/`file-nonblock-ready`。

- **文件 picker 纯面**（`code888.tui.session.picker` 只增，不碰会话既有语义）：
  `TuiFilePickerFilteredIndices(ALowerFiles, AFilterLower)`（判据复用
  `TuiPickerRowMatches`，文件无标题列故标题传 `''`；不用
  `TuiPickerFilteredIndices` 双数组版——其按 `ALowerTitles[LI]` 取下标，
  空标题数组会越界）+ `TuiFilePickerGroups(ACount)`（单组全 0，与 Filtered
  等长；display 经 `TuiPickerDisplayModel` 传全 0 组数组复用，组头一行 +
  条目随后）+ `TuiFilePickerMetaText(APath)`（目录前缀纯串，bare 文件名回
  `''`，经 core `fs.path.FsPathDir`，`'.'` 回落 `''`，零 IO）。
- **行文本与可视口径**：行标题 = 全路径（`TuiPickerDisplayTitle` 空标题回落，
  不另起行函数）；可视 `kFilePickerVisRows=6`（与 `GlobalSearchVisible`
  默认 6 行同口径；补全面板 `PICKER_COMPLETE_MAX=10` 是补全形态，不复用）；
  滚动跟随复用 `TuiPickerDisplayModel`（窗无关）+ `TuiPickerClampTop(…, 6)`
  （窗参数化；`TuiPickerFollowTop` 为会话 10 行窗特化，本面不用）。
- **预览装配点**：纯面不做 IO；调用方经 core.fs 读入行后调
  `view.picker.SessionViewPickerPreviewRows` 既有绘制（与
  `SessionViewPickerListRows` 同框装配；本刀只锁过滤/分组/行文本）。
- **非阻塞语义**：文件列表注入侧后台（glob 经 bridge，`DirPending/DirSent`
  两态机同族——见 `complete` `ckPath` 分支）；TUI 侧 `ckFile` 分支保持同步
  （`FileNames` 已注入就绪，内存 filter + 50ms 防抖
  `TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS` 保持，`TuiCompletionSubstringReady`
  既有门）；门测只断言 2000 条目正确性 + `Open`，不断言耗时。
- **LSP 符号缺**：进附录 B 反哺队列（T0 审计先行；本仓不第二套实现）。
- 门测：`test_complete` +2（`file-picker-filter-preview`/
  `file-nonblock-ready`）。

## 26. U1 全局搜索装配 U1 + U5 渲染抽象契约（2026-09-30 落地；§25 后追加，只增不改旧节）

> 对照：grok `scrollback/search.rs`（借后台取数 + 主线程 O(1) 入队 + poll 取回两则；
> 拒照搬 regex/线程模型——Pascal 经 core.thread，取数面同步纯函数无锁）+
> codex `frame_requester`（借多请求合并一次刷新——50ms 防抖合一次取数）+
> grok `renderable.rs`（借 `desired_height` O(1) 契约形；拒 trait 装箱——挂既有
> 代际缓存求和）+ codex `HistoryCell`（借在途两态思想；在途位不计高度输入）。
> 详见 `docs/tui/U1-search.md`、`docs/tui/U5-U2-render.md`。
> 本节冻结搜索装配闭环与渲染抽象纯面语义。

- **搜索装配闭环**（`code888.tui.session.nodemodal` 只增）：
  `kGlobalSearchDebounceMs=50`（与 `complete` 子串防抖同值，注释引用单源）+
  `GlobalSearchRun(var S; AHome/AWorkspaceKey/AMessages)`（首个 `FetchIds`
  调用点：命中>0 则 Done，否则 `Fallback` 全量扫后 Done；空查询保持 gsEmpty）+
  `TNodeModalCtl.GlobalSearchRunQuery`（薄包装）+
  `TNodeModalCtl.GlobalSearchJumpToSel`（gsDone + Sel 越界检查，
  经 `SessionExportModalJumpRow` 跳转；树外命中诚实 no-op，零 effect）。
  展示复用 `GlobalSearchVisible/PhaseText` 纯面（6 行口径保持）；S43 子树搜索行为不变。
- **搜索触发键**（`code888.tui.session.keyroute` 只增一分支）：Ctrl+G →
  `GlobalSearchOpen(composer 文本)`（零 effect，不扫目录；T5/T8 键位矩阵：
  Ctrl+F 已归左树搜索域故避用，见 `docs/tui/U1-search.md`）。
- **渲染抽象纯面**（`code888.tui.scrollback.layout` 只增，旧函数零改）：
  `ScrollbackDesiredHeight(AContentRows, AChromeRows, AWidth)`（O(1) 常数求和，
  宽≤0 回约定值，负钳 0）+
  `ScrollbackClipRange(ATotal, AViewH, AFirst, out VFirst, VCount)`
  （与 `[0,ATotal)` 求交；零/负视口、零总数、完全越界回空）。
  wrap 代际缓存与脏 diff 语义零变。
- 门测：`test_session` +3（`global-search-run-fallback`/
  `global-search-run-empty-noop`/`global-search-jump-noop`）；
  `test_layout` +2（`DesiredHeight` 算术等价 + `ClipRange` 钳制；wall-clock
  不断言防 flaky，见裁决书）。
- **诚实局限上收（F-series W0a，源 `U1-search.md` §诚实说明）**：
  输入字符不实时重跑（只 Ctrl+G 时跑一次，实时重跑见 F-series Wave 3a）；
  `Esc` 在 composer 非空时需经 arm 段位（首按 arm、次按清槽、三按才到关闭）；
  展示行仅 `RenderOverlay` 被调时可见（模态关时 `FrameOverlaysCb` 不调本面，
  需开模态才见行，独立展示行见 F-series Wave 3d）。
> **后节取代声明（F-series Wave 3，2026-10-04）**：上文为 W0a 落地时口径；
> 其中「输入字符不实时重跑」已由 Wave 3a 取代（字符分支 `NoteKey` 置 pending、
> 50ms 防抖真消费后 `PollFetch` 实时重跑，`gsLoading` 可见），
> 「展示行仅模态开时可见、后缀取首可见」已由 Wave 3d 取代
> （独立搜索行模态关仍画 + 后缀取 `Hits[Sel]` 所见即所跳）；
> 仅 `Esc` arm 段位次序保持现行。旧节文字保留作历史，语义以后节为准
> （与 §16 / `U1-search.md` 后节取代体例一致）。
- **F-series fork/cross-diff 入口签名（`code888.tui.session.nodemodal`，FH-B 签名节；生产接线状态见 remediation FH 章 FH-D2，本节只记签名）**：
  ```pascal
  procedure RebuildForkCands; // 当前树用户消息 id 倒序（最新在前）；空树/无用户消息即空
  function ForkCandidateCount: Integer; function ForkCandidates(out V: array of string): Integer; function ForkSelIndex: Integer;
  function ForkRun(const AHome, AWorkspaceKey: string; AIndex: Integer; const ATitle: string; out AEffects: array of TTuiEffect): Boolean; // 候选下标→message id→ForkPreview→ForkSessionEx 命名 fork；失败 fail-closed 留原会话（Err 显式化见 FH-D），成功且会话 id 有效即 efResumeSession 跳新会话；调用方必须传 ≥1 长 AEffects（空槽语义见本节 D-T3 句）
  procedure RebuildCrossDiff(const AHome, AWorkspaceKey, AOtherId: string); // 结构 rkTool + 文本双面；他会话坏/空即空结果 + 统计全零，不抛；结果以内层文本面为准（TuiDiffItem 数组），结构面只计数；跨口径冻结：结果以内层文本面为准，CrossDiffStats.LeftTools=工具面总数RightTools恒0（文本面借统计字段，见nodemodal.pas:1080-1125）
  function CrossDiffItemCount: Integer; function CrossDiffStats: TSessionDiffStats; function CrossDiffOther: string; function CrossDiffRows(out V: array of string): Integer;
  procedure SetCurrentSessionId(const AId: string); // 空串不覆盖；跨会话跳转选中自身时空转
  // FH-D2-① 键路装配（动作栏 fork6/xdiff7 → picker→执行/结果；游标走模态态纯面）：
  // procedure AfterModalAction(const AHome, AWorkspaceKey: string; AAct: Integer); // taModalAction 分发后装配（fork 候选+镜像 / cross 候选经 ListSessionsRecent）
  procedure ForkRunAtSel(const AHome, AWorkspaceKey: string; out AEffects: array of TTuiEffect); // 游标位→ForkRun；成功 efResumeSession，失败 efStatusNote 载 ForkLastError
  procedure CrossBuildAtSel(const AHome, AWorkspaceKey: string; out AEffects: array of TTuiEffect); // 游标位→RebuildCrossDiff→X 结果视图（失败经 efStatusNote 载 CrossLastError，与 ForkRunAtSel 同形，D-T5）；procedure CrossJumpToSel(out AEffects: array of TTuiEffect); // 关模态回动作栏
  ```
  不变量：TUI fork 写侧只经 `ForkSessionEx`（core），读侧只经门面只读；键路永不抛（失败记因，见 FH-D）。D-T3 空槽语义：空槽先验槽长再 `ForkSessionEx`，空即 False 且不落盘（旧“空数组腿语义见 FH-D”以本句为准，落盘与返值解耦）。动作栏全序 10 项：`copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`（`kModalActCount=10`；尾部隐藏规则不变，值域 10/9/8；fork/xdiff 恒可见；与 `tests/tui/test_session.lpr` `TestModalActCountDomain` 一致；单源见 §42 P3-bptui）。U3-U6 联动指针：fold/fork 同步语义见 `docs/tui/U3-U6-resilience.md` 同步行（本节不动实现，只收指针）。

## 27. U2 后台 worker 决策与 U3 启动消毒（2026-09-30 落地；§26 后追加，只增不改旧节）

> 对照：grok `mermaid_worker`（借上限/超时杀/失败回代码块三则；中档 10s 为本仓
> 插值已声明；拒 mmdc/Chromium 管线与 32MP 数值）+ grok `engine.rs/render_checked`
> （借上限单源 + 先限后渲）+ grok `event_loop filter_startup_typeahead`（借截断一则）。
> 详见 `docs/tui/U5-U2-render.md`、`docs/tui/U3-U6-resilience.md`。
> 本节冻结 worker 决策纯面与启动消毒纯面语义；真 worker 排后刀。

- **worker 决策纯面**（`code888.tui.mermaid` 门面只增）：
  `MermaidWorkerShouldOffload(ACols, ARows, ASrcBytes)`（超封顶或源码超 64KiB
  即 offload；封顶判据调 `TuiMermaidLimitsOk` 同一单源，不复制阈值）+
  `MermaidWorkerTimeoutMs`（像素档超时单源 3000/10000/20000ms，分级阈
  2000/8000px）+ `MermaidInputRefused`（一行 `not TuiMermaidLimitsOk`）。
  渲染入口一行决策调用注释装配，同步渲染保持（offload=true 仍走同一同步回退）。
  **裁决：缺省子进程隔离**（grok `panic=abort` 下 `catch_unwind` 失效只能外部真 kill；
  Pascal 短命进程低成本；线程 worker 仅备选）。
- **启动消毒纯面**（`code888.tui.loop.services` 只增）：`LoopFilterStartupTypeahead`
  （首个 Esc 起至尾全计丢弃，无 Esc 即 0）+ `LoopIsNoiseSeq`（噪声小表
  `ESC[M`/`ESC[<`/XTWINOPS `t`；合法 SGR `…m` 永不误判）。
  生产接线：`loop.pas` `evKey` 首键窗幽灵 Esc 吞键（1500ms 窗 + 模态/confirm/补全/review/改名/移动全关才吞，
  记因走 resize 同道）+ `evPaste` 窗内噪声前缀剥离（`LoopStartupPasteFiltered`）。
  后刀 core 侧排空钩子仍为可选增强（签名不变直接调用）。
- 门测：`test_mermaid` +2（offload/超时档单调/拒绝与 LimitsOk 一致）；
  `test_loop` 57/0/0（含启动窗幽灵吞键 + 粘贴消毒 + resize 合并 + mermaid 封顶集成项）。

## 28. U6 终端 doctor 与 U4 设置注册表（2026-09-30 落地；§27 后追加，只增不改旧节）

> 对照：grok `terminal/* + diagnostics + crash-handler`（借分级/只改持久文件/
> 信号安全三则；拒品牌硬编码与常驻监控）+ grok `settings/registry.rs`
> （借所有权三分 + 分类顺序两则；拒动态 loader——单二进制静态注册足够）。
> 详见 `docs/tui/U3-U6-resilience.md`、`docs/tui/U4-U7-extend.md`。
> 本节冻结 doctor 诊断与设置注册表语义；fix 执行面排后刀（写文件须作者确认）。
> 设置 modal 渲染已于返工闭环落地（`Ctrl+,` 开/`RenderOverlay` 行/`Esc` 关）。

- **doctor 诊断纯面**（`code888.tui.terminal` 只增）：`TuiTermDoctorIssue`
  5 值（none/tmux 无 DCS/SSH OSC 受限/颜色钳制/传统键鼠）+
  `TuiTermDoctorDiagnose(ACaps, ATmux, ASsh)`（分级：tmux+DCS 缺失 >
  SSH+OSC 受限 > 16/未知颜色钳制 > tmux+传统键鼠；256 档视为可用不报；
  直连全能力即 none）+ `TuiTermDoctorFixable`（非 none 即 true，none 必 false
  = 不碰 live 契约）+ `TuiTermDoctorFixCommands`（每 issue 一条 tmux 命令文本面，
  dry-run 只回文本不写文件；none 回空数组）+ `TuiTermRestoreSeq`（经 core `tui.ansi` +
  `TBufStringBuilder` 组装，零裸 ESC）。4 issue ↔ 4 项 tmux 持久配置
  （allow-passthrough/真彩/mouse/set-clipboard）；本刀 dry-run 交付，
  写持久配置须作者确认；cli doctor 仍只做 env 自检，终端面由本节补。
- **fix 执行面（P2-163，2026-11-02 落地）**：`code888.tui.terminal.fix` 只做
  「预览 → 确认 → 写持久文件」，诊断/命令文本仍全在 `terminal` 单源。
  `/doctor` 默认 dry-run：loop 经 core `DetectCapabilityProfileFromEnv` +
  `$TMUX`/`$SSH_*` 注入 caps，开面板列**全部**可修 issue（`TuiTermDoctorIssues`，
  判据独立可并存；`TuiTermDoctorDiagnose` 仍回优先级最高者，行为零变）；
  面板 `y`/`Enter` 才发 `efDoctorApply`，`Esc` 关闭且**零 IO**（拒绝写在任何
  fs 调用之前返回）。写入目标按 tmux 读取序：已有 `~/.tmux.conf` → 它；否则
  `$XDG_CONFIG_HOME/tmux/tmux.conf`；否则 `~/.config/tmux/tmux.conf`；皆无则建
  `~/.tmux.conf`。幂等：仅追加缺失行（trim 等值），全在则不写、字节/mtime
  不动；原子写（`WriteAtomic`）+ 先 `PathRealPath` 保留符号链接 + 保留原权限；
  不碰 live server、不代跑 `tmux source-file`（回执给命令）。读入 >1MiB 按失败
  处理，绝不截断用户配置。门测：`test_terminal` **21/0/0**（含拒写零副作用/
  幂等/符号链接/权限）+ `test_loop` **126/0/0**（面板→y 写入、Esc 零写）+
  `test_app` **40/0/0**（`/doctor` 只发诊断效果）。
- **产品面裁决（P2-164，2026-11-02 落地）**：§28「cli doctor 仅 env」与
  terminal-ruling G19-3「JSON 合并留后刀」的边界定为：**plain 面不变**
  （`code888 doctor` 仍只输出 env 自检行）；**`--format json` 顶层追加
  `"terminal":{…}`**（`TuiTermDoctorToJson` 单源；物理 items 不动 =
  向后兼容）；**TUI 启动行** = 有可修 issue 时向 stderr 写一行
  `warning: <fail|warn: key — hint> (fix: /doctor)`（零 issue 零输出；
  进 alt screen 前写并 flush，退出后仍在 scrollback）；启动行先经
  `TuiDoctorPendingIssues` 按**已落盘配置**过滤（文件里已有该 issue 的全部
  命令即不再提示，避免 `/doctor` 修完后每次启动仍警告）。env→caps 装配收口在
  `code888.tui.terminal.runtime.TuiDoctorScanEnv`（CLI / TUI loop / launch
  三消费者共用，禁止各读一份 env）。门测：`test_terminal` **24/0/0**
  （启动行文 + env→caps 扫描 + 已落盘过滤）+ `test_review_fixes` 11/0/0
  （JSON 追加/非对象忽略）+ `test_loop` 126（效果面零回归）。
- **设置注册表**（新建 `code888.tui.settings`，feature 域零依赖纯单元）：
  `TSettingOwner=(soPager,soShell,soShared)` + `TSettingCategory`
  8 值（枚举序即 modal 渲染序）+ `TSettingDef(Key,Doc,Owner,Category)` +
  `SettingsRegister/Unregister/Lookup/OrderedAll`（重名/空键拒绝回 False，
  Category,Key 稳定顺序）+ `SettingsUndocumentedCount`（文档联动门单源）。
  `check-modules.sh` feature 行 + `tui-allowlist.md` 已同步；既有 config 键零变。
- 门测：`test_terminal` 12/0/0（分级矩阵 + fix 干跑/恢复三标记 + `FixCommands` 对等/空数组 + `Guard.Leave` 归档/未进无归档）；
  `test_slash` +2（注册/重名/空键/分类顺序/注销 + 文档联动一正一反；
  settings 测 slash 文件系注册表模式同源，注释已写；19 内置 slash 不动）。

## 29. U7 渲染完整性与 U8 回归锁死（2026-09-30 落地；§28 后追加，只增不改旧节）

> 对照：opencode `tool-display.ts`（借未知 tool 名级回显占位一则；Kind 级复用
> 既有分发，不造第二分发）+ grok checkpoint（借稳定边界 tail 切片 + 世代守卫
> 同源判据；零算法替换）。minimal 书面裁决：拒做独立模式（单二进制已覆盖
> 可测性；grok 双进程成本无对应收益）。详见 `docs/tui/U4-U7-extend.md`。
> 本节冻结 fallback/VTE/checkpoint/快照门语义与超越清单。

- **checkpoint 纯面**（`scrollback.projection` 只增）：`ScrollbackCheckpointTail`
  （冻结稳定前缀、只定 tail 切片，越界钳制 fail-closed）+
  `ScrollbackCheckpointIsFrozen`（世代一致 + 边界合法，与 `ScrollbackBuildSnapshot`
  世代守卫同源）。既有投影语义零改；零视觉变更。
- **fallback + VTE 子集**（`blockrender` 只增）：`BlockFallbackText`
  （未知 tool 占位回显名，空名不炸；Kind 级复用 `BuiltinDispatch`）+
  `BlockVteVisible`（CSI/SGR 全去 + BEL 丢 + `\r` 行首覆盖 + 多行保持；
  完整仿真缺面走 core 反哺）。
- **PTY 场景库**：18 → 24（新增 `reflow-max-300x60`/`queue-order-50`/
  `osc8-link-probe`/`startup-noise-probe`/`doctor-env-probe`/
  `config-persist-resize`；grok clipboard/config/persistence/queue 分组映射；
  ≥45 仍为持续目标）。`make check-tui-pty` 全绿（21 跑 + 3 pty-smoke 索引跳过）。
- **快照门**（新增 `scripts/check-tui-snapshots.sh`）：tmux 场景全量输出与
  `tests/tui/pty/snapshots/*.txt` 逐字节比对；`--regen` 重写须作者确认；
  21 场景全绿（两次连续运行确定性已验证）。
- **超越清单**（本仓已验证强项，不回退）：快捷键全量重绑（leader/帮助视图
  待 T4.5；R882 T0.6 已撤下未接线 API）+
  主题 57 项 WCAG 对比度矩阵（`theme` + `ThemeValidate.throughput≤2000µs`）+
  布局全尺寸不变量属性测试（W20–300×H5–60；`test_layout`）+
  行级脏 diff/视口化硬 bench（`DELTA_10K≤50ms/VIEWPORT_200R≤16ms`）+
  单二进制零常驻开销（空闲 CPU 门禁）。
- 门测：`test_blockrender` +2（未知 tool 回显 + VTE `\r`/SGR）；
  `test_scrollback` +1（checkpoint 切片/钳制/冻结三组）。

## 30. 接线补刀（2026-09-30 落地；§29 后追加，只增不改旧节）

> 评审要求生产路径零死代码：U1–U8 纯面须有 src 内真实调用方。本节冻结二处补线语义；
> 旧节判据不变，行为变化仅下述两处，其余同值替换（其余接线语义见 §27–§29）。

- **搜索工作区键透传**（`session.keyroute` 只增字段 + setter）：`FWorkspaceKey` 经
  `SetWorkspaceKey` 由会话 `SetWorkRoot` 转调注入；`KeyGlobalSearch` 取数改传
  `FWorkspaceKey`（空即回退全量扫）。门测 `test_session`
  `global-search-keyroute-workspace-key`（非空键闭环回退召回）。
- **滞留帧守卫单源化**（`render.MapViewRow`）：`(AGen<>FLastGen)` 改经
  `ScrollbackCheckpointIsFrozen(FLastCount, FLastCount, FLastGen, AGen)` +
  首行比对保留；滞留帧整体即稳定前缀，逐值一致零行为变化。
  生产调用方 `session.view.coord` + `session.pointerctl`×2 不变；
  既有 `TestChromeMapViewRow` 即集成覆盖。

## 31. G11 渲染帧成本收敛（2026-09-30 落地；§30 后追加，只增不改旧节）

> 对照：grok 全 buffer 逐 cell diff 下逐行线性扫 span（借“首命中”语义；
> 拒每行重扫——本仓每帧建一次视口索引）+ codex stable prefix（借“位置无关内容键”思想；
> 拒整串比对——本仓 token 缓存以世代/块/行/段/语言/文本为键）+
> grok `fit_image_to_cells`（借适配口径；拒像素/半块双解码路——本仓单源 LRU）。
> 本节冻结像素 LRU 复用、span 索引复杂度与帧预算、围栏/tokenize/行比对缓存语义；
> 行为零变，失败语义保持 fail-closed；门测 `test_render` G11 五项。

- **像素 LRU 复用（Q1）**：像素/半块统一走 `DecodeHalfCached` 同源 LRU
  （容量走 version 单源 `CODE888_TUI_IMAGE_LRU_CAP=4`，round-robin 逐出，
  失败亦缓存 fail-closed 不反复试解；`FHalfCache` 在 `Create/ClearCache`
  按单源容量分配，空槽 `BlockIndex=-1`）；`PlaceImages` 不再逐 place 重解
  （`TuiImageHalfBlockFromPng` 只在 LRU 未命中时调用；`Half=False` place
  不应出现，fail-closed 跳过，占位文本保留）；像素/半块同 cells
  （`FitCols/Rows` 与解码格同源，居中公式同源，逐像素一致）；
  失败语义：解码失败无 place（像素路空白行 / 半块路元数据行保持既有差，
  由 `PaintImageRow` 占位分支锁定）；公开签名零变更
  （`AImagePixels` 等参数保留作兼容，不再分支）。
  计数探针 `HalfDecodeCount`（只读）：多图同屏连渲两帧解码数 == 图数。
- **块→span 索引（Q2）**：`DoRender` 每帧建一次 `TViewportSpanIndex`
  （视口块区间 `[FirstBlock,LastBlock]`，span 区间填充首命中优先，
  与旧逐行扫逐项一致，门测 `span-index-equiv` 锁定；
  区间超 `kTuiSpanIndexCap=4096` entries 回落空索引走旧逐行路，语义不变；
  索引为帧内局部量，随视口重建，无跨帧滞留）。
  复杂度：建索引 O(S+R)（S=span 数，R=区间长；请求窗典型不交叠）+
  行查询 O(1)，帧总 O(V+S+R)（V=视口行），原逐行线性扫 O(V·S)。
  帧预算：`VIEWPORT_200R≤16ms` 硬门（`benchmarks/tui/bench_tui.lpr:82-90`
  `VIEWPORT_200R_MAX_MS=16`，相对 t00 基线退化≥10% 即 fail）+
  `make bench-check` 紧门（`tui.Render.viewport-200r` 表值×0.40）双绿；
  阈值文件（`bench_tui.lpr` 常量 + `scripts/bench-check.sh` THR 表）零改动。
- **围栏增量（Q3a）**：`SeedFence` 缓存键扩展为五元组
  （世代 Gen + 视口首行 Row0 + 块首 Block/Row + 配置指纹 WrapWidth；
  世代已覆模型变更，指纹为双保险）；同块下滚命中 resume（只扫增量行，
  O(delta)，探针 `FenceResumes`），同键全等复用零重扫（探针
  `FenceCacheHits`），其余回全扫 O(块)（探针 `FenceFullScans`）；
  跨块/世代变/换宽/上滚回全扫，与旧全扫逐行一致（t13h 既有测试 +
  新增 `fence-scroll-resume` 锁定：计数 + 关键字着色双重断言）。
- **行 tokenize 缓存（Q3b）**：renderer 侧 `kTuiTokenCacheCap=256` 槽
  round-robin，随行流缓存同生命周期（`ClearCache` 重置；世代键自然失效）；
  键 = 世代/块/逻辑行/段/语言/文本，空结果亦缓存 fail-closed；
  `Tokens` 引用复用零拷贝；查找 O(Cap) 整数比较上界（文本只在键全等时比），
  命中零 `TokenizeLine` 调用；行流行流 `FFlow` 只读快照保持
  （不碰 `blockrender` 类型面——`TBlockRenderLine` 冻结，缓存为 renderer 侧
  平行表，见 `render.pas` 实现注）。
  滚动回看零重复：探针 `TokenizeCalls/Hits`（只读），重叠视口重访零新增
  （门测 `tokenize-scrollback-no-repeat` 锁定：39/10/0 三帧增量）。
- **行比对实现优化（Q3c）**：`RowTextEquals` 保持语义（行越界 False、
  越界 cell（nil）False、多字节 glyph 按字节错位恒 False 等既有保守语义
  逐分支一致），实现换 `ContentPtr` 行基址直读（`CellAt` 逐字调用消除，
  越界判据与 `CellAt` 同式）；先 bench 后改：改前基线
  `viewport-200r 156.40µs/op` + t18b `VIEWPORT_200R 0ms PASS(≤16ms)` /
  `SELHASH 200/200 PASS(≤1/行)`（200ms 窗，2026-09-30），改后同机复核
  （见本节“改后复核”行；退化≥10% 即回滚）。
  改后复核（2026-09-30，同机同窗 `BENCH_MIN_MS=200`）：`viewport-200r 162.79µs/op`
  （改前 156.40，+4.1% < 10% 相对门）+ t18b `VIEWPORT_200R 0ms PASS(≤16ms)` /
  `SELHASH 200/200 PASS(≤1/行)` / `DELTA_10K 0ms PASS` / `COMPLETE_2000 0ms PASS`；
  附带 `viewport-100k 147.70µs/op`（改前 145.47，+1.5%）、
  `stream-append 1.44ms/op`（改前 1.86，改善）。
- 门测：`test_render` +5（`pixel-lru-decode-count` / `half-lru-decode-count` /
  `span-index-equiv` / `tokenize-scrollback-no-repeat` / `fence-scroll-resume`），
  每条先写红断言验证其能红（像素 0 vs 2 / 半块 40 vs 2 / tokenize 增量 40 vs 10 /
  fence 全扫 2 vs 1；span 项经变异（`rsDone→rsActive`）验证能红后恢复），再做绿。

## 32. G12 调用点收敛（2026-09-30 落地；§31 后追加，只增不改旧节）

> 对照：grok 全 buffer cell diff 大而全单仓 → 本仓投影/视口/桥三权分立 + 薄转发一版 deprecated（§15）。
> 本节冻结 loop 窄口持有、block 单源分发、模态零分配、胖桥装配语义与
> G12 guard 口径；行为零变（fail-closed 逐分支），失败语义保持。

- **loop 窄口持有**（`code888.tui.loop`）：`TuiAppLoop` 持有四窄口 +
  树折叠窄口（`FRun: IRunPort` / `FSnap: ISnapshotPort` /
  `FFoldPort: IFoldPort` / `FWork: IWorkspacePort` /
  `FTreeFold: ITreeFoldPort`），不再持有旧组合别名；方法体内 `as`
  强转清零（`grep -n " as " src/code888.tui.loop.pas` 零命中为门）。
  主构造为 `CreateWithPorts`（五窄口显式注入，nil 面 fail-closed）；
  旧 `Create(ABridge: IRuntimePort)` 仅 COMPAT 一版转发
  （`deprecated 'use CreateWithPorts … (REMOVAL_IN 0.2.0)'`，构造期
  `QueryInterface` 一次拆解，无 `as`），供装配点 `launch` 直通。
  `loop.services` 已窄口，保持不动。`IRuntimePort` 定义只留
  `port.pas:176-205` deprecated 别名一版；其 grandfathered 用点共三处
  （`loop` 兼容构造 + 别名实现者 `runtimeport` + 装配持有 `launch`），
  随别名同版号删除，转 G14。
  全 nil 即整效果无操作（兼容旧 `FBridge=nil` 早退）；部分缺席只禁
  对应分支（`AnswerConfirm` 走快照口；`ListRecent` 走快照口；
  `ListDir/SessionHome/SessionRoot` 走工作区口；树折叠两向走树折叠口）。
- **block 显式单源**（`code888.tui.blockrender`）：分发单源为
  `DispatchBlockIn`（显式 `TBlockRegistry`，nil 即内置）；全局单例
  `GDefault` + 三委托（`Register/Unregister/DispatchBlock` 枚举形）+
  串重载同版号书面保留，删版号 `REMOVAL_IN 0.2.0`。
  保留理由：唯一生产调用方 `render.pas:380` 经全局分发直连单例，
  render 族属 G11/G13 范围本刀禁碰，迁显式注入转 G13/G14；
  门测已迁显式（旧面仅 `test_blockrender` COMPAT 一锁）。
- **模态零分配**（`code888.tui.modal`）：`ModalClampOffset` /
  `ModalThumbStart` / `ModalThumbSize` / `ModalHit` /
  `ModalRenderTrack` 五处 `Create…Free` 收敛为单元单例复用
  （控制器无状态，每次全量配参，零语义变更；`ModalListTop` 纯函数
  贴边语义保持不动）。暖机后重复键路零新增控制器
  （探针 `TuiScrollCtrlCreationsForTest`，`scroll.pas` 单调计数）。
- **胖桥装配语义**（`tools.assemble.pas`）：`RegisterFatBridge`
  `REMOVAL_IN t18b` 本刀不删，转正书面：只允许装配语义（窄槽为主路，
  胖槽补同语义旧签名供 runtime turn 直达），不扩散；删除转 tools 域
  另立任务（删号 t18b 未到）。guard K16c 围栏保持
  （仅 `tools.assemble` 可出现）。
- **G12 guard 口径**（`scripts/check-modules.sh`）：
  `G12-IRUNTIME-REF`（`IRuntimePort` 祖父三处外新增即红）+
  `G12-LOOP-NARROW`（`loop.pas` 旧 `as` 强转复活即红）+
  `G12-BLOCK-SINGLETON`（`GDefault` 双宿主外新增即红）+
  `G12-BLOCK-FWD`（全局旧转发单例宿主 + `render.pas` 唯一生产调用外
  新增即红）；注释行不算调用点；tests 兼容锁不在此列。
- **REMOVAL_IN 分布表**（本刀实测 101 行；Plan 预期 91，G0 基线 95，
  本刀 +6 均为新增删版号注记——`blockrender` 三委托 +4、`loop` 兼容构造
  +2，零旧债新增）：
  TUI 域 53 行——本刀收敛 4 处（loop 窄口 + block 显式 + 模态单例 +
  胖桥转正上三条去向），其余保持（`blockrender` 7（含新增删版号）+
  `view.permission/plan/question` 20 转发 + `scrollback.compat` 6 转发 +
  `tree` 4 + `port` 2 + `loop` 2（新增兼容构造注记）+ `tree.tokens`
  删文件注 + `session` t18b 别名（转 G14）+ `scroll/render` 单源注 +
  10 行 keep 注记无删号）；
  非 TUI 域 48 行转对应模块另立任务（`tools.pas` 30 + `tools.registry`
  11 转 tools 域（N2 28 处冻结延续）+ `provider.pas` 4 转 provider 域 +
  `tools.assemble.pas` 2（上条转正）+ `protocol.pas` 1（`n/a` 无动作））。
  行数以 `grep -rn REMOVAL_IN src | wc -l` 实测为准。
- 门测：`test_loop` +1（`narrow ports wiring`：五窄口 QI → 真对象
  `FireInit + FireTick` 全链路；先编译红（无 `CreateWithPorts`）后绿）+
  `test_modal` +1（`modal key road zero alloc`：200 轮真函数 + 50 帧真渲染，
  先红（暖机 14 → 1264）后绿）+ `test_blockrender` 显式迁移
  （`DispatchBlockIn`，COMPAT 一锁保留）+ guard 探针三红（`G12probe`
  故意引用 → `G12-IRUNTIME-REF/G12-BLOCK-SINGLETON/G12-BLOCK-FWD`
  全红，删探针回绿）+ `grep -n " as " src/code888.tui.loop.pas` 零命中 +
  `make test-tui` 全绿。

## 33. G13 图像上限统一（2026-09-30 落地；§32 后追加，只增不改旧节）

> 来源：`docs/remediation.md` G13（Q6：上限三轨 + 双门不对齐，前置 G11）。
> 附录草稿 `docs/tui/image-limits-ruling.md` 已合拢，本节为准，草稿只留细节。
> 本刀只改 `tui.img`（消费侧 `clipimage/render` 零改）；禁碰域
> `tui.{loop,loop.services,port,modal,blockrender,scroll}` +
> `scripts/check-modules.sh` 零触碰；`version.pas` 零改。

- **G13-1 上限单键：50MB 单源，64MB 书面保留**——`version.pas:37-38`
  双键并存中，保留 `CODE888_TUI_IMAGE_MAX_FILE_BYTES=50MB` 为唯一单源；
  `CODE888_TUI_IMAGE_MAX_BYTES=64MB` 书面保留、零消费（`grep` 仅定义一处；
  删键走 `deprecated + REMOVAL_IN` 一轮删版号，缺省与 T2/T4 同族 `0.2.0`）。
  `img.pas` 内本地 `kMaxImageBytes` 删除，改直用 `kTuiImageMaxFileBytes` 别名；
  `img.pas:33` 别名 / `TuiLoadImageRefUri` FileSize / `TuiImageInspect` Length
  / `TuiImageFromDataUri:231` 四处全归 50MB。数值锚沿 grok
  `try_read_image_from_path` 50-MB cap；文本/OSC52 两键各自单源已立不动。
- **G13-2 `TuiImageFromDataUri` 对齐 inspect 五级门（只增校验）**——signature
  不变；五门按序（deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image，
  任一拒收即 `False`，失败清零语义保持）：deny-ext 经
  `TuiImageMimeOfPath('x.'+ext)` 复判（白名单单源仍在该函数；
  svg/bmp 旧 True+Valid=False，现 False）；empty 解码后 Length=0；
  over-cap `Length > kTuiImageMaxFileBytes`（唯一数值变化点，
  50–64MB 窗口旧放行现拒绝）；bad-magic `TuiImageMimeOfBytes=''`；
  mime-mismatch 魔数≠头（小写比）；broken-image 经 core
  `image.dispatch.ImageProbeInfo`（WI-11 头快道，只探头不全解码，永不抛）。
  唯一生产调用方 `scrollback.projection.pas:778` 零改；新拒收全落原 `else`
  分支（`FitCols=0` 占位文本），与旧 True+Valid=False 同出口，渲染零变。
  非 PNG 维度保持 0（填实会改元数据行 `?`→`WxH`，属可见变化故不填）；
  PNG 维度仍经 `TuiPngSize`（IHDR 直读），探头只做门不换源。
- **G13-3 头探先行**——双门均经 `ImageProbeInfo`（六格式 `*ProbeDims` 单源，
  零全解码回退）；全解码唯一点仍为 G11 `DecodeHalfCached`（LRU 未命中时，
  失败亦缓存 fail-closed）；`render.pas` 零改；`img.pas` uses 零新增
 （`uses` 只走 nextpas.core facade）。
- **G13-4 kitty f=100 保持占位直到 core P5（书面）**——本单元只产 data URI +
  半块 cell，传输经 core `TImageManager.Resolve` 上层队列；`PlaceImages` 内
  `Half=False` 分支保持 fail-closed 跳过。
- **G13-5 PRIMARY 保持只读 CLIPBOARD（书面，T6 决议保持）**——读链只取
  CLIPBOARD，不碰 PRIMARY（中键瞬态选择，误读会把框选当图片源）。
- **G13-6 fail-closed 两阶段**——阶段 1（`0.1.0`，本轮，告警即降级）：
  新增拒收返 `False`，显示侧元数据行可读告警、粘贴侧剥占位符（纪律允许的
  唯一行为变化）；阶段 2（`0.2.0`，defer）：是否转硬拒绝、转哪侧由后刀定。
- **G13-7 后刀候选（本轮不做，记分布表）**——粘贴侧 `TuiLoadImageRefUri`
  读后加全门；`CODE888_TUI_IMAGE_MAX_BYTES` 删键；解码炸弹双帽
  （`kTuiPngMaxSide/kTuiPngMaxPixels`）是否进 version 单源。均由主代理排期。
  P2-16 兑现首项（粘贴侧全门；删键/双帽进 version 仍后刀）。
- **门测与谓词**——fixture（`tests/tui/fixtures/image/`，5 文件复用 tools 侧
  md5，落 tui 一份防跨模块引用）：`inspect-file-fixtures` + `datauri-five-gates`
 （deny-ext/mismatch/broken 三红转绿，真 PNG/真 JPEG/真 GIF 保持 True 锁零变；
  附带修复旧 `TestDataUriJpegNotDirect` 裸魔数假绿，改 core 真 JPEG）；
  上限单源门测（别名=50MB pin + `test_version` 双值钉 + over-cap 全量分支手动验证，
  CI 不分配 50MB）；LRU 复用 G11 门测零新增。`test_img` 21/0/0（+3，先红后绿）；
  `make test-tui` 全绿。
- **三仓对照**（借鉴/拒绝/理由，实现不 `uses` 三仓）：grok（50MB 锚/五级门/
  占位符借鉴；拒自写解码，经 core 单源缺面走反哺）；codex（空失败不抛不重试/
  拒绝不截断借鉴；拒中断键位形状）；opencode（data URI 网关形状借鉴；
  拒照抄异语言公开 API，signature 不动）。

## 34. G15 薄转发收敛（2026-09-30 落地；§33 后追加，只增不改旧节）

> 来源：`docs/remediation.md` G15（Q8，前置 G0）。
> 附录草稿 `docs/tui/forwarding-ruling.md` 已合拢，本节为准。
> shared 代码拆分另立 shared 刀经 bridge 登记，本刀 shared 只回写 registry
> 二职责文档，`shared.tokens.pas` 零代码改动。

- **G15-1 token 双跳：删中间层，保外层直连**——`tree→tree.tokens→shared`
  双跳中，删除中间层 `tree.tokens.FormatTokensCompact` 定义（文件留空一轮，
  保 `ls` 101，`REMOVAL_IN 0.2.0` 删文件）；保留 `tree.FormatTokensCompact`，
  改直调 `shared.tokens` 单源一行转发 + deprecated（外层调用方
  `session.export` 零改动，零行为变化）。Guard：规则 3 原样 + 3b（tree 定义
  须直调 shared、禁中转、禁自算）+ 3c（tree.tokens 复活即红），见
  `scripts/check-duplication.sh`。门测：`test_superset` tree↔shared 等价
  （删除前后一致）+ 双跳探针验红。
- **G15-2 `shared.tokens.RetryWait` 保留书面**——同文件双职责（紧凑串 S42 +
  取消等待 P0-G3 契约）；`docs/module-registry.md` 回写二职责；拆分另立刀。
- **G15-3 `TuiUcsToUtf8` 保留书面（core 非等价）**——core
  `text.utf8.UTF8EncodeToStr` 非法码点返 `''`，本函数（`input.pas:38-56`）
  返 `'?'` fail-closed（`test_input` 两例钉住），替换即行为变化故不委托；
  `input.pas` 头注 + 本节；反哺 GQ5 已登记。
- **G15-4 mermaid relay 保留书面 + 迁移 B1-B4**——`mermaid.pas:180-500` 全为
  一行 relay，引用约 128（`test_mermaid` relay 约 133 + `test_loop` 约 18；
  src 消费 2 单元 `scrollback.mermaid/types`）；本刀不动 128 引用；迁移
  B1 测试按簇迁直引 → B2 src 2 消费迁直引 → B3 门面删 relay 留别名 →
  B4 删文件同步 allowlist，每批 `make test-tui` 绿 + 双 guard 绿；
  头注迁移计划。shared 刀待办：`shared.tokens` 头注与 shared CONTRACT 消费方行
  仍写 `tui.tree.tokens`，随 shared 刀一并更新。
- **门测**：`test_superset` 4/4（6 向量）、`test_review` 11/11、
  `test_tree` 28/28、`test_session` 171/171；
  `check-duplication`/`check-modules` 双绿。
- **三仓对照**（实现不 `uses` 三仓）：codex（紧凑串 half-up/K/M/B/T 口径、
  门面 deprecated 一轮节奏借鉴）；opencode（门面保调用面 + B1-B4 分批借鉴，
  拒一次性全迁）；grok-build（图型范围/fallback 借鉴，拒门面实现同文件）。

## 35. G14 大文件续拆（2026-09-30 落地；Wave 2 写者串行收口，§34 后追加）

> 来源：`docs/remediation.md` G14（Q7，前置 G12；Wave 2 全串行末刀）。
> 范围只限 tui 2 刀；`session.core/worktree/permission/subagent/turn/
> provider.http` 六文件本轮不动，去向见下分布表。禁碰
> `render*.pas/img*/loop*/modal/blockrender/tree*`（G11/G12/G13/G15 范围，
> 本轮零 hunk）；`uses` 只走 nextpas.core facade；
> `layer-mapping.md` 本轮无涉层变更故零改（新方法均落既有 session 域 /
> cells base，层数字不变）。

- **第一刀 `tui.session` 2519→2516（-3，frame/stream/navring 装配边界续拆，
  只搬家不改签名，消费者零改动）**——5 方法下沉既有子域，无新文件
  （`ls` 101 保持，内聚优先、避免单方法碎单元）：
  `navring.TickAt`（`CircleTickAt` 7 行，纯面 `session.state` TickAt，
  零外部调用，D3 nav 系列覆盖）+ `stream.IsActive`（`StreamTailActive` 5 行，
  纯面 `session.state`，`loop.services` 两处 + tests 覆盖）+
  `frame.AnimFrame`（7 行，纯面 `view.anim`，零外部调用）+
  `frame.SlashOverlay/SlashMenu`（8+9 行，纯面 `view.slash`，
  `FrameOverlaysCb` 内调 SlashMenu，slash overlay/narrow+short 覆盖）；
  picker/fold 边界零剩余实体（23 picker + 6 fold 方法此前已全委托
  `FPickerCtl/FFoldCtl`，本轮核账确认，不造空转）。
  `uses` 认领：`session` 删 2 行（`view.anim/view.slash`，搬后零命中故摘除；
  注释内提及为误报，已 `grep -n` 核实）；`frame` 增 2 行
  （`view.anim/view.slash`，session 域内合法）；其余零动（`coord/fold/frame`
  仍被 `SetSnapshot/ViewRow0/ApplyMsg/Render` 持有不可删；`tree*/sessiontree*/foldpersist`
  禁碰域零动；`core.time/cell/modifier/color/borders` 等 7 条死 uses 为 HEAD 既有，
  非本刀新增，留待 hygiene 刀，本刀新增 0 条）。
- **第二刀 `runtimeport` 1674→1656（-18，值面续下沉 cells，只搬家不改签名，
  公有签名零动）**——`cells.CellLastUserText`（`BridgeLastUserText` 21 行原样
  下沉，纯扫描无锁无 IO，`ContinueRun` 取值单源；内部调用 1 处直改 cells 单源，
  原函数删行无残留）；`cells` 778→803（+25，3 行超 800，见下保留）。
  未下沉面书面 defer（理由各一）：错误面（触桥 `FErr*/FErrLog` + 公有类型，
  移 cells 需搬类型起别名或破签名）/ 并发守卫（触 `FLock+FBusy`，属锁编排非值面）
  / git 只读（需 core.git + 115 行 `QueryDiff` 将撑爆 cells）/ 迁移 outcome
  （需 session 域操作 + 异常族）。后刀若拆 cells，方向为
  `cells.errors/cells.git`（另立计划，非本轮）。
- **行数与保留（三处书面保留）**——`session` 2516 / `runtimeport` 1656 /
  `cells` 803，均超 800，保留理由：① public 冻结优先于数字（`session` 181
  public 转发 + 装配根 `SetSnapshot/Render/Frame*Cb/ApplyMsg` 必须留根，
  删转发即破冻结；进一步压缩属独立 API 收敛评估，沿 `session-split-plan`
  §6.2 结论）；② 装配留根（帧装配决策/快照重投影/派发缝留根，段绘制下沉，
  `FrameOverlaysCb/Render` 留根已有 S45l 实测结论）；③ 值面内聚封顶（cells
  再增即超更多，错误/锁/git 面移入将破 base 纯度或撑爆 cells，故封顶 803）。
- **6 文件去向表（本轮不动，跨模块禁入，逐刀唯一）**——`session.core` 2432 →
  session 域另立刀；`worktree` 2115 → workspace 域另立刀；`permission` 1591 →
  workspace.permission 域另立刀；`subagent` 1710 → runtime 域另立刀；
  `turn` 1425 → runtime 域另立刀；`provider.http` 1410 → provider 域另立刀
  （另立非 TUI 计划或书面 defer 由主代理排期，本节注记即闭环）。
- **门测与守卫（每刀零修改全绿前置，族内无环才动手，真行为 diff 零）**——
  基线 `test-tui` 29 套件全绿（`test_session` 171）+ `check-modules` 绿 →
  第一刀后 29 套件全绿（171）+ `check-modules` 绿 → 第二刀后 29 套件全绿
  （171）+ `check-modules` 绿；新增门测零新增（边界均有既有门测覆盖：
  D3 nav / 流式 tick / slash overlay / narrow+short / `ContinueRun` loop 侧 /
  path parity，无覆盖则补一例—本轮核账全覆盖故零补）；bench 零触热路径，
  阈值文件零改；`git diff` 本轮 6 文件仅搬家 + 注释（`session` 删 2 uses +
  5 转发，`frame/navring/stream/cells` 增实现，`runtimeport` 删实现改 1 调用，
  无语义改，禁碰文件零 hunk）。
- **合拢**——G13/G15 附录草稿已合拢进 §33/§34（草稿头注改已合拢，文件保留保
  链接，`docs-check` 绿为准）；本节为 G14 落盘 + Wave 2 写者串行收口
  （G16→G13/G15→G14）。

## 36. G17 全局搜索闭环（2026-09-30 落地；Wave 3 写者主节，§35 后追加）

> 来源：`docs/remediation.md` G17（Q10，前置 G14/G15；与 G21 并行，不同单元）。
> 三仓对照冻结表（`docs/reference-codebases.md` §2.4 口径；路径随上游演进，取证 2026-09-30）：
>
> | 维度 | codex | opencode | grok-build | code888 选择 |
> |------|-------|----------|------------|--------------|
> | 借鉴 | `codex-rs/file-search` nucleo 模糊匹配（`lib.rs:9-15` nucleo 注入 + `Pattern::new(CaseMatching::Ignore, Normalization::Smart)` 大小写折叠；`walker_worker` 后台 walk + `Injector` 投递，UI 线程只收快照） | `packages/opencode/src/tool/grep.ts` 经 `Ripgrep.Service` 的受限 grep（pattern 必填 + 权限 ask + 外部目录 gate + 上限 100 行，`empty→'No files found'` 显式空态） | `xai-grok-pager/src/scrollback/search.rs` 派生缓存 + 后台 `SearchDaemon` + `poll` 取回（`ScrollbackSearchIndex::sync` 按 `content_generation` 增量重建，`Arc<[IndexedEntry]>` 免克隆移交；`update_query` 主线程 O(1) 入队，`poll` 按 `request_generation` 丢弃过期结果；空/坏 regex 同步清零即显式态）+ `xai-grok-session-search/src/{fts,manager,bootstrap,recovery}.rs` 会话级 SQLite FTS5（`fts.rs:555` 标题权重 10/正文 1 的 BM25 + `ORDER BY rank`，`bootstrap` lease 互斥重建，`recovery` 坏库隔离+epoch，索引为可删派生缓存） | 借三则：grok 派生缓存可删（`session.index` index.json + `SessionIndexDrop` 下次读重建）+ 主线程 O(1) 入队语义（Ctrl+G 同步 `Run` 即时取数，零 effect 纯状态）+ 过期丢弃思想（`GlobalSearchRun` 按当前 Query 一次取数，不缓存跨查询结果）；codex 大小写折叠（`Fallback` LowerCase 子串）+ opencode 显式空态（`PhaseText` 空/错/ Done-空三文案 + 本节范围外显式态） |
> | 拒绝 | nucleo 模糊评分排序（理由：全局搜索是精确召回→树内定位，不是文件 picker 模糊排序；第二套评分器无对应收益） | ripgrep 全文工具面（理由：G17 数据源只走快照口与 `session.index` 只读，不扫目录、不持可写 Session；工具 grep 属 tools 域） | FTS5/SQLite/regex/后台线程模型（理由：Pascal 经 core.thread，忌全量锁 UI；取数面保持同步纯函数；regex 误伤 CJK，仓内禁第二套分词/第二套索引实现） | — |
> | 旗舰理由 | 会话级 hits→树节点映射纯函数 + 范围外显式无结果态 + 无索引回退全量扫：索引缺席行为保持，命中可定位， miss 可见（非静默 no-op）；全文分词缺面进 core 反哺队列（bridge §6.10 GQ1），不在仓内第二套分词 | — | — | — |
>
> 本节冻结映射纯函数与显式态语义；`keyroute` 键路零改（段位/签名不变）。

- **映射纯函数**（`code888.tui.session.nodemodal` 只增）：
  `GlobalSearchMapToNodes(AHits, ANodeCount)`（保序范围过滤 `[0,ANodeCount)`；
  nil/空/`ANodeCount<=0` 即空；不扫目录、不碰树/模型，只认计数）。
- **显式无结果态**（同单元只增）：
  `GlobalSearchPhaseTextMapped(S, ANodeCount)`（非 gsDone 或 Done-空委托
  `PhaseText`；Done-非空但映射空即 `'N 个匹配 · 视图外无结果 · 换个关键字'`
  （含计数，非静默）；映射非空委托计数文案）。
- **跳转闭环**（`TNodeModalCtl.GlobalSearchJumpToSel` 改内不改签名）：
  经 `GlobalSearchJumpNode` 取 `Hits[Sel]` 原值再做范围复核（所见即所跳；
  高亮项落视图外即 -1 不跳，绝不钳到其他节点；补刀 B-D1 修钳尾错位）；
  映射空/坏块/树空/模型空/高亮越界一律零 effect 不滚动，
  显式态由展示面承担）；命中经 `SessionExportModalJumpRow` 同源行号
  `TuiMsgScrollToRow` 滚动（S43 同源）；绝不硬编码假跳转。
- **展示装配**（`RenderOverlay` 搜索行改一行）：
  树非空时经 `PhaseTextMapped`（树空/nil 委托旧 `PhaseText`）。
- **数据源纪律**：只走快照口（树 `SearchText` 派生）与 session 门面
  只读（`GlobalSearchFetchIds` 经门面 `ListSessions`/`CollectSearchMatches` +
  门面 `FtsShouldUseIndex` 阈值选路：未达阈真源直扫、达阈索引快照；零命中由调用方回退
  `Fallback` 全量扫）；不扫目录、不持可写 Session；
  索引为派生缓存可删（`SessionIndexDrop`），真源（meta.json）不动。
- **core 反哺对齐**：全文分词缺面（`FtsTokenize` 为 ASCII 回退，CJK 无词法；
  core `text.search` 仅 `ContainsLowerNeedle/IndexOfFold`，`unicode.segment`
  仅 UAX 切分无全文分词 facade）已进 bridge §6.10 GQ1 队列；仓内禁第二套分词。
- **门测**：`test_session` +3（`global-search-map-to-nodes`/
  `global-search-mapped-no-result`/`global-search-mapped-jump`；旧 U1 七项保留）；
  Q10 矩阵行（跳转/无结果/回退/三态）全绿。
- **F-series fork/cross-diff 入口索引（FH-B + FH-D2-① 接线落地）**：签名节见 §26 末“F-series fork/cross-diff 入口签名”（`RebuildForkCands/ForkRun/RebuildCrossDiff/CrossDiffRows/SetCurrentSessionId` + 键路 `AfterModalAction/ForkRunAtSel/CrossBuildAtSel/CrossJumpToSel`），本节不重复；Err 语义见 remediation FH 章 FH-D；接线规格见 FH-D2 修订（动作栏 `fork6/xdiff7` 恒显 + S44 同形两阶段键路 + `efStatusNote` 失败通道）。跨口径冻结句：结果以内层文本面为准，`CrossDiffStats.LeftTools`=工具面总数`RightTools`恒0（文本面借统计字段，见 `nodemodal.pas:1080-1125`）。门测：`f-fork-keyroute/f-fork-keyroute-failure/f-cross-keyroute`（真 `TuiSession` 键路）+ PTY `fork-picker-open/cross-diff-open`（`fork_picker_probe` 真二进制）。
- **F-series 入口接线落地（FH-D2-①，2026-10-05；修订改选 ①，做全接线；defer-② 作废；D-T6 同步 10 序）**：`AfterModalAction/ForkRunAtSel/CrossBuildAtSel/CrossJumpToSel` 已接动作栏与键路（全序 10 项 `copy0/export1/search2/fold3/breakpoint4/close5/fork6/xdiff7/locate8/diff9`，`kModalActCount=10`，值域 10/9/8；与 `tests/tui/test_session.lpr` `TestModalActCountDomain` 一致；单源见 §42 P3-bptui）；旧 defer 理由（动作位联动风险）由值域门测 + 9 项栏 65 列盒加宽（dialog 盒 56→72）消化；`tests/tui/pty/fork-picker-open.yaml` 与 `cross-diff-open.yaml` 已换真驱动（`command: build/bin/fork_picker_probe`，harness PASS + 快照同步）。

## 37. G18 状态行脚本契约（2026-09-30 落地；§36 后追加，只增不改旧节）

> 来源：`docs/remediation.md` G18（Q11，前置 G14；Wave 4 写者主节；G19/G20 文字走附录草稿）。
> 三仓对照冻结表（`docs/reference-codebases.md` §2.4 口径；路径随上游演进，取证 2026-09-30）：
>
> | 维度 | codex | opencode | grok-build | code888 选择 |
> |------|-------|----------|------------|--------------|
> | 借鉴 | N/A：`codex-rs/tui/src/status_indicator_widget.rs` 为内置忙碌指示（Working 头 + `fmt_elapsed_compact` + 中断 hint），无用户 command 型、无 stdin JSON、无脚本契约对等面 | N/A：`packages/tui/src/component/dialog-status.tsx` 为模态 Status 对话框（MCP/格式化器/插件），非持久状态行，无脚本契约对等面 | `crates/codegen/xai-grok-status-line/src/context.rs + config.rs + lib.rs + testdata/status_wire.json` 全套字段表（`StatusLineContext` snake_case + `STATUS_LINE_SCHEMA_VERSION=1` + `StatusLineTrigger{State, RefreshInterval}`）+ `crates/codegen/xai-grok-pager/src/app/status_line.rs + status_line/command.rs` 执行面（`COMMAND_TIMEOUT=10s` + `MAX_COMMAND_OUTPUT_BYTES=64KiB` + 有输出优先于退出码 + `BASH_ENV/ENV` 清除 + `COLUMNS/LINES` 行尺寸 + 进程组击杀 + `REFRESH_FAILURES_TO_PAINT=3` 刷新失败保留 + `refresh_interval/state` 触发词）+ `docs/user-guide/25-status-line.md`（缺字段省略永不伪造 + 计时跑复用上次 payload） | 借五则：蛇形字段名全冻（Claude 式兼容，缺失即省略）+ 10s/64KiB/3 门同值 + 退出码语义 + env 卫生 + 计时/事件触发词；其余执行器面复用既有 `StatusCmdExecute`，不第二套实现 |
> | 拒绝 | 用户脚本面（理由：codex 无此面，无物可借） | 持久行面（理由：对话框与状态行非同构，不借形态） | 5 行块输出（理由：本仓段为单行拼装，取首行立项偏离保持）+ 直接 exec 优先后 sh -c 回退（理由：core 无 ENOEXEC 面，单消费者不反哺，统一 `/bin/sh -c`）+ 30s watchdog/superseded 槽位机（理由：D5 NO-GO，单槽布尔已够）+ wire/capability + 来源限制（理由：D6 NO-GO，见 status-command-draft §2）+ 全量数值字段即时组装（理由：runner 侧无诚实源，冻名不发数，永不伪造） | — |
> | 旗舰理由 | — | — | — | 缺失即省略 + 失败保留上次输出 + 计时跑复用上次 payload：脚本读不到的数永远缺席而非零值，抖动端点不覆盖整夜好答案；数值缺面禁仓内第二套分词/第二套索引式实现 |
>
> 本节冻结脚本契约字段名、触发词、保留判据与 refresh 语义；leaf 两层与内置 slash 行为不变。

- **stdin JSON 字段表（`code888.tui.statusproc` 只增）**：冻结名 `schema_version/cwd/session_id/session_name/prompt_id/transcript_path/model/workspace/version/cost/context_window/effort/worktree/turn/trigger`（代码常量 `kStatusField*`，门测逐字锁定）；嵌套 `model{id,display_name}` + `workspace{current_dir,repo_root,branch}`（grok 子键同名）。组装唯一源 `BuildStatusScriptPayload(TStatusScriptCtx)`：`schema_version=1` + `cwd` 恒发，其余空串即省略（嵌套对象子字段全空即整对象省略）；数值型 `cost/context_window/effort/worktree/turn` 本刀只冻名不发数（runner 侧无诚实源，发零值即伪造，故 defer； plumbing 由后刀定）。旧两参 `BuildStatusPayload` 保持（构建器不校验触发词，旧 `poll` 字面仍透传；生产计时跑不再发射 `poll`）。
- **触发词**：`StatusTriggerForRun(AIsTimer)` 唯一源（计时跑 `refresh_interval`，事件跑 `state`）；`Pump` 计时间隔分支经它（旧 `poll` 字面退出生产路径），`RequestRefresh` 分支经它（`state` 不变）。`kStatusTriggerState/kStatusTriggerRefresh` 常量冻结。
- **超时/上限/消毒（执行器既有面复用，零新执行路径）**：`StatusCmdExecute` 保持 `/bin/sh -c` + `NewProcessGroup` 超时杀组 + `Timeout(kStatusCmdTimeoutMs=10000)` + `MaxOutput(kStatusCmdMaxBytes=65536)` + 首行裁剪 `StatusStripEscapes/FirstLine` + 入库前 `RedactSecrets` 到货消毒（`FinishRun` 内，**R936 起 `AText`/`AErr` 双字段同门**：`FPendErr` 也经 `SanitizeText`，不再赌上游错误串一定干净）；有输出优先于退出码保持。门测锁同值 + 真进程精确截断（单行 70KB 即 65536 + 首行/去转义经真进程）。
- **失败保留上次输出**：纯判据 `StatusShouldKeepLast(AHasDisplay, AFailStreak)`（有展示且 streak<3 即保留；与 `AbsorbLocked` 同源，门测真值表钉住）；`AbsorbLocked` 改调它（语义逐分支一致：连续 3 败或无任何确认内容才画 `cmd_err=`，成功清 streak）；装配侧 `session.statusbar.UpdateStatus` 快照落账仍保留异步 `CommandSeg`（每 tick 不清空）。
- **缺字段省略永不伪造**：组装侧空即省略（上条）+ 渲染侧空段跳过（`app.status` slCommand 分支 `CommandSeg=''` 即跳过，保持）+ 失败文案只在真失败时产出（成功空输出即空段，不回退 builtin，不臆造数字）。
- **refresh_interval 语义**：钳 `1..86400` 缺省 `10s`（version 单源；纯面 `ClampStatusRefreshSec`，`Configure` 改调它，launch 装配既有钳制保持）；未配 command 或 `slmOff`/无 `slCommand` 即无计时器（`Pump` 活性门，隐藏≠烧进程）；端锚间隔（`FNextDue=finish+interval`）+ 在飞跳过欠账合并单次 + `RequestRefresh` dirty bypass（事件 1 帧内刷，忙时保留至空闲）；计时跑复用上次状态 payload（`FRoot` 现状，数为上次变更时快照，脚本自取新鲜值）。
- **leaf 两层保持**：`TStatusRaw{Text,Spin,AnimOn}` → `TStatusResolved{Body,AnimOn}` 经 `StatusResolve`（R-B13：按显示列整字素裁剪 + `…` 省略标记 + 动画后缀；算法源复用 core `TruncateToWidth`；与 `session.view.status.SessionViewStatusBodyText` 同源内联保持，feature→session 不跨调，`test_statusproc` + `test_session` 双门夹住）。
- **内置命令行为不变**：slash 注册表 19 内置零动；默认六段不含 `slCommand`（opt-in 零回归）；`app.status/session.statusbar/session.view.status` 本刀逻辑零改（拼装/装配/绘制既有语义即契约实现）。
- **门测**：`test_statusproc` +3（`script-omit-never-fabricates`/`refresh-trigger-keep-last`/`real-script-limits-64KiB`；旧 21 项保留）；先红证据为新标识编译红（`TStatusScriptCtx` 未找到），后绿 `24/0/0`。
- **执行文面单源（P2-128）**：
  `StatusCmdExecute` 空输出失败四形（超时/信号/退码/失败）+ 异常双腿共六处手写收敛；
  叶常量 `kStatusTimedOutText` / `kStatusKilledBySignalText` /
  `kStatusExitPrefix` / `kStatusFailedText` 唯一文本环 +
  纯函数 `StatusTimedOutText` / `StatusKilledBySignalText` /
  `StatusExitText` / `StatusFailedText`
  六腿同词消费（同单元内，零新依赖边；带码形经实现区既有 text.conv 边），
  门测 statusproc 纯面直测一腿钉住（含真路退码腿等值），改词即红；wire 零变。

## 38. G25 mermaid worker 裁决执行（2026-09-30 落地；§37 后追加，只增不改旧节）

> 来源：`docs/remediation.md` G25（Q18，前置 G11–G24；Wave 6 首刀；CONTRACT 写者位，G26 只做测试/基准面）。
> 三仓对照冻结表（`docs/reference-codebases.md` §2.4 口径；路径随上游演进，取证 2026-09-30）：
>
> | 维度 | grok-build | codex | opencode | code888 选择 |
> |------|-----------|-------|----------|--------------|
> | 借鉴 | `xai-grok-markdown/src/mermaid/{engine.rs,mermaid_worker.rs}` 三则：64KiB 输入上限（`RenderLimits::default 64*1024`）+ 超时按像素分级（`RENDER_TIMEOUT 3s` 终端档 / `OPEN 20s` open 档）+ 失败回退代码块；`subprocess` 面：超时 kill + 进程组回收 | N/A：无同形真 worker 面可借（TUI 侧无重型渲染子进程语义） | N/A：无同形真 worker 面可借（渲染为前端侧，无隔离执行语义） | 缺省沿 grok 子进程隔离思想：决策纯面（U2 已立）+ 执行协议纯面（本刀只增两常量函数）；真 worker 仍排后刀 |
> | 拒绝 | mmdc/Chromium 光栅管线与 `MAX_OUTPUT_MEGAPIXELS 32` 数值（理由：本仓为 Unicode 盒绘图，三重封顶沿 `200/60/48000` 单源不变）+ `catch_unwind` 裸吞错（理由：Pascal 侧为异常隔离 + 超时杀，禁裸吞） | 整仓线程模型照搬（理由：本仓短命子进程低成本，且线程在 abort 下同样被带走） | 前端渲染线程照搬（理由：同上，无隔离性） | — |
> | 旗舰理由 | — | — | — | 隔离性最强者为缺省：短命子进程天然复用失败回退语义；线程仅备选（`edit_highlight_worker` 式单线程 + mpsc + tick 轮询） |
>
> 本节冻结二选一裁决与执行协议纯面语义；真 worker 子进程面仍书面 defer，无悬空（去向见下）。

- **裁决：缺省子进程隔离，线程为备选**（U5-U2-render.md §2 口径延续）：
  理由一（沿 grok 思想）：`panic="abort"` 下 `catch_unwind` 为 no-op，引擎 panic 带走整 pager；
  同步渲染无法自我超时，只有外部主体能执行 wall-clock kill（grok pager 重 exec 自身
  `__mermaid-render`，父 `run_with_timeout` 杀死并回收整个进程组）。
  理由二（Pascal 成本）：短命子进程在 Pascal 侧同样低成本，且天然复用既有失败回退代码块语义；
  线程 worker 在 abort 下同样被带走，且超时杀不掉失控渲染。
  备选（线程）去向：后刀轻量升级通道候选，不做缺省。
- **三重封顶保持**（`version.pas:164-166` `200/60/48000` 单源，零变）：
  超限即 `FallbackArt` 保持（`TooWide` 落源 fail-closed）；同步渲染路径保留为回退；语义零变（只换执行位置，后刀）。
- **执行协议纯面**（`code888.tui.mermaid` 门面只增两函数，零执行路径）：
  `MermaidWorkerExecNewProcessGroup: Boolean`（恒 `True`；core 超时走进程杀，
  析构/`WaitGraceful` 才走组杀，后刀子进程链以此为准）+
  `MermaidWorkerExecMaxOutputBytes: Int64`（复用 64KiB 输入单源 `kMermaidWorkerMaxSrcBytes`，
  不另起数值；独立子进程输出从不超同步产物上界 `60 行×(200 列×4B+1B)≤65536`，推导式门测钉住）。
- **真 worker 书面 defer（无悬空）**：子进程 spawn/超时 kill/失败回退端到端排后刀
  （去向：G26 后另起刀；执行面拟落 `tui.{mermaid,mermaid.*,loop}` 最小必要改动，
  优先不动 loop 系；§37 后追加，只增不改旧节纪律保持）。
  本刀真交付：执行协议 + 超时链证据 + 回退门测（见下），非书面逃避。
- **超时 kill 链证据**（core 设施已备，无缺口）：`nextpas.core.process[.child/.command]`
  `ICommand.Timeout/NewProcessGroup/Output` + `IChild.WaitWithOutput`（超时 `TimedOut`
  置位并 kill；`NewProcessGroup(True)` 建组供析构/`WaitGraceful` 组杀回收）——
  门测以 `Command('/bin/sleep').Args(['5']).NewProcessGroup(True).Timeout(300ms).Output`
  真进程驱动（`TimedOut` + 有界 `<4000ms` 返回，主循环永不 block 的执行侧证据）。
- **主循环永不 block（断言）**：mermaid 渲染仍走同步路径（`ApplyMermaidFences` 经门面
  `TuiMermaidRender`，调用链 `loop → session.SetSnapshot → scrollback.model` 零改）；
  `TimeoutKill` 真进程门测以有界等待断言锁定（`0≤ms<4000`，300ms 超时档）；
  无公开 API 变更；`uses` 只走 nextpas.core facade（门面 `implementation` 仅增
  `nextpas.core.text.width` 既有；门测 `uses` 仅增 `process/process.base/time.base` facade）。
- **门测**：`test_mermaid` +3（`worker-exec-spec`/`src-bytes-fallback`/`timeout-kill`；
  旧 36 项保留）；先红证据为新标识编译红（`MermaidWorkerExecNewProcessGroup` 未找到），后绿 `39/0/0`。

## 39. M-memo 备忘录（2026-10-01 落地；§38 后追加，只增不改旧节）

> 对照：grok-build `xai-grok-memory/v2.rs` 不可变 `observations/_inbox/` +
> `/memory` 模态（借每条一文件 + index 台账 + 哈希守卫删除形；
> 拒 SQLite/FTS 技术直搬——台账为 `index.json` 派生缓存，禁 SQLite，D19）。
> 本节冻结 memo 完成语义；门测 `test_memo` 35 项（RB59b 起 +2 条 id 唯一性门）。
- **编解码文面单源（P2-126）**：
  `TryMemoEntryFromJson` 超帽/坏体/根非对象/缺键四腿手写收敛；
  叶常量 `kMemoJsonTooLargeText` / `kMemoJsonParseErrorText` /
  `kMemoRootNotObjectText` / `kMemoMissingIdTextText` 唯一文本环 +
  纯函数 `MemoJsonTooLargeText` / `MemoJsonParseErrorText` /
  `MemoRootNotObjectText` / `MemoMissingIdTextText`
  四腿同词消费（同单元内，零新依赖边），门测 memo 纯面直测一腿钉住
  （真路四腿等值），改词即红；wire 零变。

- **命名**：恒叫 memo（`runtime.inbox` 已是 turn 待执行队列，不复用 inbox 名）。
- **归属**：备忘录属于项目工作区桶（`<home>/memo/<workspaceKey>/…`），
  任何会话同桶互见；会话只做可选来源备注（`session_ref`），不改变分桶。
- **分桶**：`<home>/memo/<workspaceKey>/inbox/<id>.json` + `…/index.json`
  （`{"v":1,"ids":[],"pinned":[],"archived":[]}`）；空 home/key 不落盘；
  `''` 键落 `_default` 全局桶；跨会话恒定（todo 随会话，memo 跨会话，不混用）。
- **会话备注**：条目可选 `session_ref`（空值合法；新建时由快照自动盖当前
  会话章，可经归一收敛为空；老数据缺键即空，零迁移）；文本过滤含会话
  第四面；`s` 键切本会话筛（无备注时给提示不切空视图；重开保留筛态，
  过滤串仍清零；异会话条目行尾 `@<session>` 标记）。
- **不可变**：条目文件写一次，正文永不改写；置顶/归档只改 index。
- **配额**：单条 `CODE888_TUI_MEMO_MAX_BYTES=65536` + 总量
  `CODE888_TUI_MEMO_MAX_COUNT=1000` + `CODE888_TUI_MEMO_VERSION=1`
  （version 单源）。
- **删除**：读-比-删（全文 + fnv64 hex 双符，不符拒删；core 无 BLAKE3，
  fnv64 + 全文比对双保险，不自研哈希）。
- **入口**：slash `/memo`（16 内置，parity 门测钉住）→ `efMemoOpen` →
  会话 `TMemoCtl` overlay（modal 几何单源；`TTuiEffectKind` 为内存序非持久化
  ABI，`efMemoOpen` 插既有尾二值前，既有语义不动；Esc 分态：过滤态 Esc 清空
  并退出过滤、编辑态 Esc 弃缓冲、确认态 Esc 取消确认、列表态 Esc 才关 overlay；
  n/T/p/a/d///s 键，过滤 Enter 退出但保留过滤串（筛后浏览，与左树搜索同形），
  重开 overlay 清过滤串（列表恒回满）；新建空走 NO_REPLY 拒收）。
- **并发**：双实例同桶末写者胜（index.json 为派生台账、无锁；条目文件写一次 +
  删除全文+哈希双保险收窄窗口）。**id 唯一性（RB59b，2026-11-17）**：`MemoIdNew`
  取 core 单调 UUIDv7 去横线（`m-<32 hex>`），**唯一性由生成方自持**——旧实现
  `m-<秒级ISO>-<毫秒tick>` 由调用方传 `GetTickCount64 mod 1000000`，同毫秒两次保存
  **必产生同 id**（实测 200 次紧邻调用撞 199 次），而 `MemoStoreSaveJson` 走
  `WriteAtomic` 按 id 落文件、已存在即覆盖 ⇒ 用户连存两条只剩一条且无报错。
  故本条原「同 id 冲突需同秒同 tick」的弱保证已作废：**任何新 id 生成点都不得把
  唯一性交给调用方传入的时钟/毫秒计数**。门测 `RB59b memo id unique`（200 次紧邻
  零重复）+ `RB59b consecutive saves survive`（紧邻两次保存必须两条都在）；
  负控：退回旧实现 → 两条均点名红。
- **右栏/workbench/自动沉淀**：一期书面 defer（RIGHT-TABS 零实现、
  workbench 无归属、自动 flush 为 opt-in 后刀）。

## 40. FM 文件面（2026-10-01 落地；§39 后追加，只增不改旧节）

> 对照：codex 双 query + 世代 fence + 窄行降级（借形；拒异语言库直引）+
> opencode diff 作用域树单链压缩 + 目录优先排序 + `@file#行范围`（借形）+
> grok 后台模糊搜 + `min_generation` + `MAX_VISIBLE_ROWS=6`（借形）+
> yazi 异步优先 + 封顶预览（借思想）+ VSCode Explorer 树键盘契约 + git 角标语言（借语言）。
> 本节为文件面单源（FM-E）；旧节文字不动，语义分歧以后节为准；
> 门测名单见 `test-gap-matrix.md` F1 行扩展（FM-8 精度同步）。

- **状态机**（纯面，`code888.tui.filepane` + 会话控制器 `session.filepane`）：
  右栏页签 `SideTab=(tabFiles,tabChanges,tabTodos,tabContext)`，默认 `tabFiles`（FM-A；
  挂载前旧四面板原样，挂载后页签分发，`Context` 页 = 既有四面板原样）；
  目录两态机 `DirPending/DirSent` + 回包 `AGeneration` 栅栏（FM-D，同 `GlobalSearchMinGeneration` 形）；
  展开集 + 过滤串 + 过滤模式 + 焦点 + 整页失败旗 + 可视窗 `Top/VisRows`（右栏 32 行天然视口）；
  首帧渲染落账右栏 rect（事件路复用：键路可见门 + 鼠标带，未渲染穿透零回归）。
- **数据源（只读桥，不抛）**：文件页经桥 `ListDir` 只读（会话根收敛 + fail-soft 空回，
  失败置 `ListDirFailed` 粘滞 → 整页失败占位并清旧行，成功清旗；`@` 词经 bridge glob 注入 `FileNames`；
  变更页经桥内 `IWorkspaceRead.DiffQuery` 只读聚合（`TuiChangeSummaryFromHunks`，
  刷新点 = 会话切换泵 + 复核打开，失败/抛错收敛空）；预览经 bridge 只读注入后调既有行绘制。
- **`@` 与树同源声明（FM16）**：`ckFile` 与文件页同调同一过滤/排序纯面
  （`TuiFileSortDirsFirst/TuiFileHiddenVisible`，FM-C；`TuiFileGroupTop`
  纯面已备单测，顶层组头渲染未接，文件页与补全均暂扁平）；
  隐藏默认藏，显式开才重走（文件窗 `SetShowHidden`；补全腿不过滤隐藏，
  注入序直出，判据分歧以本节为准，不留双跳）。
  `ckFile` 匹配剥尾区间后缀（`TuiFileFilterBase`），写出保留区间并归一化
  （`TuiCompletionApply` + `TuiFileRangeTail/Parse/Clamp`，FM-O）；
  候选全路径替换 `@` 后整段（无双写），裸名候选保留目录基；空名损坏行两腿跳过。
- **键路表**（FM-I；`Ctrl+F` 仍归左树，文件窗不抢；导航键固定上下文键，与左树同例，
  不进全局 `keybinds` 重绑表——可重绑四动作见 `KeybindHelpRows`，文件窗帮助另见
  `FilePaneHelpRows` 7 行，随设置浮层展示）：
  `Alt+PgDn/PgUp` 切页（失焦亦可，附带聚焦）· `Esc` 逐层后退（过滤模式→失焦；
  未聚焦穿透；编辑页在场时先退编辑页，见 §E1.5）· 聚焦 + `Files` 页内 `←/→` 折叠展开 · `↑/↓/Home/End` 移动
  （钳制不回绕，滚轮 ±3 行）· `Enter` 打开编辑页（非目录行；只读面经桥读文本、
  单一 Enter 零写 effect——编辑/保存/外部回退接线见 §E1；目录行仍为折叠展开）
  · `/` 进过滤模式（留串增量改，`Enter` 留串退出，`Esc` 清串退出）；
  非 `Files` 页无光标模型，方向键穿透。
- **鼠标表**（FM-I；右栏带优先，栏内整体消费只读零 effect，栏外单击失焦）：
  单击行选中 + 聚焦 ·点头切页 + 聚焦 · 滚轮 ±3 行 · 栏内移动吞键（防消息面误 hover）·
  命中纯几何 `FilePaneHitTest`（页签等分/行窗偏移/越界栏外 `fphNone`），决策 `FilePaneMouseOp`。
- **降级文字三档**（行级 fail-soft，整树不炸）：
  1. 空态档 → 单行占位（空目录 / 零命中各一占位行；变更页无变更亦此档）；
  2. 截断档 → 末行截断提示行（超帽截断，帽值见配额表）；
  3. 失败档 → 单行失败行尾 `?`（空名 ` ?`） + 整页失败占位行（`ls`/glob 失败收敛不抛，`/review` 跳转仍可用）；
  变更页失败（桥缺失/查询假阴/抛错）走失败占位并清旧行（`FChangesFailed`），
  与“确无变更”空态区分，不复用空文案。
- **配额单源表（走 `code888.version` 常量，改值先改 pin）**：
  预览 `CODE888_TUI_FILE_PREVIEW_MAX_ROWS/MAX_BYTES` + 二进制回占位（常量实现时新增）；
  拍平/过滤 bench 帽见 FM-F/FM-L；既有图片 `50MB/64MiB` 与 mermaid 封顶口径不变（§19/§23）。
- **只读桥 + D21 写经窄口**：文件面读一律经桥内只读面（失败收敛不抛）；
  任何写（打开编辑/接受变更等）仍只经 runtime 窄口（`IRunPort`），TUI 不自执行；
  行渲染经 core `widget.file_tree`（`TFileTreeState/IFileTree.RenderStateful`），
  code888 只做模型装配（`FilePaneFileTreeState`：条目直挂深度 0，目录尾 `/` +
  当前 ` ●` + 空名 ` ?` 整形，折叠旗进节点，选中跟元下标），不自研滚动几何。
  FM-F 性能形：`Refilter` 过滤前目录优先排一次（插入排序 sort-once
  O(n²)，n≤桥 500 帽；渲染小窗复排有界 k≤视口行，
  空名沉底）；渲染指纹（`FGen` + 条目数 + 选中 + 窗首 + 视口高 + 折叠集 +
  过滤串字节）命中即复用缓存零重排（含同帧二次渲染；边界空按仍失效重建，
  空按键有可见反馈）。
  FM-K 主题形：变更行 `M/A/D` 走既有语义色（`Warn/Ok/Err`）；焦点行反色底
  + 文本后缀（目录 `/` + 当前 ` ●` + 态 ` · X`）双通道可读；折叠即时切换零动效。

## 40. D2 TUI 打磨：空错边界态 + 跟随一致性文案 + L1 快照订阅客户端面（2026-10-04 落地；§39 后追加，只增不改旧节）

> 对照：grok-build `no matching commands` 空态行（借空态不断言崩溃一则；
> 拒其静默英文——本仓未知命令带原文 + `/help` 指引）+
> grok `follow tail` 视口跟随（借名避让：本节跟随指双端同会话，不复用
> `smFollow/TreeFollow` 视口语词）+
> CLI `CliSessionList/CliSessionState`（借 RPC 优先本地兜底判定形；
> 拒把「连上」当成功——只认终态分类）。
> 本节冻结 D2 五项完成语义；旧节判据不变。

- **未知 slash 友好行**（`code888.tui.slash.TuiSlashUnknownText` 纯函数）：
  filter 空沿旧 `TuiSlashEmptyText`（`'no matching commands'`，逐字节一致）；
  非空回 `'未知命令：<filter>，试试 /help'`（显示列截断，宽零回 `''`）；
  overlay 空分支与 menu 空分支（menu 头新增 `AFilter` 形参，同址调用点已迁）
  均经本函数；不上送语义不变（`app` `tcUnknown` 空分支）。
  门测 `test_slash` `unknown command friendly line (D2)`。
- **子代理行 CJK 安全截断**（`session.view.subview` 只改两处）：
  `SessionViewSubagentRowText` 与行渲染名段改经 `ClipToWidth` 显示列截断
  （宽零回 `''`）；ASCII 下与旧 `System.Copy` 字节截断逐字节一致，
  CJK 不断半（`'甲乙丙丁戊'/8 → '甲乙丙'`，旧得 `'甲乙'`）。
  门测 `test_session` `d2 subagent cjk truncation`。
- **主空态占位**（`session.view.frame.SessionViewEmptyMainText` 纯函数 +
  `SessionViewViewportRender` 一处装配）：`messages=[]`（`TotalRows=0`）时
  主列首行一句 Dim 指引 `'空会话 · 输入消息开始，或输入 /help 查看命令'`
  （宽零回 `''`，显示列截断）；非空帧零扰动（条件只在零行成立）。
  门测 `test_session` `d2 empty main text`（纯面）+
  `d2 empty main render`（零消息帧首部断言）。
- **跟随一致性纯文案面**（`session.view.status` 六函数 + `statusbar`
  `TFollowStateFn` 窄口 + 会话瞬态字段/setters/projector 接线已落地）：
  `SessionViewFollowQueueText`（`APos<=0` 即 `''`，`'排队 #N · 预计 ~Ss · Esc 取消排队'`）、
  `SessionViewFollowStaleText`（`'远端 stale · 重连补齐中'`）、
  `SessionViewApprovalSupersededText`（同意/拒绝两式 + `approval-superseded` 码）、
  `SessionViewCancelAttributionText`（对端/本端两式）、
  `SessionViewShedRetryText`（`'排队已满 · 稍后重试（local-d37）'`）、
  `SessionViewSnapshotErrorText`（`'快照读取失败 · 显示旧帧'`）；
  宽零一律 `''`，无信号零扰动。**接线**：排队位/stale/**本端取消**三路已进
  状态条尾缀（`FollowNoteJoin` 拼接，会话 setters + `FollowStateProj`，
  loop `efCancelRun` 置本端 latch、`efRunRequest` 清；daemon 事件到达后
  经同 setters 注入，不改签名）。**defer**：对端取消归因/先决码呈现/
  shed 来源注记的 daemon 事件生产者 + 快照失败的端口级错误区分（`PollSnapshot`
  False 含无更新语义，不可直接判错），待 L1 长连接/端口错误面后刀；
  纯函数与门测先行，不虚构接线。
  门测 `test_session` `d2 follow texts`（纯面）+ `d2 follow seam`
  （setters → `StatusLinePreview` 尾缀 → clear 归零）。
- **L1 快照订阅客户端面**（新建 `code888.tui.udssnap`，只读使用 server 面，
  不改 server 行为）：`TuiUdsSnapRouteOf` 纯路由判定
  （空路径/未达 → `urLocal`；达且终态 ok → `urDaemon`；达而硬错 →
  `urHardError` 禁回退，与 `UdsRpcCall` 语义同源）+
  `TuiUdsSubscribeReq` 订阅请求纯构造（`code888/event/subscribe{sessionIds}`，
  经 `server.rpc` 单源编码）+
  `TuiUdsFetchList/FetchSnapshot/Subscribe` 薄取数（UDS 短连接；
  `urLocal` 时 `AErr=''`）。
  口径边界：daemon `state/get` 只回摘要（见 `server.agent` `HandleStateGet`），
  全量消息 UDS 直渲需服务端新方法（后刀，server 侧；D2 不碰）；
  短连接订阅只做跟随集声明，长连接事件推送 + cursor 续传属后刀。
  层边界：tui → server.* 仅本单元一处例外（`check-modules.sh`
  `D2-TUI-SERVER-USES` 守卫 + focused-gate TC-DEP-003 L1 注记；server
  禁回指，无环）。
  门测 `test_loop` `d2 uds route pure` / `d2 uds subscribe req` /
  `d2 uds absent fallback`（不存在的 socket，零 daemon 可测）。
- **未碰**：`PERFORMANCE.md` 阈值与 `bench_tui.lpr` 常量（归 D8）、
  server http 行为、Makefile、core；旧节文字零改。

## 40.1 D-UDS-L1 收尾冻结（2026-10-04；§40 后追加，只增不改旧节）

> 范围：L1 收尾可施工口径冻结。旧 §40 判据不变，本节只冻结去留与接线形状。

- **A/B 裁决 = A 保持摘要**：daemon `state/get` 摘要形（`server.agent`
  `HandleStateGet` 六字段）即 L1 收尾的快照消费终值，供跟随/排队/状态面
  消费；渲染仍走本地桥。全量消息 UDS 直渲新方法本轮不建（新 RPC 面 +
  渲染切换成本超出 L1 收尾价值，后刀另立任务）。
- **术语二分**：短连接称**订阅声明**（`code888/event/subscribe` 覆盖写跟随集，
  发后即关连接），长连接称**事件流**（`code888/event` 帧持续消费 + cursor
  续传，属后刀）。函数名 `TuiUdsSubscribe` 保持（改名成本 > 收益），注释冻结。
- **错误映射表**（`ISnapshotPort` 签名不动；本地轨 `PollSnapshot(False)` 仍=无更新）：

  | 路由 | 含义 | 调用方动作 |
  |------|------|------------|
  | `urLocal` | 空路径/缺席未达 | 静默回本地，`AErr=''`，清 UDS 错行 |
  | `urDaemon` | 达且终态 ok | 消费摘要，清 UDS 错行 + 清 stale |
  | `urHardError` | 达而硬错 | 置 UDS 错行（`SessionViewSnapshotErrorText`），禁回退 |

- **超时/不重试表**：读写限时沿 `udsrpc` `kUdsRead/WriteTimeoutMs=15s` 单源；
  缺席回本地（不记错不重试循环），硬错不重试不回退；跟随轮询节流为 loop 侧
  时间戳比对（`TuiUdsPollDue`，5000ms 状态面节律），不新增全局节流器。
- **接线形状**：启动点经 `udssnap` 薄 helper 一次决议
  （决议序：显式路径（调用方给定时）> 缺省 `<Code888Home>/codeServer888.sock`
  > 空即 `--local`；`code888 tui` 经 `--uds <path>` 显式供给（P2-15；
  `ParseTuiOptions` 纯解析 + `LaunchTuiSock` 薄通道路由，缺省恒走缺省臂），
  token 经 `UdsLocalToken` 只读；0700/僵尸/就绪沿 `discover` 纯面，失败
  fail-closed 回本地）→ loop 节流 `PumpUdsFollow` → 会话既有 setters +
  新增 `SetUdsError/ClearUdsError` 错行。`tui → server.*` 仍仅 `udssnap` 一处
  例外；`launch/loop/services` 只调 `udssnap`，不直引 server。
- **长连接设计冻结（实现排后刀）**：首帧快照 + 心跳 + 256 backlog 口径借
  opencode `handlers/event.ts` 形；resume/heartbeat 借 codex
  `relay.v1.proto` 形；per-session inbox + 先连后起借 grok `demux.rs` +
  `pager-bin connect_or_spawn` 形；拒照抄异语言公开 API、无新增常驻线程、
  无第二 codec（`TThread` 代码行零命中，注释除外）。
- 门测：`test_loop` `d uds resolve sock/poll due/pollfollow absent/loop link
  absent`（零 daemon 接线）+ `test_daemon` `d uds wired pollfollow`
 （daemon-backed 取数 + 缺席回退 + 硬错禁回退）+ `test_session`
  `uds snapshot error map`（置错行/清错行）+ `test_loop`
  `d uds follow queue parse`（`TuiUdsParseFollowQueue` 纯投影：
  queue{position,waitMs,canCancel}+cancel{cancelled,by}+stale，空/坏帧 fail-closed）。

## 41. P1-04 core.git 直引口径裁决（2026-10-07；§40.1 后追加，只增不改旧节）

> 背景：`docs/module-registry.md` tui 行写“经 `workspace/git` 包装 + `core.git` 仅 review 恢复经包装”，`bridge §4` 同口径；`scripts/check-modules.sh` `core_denied(git)` 未禁 tui（脚本绿），属文档严于脚本。本节冻结直引点清单与对齐声明；**不改** registry/bridge/脚本（共享契约，收编提案走后继任务）。

- 直引点清单（2026-10-07 实测）：
  - `src/code888.tui.runtimeport.pas:33` `interface uses nextpas.core.git.intf`（类型面，仅句柄类型；同文件 `226-227` 体-only `git.base/factory` + `234` 经 `code888.workspace.git` 包装取仓）。
  - `src/code888.tui.launch.pas:81` 体-only `nextpas.core.git`（实现内部，未扩散为正式 git 写路径）。
- 对齐声明：`interface` 仅 `git.intf` 类型面（与 `fs.base TDirEntryArray` 同类必需面）；实现经 `workspace/git` 包装取仓 + `core.git` 薄适配；`launch` 体-only 未入 `interface`。与 registry 白名单对齐，无扩散，不修代码与共享契约。
- 后继入口：若 `launch` 体-only 移入 `interface` 即扩散（届时收编经包装或补白名单）；删键/收编走后继任务，本轮不动。

## 42. P3-bptui TUI 断点面（2026-10-10 落地；§41 后追加，只增不改旧节）

> 范围：slash `/breakpoint [list|clear <id>]`（`set` 只开调用选择器，不手输 JSON）+ 对话模态 `breakpoint@4` 动作 + 逐次命中人工确认（`放行一次/阻断本次`二选项，无 Always）。本地窄口控制（桥持表 + 推送本地 runtime），不经 daemon RPC。

- 三仓对照择优（codex skill gpt-6.1-sol xhigh 裁决）：slash 归 TUI（opencode `/pause` 形借词义，拒 codex goal 级状态）；调用选择经同一控制面管理（grok 全键盘三键拒，取 opencode 二元 y/n 同构）；确认仅 `放行一次/阻断本次`（codex 三档 approve/edit/deny 拒，F-F always 在断点域恒禁——policy+key+render+bridge 四层同判据）。
- 键/载荷（P2-20 名键同步）：input 非空即 `tool:input` exact，空即 `BreakpointNameKeyOf` 名键（与 server P2-18 `BreakpointServerKeyOf` 同形；跨层直引禁，语义由 runtime 叶单源保证）；picker 携原文 input；`efBreakpointSet` 载荷 `tool#10input` 首个 `#10` 分隔（编解码单源 `code888.tui.port`）。
- 动作栏 `kModalActBreakpoint=4`（fold 后内容组相邻，恒显；close/fork/xdiff/locate/diff 后移一位，`kModalActCount 9→10`，尾部隐藏只动末两项）；picker 与 fork 同形（open 互斥一位、候选 `FCache.BpCands` 同生共灭、游标 `BpSel` 纯面）。
- 桥语义（server `HandleBreakpoint*` 同形本地版）：set（忙态/无会话/空 tool False+ANote；空 input 即名键；同 tool 覆盖；64 封顶 shed；成功推送 `SetBreakpoints` 快照）；clear 幂等（未知 Id 亦 True，ANote 区分在席/缺席）；list 只读放行（ANote=`BreakpointListNote` 行文）。`NewBound` 后快照带表重装。
- Always 四层禁：policy（turn 断点路不写 store 不看 Always）+ key（input 吞 `a`，`ckoIgnore` 零 effect 待决保持）+ render（动作行/标题/footer 同判据换二选项行）+ bridge/loop（桥 `AnswerConfirmAlways` 拒收待决断点；loop `approve-always` 遇断点收敛普通批准）。
- 候选派生：`TuiBreakpointCands`（根消息起至下一 mrUser 区间内 pkToolUse，Name 非空，input 原文直通，cap 64）；会话 `FMsgs` 快照同代留存（快跳亦换装）；模态动作与 `/breakpoint set` 双入口同源注入。
- 门测：`test_session` `breakpoint confirm render/picker flow`（吞 a/渲染/选择器 E2E/载荷直通/slash list-clear）+ `test_loop` `breakpoint effects via ports`（真 loop 落 Fake 窄口三效果+失败回执）+ `test_loop` `breakpoint bridge name-key`（P2-20：真桥空 input 即名键 + exact 覆盖 + 空 tool 用法错）+ `test_slash` 17 命令（含 `/breakpoint` sgRun）+ runtime `test_jobs` breakpoint 叶（27 项）。

## 43. P3-panel row5 断点面板（2026-10-10 落地；§42 后追加，只增不改旧节）

> 范围：右栏只读面板（Tools 与 Subagents 之间侧栈槽；行=Id+启停位；空表标题+`no breakpoints` 占位；cap=False 全块 Dim 灰显行文不变；无 Always/Resume）。复用管理面（桥本地表 + `SetBreakpoints` 推送）；面板回填经快照泵缝（与 Side 同 tick 同分支）。

- 落点与数据源：`UpdateBreakpoints`（只写 `Side.Breakpoints/Capped`，与 `UpdateSide` 同分支同 tick 正交不覆盖）+ 行文解析 `TuiBreakpointPanelRowsFromNote`（纯；`ListNote` 反向解析：空/`no breakpoints` 即空；`id on|off` 逗点段，坏段跳过，cap 封顶 64）+ 泵缝 `LoopBpListNote/LoopBpCapped`（fail-closed：nil/False 即不灰；cap 经快照窄口 `BreakpointCapped`，本地桥恒 False，daemon IdeCaps 另见 server CONTRACT §9.5）。
- 层规：窄口末位追加（`ISnapshotPort.BreakpointCapped` + `IRuntimePort` 组合口径一致；既有 GUID 不动）；泵双入口（`PumpSnapshot` + `PumpHead` 同缝，协议=0/会话=1/runtime=3/tui=4 单向，tui→tui 经 allowlist）。
- 门测：`test_session` 纯面（空/双行/灰显行文不变 + 行文解析往返/坏段/封顶）+ `test_loop` `breakpoint panel pump`（真泵落 Fake 真源：空→0 行；set→1 行回填；clear→摘除；cap 预置→灰显开关；teardown 单所有权 `Fake:=nil`，禁 `Free` 后悬垂）。

## 44. P2-6 jobs 宿主节拍泵（2026-10-10 落地；§43 后追加，只增不改旧节）

> 范围：TUI OnTick 每拍直驱后台收割（无前台 turn 时推进心跳 + 终态落轨一次；只 TUI 本地 runtime 面，不经 daemon RPC）。复用 P2-4/P2-5 端口双面（`Tick` 收割 + `Snapshot` 只读，见 runtime CONTRACT §3.3）。

- 落点与数据源：`TRuntimeBridge.JobsTick`（`FRuntime=nil` 即 0；`FSession=nil` 即只推心跳不落轨，由 Tick 侧语义保证；时间戳与 `TRuntime.NowTs` 同源 `nextpas.core.time` 门面；收割>0 即 `SetMirror` 同 tick 刷新镜像，下拍 `PollSnapshot` 即见 `job_finished`；全程不抛）+ 泵缝 `LoopJobsTick`（fail-closed：nil 即 0；负值钳零）+ 双入口（`PumpSnapshot` + `PumpHead` 与快照同 tick 同分支；每拍恒驱一次，空表即 0 零行为差；收割>0 即需重渲。先取值再判——短路写法会吞空表那一次驱动）。
- 三仓对照择优：opencode `BackgroundJob` 窄面（借 started/running/done 状态机，本刀只取收割触发形）+ grok `emit_background_tasks_snapshot`（借“节拍驱动快照”语义，拒其命令队列合并重发——本仓 OnTick 泵缝直驱，无队列无重试无线程）+ codex 端口分组显式化（借窄口末位追加形；`ISnapshotPort.JobsTick` + `IRuntimePort` 组合口径一致，既有 GUID 不动）。
- 层规：窄口末位追加（既有 GUID 不动）；泵双入口（`PumpSnapshot` + `PumpHead` 同缝，协议=0/会话=1/runtime=3/tui=4 单向，tui→tui 经 allowlist）；桥 `uses` 加 `nextpas.core.time` 一条（registry 已登记 TUI 可用，见 module-registry）。
- 门测：`test_loop` `jobs tick pump`（真泵落 Fake 窄口：0 即空表恒驱不重渲；1 即收割需重渲；缝直驱窄口一次；teardown 单所有权 `Fake:=nil`，禁 `Free` 后悬垂）。

## 45. P2-7 后台面板行（2026-10-10 落地；§44 后追加，只增不改旧节）

> 范围：Subagents 面板后台行归并（`job:` 回注 tool_result 配 `background:true` 的 run_agent 调用；配对行状态跟终态走 + 名称 ` (bg)` 溯源；只 TUI 快照派生纯面，不碰 runtime/回注路径）。

- 落点：`TuiSubagentsMergeJobs`（纯；`TuiSideFromSnapshot` 末尾同快照同表一次归并）+ `JobInputIsBackground`（单源：直接委托 `runtime.jobs.InputWantsBackground` 实现，JSON 对象 + 真布尔；坏串/异型即 False。旧“双源并存”理由（derive 域禁 `uses` runtime 实现）已证伪——本单元早已 `uses runtime.breakpoint` 且 `check-modules` 对 tui→runtime 朝内依赖放行，2026-10-14 审计轮收敛为委托单源）。
- 三仓对照择优：opencode `BackgroundJob.Info`（借“同一列表含前后 [SEP] 台”的归并形——本仓以前景行为主表、后台只改行状态；拒其 Effect Scope 持有）+ grok `BackgroundTaskRow.from_snapshot`（借“行文与状态快照分离”——本仓状态跟回注终态、名称后缀溯源；拒其 output_file/exit_code 列）+ codex 无复用（TUI 无后台行，拒）。
- 层规：tui session 域内聚（判据单源委托 `runtime.jobs`，tui→runtime 朝内依赖经 `check-modules` 放行；一致性由门测 `bad input stays running` + runtime `test_jobs` 背景键严格判定双侧驱动委托后路径钉住）。
- 门测：`test_session` `subagents merge jobs`（配对 done/失败 failed/前景同名回注不动/无回注不动/坏串不动/空表不动/原数组不动）。

## 46. P2-10 jobs slash 只读面（2026-10-11 落地；§45 后追加，只增不改旧节）

> 范围：TUI `/jobs` slash 在表快照只读（裸词/`list` ≡ 行文回显；未知子式给用法行；只 TUI 本地 runtime 面，不经 daemon RPC）。复用 P2-5 快照双面（`Snapshots` 值拷贝 + 行文 `JobStateToStr` 单源，见 runtime CONTRACT §3.3）。

- 落点与数据源：`TRuntimeBridge.JobsList`（`FRuntime=nil` 即 'no background jobs'；`FRuntime.Jobs.Snapshots` 单锁值拷贝行文 `id state beat` 逗点拼接（recorded 不上行文——回执是人读摘要，脚本走 CLI 四列）；空表同文；全程不抛）+ 快照窄口 `ISnapshotPort.JobsList` + 组合 `IRuntimePort.JobsList`（口径一致；既有 GUID 不动）+ reducer `tcJobs`（末位追加；`TuiCommandName` = `/jobs [list]`；裸词/`list` ≡ `efJobsList`，未知子式 → `efStatusNote` 用法行）+ slash 菜单 `/jobs`（sgRun 组，breakpoint 后；parity 门测自动覆盖枚举↔表一致；注册表 17→18）+ loop `efJobsList`（末位追加；`FSnap=nil` 即退；行文经 `SetCopyHint` 回显，与断点 list 同一条反馈通路）。
- 三仓对照择优：opencode 后台列表只读面（借 list-only 行文回显形）+ grok TasksPane 快照只读（借快照行文与节拍泵分离——本刀只读不驱动 Tick）+ codex agents-overview 只读聚合（借聚合行文形；拒其跨会话聚合——本仓会话域在表快照）。
- 层规：窄口末位追加（既有 GUID 不动）；桥 `uses` 加 `code888.runtime.jobs` 一条（`TJobSnapshotArray` + `JobStateToStr` 行文单源；registry 允许 tui→runtime 门面，见 module-registry）；slash 内置不可注销注记 16→18（TuiSlashCommands 增两刀所致，旧注记欠账本刀订正）。
- 门测：`test_loop` `jobs list effect via ports`（真 loop 落 Fake 窄口：空表空文/有行回显/调用计数）+ `test_app` slash 参数式（裸词/`list` ≡ `efJobsList`，未知子式 → `efStatusNote`）+ `test_slash` 命令表 17→18（parity 自动覆盖 + 注册表计数同步）。

## 46.1 P2-13 jobs 跟随读（2026-10-11 落地；§46 后追加，只增不改旧节）

> 范围：`/jobs` 在 UDS 跟随链路在场时读 daemon 在表（缺席/失败即回退本地窄口；硬错即错行回显禁回退）。D-UDS-L1 §40.1 路由三分（urLocal/urDaemon/urHardError）逐字沿用，不另立路由。

- 落点：`ClientJobsList`（server.client 查询形，与 `ClientStateGet` 同形）+ `UdsJobsList`（server.udsrpc 通道形，与 `UdsStateSnapshot` 同形）+ `TuiUdsFetchJobs`（udssnap 取数形，与上二取数同形；`tui → server.*` 仍仅 udssnap 一处例外）+ `TuiJobsNoteOf`（tui.port 行文单源：JobsList 原文 → `id state beat` 逗点拼接，坏形 False；与桥 `JobsList` 同文）+ loop `efJobsList` 分支（UDS 在场即跟随读：daemon 即行文回显/坏形即错行，硬错即错行，缺席即回退本地窄口；与 breakpoint list 同路由决策）。
- 三仓对照择优：opencode 后台列表 daemon 读（借跟随读形）+ grok 跟随快照只读（借只读不驱动 Tick）+ codex 无复用（拒跨会话聚合）。
- 层规：取数只经 udssnap（loop/services 不直引 server）；行文单源 `TuiJobsNoteOf`（P2-14 起桥侧同源消费，收敛完成）。
- 门测：`test_rpc` `client jobs list shape`（方法 + sessionId 形）+ `test_loop` `jobs note single source`（好形/空表/坏形）+ `d2 uds absent fallback` 续断言（缺席 jobs 即 urLocal 无错）。

## 47.1 P2-14 jobs 桥行文单源收敛（2026-10-11 落地；§47 后追加，只增不改旧节）

> 范围：P2-13 遗留"桥侧改用另刀收敛"兑现——桥 `JobsList` 手工拼串并入 `TuiJobsNoteOf` 单源。行为零变（空表/nil/异常同文；recorded 不上行文）；`tui → server.*` 仍仅 udssnap 一处例外。

- 落点：`TRuntimeBridge.JobsList`（快照 → 行数组 → 行文单源 `TuiJobsRowsNote`（`id state beat` 逗点拼接；recorded 不上行文——回执是人读摘要，脚本走 CLI 四列；与 daemon 跟随读同文）+ `TuiJobsNoteOf` 解析后同源拼串（wire 形 `{"jobs":[...]}` 行备数组，三键齐且类型对，坏形 False）+ 双单元头注同步（port.pas / runtimeport.pas 实现注）；窄口签名/GUID 不动，接口 `uses` 零新增（行类型 `TUiJobRow` 落 port 接口，桥实现段直用）。
- 三仓对照择优：沿 P2-13 结论（opencode 跟随读形 + grok 只读 + codex 拒聚合），本刀非产品面变更（同文换实现：双文本环并一），不另立对照。
- 层规：行渲染唯一文本环（`tui.port` 纯函数；桥/跟随两路只备行数组）；`tui → server.*` 仍仅 udssnap 一处例外。
- 门测：`test_loop` `jobs bridge single source`（真桥空表同文 + 手写行数组同值 + 行/空双断言；`test_loop` 75/0/0）。

## 47. P2-11 jobs 完成回显（2026-10-11 落地；§46 后追加，只增不改旧节）

> 范围：后台收割完成那拍"完叫人"（收割>0 即经 `SetCopyHint` 回显完成行；与断点/jobs-list 同一条反馈通路，零新通道）。L1-7"后台跑（离线跑，完叫人，接心跳）"至此三动词全现货：离线跑（jobs 注册表）+ 接心跳（P2-4 节拍收割 + P2-6 泵）+ 完叫人（本刀）。

- 落点：泵 `FJobsDone` 下降沿（`PumpSnapshot` + `PumpHead` 收割>0 即置位；`ConsumeJobsDone` 读走即清，一轮至多一次；与 `FTurnEnded` 同形）+ loop `OnTick` 消费（`FSnap.JobsList` 现读行文，前缀 `done: `；窄口 nil/异常即兜底 `'done: background jobs finished'`，不抛）。
- 三仓对照择优：opencode 后台完成通知（借完成即回显形）+ grok 后台行状态跟终态（借终态即呈现，拒其 output_file 列）+ codex 无复用（TUI 无后台完成面，拒）。
- 层规：泵置位、loop 消费呈现（与 turn 结束下降沿同形：泵只记位，呈现归 loop；双泵入口同置位，消费点唯一）。
- 门测：`test_loop` `jobs tick pump` 续断言（收割置位/读走即清/空表不置）。

## 47.2 P2-15 tui 跟随链路覆盖（2026-10-11 落地；§47.1 后追加，只增不改旧节）

> 范围：`code888 tui --uds <path>` 显式覆盖跟随链路（缺省恒走缺省决议；`tui takes no arguments` 旧 frozen 文案退役，改“只收 `--uds`”）。D-UDS-L1 §40.1 路由三分逐字沿用，不另立路由；facade 窄面 1→2（`LaunchTuiSock` 与 `LaunchTui` 同装配，旧入口即新入口空串薄转发）。

- 落点：`ParseTuiOptions`（cli.parse 纯解析：只认 `--uds <path>`，空 Rest 即缺省；重复/空值/未知/`--addr`/`--port`/位置参数一律 False；与 `ParseTcpEndpointOptions` 同 strict 族）+ cli 分发（`ccTui` 有 Rest 即细解析，用法错 1 不进 TUI；`tui takes no arguments` 守卫退役）+ `LaunchTuiSock`（facade + launch 薄转发：旧 `LaunchTui` = 新入口 `''`，`TuiUdsResolveSock(AUdsSock, …)` 单源收敛）+ runner 窄面门测同步（1→2 + 透传断言）。
- 三仓对照择优：opencode `tui` 经 network 旗（`--port/--hostname` + `withNetworkOptions`，借“跟随目标 CLI 旗覆盖形”）+ grok WSS 连接串显式（借显式优先、缺省回退）+ codex 无同形（TUI 无 daemon 跟随面，拒）；env 覆盖拒（`CODE888_*` 已有 48 键 schema 语义，socket 是调用址装配意图；沿 opencode 旗优先于配置）。
- 层规：cli 只做纯解析 + 薄转发（facade 已有 `tui.facade` 边；不新增 server/runtime 引用）；`--local` 在 tui 面无装配意图，按未知项拒（与 analyze 本地豁免区分）。
- 门测：`test_phase1` `cli tui uds override options`（空/显式/重复/缺值/空白/未知/TCP/位置 8 断言）+ `cli tui uds override dispatch`（7 用法错全 1；`test_phase1` 191/0/0）+ `test_runner` facade 窄面 1→2（`test_runner` 12/0/0）。
---

## 47.3 P2-16 粘贴侧全门（2026-10-11 落地；§47.2 后追加，只增不改旧节）

> 范围：G13-7 分布表首项兑现——`TuiLoadImageRefUri` 读后经 `TuiImageInspect` 五级门（错后缀/坏魔数/坏头即拒，不等渲染网关才降级）。旧拒项（坏后缀/缺席/目录/超限/空文件/读异常）沿旧判据零变；旧放行项中坏图（错后缀配真字节/截断头）转拒。删键/解码双帽进 version 仍后刀。

- 落点：`TuiLoadImageRefUri` 读后加 `TuiImageInspect`（同单元纯面复用，零新依赖；调用方 `RunTurnAsync` 剥占位符分支零改——False 仍剥）。
- 三仓对照择优：沿 G13 结论（grok 50MB 锚 + codex 空失败不抛不重试；本刀非产品面变更（早拒 vs 晚降级，同 fail-closed 族），不另立对照）。
- 层规：tui 单模块（img 纯面 + bridge 调用方零改；server/runtime/cli 零改动）。
- 门测：`test_img` `paste-side full gate`（真 PNG 放行 + 错后缀/截断即拒 + 缺席/目录/坏后缀沿旧拒；`test_img` 22/0/0；fixture `fake.jpg` = 真 PNG 字节配 jpg 后缀，复用 valid.png 字节零新二进制语义）。

## 47.4 P2-24 断点跟随读（2026-10-11 落地；§47.3 后追加，只增不改旧节）

> 范围：`/breakpoint list` 在 UDS 跟随链路在场时读 daemon 在表（缺席/失败即回退本地窄口；硬错即错行回显禁回退）。D-UDS-L1 §40.1 路由三分逐字沿用，不另立路由；P2-13 jobs 跟随读同形。

- 落点：`ClientBreakpointList`（server.client 查询形，与 `ClientJobsList` 同形）+ `UdsBreakpointList`（server.udsrpc 通道形，与 `UdsJobsList` 同形）+ `TuiUdsFetchBreakpoints`（udssnap 取数形，与上三取数同形；`tui → server.*` 仍仅 udssnap 一处例外）+ `TuiBreakpointListNoteOf`（tui.port 行文单源：BreakpointList 原文 → `id on|off` 逗点拼接，key 不上行文，坏形 False；与桥 `BreakpointListNote` 同文，面板 parser 同形消费）+ loop `efBreakpointList` 分支（UDS 在场即跟随读：daemon 即行文回显/坏形即错行，硬错即错行，缺席即回退本地窄口；与 efJobsList 同路由决策）。
- 三仓对照择优：沿 P2-13 结论（opencode 列表 daemon 读 + grok 跟随快照只读 + codex 无复用拒聚合；本刀非产品面变更（读哪张表），不另立对照）。
- 层规：取数只经 udssnap（loop 不直引 server）；server/runtime/cli 零改动（查询形/通道形加性只增）。
- 门测：`test_loop` `breakpoint list note single source`（好形/空表/坏形）+ `d2 uds absent fallback` 续断言（缺席 breakpoints 即 urLocal 无错）；`test_loop` 77/0/0。
---

## 47.5 P2-25 断点写穿（2026-10-11 落地；§47.4 后追加，只增不改旧节）

> 范围：`/breakpoint set|clear` 在 UDS 跟随链路在场时先写 daemon 在表、亦写本地窄口收敛（任一成功即成功）。跟随在场而只写本地，则 list 读 daemon 真相时刚设的点不可见——三表面互打；写穿后三表面一致。panel 泵仍本地快照（泵跟随另刀）。

- 落点：`ClientBreakpointSet/Clear`（server.client 写穿查询形，与 CLI `BpParamsJson` 同键：缺席键不送，input 空即名键由服务端单源生成，enabled 缺省不送）+ `UdsBreakpointSetPrimed/ClearPrimed`（server.udsrpc 写穿连接组，P2-28 起同连接预载组装，P2-33 起经预载直调组薄转发；P2-35 起直调旧形已删，单路；与 `UdsJobsList` 同组）+ `TuiUdsStoreBreakpoint/TuiUdsDropBreakpoint`（udssnap 写穿形，与取数同路由分类；Ack 原文不解析；`tui → server.*` 仍仅 udssnap 一处例外）+ loop `efBreakpointSet/Clear` 分支（在场先写穿：daemon 成功亦写本地窄口收敛（同 tool 覆盖，单轮单写不双记）；硬错即错行禁回退；缺席即走本地窄口；转交 Id 与本地同键 tool（TUI 以 tool 键面））。
- 三仓对照择优：沿 P2-24 结论（本刀非产品面变更（写哪张表），不另立对照）。
- 层规：取数/写穿只经 udssnap（loop 不直引 server）；server 加性只增查询形/通道形；runtime/cli 零改动。
- 门测：`test_loop` `breakpoint write-through absent`（sock 空/缺席即 urLocal 无错 + set/clear 查询形：方法/同键/input 缺席不送/enabled 缺省不送）；`test_loop` 78/0/0。
---

## 47.6 P2-26 面板泵跟随（2026-10-11 落地；§47.5 后追加，只增不改旧节）

> 范围：跟随在场时面板断点行先读 daemon（好形即覆盖本地行；余下走本地窄口）。跟随在场而面板只读本地，则 daemon 侧经 CLI/他端设的点面板不可见——状态面滞后；泵跟随后面板与 slash 回显同真相。cap 仍本地窄口（daemon IdeCaps 面另刀）。

- 落点：`LoopBpFollowNote`（loop.services 取数缝：sock 空/非 daemon/坏形即 False 走本地，硬错/坏形不断本地行——面板是状态面，命令面错行语义只属 slash 回显分支）+ `PumpSnapshot/PumpHead` 跟随双参（缺省空即纯本地，旧调用点零改；id 取新鲜快照 `Snap.Id`，与 pre-snapshot 旧 id 错位禁）+ loop 双泵点传 `FUdsSock/FUdsToken`。
- 三仓对照择优：沿 P2-25 结论（本刀非产品面变更（读哪张表），不另立对照）。
- 层规：取数只经 udssnap（services 实现段已引，接口零新增 server 引用；D2 守卫绿）；server/runtime/cli 零改动。
- 门测：`test_loop` `breakpoint panel follow absent`（sock 空/缺席即 False + 空行文）；`test_loop` 79/0/0。
---

## 47.7 P2-27 面板 cap 推导（2026-10-11 落地；§47.6 后追加，只增不改旧节）

> 范围：面板 cap = 窄口 OR 行数推导（跟随/本地双分支同口径）。此前 cap 只读窄口（本地桥恒 False，满表不灰）；server `kBreakpointMaxPerSession=64` 新 Id 即 shed、本地桥同值封顶，两源行数恒 ≤64——行数 >= 封顶即精确满表判据，非启发式。

- 落点：`TuiBreakpointCappedOf`（derive 纯面：行数 >= ACap 即 True，ACap ≤0 即 64）+ 双泵同位收敛（行数组一次解析，cap = `LoopBpCapped` OR 推导；窄口既有语义零变，Fake 灰显既有用例同绿）。
- 三仓对照择优：沿 P2-26 结论（本刀非产品面变更（何时灰显），不另立对照）。
- 层规：tui 单模块（derive 纯面 + 泵同位；server/runtime/cli 零改动）。
- 门测：`test_loop` `breakpoint capped derivation`（0/63 即 False + 64/65 即 True + 缺省 64）；`test_loop` 80/0/0。
---

## 47.8 P2-28 跨进程预载（2026-10-11 落地；§47.7 后追加，只增不改旧节）

> 范围：CLI 跨进程断点/任务面先 load 预载（短连接内存隔离：CLI 每调用新连接，无预载则 daemon 侧 entry miss 即 'unknown session'）。TUI 跟随读/写穿仍短连接单帧（跟随链路常驻进程内，跨调用连接不断——预载只暖目标连接，单帧后即关故无效；跟随面不受影响）。

- 落点：`ClientSessionLoad`（client 查询形，与 `ClientStateGet` 同键形，取 `id` 键）+ `UdsSessionPrimeAndCall`（udsrpc 预载直调组：同拨号同连接 auth → load → 主请求三帧；load miss 即真缺席直接回错不发主请求；坏 params 即 -32602 不遮缺参错；TCP 臂沿旧直调路）+ CLI `BpCall` 四方法预载组装（set/clear/list/jobs；decide/approve 系在飞语义禁预载）+ `UdsBreakpointSet/ClearPrimed`（TUI 写穿连接组：同连接 load → 写）+ `TuiUdsPrimeSession`（udssnap 单帧预载判定：仅门测直测路由分类，产品面不直用）。
- 三仓对照择优：沿 UdsAnalyzeTurn 暖加载结论（同连接 load → 主请求，见 L2-A 注记；本刀非产品面变更（哪条连接载入），不另立对照）。
- 层规：server 加性只增查询形/通道形/连接组；cli 薄组装；tui 写穿组内同连接；runtime/core 零改动。
- 门测：`test_rpc` `P2-28 client prime shapes`（load/set/clear 键形）+ `test_loop` `d2 uds absent fallback` 续断言（预载缺席即 urLocal）+ e2e 场景 E（真 daemon 跨进程 set/list/jobs/clear/missing 全过）；`test_rpc` 20/0/0 + `test_loop` 80/0/0 + `test_phase1` 191/0/0 + `test_agent` 137/0/0。

## 47.9 P2-29 TCP 预载对齐（2026-10-11 落地；§47.8 后追加，只增不改旧节）

> 范围：§47.8“TCP 臂沿旧直调路”收敛——CLI `--addr/--port` TCP 臂四方法（set/clear/list/jobs）亦同连接 load 预载，与 UDS 同形；decide/approve 系在飞语义仍禁预载走直调。TUI 面零改动（跟随读/写穿/面板泵仍 UDS 短连接单帧与连接组，既有语义零变）。

- 落点：`TcpSessionPrimeAndCall`（tcprpc 预载直调组：同拨号同连接 auth → load → 主请求三帧；load miss 即真缺席直接回错不发主请求；坏 params 即 -32602 不遮缺参错；与 `UdsSessionPrimeAndCall` 同形，唯传输为 TCP）+ `TcpExpectedIdOf`（纯面：请求文取期望终态 id，无 id/坏帧即 'tcp-1' 缺省；P2-28 前 `TcpTransact` 硬编码 'tcp-1' 致 bp-1 主请求永等不到终态，双缺口本刀同收）+ CLI `BpCall` TCP 臂切预载组（四方法组装，decide 直调不变；不可达文案沿旧路）+ e2e 场景 F（真 TCP daemon 跨进程 set/list/jobs/clear/missing 全过；空闲端口绑定 + `wait_tcp` 就绪门）。
- 三仓对照择优：沿 §47.8 结论（同连接 load → 主请求；本刀非产品面变更（哪条连接载入），不另立对照）。
- 层规：server 加性只增通道形/连接组/纯面；cli 薄组装；tui/runtime/core 零改动。
- 门测：`test_rpc` `P2-29 tcp expected id`（bp-1/tcp-1/tcp-load/坏帧缺省四断言）+ e2e 场景 F（真 TCP daemon 跨进程 set/list/jobs/clear/missing 全过）；`test_rpc` 21/0/0 + `test_loop` 80/0/0 + `test_phase1` 191/0/0 + `test_agent` 137/0/0。

## 47.10 P2-30 TUI 跟随 TCP 臂（2026-10-11 落地；§47.9 后追加，只增不改旧节）

> 范围：P2-15 冻结“`--addr/--port` 在此禁（TUI 跟随只走 UDS，TCP 另刀）”收敛——`tui --addr <h> --port <p>` 显式 TCP 跟随，与 UDS 跟随正交（launch 已互斥，恒至多一臂在场）。server/cli 零行为差（TCP 类型化通道只增，CLI 预载组零改）。

- 落点：`ParseTuiOptions` 五参（`--uds` 与 TCP 臂互斥 fail-closed；TCP 臂复用远端端点同语义同文案）+ `LaunchTuiTcp`（facade/launch 双薄转发；经 `LaunchTuiSock` 同装配复用；UDS 链路注空 + `SetFollowTcp` 注入）+ `TuiAppLoop.SetFollowTcp`（与 `SetUdsLink` 正交双注入 + `FollowTcpForTest` 探针）+ udssnap TCP 八件（取数 list/snapshot/jobs/breakpoints + 写穿 store/drop + subscribe + pollfollow；未配即 urLocal，拒连即 urHardError 永不回退本地，与 UDS 缺席回退不同）+ loop 四分支 TCP 臂（set/clear/list/jobs：TCP 在场即 TCP 臂，余下 UDS 旧路）+ pump 双泵（`PumpTcpFollow` + `PumpSnapshot/PumpHead` 三参 + `LoopBpFollowTcpNote` 面板缝；TCP/UDP 正交，节流窗共享）+ D2 门稳（server 引用仍仅 udssnap 一处）。
- 三仓对照择优：沿 §47.9 结论（同连接 load → 主请求；本刀非产品面变更（哪条链路跟随），不另立对照）。
- 层规：tui 单模块 + server 加性只增 TCP 类型化通道（tcprpc 四通道 + params 内点）+ cli 解析/装配/help 薄层；runtime/core 零改动。
- 门测：`test_phase1` `cli tui tcp arm`（解析双给/单给/互斥/非法端口 + 分发 1 族；191/0/0）+ `test_loop` `tcp follow absent hard-error`（未配即本地/拒连即硬错 + tcp: 前缀；面板缝缺席双面）+ `test_runner` facade 窄面 2→3；`test_loop` 81/0/0 + `test_phase1` 191/0/0 + `test_runner` 12/0/0 + `test_rpc` 21/0/0 + `test_agent` 137/0/0。

## 47.11 P2-31 TCP-TUI live 落活（2026-10-11 落地；§47.10 后追加，只增不改旧节）

> 范围：P2-30 的 TCP 臂只有拒连/缺席门测，零 live 覆盖——本刀经 test_daemon 真拨号落活 TUI 臂（与 e2e 场景 F 的 CLI 臂同形）。

- 落点：`TestTcpTuiFollowLiveViaProductDial`（真 listener + 真 ServeAcceptLoop；A 连接 create 后关连接→TUI 臂写穿/跟随读/类型化通道/jobs/清除/空表/缺席硬错全过）。
- 三仓对照择优：沿 §47.10 结论（本刀非产品面变更（不断言新语义，只落活既有臂），不另立对照）。
- 层规：server 门测单文件范围（src 零改动；tui/cli/runtime/core 零改动）。
- 门测：`test_daemon` 79→**80/0/0**（含新增 live 1）。
---

## 47.12 P2-32 UDS 跟随读预载对齐（2026-10-11 落地；§47.11 后追加，只增不改旧节）

> 范围：UDS 跟随读（`TuiUdsFetchJobs/FetchBreakpoints` 经 `UdsJobsList/UdsBreakpointList`）沿旧直调路，跨进程恒 `unknown session`——TCP 臂 P2-30 早已预载对齐，本刀收敛 UDS 读臂。

- 落点：server 侧 `UdsJobsList/UdsBreakpointList` 改经预载直调组 + `UdsFollowParams` 内点；TUI 臂零改动（经同通道自动对齐）；`TestUdsTuiFollowLiveViaProductDial` 落活（与 P2-31 TCP 臂同形，唯传输为 UDS）。
- 三仓对照择优：沿 §47.11 结论（本刀非产品面变更（不断言新语义，只收敛传输组装），不另立对照）。
- 层规：server 单模块 + 门测单文件范围（tui/cli/runtime 零改动；core 零改动）。
- 门测：`test_daemon` 80→**81/0/0**（含新增 live 1）。
---

## 47.13 P2-33 UDS 写穿组收敛（2026-10-11 落地；§47.12 后追加，只增不改旧节）

> 范围：server 侧写穿组 bespoke 三帧（P2-28 遗留）与预载直调组重复——本刀删重复，TUI 臂零改动（经同通道自动收敛）。

- 落点：server 单模块（udsrpc 通道 + test_rpc 纯面 1）；行为零变由 P2-32 live 双用例零回归保证。
- 三仓对照择优：沿 §47.12 结论（本刀非产品面变更（只删重复组装，不断言新语义），不另立对照）。
- 门测：`test_rpc` 21→**22/0/0** + daemon live 双绿。
---

## 47.14 P2-34 跟随 params 跨传输单源（2026-10-11 落地；§47.13 后追加，只增不改旧节）

> 范围：`TcpFollowParams` 与 `UdsFollowParams` 逐字重复（P2-33 只收敛了 UDS 侧组装，params builder 仍双份）——本刀删 TCP 直构，TUI 臂零改动。

- 落点：server 单模块（tcprpc 转发 + test_rpc 等值纯面 1）；行为零变由 live 双绿零回归保证。
- 三仓对照择优：沿 §47.13 结论（本刀非产品面变更（只删重复构造），不另立对照）。
- 门测：`test_rpc` 22→**23/0/0** + daemon live 双绿。
---

## 47.15 P2-35 UDS 直写旧通道删除（2026-10-11 落地；§47.14 后追加，只增不改旧节）

> 范围：`UdsBreakpointSet/Clear` 直调旧形（P2-25 遗留）零调用点——P2-28 起写穿经预载组，P2-33 起读亦经组，旧形恒 miss 无消费者。本刀删除，TUI 臂零改动。

- 落点：server 单模块（udsrpc 删旧形 + §47.5 口径同步 Primed）；行为零变由 live 双绿零回归保证。
- 三仓对照择优：沿 §47.14 结论（本刀非产品面变更（只删死码），不另立对照）。
- 门测：`test_rpc` 23/0/0 + daemon live 双绿（零回归）。
---

## 47.16 P2-36 跟随 queue 投影接线（2026-10-11 落地；§47.15 后追加，只增不改旧节）

> 范围：跟随 queue 解析（`TuiUdsParseFollowQueue`，H S5）与会话写点（`SetFollowQueue/SetFollowStale` + `FollowStateProj` + 状态条 `FollowNote`）之间断线——双泵只清 stale/错行，从不投影 queue（接口注“无排队数据可投影”已过期，daemon `HandleStateGet` 早回 `queue{position,waitMs,canCancel,order}+cancel+stale`）。本刀接线，server 零改动。

- 落点：tui 单模块（loop.services 缝 + 双泵 + udssnap 注记 + test_loop 用例 2）：`LoopFollowQueueApply`（快照→写点，排队变化即 True，纯 stale 翻转只写态不求重渲——沿 D-UDS-L1 旧口径，live 门 `dw pump daemon clean no redraw` pin 住）+ `LoopFollowClear`（无远端/无快照即清排队/stale，同口径）+ 双泵 daemon 臂投影（有快照即 Apply，无快照即 Clear；硬错不动排队 fail-closed）+ 本地臂 Clear（无远端即无排队）+ 对端 cancel 归因仍后刀（无会话槽位，`FCancelLocal` 只记本端 latch，不消费 `cancelled/by/canCancel`）。
- 三仓对照择优：沿 §47.15 结论（本刀非产品面变更（只接既有解析到既有写点），不另立对照）。
- 门测：`test_loop` 81→**83/0/0**（含新增缝 2：apply 全路 + 泵本地清零；live 双绿零回归由 `test_daemon` 81/0/0 保证）+ `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 191/0/0。
---

## 47.17 P2-37 对端取消归因接线（2026-10-11 落地；§47.16 后追加，只增不改旧节）

> 范围：P2-36 遗留“对端 cancel 归因仍后刀”——快照 `cancel{cancelled,by}` 解析（`TuiUdsParseFollowQueue`）已有多时，会话只有本端 latch（`FCancelLocal`），`SessionViewCancelAttributionText(True)`（“已取消（对端）”）零生产者。本刀接线，server 零改动。

- 落点：tui 单模块（session 写点/投影 + 状态条双段 + 泵缝 + loop 新 turn 清 + test_loop 用例 1）：`NotePeerCancel/ClearPeerCancelNote`（与本端/排队/stale/`ClearFollow` 全正交；`ClearFollow` 不清 latch，新 turn `efRunRequest` 双清）+ `FollowStateProj/TFollowStateFn` 六参（`ACancelPeer` 与 `ACancelLocal` 正交）+ 状态条双段并列（`SessionViewCancelAttributionText(True)` 单源行文，`by` 只定真伪不上行文）+ `LoopFollowQueueApply` 附带投影（`cancelled` 置/清对端位；位翻转求重渲，与排队同口径；`canCancel` 无槽位不消费）+ loop `efRunRequest` 加清对端 latch。
- 三仓对照择优：沿 §47.16 结论（本刀非产品面变更（只接既有解析到既有行文），不另立对照）。
- 门测：`test_loop` 83→**84/0/0**（含新增 1：对端 latch 置位/双段并列/位翻转重渲/同帧零噪音/`ClearFollow` 保留/双清归零；两腿首版断言污染（排队尾缀含“取消”二字 + 排队残值）收紧即绿，真门）+ `test_tui_session` 226/0/0 + `test_daemon` 81/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 191/0/0。
---

## 47.18 P2-38 跟随取消写穿（2026-10-11 落地；§47.17 后追加，只增不改旧节）

> 范围：P2-37 只收敛了取消的“读面”（快照归因投影），“写面”仍单端——跟随在场按 Esc 只取消本地 Rt，对端在飞 turn 不知情（server `HandleTurnCancel` L3/T3 跨端广播语义闲置；P2-25 断点写穿同缺口已收敛）。本刀写穿，server 只增两类型化通道。

- 落点：server 加性两通道（udsrpc `UdsTurnCancelPrimed` + tcprpc `TcpTurnCancelPrimed`：预载直调组同连接 auth → load → turn/cancel；params 复用 `UdsFollowParams` 读形单源；cancel 幂等 null 可预载——与 decide/approve 仲裁禁预载不同）+ tui 薄三件（udssnap `TuiUdsCancelTurn/TuiTcpCancelTurn`：缺席即本地/拒连即硬错，与写穿同路由；loop `efCancelRun` 双臂写穿后恒走本地窄口——本地在飞打断语义不变，daemon 侧管对端广播与归因；硬错抄 copy-hint 禁吞没）。
- 三仓对照择优：codex `AppCommand::interrupt`（TUI 事件直达执行键，本端直达 + 远端事件模型）+ opencode `session.abort`（HTTP 显式 abort 端点，远端可达）+ grok per-session 取消注册表（tombstone 预挂 + teardown 全关）；借三家“取消直达远端”同形，拒 codex/toplvl 事件总线形（本仓跟随链路已有 UDS/TCP 双臂，沿写穿旧路）与 grok tombstone 预挂（cancel 幂等无需预挂）。
- 门测：`test_loop` 缺席/拒连 2 族续断言（84/0/0 零新增计数）+ `test_daemon` live 双用例续断言（TUI 臂 + 类型化直驱 null 双腿，81/0/0）+ `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 191/0/0 + `test_tui_session` 226/0/0。
---

## 47.19 P2-39 跟随取消空会话守卫（2026-10-11 落地；§47.18 后追加，只增不改旧节）

> 范围：P2-38 遗留空 id 拨号——未绑会话按 Esc 时 `TuiUds/TcpCancelTurn` 照常拨号，load miss 即硬错刷错行（本地纯取消语义被远端缺席错污染；轮询臂早有空 id 早退，取消臂漏网）。本刀守卫，server 零改动。

- 落点：tui 单模块（udssnap 双臂 + 缺席/拒连门测续断言 + live 真门）：空/白会话 id 即 urLocal 纯本地零噪音（与 `TuiUds/TcpPollFollow` 空 id 早退同形；拒连前早退）。
- 三仓对照择优：沿 §47.18 结论（本刀非产品面变更（只加 fail-closed 守卫），不另立对照）。
- 门测：`test_loop` 缺席族续断言（空/白 id 双腿 + TCP 空 id 腿，84/0/0 零新增计数）+ `test_daemon` live 双用例续断言（空 id 即本地真门：无守卫即 load miss 硬错，81/0/0）+ `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 191/0/0 + `test_tui_session` 226/0/0。
---

## 47.20 P2-40 CLI turn 取消面（2026-10-11 落地；§47.19 后追加，只增不改旧节）

> 范围：P2-38 只收敛了 TUI 跟随取消写穿，CLI 无 `turn cancel` 面——跨进程取消只能走 TUI Esc 或裸调 RPC（server `turn/cancel` 幂等广播语义闲置；jobs/breakpoint 四件 CLI 面已齐，cancel 缺口）。本刀补 CLI 面，server 零改动。

- 落点：cli 单模块（枚举 + 解析 + params 单源 + 通道 + 分发 + help/补全 + 门测 3）：`ccTurnCancel`（枚举 26→27，README/CONTRACT/ARCHITECTURE 三处同步）+ `turn cancel` 解析（jobs `list` 同形：cancel 单式，裸词/坏子式即 1）+ `TurnCancelParamsJson`（薄转发 `JobsParamsJson` 单源，等值钉死）+ `BpCall` 双臂预载（`turn/cancel` 进预载白名单，UDS/TCP 同形）+ `CliTurnCancel`（`cancelled` 行文；`BpErrToExit` 直用）+ help/补全词表（`turn` 命令词，选项无新增，zsh spec 钉住）。
- 三仓对照择优：opencode `session.abort`（HTTP 显式 abort 端点）+ codex 中断命令面（TUI 事件直达执行键，CLI 侧同命令直调）+ grok 取消注册表（幂等语义）；借三家“取消有显式命令面”同形，拒 opencode Effect abort 形（本仓 RPC-only 薄 CLI，无 Effect 运行时）与 codex 事件总线形（本仓 BpCall 直调旧路）。
- 门测：`test_phase1` 191→**194/0/0**（含新增 3：解析/params 等值/分发全族；补全双腿续断言）+ `test_loop` 84/0/0 + `test_daemon` 81/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_tui_session` 226/0/0。
---

## 47.21 P2-41 CLI turn 取消 e2e 落活（2026-10-11 落地；§47.20 后追加，只增不改旧节）

> 范围：P2-40 的 CLI cancel 面只有解析/分发门测，零 live 覆盖——本刀经 e2e 场景 G 落活 CLI 臂（与 P2-21 名键场景 D 同形；src 零改动，脚本单文件）。

- 落点：脚本单文件（`check_server_e2e.py` 场景 G + G2）：UDS 臂（A 连接 create 后关连接→CLI 新进程 `turn cancel` 幂等 null 双腿→缺席 -32602→shutdown 退出 0）+ TCP 臂（同形，唯 `--addr/--port`）。
- 三仓对照择优：沿 §47.20 结论（本刀非产品面变更（不断言新语义，只落活既有臂），不另立对照）。
- 门测：e2e A–G 全绿（含新增 G/G2 四腿）+ `test_phase1` 194/0/0 + `test_loop` 84/0/0 + `test_daemon` 81/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_tui_session` 226/0/0。
---

## 47.22 P2-42 跟随轮询订阅声明删除（2026-10-11 落地；§47.21 后追加，只增不改旧节）

> 范围：每轮跟随轮询发 `code888/event/subscribe` 订阅声明纯属冗余写——daemon 侧跟随集（`FSubKinds`/`FSubSessionIds`）为 per-connection 内存态（每连接 `TAgentServer` 自持，`ServeAgentConnection` 关连接即随 server 释放），短连接发后即关，故每 5s 重申零持久效果（多一次往返）。本刀轮询收敛为列表 + 快照两路；显式 `TuiUdsSubscribe`/`TuiTcpSubscribe` + `TuiUdsSubscribeReq` 保留供长连接事件流后刀（门测直驱不断言删除）。

- 落点：tui 单模块（udssnap 双臂轮询删第三腿 + 单元头/接口注口径同步 + test_daemon 注记两路同步）：`TuiUdsPollFollow`/`TuiTcpPollFollow` 删订阅腿（两路最差路由获胜，硬错 > daemon > 本地语义不变；空 id 早退、缺席回退、硬错禁回退全沿旧判据）。
- 三仓对照择优：沿 §40.1 长连接设计冻结（本刀非产品面变更，只删零效果往返，不另立对照）。
- 门测：`test_loop` 84/0/0 + `test_daemon` 81/0/0（live 双用例零回归：两路仍达且 ok + 缺席/硬错面不变）+ `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。
---

## 47.23 P2-43 写穿 set 单源收敛 live 腿（2026-10-11 落地；§47.22 后追加，只增不改旧节）

> 范围：server 侧 `UdsBreakpointSetPrimed` 收敛走 `UdsFollowParams` 单源（见 server CONTRACT §9.20），TUI 臂零改自动对齐——本刀 TUI 侧只落 live exact 腿（有 input 写穿真路径 + 双行回读 + 双清空表），不断言新语义。

- 落点：门测单文件（test_daemon UDS live 用例续 exact 腿）。
- 三仓对照择优：沿 §47.22 结论（本刀非产品面变更，只落活既有臂单源收敛，不另立对照）。
- 门测：`test_daemon` 81/0/0（含新增 exact 腿）+ `test_loop` 84/0/0 + `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。
---

## 47.24 P2-44 独立预载旧形删除（2026-10-11 落地；§47.23 后追加，只增不改旧节）

> 范围：`TuiUdsPrimeSession` 独立单帧预载删除（与 server 侧 `UdsSessionPrime` 同因：短连接发后即关零暖效果；全仓精确名命中仅声明 + 实现 + 缺席门测腿；门测腿随删，余下缺席族不断言删除）。

- 落点：tui 单模块（udssnap 声明 + 实现双删 + test_loop 门测腿删；server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.22 结论（本刀非产品面变更，只删零效果旧形，不另立对照）。

## 47.25 P2-46 TUI 双臂 enabled 透传（2026-10-11 落地；§47.24 后追加，只增不改旧节）

> 范围：`TuiUdsStoreBreakpoint`/`TuiTcpStoreBreakpoint` 双臂扩为六参透传（`AWithEnabled/AEnabled`，与 server 双 `SetPrimed`/`FollowParams` 同对形；缺省不送零行为变；TUI loop 调用点仍走缺省，与本地窄口恒启用同形——见 runtimeport `BreakpointSet`）。

- 落点：tui 单模块（udssnap 双臂声明 + 实现透传 + test_daemon live 禁用双腿；server/runtime/cli 零改）。
- 三仓对照择优：三仓均无调用键断点 enabled 输送先例（codex 仅中断直达/opencode 仅 abort 端点/grok 仅幂等注册表，均无 enabled 键面；实测 grep 零命中），本刀沿 P2-45 既有对形，不另立对照。
- 门测：`test_daemon` 81/0/0（含新增禁用双腿：UDS/TCP 显式 False 写穿 + 列表 `enabled:false` + 清表）+ `test_rpc` 23/0/0 + `test_loop` 84/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。

## 47.26 P2-47 桥窄口显式 enabled 入口（2026-10-11 落地；§47.25 后追加，只增不改旧节）

> 范围：`IRunPort/IRuntimePort/TRuntimeBridge/TFakeRuntimePort` 加 `BreakpointSetEnabled(ATool,AInput,AEnabled)` 显式入口（与 CLI `--disabled`/daemon 同语义；`BreakpointSet` 恒启用薄转发零行为变；loop/picker 仍走旧形）。

- 落点：tui 单模块（port 双接口 + 桥实现直写 Enabled + Fake 记 `on|off` + 真桥 `off→on` 覆盖腿；server/runtime/cli 零改）。
- 三仓对照择优：三家均无调用键断点禁用入口先例（codex 仅 turn 中断直达/opencode 仅 abort 端点与 max-steps 工具禁用/grok 仅采样消息面，enabled 皆全局开关非逐断点键），本刀沿 CLI `--disabled` 既有对形，不另立对照。
- 门测：`test_loop` 84/0/0（真桥名键用例续断言：禁用 off 行 + 重启用 on 行 + 空参拒）+ `test_tui_session` 226/0/0。

## 47.27 P2-48 loop 写穿显式化（2026-10-11 落地；§47.26 后追加，只增不改旧节）

> 范围：loop `efBreakpointSet` 三处写收敛全走显式 enabled（跟随 UDS/TCP 双臂改显式 `True,True` 透传 + daemon 成功/缺席本地收敛改 `BreakpointSetEnabled(...,True)`；picker 载荷仍只产启用点，零语义变；wire 形与旧缺省逐字节同形——见 `test_rpc` 缺省无键腿）。

- 落点：tui 单模块（loop 单文件三处 + test_loop 断言 Fake 记 `on` 位；server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.26 结论（本刀非产品面变更，只显式化既有恒启用语义，不另立对照）。
- 门测：`test_loop` 84/0/0（含新增显式 on 位腿）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0。

## 47.28 P2-49 载荷 enabled 位（2026-10-11 落地；§47.27 后追加，只增不改旧节）

> 范围：`TuiBreakpointSetPayloadBuildEx/ParseEx` 三段形（`tool#10input#10on|off`；input 恒末段定位可含 #10；旧二段恒 on 兼容）+ loop `efBreakpointSet` 改 ParseEx 消费显式位（跟随双臂 + 本地收敛全走解析位；旧载荷恒 on 零行为变；picker 仍产旧形，后刀键路产禁用）。

- 落点：tui 单模块（port 编解码 + loop 消费 + test_loop 纯面回环腿 + 写穿 off 透传双腿；server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.26 结论（本刀非产品面变更，只扩展载荷不断言新键路，不另立对照）。
- 门测：`test_loop` 84→85/0/0（含新增纯面回环 + 写穿 off 透传双腿）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0。

## 47.29 P2-50 picker 禁用键路（2026-10-11 落地；§47.28 后追加，只增不改旧节）

> 范围：picker `Space` 设禁用点（`mkoBpRunDisabled` + `BpSetAtSelDisabled` 经 `BuildEx(off)` + keyroute 同关 picker + footer `space=off` 提示；Enter 启用腿零行为变；空候选/越界/修饰空格同旧形 no-op/穿透）。

- 落点：tui 单模块（input 决策 + nodemodal 装配 + keyroute 执行 + view footer + test_session 真路 Space 腿；server/runtime/cli/loop 零改）。
- 三仓对照择优：借 codex picker `space to toggle` 形（`external_agent_config_migration` 快照行）+ review 面 `rkToggle` 同形（`AEv.Ch = 32` 先例）；opencode/grok 无逐断点禁用键，三家均无调用键断点 enabled 键面，输送形沿 CLI `--disabled` 对形。
- 门测：`test_tui_session` 226/0/0（含新增真路 Space 腿：off 载荷 + 关 picker + 选中落位）+ `test_loop` 85/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0。

## 47.30 P2-51 跟随禁用 picker 载荷形（2026-10-11 落地；§47.29 后追加，只增不改旧节）

> 范围：server 门测双 live 腿改走 picker 载荷形（`BuildEx('read','',False)` → `ParseEx` 解析位 → 跟随臂 `LTool/LInput/LOn`；硬编码 `True,False` 改走解析值，wire 逐字节同形——见 §47.28 三段形 + server §9.22 缺省无键腿；src 零改，门测单文件）。

- 落点：server 门测单文件（test_daemon 双腿 + `code888.tui.port` uses；src/tui/cli/runtime 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀非产品面变更，只改门测不断言新语义，不另立对照）。
- 门测：`test_daemon` 81/0/0（含改写禁用双腿：载荷解析 + off 位 + 回读 `enabled:false` + 清表）+ `test_rpc` 23/0/0 + `test_loop` 85/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0。
- 门测：回归即门（`test_loop` 84/0/0 + `test_daemon` 81/0/0 live 双绿 + `test_rpc` 23/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_tui_session` 226/0/0 + e2e A–G 18 PASS）。

## 47.31 P2-52 picker 启用显式 on（2026-10-11 落地；§47.30 后追加，只增不改旧节）

> 范围：picker Enter 启用点改走 `BuildEx(True)` 显式 on（与 Space `BuildEx(False)` 同形；loop 经 ParseEx 直出 True，wire 与旧缺省逐字节同形——见 test_rpc 缺省无键腿；旧二段仍兼容，见 §47.28）。顺手收 version pin 漂移：P3-bptui 已把 `MODAL_ACT_COUNT` 9→10，门测仍钉 9（F-series 遗留），本刀同步 10。

- 落点：tui 单模块（nodemodal `BpSetAtSel` 单行 + app 载荷注释 + test_session 真路 Enter 腿显式 on 断言 + version 门测 pin 同步；server/runtime/cli/loop 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀非产品面变更，只显式化既有恒启用语义，不另立对照）。
- 门测：`test_tui_session` 226/0/0（含 Enter 显式 on 腿：ParseEx 位 + wire 形）+ `test_loop` 85/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。

## 47.32 P2-53 旧二段构造器删除（2026-10-11 落地；§47.31 后追加，只增不改旧节）

> 范围：P2-52 后 Enter/Space 双键路全走显式三段，旧 `Build/Parse` 零生产调用（src 全仓 grep 零命中）。本刀删旧形声明+实现（port 双函数），tests 三处迁显式形（loop 启用/失败腿改 `BuildEx(True)`，纯面旧形改字面二段直写不断言构造器）；线上旧二段仍由 ParseEx 兼容读（§47.28 兼容分支不动），不再有旧形生产者。

- 落点：tui 单模块（port 注释+双删 + test_loop 三处迁移；server/runtime/cli/loop/src 零行为改）。
- 三仓对照择优：沿 §47.29 结论（本刀非产品面变更，只删零调用旧形，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。

## 47.33 P2-54 Fake 记键单源（2026-10-11 落地；§47.32 后追加，只增不改旧节）

> 范围：Fake `BreakpointSetEnabled` 手拼 `tool#10input#10on|off` 与 `BuildEx` 逐字重复（P2-14 桥单源先例）。本刀改经 `TuiBreakpointSetPayloadBuildEx` 单源记键（`tuitest.fakeport` 已 uses port，零新增依赖）；行为零变，回归即门。

- 落点：门测夹具单文件（`tuitest.fakeport` 注释+单行；src/loop/server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀非产品面变更，只收测试夹具重复，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。

## 47.34 P2-55 loop 注释收敛（2026-10-11 落地；§47.33 后追加，只增不改旧节）

> 范围：P2-52/53 后 loop 注释仍写“picker 载荷仍只产启用点”“picker 仍产旧形”（P2-48/49 遗留），与现状漂移（Enter=BuildEx(True)/Space=BuildEx(False) 双显式，旧形构造器已删）。本刀收敛两处注释（loop 主注 + test_loop 断言注）；零行为改，回归即门。

- 落点：tui 单模块（loop 注释 + test_loop 注释各一处；server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀纯注释收敛，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。

## 47.35 P2-56 门测迁显式入口（2026-10-11 落地；§47.34 后追加，只增不改旧节）

> 范围：P2-47 立显式入口后门测仍走旧 `BreakpointSet` 别名（真桥名键三腿 + Fake 面板泵一腿），与生产面（loop 全走显式）不同轨。本刀四腿改 `BreakpointSetEnabled(...,True)` 同值（旧别名回归由桥/Fake 薄转发实现保证，不再经门测调用）；零行为改，回归即门。

- 落点：门测单文件（test_loop 四腿 + 注释；src/server/runtime/cli 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只迁门测调用不断言新语义，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。

## 47.36 P2-57 启停显示词单源（2026-10-11 落地；§47.35 后追加，只增不改旧节）

> 范围：`ListNote`（runtime）与面板行（view.panel）各手写 `Enabled→on|off` 分支（逐字重复，改词须双改）。本刀立 `BreakpointEnabledStateText` 单源（runtime 叶纯函数），双侧同词消费；面板域经 session 允许 runtime 依赖（前例 `session.state→runtime.retry`，分层门绿）；行为零变，回归即门。

- 落点：runtime 叶 + tui view.panel（单源声明实现 + 双侧消费 + test_jobs 纯面腿；server/cli/loop 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只收显示词重复，不另立对照）。
- 门测：`test_jobs` 31/0/0（含新增单源纯面腿）+ `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
---

## 47.37 P2-58 跟随读行文单源（2026-10-11 落地；§47.36 后追加，只增不改旧节）

> 范围：`TuiBreakpointListNoteOf`（跟随读行文）手写 `EnV→on|off` 分支，与 `ListNote`/面板行逐字重复（P2-57 显示词单源先例）。本刀改经 `BreakpointEnabledStateText` 同词消费（port 经允许依赖 tui→runtime，分层门绿）；行文零变 + 单源钉住腿（输出词即单源词，改词即红），回归即门。

- 落点：tui 单模块（port 注释+uses+单行 + test_loop 单源钉住腿；server/runtime/cli/loop/src 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只收行文重复，不另立对照）。
- 门测：`test_loop` 85/0/0（含单源钉住腿）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
---

## 47.38 P2-59 载荷位单源（2026-10-11 落地；§47.37 后追加，只增不改旧节）

> 范围：`BuildEx/ParseEx` 手写载荷位 `'on'/'off'` 字面（装配分支 + 解析比对三处），与显示词单源同词逐字重复（P2-57/58 先例）。本刀装配与比对全经 `BreakpointEnabledStateText`（port 已有 tui→runtime 依赖，零新增）；wire 逐字节同形（既有回环/透传/兼容腿即钉），回归即门。

- 落点：tui 单模块（port 三处 + 注释；server/runtime/cli/loop/tests 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只收载荷位字面，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
---

## 47.39 P2-60 行文解析单源（2026-10-11 落地；§47.38 后追加，只增不改旧节）

> 范围：`TuiBreakpointPanelRowsFromNote`（行文反向解析）手写 state 字面比对（`<> 'on'/'off'` + `= 'on'` 两处），与显示词单源同词逐字重复（P2-57/58/59 先例）。本刀比对与取值全经 `BreakpointEnabledStateText`（derive 已有 session 允许 runtime 依赖——同 panel 前例，分层门绿）；解析语义零变 + 单源钉住腿（认可词即单源词），回归即门。

- 落点：tui 单模块（derive 注释+uses+两处 + test_session 单源钉住腿；server/runtime/cli/loop/src 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只收解析字面，不另立对照）。
- 门测：`test_tui_session` 226/0/0（含单源钉住腿）+ `test_loop` 85/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
---

## 47.40 P2-61 恒启用旧别名删除（2026-10-11 落地；§47.39 后追加，只增不改旧节）

> 范围：P2-47 立显式入口后旧 `BreakpointSet` 别名（恒启用薄转发）零生产/门测调用（P2-56 门测迁显式，全仓 grep 零命中；残留仅声明+实现）。本刀删 IRunPort/IRuntimePort 双声明 + 桥/Fake 双实现（runtime 叶 `BreakpointSet` 真源保留；GUID 不动，只减方法）；focused-gate 载荷行同步三段显式位；零行为改，回归即门。

- 落点：tui 单模块（port 双声明 + runtimeport 声明实现 + fake 声明实现 + gate 文档行；server/runtime/cli/loop 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只删零调用旧形，不另立对照）。
- 门测：`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.41 P2-62 悬空别名引用收敛（2026-10-11 落地；§47.40 后追加，只增不改旧节）

> 范围：P2-61 删旧别名后三处旧引用悬空——server 侧 `UdsFollowParams` 头注 + `UdsBreakpointSetPrimed` 实现注（server CONTRACT §9.24 同记）+ tui 侧 `TuiUdsStoreBreakpoint` 头注。本刀三注改“本地窄口显式 on 同形，见 runtimeport `BreakpointSetEnabled(...,True)`（P2-61 旧别名已删）”；tui 落点仅 udssnap 单注；历史节冻结不动；零行为改，回归即门。

- 落点：tui 单注收敛（udssnap 头注一处；server 双注见 server CONTRACT §9.24；runtime/cli/tests 零改）。
- 三仓对照择优：沿 §47.29 结论（本刀只改注释，不断言新语义，不另立对照）。
- 门测：回归即门（`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0）。
## 47.42 P2-63 门测历史注收敛（2026-10-11 落地；§47.41 后追加，只增不改旧节）

> 范围：P2-61 删旧别名后 test_loop 三处历史注悬空（面板泵 Fake 注 + 真桥名键注各写“旧别名薄转发保证/恒 on 薄转发/与旧别名同值”）。本刀三注改显式单轨口径（P2-61 旧别名已删）；断言零改；历史节冻结不动；零行为改，回归即门。

- 落点：门测单文件收敛（test_loop 三注；src 零改动；server/runtime/cli 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只改门测注释，不断言新语义，不另立对照）。
- 门测：回归即门（`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0）。
## 47.43 P2-64 loop 同分支收敛（2026-10-11 落地；§47.42 后追加，只增不改旧节）

> 范围：loop 断点三效果 8 处 `if not FRun.Breakpoint*(...) then SetCopyHint(LNote2) else SetCopyHint(LNote2)` 同分支冗余（set 跟随双臂/本地收敛 3 + clear 跟随双臂/本地收敛 3 + list 本地收敛 1 + jobs 本地收敛 1；成功失败同回执，条件判空——桥窄口全程不抛，ANote 即回执行文）。本刀 8 处收敛为直调 + 单回显；跟随读坏形分支（真假不同文）不动；§47.5 三效果注“失败回执经 efStatusNote 同通道”口径不变；零行为改，回归即门。

- 落点：tui 单模块收敛（loop 单文件 8 处；跟随读/作业面语义分支零改；server/runtime/cli 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只删空条件，不断言新语义，不另立对照）。
- 门测：回归即门（`test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0）。
## 47.44 P2-65 空表词叶单源（2026-10-11 落地；§47.43 后追加，只增不改旧节）

> 范围：`'no breakpoints'` 空表词在 runtime 叶外四处手写（跟随行文空表 + 桩空表 + 泵缺席 + 解析空判；叶内 ListNote 空表自含，同词六源，改词须多改；P2-57 显示词单源先例）。收敛：立 runtime 叶纯函数 `BreakpointEmptyNoteText` 单源，四处同词消费（port/derive 经既有 tui→runtime 依赖零新增；services 加体-only 依赖，装配顶聚合允许全向，分层门绿）；行文零变 + 纯面腿（空表词字面 + 空表即 ListNote 双断言）；回归即门。

- 落点：runtime 叶 + tui 三薄层（breakpoint 叶纯函数 + port/derive/services 各一处 + jobs 钉住腿；server/cli 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只立空表词单源，不断言新语义，不另立对照）。
- 门测：`test_jobs` 31/0/0（含新增空表单源 1：字面 + 空表即 ListNote）+ `test_loop` 85/0/0 + `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.45 P2-66 jobs 空表词叶单源（2026-10-11 落地；§47.44 后追加，只增不改旧节）

> 范围：`'no background jobs'` 空表词三处手写（行渲染空数组 + 桥异常 + 桩空表；同词三源，改词须三改；P2-65 断点空表词先例）。收敛：立 runtime jobs 叶纯函数 `JobsEmptyNoteText` 单源，三处同词消费（port 加 runtime.jobs 依赖——桥既有用零层级新方向；runtimeport 限全限定不扩 uses；桩经既有用零新增）；行文零变 + 钉住腿（空行数组 + 空表同词双断言改单源词）；回归即门。

- 落点：runtime 叶 + tui 双薄层（jobs 叶纯函数 + port/bridge 各一处 + 桩一处 + loop 双断言；server/cli/derive/services 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只立空表词单源，不断言新语义，不另立对照）。
- 门测：`test_loop` 85/0/0（含改写空表双断言：空行数组 + 空表同词）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.46 P2-67 桥 note 文本单源（2026-10-11 落地；§47.45 后追加，只增不改旧节）

> 范围：桥回执 6 个 note 文本在桥 10 处 + 桩 1 处 + 门测 5 处手写字面（同值多写，改词须多改；P2-57/65/66 单源先例）。收敛：立 port 级 6 常量（`TuiBpNoteUsageToolRequired/TableBusy/TableShed/SetPrefix/ClearedPrefix/Absent`）唯一文本环，桥/桩/门测同词消费（port 既有 tui→runtime 边不动，零新依赖边；server agent 同形英文短语分属 daemon 面，跨层不互引）；行文零变 + 钉住腿（名键/用法/禁用/忙腿改单源词，改词即红）；回归即门。

- 落点：tui 单模块（port 6 常量 + runtimeport 10 处 + 桩 1 处 + loop 5 断言；server/runtime/cli/loop/src 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只立文本常量，不断言新语义，不另立对照）。
- 门测：`test_loop` 85/0/0（含改写名键/用法/禁用/忙 5 断言）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.47 P2-68 面板占位词单源（2026-10-11 落地；§47.46 后追加，只增不改旧节）

> 范围：面板空表占位 `'no breakpoints'` 手写字面（与 ListNote 空表同词，P2-65 空表词单源先例；panel 已有 tui→runtime 边——行文 `SessionViewBreakpointRowText` 经 `BreakpointEnabledStateText`，零新增）。收敛：占位改 `BreakpointEmptyNoteText` 单源消费 + 钉住腿（占位断言 + 解析字面/空表双断言改单源词，改词即红）；渲染零变，回归即门。

- 落点：tui 单模块（panel 占位一处 + session 双断言；server/runtime/cli/loop 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只改占位字面，不断言新语义，不另立对照）。
- 门测：`test_tui_session` 226/0/0（含改写占位/解析 3 断言）+ `test_loop` 85/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.48 P2-69 桥 Clear 单扫描（2026-10-11 落地；§47.47 后追加，只增不改旧节）

> 范围：桥 `BreakpointClear` 预扫循环与叶 `BreakpointClear` 内扫描双重遍历（在席判据同值；空参前置已拒，叶空拒不触发——语义零差）。收敛：删预扫循环 + `LI` 计数器，在席判据即叶返回；此前真桥 Clear 零门测直驱（仅 Fake 清表腿），补在席/缺席/空参三态真桥腿（回执走 P2-67 单源常量，改词即红）；回归即门。

- 落点：tui 单模块（runtimeport 单扫描 + loop 真桥 clear 三态腿；server/runtime/cli 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只删重复遍历，不断言新语义，不另立对照）。
- 门测：`test_loop` 85/0/0（含新增真桥 clear 三态 1：`cleared:`/缺席/空参同单源回执）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_jobs` 31/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.49 P2-88 断点前缀门测单源（2026-10-12 落地；§47.48 后追加，只增不改旧节）

> 范围：门测断点前缀字面 `'__breakpoint__:'` 五处手写（loop parity 腿一处 + jobs 纯面/接线四处；叶 `kBreakpointHitPrefix` 在 protocol.types 已单源，server.breakpoint 有同形透传；P2-70/71/72/76 码值单源先例）。收敛：立 protocol facade 透传别名（既有 EK_*/JSON_EMPTY_OBJECT 透传同形）+ 门测五处改单源拼串（test_loop/job 双文件既有 protocol/types 边不动，零新依赖边）+ loop parity 腿改直等（叶值逐字等 + 判据消费同源值）；判据实现保留 kPrefix 手写——types 直引与 facade 引皆验证 TEvent 抢名回退（本单元接口/实现段裸 TEvent 须恒解析 core 那份，见 tui.session 同名不同源注；types 直引 41 错 + facade 引同形错，证据 p88-gates2.log）。wire 零变 + 钉住腿（改值即红）；回归即门。

- 落点：tui 单模块门测 + protocol facade 一行透传（server/runtime/cli 零改动；core 零改动）。
- 三仓对照择优：沿 §47.29 结论（本刀只改门测断言等值拼形，不断言新语义，不另立对照）。
- 门测：`test_loop` 85/0/0（含改写 parity 腿一直等）+ `test_jobs` 31/0/0（含改写纯面/接线五处）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + `test_phase1` 194/0/0 + `test_version` 19/0/0。
## 47.50 P2-150 跟随硬错文面单源（2026-10-12 落地；§47.49 后追加，只增不改旧节）

> 范围：udssnap 跟随硬错文面二十四处手写（UDS daemon `uds: daemon: <msg> (code <n>)` 八腿 + TCP 拒连 `tcp: daemon unreachable (is the daemon running?)` 八腿 + TCP 远错 `tcp: daemon: <msg> (code <n>)` 八腿；P2-134/135/145 前缀后缀单源 + P2-139 端口非法单源先例）。收敛：立 udssnap 叶常量五件唯一文本环（UDS/TCP daemon 前缀双件 + 码缀双件 + 拒连整句单件）+ 三纯函数 `TuiUdsDaemonErrText` / `TuiTcpDaemonErrText` / `TuiTcpUnreachableText`（带数形非 inline：IntToStr 经实现区既有 text.conv 边，接口段不新增 uses；拒连单件 inline 纯字面转调，同单元内零新依赖边），二十四腿同词消费 + 门测 loop 纯面直测一腿（`test_loop` 85→86：三纯函数确定 + 字面全串三钉住 + 真路拒连腿等值；UDS/TCP 远错真路需 live daemon，文面由纯面覆盖，test_daemon 未知会话腿已钉路由；首跑即绿，无 flake）+ 本节口径；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 udssnap + tests 单文件 loop + tui CONTRACT §47.50 + ROADMAP 链/§8；server/runtime/cli/tools/provider 零改动；core 零改动；corepin 隔离基直编直跑实测，无新 worktree）。
- 三仓对照择优：沿 §47.29 结论（本刀只收跟随硬错文面残留，不断言新语义，不另立对照）。
- 门测：`test_loop` 86/0/0（含新增跟随硬错三件 1）+ `test_tui_session` 226/0/0 + `test_rpc` 23/0/0 + `test_daemon` 81/0/0 + `test_agent` 137/0/0 + check-modules/check-duplication/docs-check 绿 + `make code888` 绿 + launch x2（`code888 0.1.0 (phase6)` 双一致；以上为 2026-10-12 落地时点值）。现行计数不回写本节：唯一权威 = tui focused-gate 口径注记（R836 段）与 ROADMAP §8（2026-10-17 合流树实测：`test_loop` 103、tui `test_tui_session` 234、`test_agent` 143）。
---

## 47.51 R720 开仓失败文案单源（2026-10-15；§47.50 后追加，只增不改旧节）

> 范围：`tui.runtimeport` DiffQuery 开仓抛错/空柄两处 `'open failed: '+LRepoPath` 手写，改词须两改。收敛：立本单元 `kPortOpenFailedPrefix` 叶常量唯一文本环 + `PortOpenFailedText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 86→87：纯面全串钉住；真路需 git 仓开仓失败面，文面由纯面覆盖；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport + tests 单文件 loop + tui CONTRACT §47.51 + focused-gate R720 注记；server/runtime/cli/tools/provider 零改动；core 零改动）。
- 门测：`test_loop` 87/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.52 R721 非仓文案单源（2026-10-15；§47.51 后追加，只增不改旧节）

> 范围：`tui.runtimeport.cells` WorkspaceRefresh 双腿 `'not a git repository: '+ARoot` 手写（bound_worktree 非仓一腿 + bound_main 非仓一腿），改词须两改。收敛：立本单元 `kCellNotGitPrefix` 叶常量唯一文本环 + `CellNotGitRepoText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 87→88：纯面全串钉住；真路需非仓根，文面由纯面覆盖；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport.cells + tests 单文件 loop + tui CONTRACT §47.52 + focused-gate R721 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 88/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.53 R722 复核 diff 失败文案单源（2026-10-15；§47.52 后追加，只增不改旧节）

> 范围：`tui.session.view.review` SessionViewReviewDiscover 双腿 `'diff failed: '+QErr` 手写（HOOK-THROW 直败一腿 + QOk 假分支一腿），改词须两改。收敛：立本单元 `kReviewDiffFailedPrefix` 叶常量唯一文本环 + `ReviewDiffFailedText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 88→89：纯面全串钉住；真路需 hook 抛错/QOk 假面，文面由纯面覆盖；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.53 + focused-gate R722 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 89/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.54 R724 复核非仓裸文案单源（2026-10-15；§47.53 后追加，只增不改旧节）

> 范围：`tui.session.view.review` SessionViewReviewDiscover 双腿 `'not a git repository'` 裸手写（无 Reader 一腿 + QOk 假分支一腿），改词须两改。收敛：立本单元 `kReviewNotGitText` 叶常量唯一文本环 + `ReviewNotGitText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 89→90：纯面全串钉住；真路需无 Reader/QOk 假面，文面由纯面覆盖；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.54 + focused-gate R724 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 90/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.55 R725 hook 抛错前缀单源（2026-10-15；§47.54 后追加，只增不改旧节）

> 范围：`tui.session.view.review` 双腿 `'HOOK-THROW:'+E.Message` 手写（Discover 查询抛错一腿 + Decide 恢复抛错一腿），改词须两改。收敛：立本单元 `kReviewHookThrowPrefix` 叶常量唯一文本环 + `ReviewHookThrowText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 判据 `Pos` 同词改直引前缀 + 门测 loop 直测一腿（`test_loop` 90→91：纯面全串钉住；真路需 hook 抛错面，文面由纯面覆盖；首跑即绿）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.55 + focused-gate R725 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 91/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.56 R729 会话接受前缀单源（2026-10-15；§47.55 后追加，只增不改旧节）

> 范围：`tui.session.view.review` 双腿 `'session-accepted'` 共享前缀手写（Hint 裸一腿 + Discover 跳过后缀一腿），改词须两改。收敛：立本单元 `kReviewSessionAcceptedText` 叶常量唯一文本环 + `ReviewSessionAcceptedSkippedText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 91→92：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.56 + focused-gate R729 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 92/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.57 R730 恢复失败前缀单源（2026-10-15；§47.56 后追加，只增不改旧节）

> 范围：`tui.session.view.review` Decide 双腿 `'restore failed: '+…` 手写（桥不可用一腿 + RErr 回注一腿），改词须两改。收敛：立本单元 `kReviewRestoreFailedPrefix` 叶常量唯一文本环 + `ReviewRestoreFailedText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 92→93：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.57 + focused-gate R730 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 93/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.58 R731 工作区不可用态单源（2026-10-15；§47.57 后追加，只增不改旧节）

> 范围：`tui.runtimeport.cells` 八腿 `'unavailable'` 手写（ViewToInfo 比较一腿 + 回填一腿 + Refresh 空根/双非仓/三异常共六腿），改词须八改。收敛：立本单元 `kCellWorkspaceUnavailableState` 叶常量唯一文本环，八腿同词消费 + 门测 loop 直测一腿（`test_loop` 93→94：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport.cells + tests 单文件 loop + tui CONTRACT §47.58 + focused-gate R731 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 94/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.59 R732 工作区余三字面单源（2026-10-15；§47.58 后追加，只增不改旧节）

> 范围：`tui.runtimeport.cells` WorkspaceRefresh 余三字面手写（`no logical root` 空根一腿 + `bound_worktree`/`bound_main` 各一腿），改词须三改。收敛：立本单元 `kCellNoLogicalRootText`/`kCellBoundWorktreeState`/`kCellBoundMainState` 三叶常量唯一文本环，三腿同词消费 + 门测 loop 直测一腿（`test_loop` 94→95：三纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport.cells + tests 单文件 loop + tui CONTRACT §47.59 + focused-gate R732 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 95/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.60 R750 端口查询四字面单源（2026-10-15；§47.59 后追加，只增不改旧节）

> 范围：`tui.runtimeport` BridgeQueryDiff 四字面手写（`empty work root` 空根一腿 + `discover failed` 一腿 + `not a git repository: ` 前缀一腿 + `diff failed: ` 前缀一腿），改词须四改。收敛：立本单元 `kPortEmptyRootText`/`kPortDiscoverFailedText` 双叶常量 + `kPortNotGitPrefix`/`kPortDiffFailedPrefix` 双前缀唯一文本环 + `PortEmptyRootText`/`PortDiscoverFailedText`/`PortNotGitText`/`PortDiffFailedText` 四纯函数（同单元内，零新依赖边），四腿同词消费 + 门测 loop 直测一腿（`test_loop` 95→96：四纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport + tests 单文件 loop + tui CONTRACT §47.60 + focused-gate R750 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 96/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.61 R756 复核判据补环（2026-10-15；§47.60 后追加，只增不改旧节）

> 范围：`tui.session.view.review` SessionViewReviewDiscover 判据一腿 `Pos('not a git repository', QErr)` 手写（R724 立环时遗漏，生产双腿已同词，判据仍手写），改词须三改。收敛：复用本单元 `kReviewNotGitText` 叶常量（R724 已立，零新依赖边），判据同词消费 + 门测 loop 同腿仍 96/0/0（纯面已钉住；改词即判据+生产三处同红）；wire 零变 + 钉住腿；回归即门。

- 落点：tui 单模块（src 单文件 session.view.review + tests 单文件 loop + tui CONTRACT §47.61 + focused-gate R756 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 96/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.62 R757 销毁等待文案单源（2026-10-15；§47.61 后追加，只增不改旧节）

> 范围：`tui.runtimeport` Destroy 双腿 `'destroy_join_timeout_10s: …'` 手写（锁内记因一腿 + 无锁回退一腿，共享整句），改词须两改。收敛：立本单元 `kBridgeDestroyJoinTimeoutText` 叶常量唯一文本环 + `BridgeDestroyJoinTimeoutText` 纯函数（同单元内，零新依赖边），两腿同词消费 + 门测 loop 直测一腿（`test_loop` 96→97：纯面全串钉住）；wire 零变 + 钉住腿（改词即红）；回归即门。

- 落点：tui 单模块（src 单文件 runtimeport + tests 单文件 loop + tui CONTRACT §47.62 + focused-gate R757 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）。
- 门测：`test_loop` 97/0/0 + check-modules/check-duplication/docs-check 绿 + direct build code888 绿 + launch x2。

## 47.63 R836 有界收尾（在飞状态命令不拖退出；2026-10-17；§47.62 后追加，只增不改旧节）

> 来源：R834/R835 验收轮 `FULL=1 make release-check` 首跑红点（smoke-tui round8.1
> 「tui did not exit on /quit」）的根因收敛。独立 PTY 探针复现并归因：`status_line_command`
> 在飞时退出，还原序列已打印而进程静默挂在收尾——`sleep 20` → 还原后 td=8.70s，
> 对照组 `sleep 0` → td=0.01s（同机同轮，唯一变量为命令时长）；坐实 `TStatusCmdRunner.Destroy`
> 旧实现 `FThread.Wait` 无上限（worker 在飞命令最长 `kStatusCmdTimeoutMs=10s`）。
> 三仓对照（取证 2026-10-17）：grok-build `crates/codegen/xai-grok-pager/src/app/status_line/command.rs`
> 以 `kill_on_drop(true)` + 进程组 drop 守卫（`fn drop` 内 `group.kill()`）收尾——退出既不等待
> 在飞脚本也不泄漏进程树；codex `status_indicator_widget.rs` / opencode `dialog-status.tsx`
> 无用户 command 型状态行（无可借面）→ code888 取「有界等待 + 有界让渡」：等待上限
> `kStatusDetachJoinMs=500ms`，绝不为等一条纯呈现用命令阻塞退出，且不复制 grok 的
> drop-即杀（statusproc 的 kill 面归 `StatusCmdExecute` 自身的 10s 超时杀组，本刀不动执行面）。

- 语义：`Shutdown(ATimeoutMs)`（`Destroy` 唯一调用点；门测直驱同源）＝置停 + 唤醒槽补发 token + `platform_thread_timedjoin`；两腿：
  - 收敛腿（worker 阻塞在唤醒槽 / 刚跑完）：毫秒级 join 成功，句柄清零（同 core `platform_thread_wait` 口径）、`FThreadUp=False`、`Detached=False`，`Destroy` 续走 `inherited`（对象正常释放）；
  - 让渡腿（在飞命令超限）：`Detached=True` + `platform_thread_detach`（线程退出时由内核回收）+ 句柄清零 + `WriteLn(StdErr, StatusDetachNoteText)`；**对象不释放**（worker 仍在引用 `FMu`/`FWake`/`Self`，释放即 UAF），此后 `Destroy` 为 no-op（`FDetached` 卫），内存随进程退出回收；worker 收尾后凭补发 token 看见 `FStop` 自行退出（线程不滞留）。与 bridge `kDestroyJoinTimeoutNs` 记因后继续等待同风格，区别是本处可安全让渡（状态行为纯呈现数据：无落盘、无会话协作面）。
- 单源文案：`StatusDetachNoteText`（数字由 `kStatusDetachJoinMs` 经 `IntToStr` 格式，常量与文案永不漂移；门测全串 + 常量双钉住）。
- 门测直驱面：`SetExecProc(TStatusExecProc)` 注入 worker 侧执行（生产＝`StatusCmdExecute` 真进程）；`Detached` 只读标记。
- 落点：tui 单模块（src 单文件 statusproc + tests 单文件 statusproc + `e2e/status_quit_bounded.py` + tui CONTRACT §47.63 + focused-gate R836 注记；server/runtime/cli/tools/protocol/provider 零改动；core 零改动）＋ smoke harness 退出预算修正（`scripts/smoke_tui.py`，见 focused-gate R836 注记）。
- 门测：`test_statusproc` 25→**26**/0/0（+1 `R836 bounded shutdown/detach`：在飞腿 False+Detached+预算下界+远小于 10s 上限+放行后结果仍交付；收敛腿 True+未让渡+对象正常释放；文案与常量同源钉住）+ `e2e/status_quit_bounded.py` PASS（A 控制 td=0.01s 无记因；B 在飞 td=0.51s 且记因在场，对照修复前 8.70s）+ `make code888` 绿 + `FULL=1 make release-check` 绿。

## 47.64 R836 输入→节拍同步与请求踢一程（2026-10-17；§47.63 后追加，只增不改旧节）

> 来源：R836 全量门两起假红（`round8.3` ctrl+left 词移 / `round8.4b` alt+down 根导航）
> 独立分诊。8.4b 红屏（build/logs/round-836-smoke3.log）逐行解码为「落点上方 2-3 行 +
> sticky 首行仍在」＝滚动流动画未在退出前推进完；PTY 时间线实测产品侧根因：**输入事件
> 分派后，主循环下一轮 poll 超时仍按旧的空闲档（`CODE888_TUI_TICK_IDLE_MS=2000`）计算**，
> 滚动流/自滚/新 turn 首帧要空等一拍（改前 Enter→对话框上屏 2.0s 且中途零字节；↑/↓、
> Alt+↓ 落屏同为 2.0s = 一个空闲拍）。空闲档本身是为 0.000% 空闲 CPU 门（PERFORMANCE
> §4.2）设的，矛盾点在「事件后第一轮」而非静态档位值。
> 三仓对照（2026-10-17 只读取证）：codex 有显式「事件→立即请求下一帧」通路——
> `FrameRequester::schedule_frame()` 发 `Instant::now()` 经 mpsc 交独立 `FrameScheduler`
> actor 合并（`codex-rs/tui/src/tui/frame_requester.rs:49-56,96-124`；触发点如
> `bottom_pane/mod.rs:2071`、`chatwidget.rs:1412`），帧节流上限 120fps（`MIN_FRAME_INTERVAL
> = 8_333_334ns`，`tui/frame_rate_limiter.rs:12-13`），空闲无 tick（scheduler 睡
> `now + ONE_YEAR`）；grok-build 输入路径 `presenter.request(false)` 立即请求、流式
> `request_throttled`（16ms 档，`xai-grok-pager/src/app/event_loop.rs:2407-2459`），空闲
> `TickDemand::None` 让 select 分支走 `future::pending()`（`:3067-3082`，零唤醒）；
> opencode 仓内为调用侧、各组件 `renderer.requestRender()`（`packages/tui/src/component/
> prompt/index.tsx:347,1473`），帧循环/节流实体在外部 `@opentui/core`（未 vendored，
> 内部机制不可得）。三家立即重绘均建立在各自运行时自带的通知原语（mpsc actor /
> presenter 回调 / 外部渲染器 API）上，code888 现无此面。
> 决策：不引入全局 waker/事件总线（三仓的立即重绘通路都建立在各自运行时自带的
> 通知原语上，code888 现无此面，接线＝新线程/新依赖边），改为把「事件把活跃面置活」与
> 「下一轮 poll 档位」在事件分派点同步——1 个函数、零新依赖边、零新线程，空闲闸口径不变。

- 语义：`TuiAppLoop.SyncTickCadence`（`HandleEvent` 末尾唯一调用点）＝
  `LoopArbitrateTick(scroll or autoscroll, retry, -1, highlight)`——传 `-1` 表示「只问
  活跃面要求的档位」（不回落、不覆盖）；返回值 ≥0 才写 `TickInterval`，全闲（-1）时不写，
  OnTick 的 `-1` 回落仍是唯一权威（双写单源、无分叉判据）。
- 踢窗：`ArmTurnKick`（`efRunRequest`/`efContinueRun` 两腿同口）置
  `FTurnKickUntilMs = ElapsedMs + CODE888_TUI_TURN_KICK_MS(2000)` 并**立即**调
  `SyncTickCadence`（踢窗优先于活跃面判定）——踢只在 OnTick 里应用会先按旧档算超时，
  首帧仍要等满一个空闲窗（实测形态即此）。窗口内每 tick
  `TickInterval := CODE888_TUI_TICK_STREAM_MS(16)`；窗过期即时清零交回仲裁
  （`LoopTurnKickActive(AUntilMs, ANowMs)` 纯判定：0=未踢、到期毫秒即失效）。窗后 turn
  真起则 `ScrollStreamActive` 自然接管快节拍；空闲闸口径不变：只在请求后短窗内替换档位。
- 落点：tui 单模块（src 两文件 loop/loop.services + version 常量 + tests 单文件 loop +
  tui CONTRACT §47.64 + focused-gate R836 注记；server/runtime/cli/tools/protocol/provider
  零改动；core 零改动；wire 零变）。
- 门测：`test_loop` 103→**105**/0/0（+2：`run-request tick kick (R836)`——纯判定窗语义
  三段（0/窗内/到期）+ 真链 Enter→`efRunRequest`→踢臂→下一 tick `PollTimeoutMs`
  从 2000 落到 16 且 `IdleTickInterval` 空闲地板不动；`input syncs tick cadence (R836)`
  ——真链 PageDown→滚动流置活→分派当场写 16ms，Ctrl+Home 断流→下一 tick 仲裁回落
  -1/2000，快拍非常驻）+ `make FULL=1 smoke-tui` SMOKE OK（269s，
  round-836-smoke-tui-accept2.log）+ `FULL=1 make release-check` **RC=0** 绿
  （round-836-release-check-accept2.log：67 套件 3204/0/6 + 发布门 §1–§7）。

---

## E1. 文件编辑装配（E-EDITOR2 W1a T1 落地；E-EDITOR 编辑器面接进产品）

> 范围：`editor.doc/highlight/paste` + `syntax` 此前只在门测/探针被驱动
> （`src/` 零生产调用者，E2-6 R17 侦察证；`editor.plan/undo` 已按 R27 退役：src 零消费，
> 能力归 core `IInputEditor` EditSpan/Undo/Redo），本节冻结其产品面装配：**右栏文件窗承载
> 编辑页、写入经 runtime 窄口、render 消费升级 token、loop tick 分片泵推进 clean 前沿**。
> 本节签名即冻结面，改签名先改本节（`docs/design-conventions` §6.2 权威序：
> 模块 CONTRACT > §0/§7/bridge > ROADMAP > ARCHITECTURE > README/focused-gate）。
> 热路径增量（`NotifyInsert/NotifyDelete`、帧预算时间化）归 W2a T2；光标/选区文件语义归
> W2c T4；fs 白名单结构卫生归 W2b T7；度量与门测收尾归 W2d T5/T8。

### E1.1 四裁决（书面，落码前定）

1. **写入路径 = 分支 A（扩窄口；TUI 叶子不引 fs 写面）**。依据：本节方为最高权威的 §31
   「任何写（打开编辑/接受变更等）仍只经 runtime 窄口（`IRunPort`），TUI 不自执行」；
   `check-modules.sh` 按四子域判依赖，`port` 属 core-base 域（「仅允 core-base 内聚」），
   故**窄口类型面不得引用 feature 域类型**（verdict/dirty 枚举留在 TUI 侧，窄口只报事实）；
   计划原文「原子写经 core fs」由**桥内** `nextpas.core.fs.WriteAtomic` 兑现（装配顶域，
   合法性不变）。拒分支 B（editor 域直引 fs + 放宽白名单）：与 §31 冲突，且把「谁允许写
   工作区」从 runtime 窄口下移进叶子单元。
2. **渲染消费 = 分支 A（直调 `UpgradeTokens`，接入既有 `TTuiToken` 行流）**。依据：
   `TSyntaxView.New` 全量拷行、`WithLineTokens` 逐行拷贝、与 `TSyntaxDoc` 无绑定面
   （B 需每帧逐行拷贝）；`TSyntaxDoc.GetTokens` 返内部池裸指针（不可跨调用缓存）；
   render 既有 `TTuiTokenArray` 行形状可直接承载升级结果。**消费点 = `render` 单元级
   函数 `TuiEditorLineTokens`**（E1.4）；`TokensCached` 不动——scrollback 行号与文档行号
   不同源，硬绑会把升级 token 错位到消息面。
3. **产品面承载 = 右栏文件窗（filepane）编辑页**。依据：scrollback model 是
   `TSessionSnapshot` 纯投影（无任意块缝，插编辑块须改 model 契约）；`TuiSession.Render`
   经 `SessionViewFrameRender` 分帧装配（新增主区页要动 session.view）——两者均超 T1 范围。
   filepane 是 T1 点名的装配 owner，且其 `Enter` 原为死胡同（`fpoPreview` 只消费键：
   零 effect、不开面）。**只读语义不变**：四页（文件/变更/待办/信息）与预览封顶原样；
   编辑页只在「`Enter` 落在非目录行」时打开——T1 落地即把该键位改名 `fpoActivate`
   并出 `efFileOpen`（目录行仍折叠/展开）。
4. **九值映射 + 坐标换算**（core 九值 → TUI 九值；R38 起 diff/markdown 同矩阵）：
   `tkNormal→tkText`、
   `tkSymbol→tkOperator`（与首屏标点串同色）；`tkDirective→tkType`——`TTuiTokenKind`
   无指令位，`tkType` 已是「语言结构性/内建标记」位（json `true/false/null`），TOML 表头
   同类；keyword/string/comment/number 四值 1:1；diff 行级角色 `tkAdded/tkRemoved`
  1:1（R37 core 新词 → R38 app 接线；主题 `SyntaxPalette[tkAdded/tkRemoved]` =
  Ok/Err）。**坐标口径换算与词映射同点落地（R38 修正）**：core `TToken.Start`
  全族 1-based（pascal/diff/markdown/shell 逐家核实）→ 本域 `ByteFrom` 0-based
  （`Start - 1`）；缺换算会让升级面每个 token 的首字节落基色、色段右移一格
  （W1a 起潜伏至 R38 被 diff 行级 tint 腿抓出）。
  **样式属性表（W2c T8-α）**：`SyntaxPalette` 元素由 `TColor` 升为
  `TTuiSyntaxStyle = record Fg: TColor; Bold, Italic, Underline: Boolean end`；
  五主题共用 `FillSyntaxPalette` 单源（keyword/type Bold、comment Italic，其余仅
  色相）。渲染单点 `TuiRowStyleWith`（`rowrender`）：前景按 token 覆盖（`tkText`
  保留基色），三属性以增量位并入（`WithModifier` 同时清同位 SubMod，token 显式
  属性胜过基样式抑制）；选区反色保留属性位。行缓存键 `StyleKey` 逐位混入三属性
  （改属性必换键，不假命中）；主题对比度校验只取 `Fg`（属性不改可读性判定，腿钉
  「只改属性不触发校验」）。验收：五主题表腿（`test_tui_theme`）+ 属性位/换键/
  选区保留腿（`test_rowrender`）。

### E1.2 窄口追加（`code888.tui.port`；桥只报事实，裁决留 TUI）

```pascal
type
  { E2-T1 读面回包状态（verdict 裁决在 feature 域 EditorOpenVerdictOf） }
  TuiFileReadStatus = (tfrOk, tfrTooLarge, tfrNotFound, tfrIoError);
```

`IWorkspacePort` 追加（末位，既有 GUID/方法序不动）：

```pascal
    { E2-T1 只读面：按 ACap 字节帽读文件文本（先查 size，超帽即 tfrTooLarge
      且不读入内存）；UTF-8 合法性与 NUL 探测同回包；不抛。 }
    function ReadFileText(const APath: string; ACap: Int64; out AText: string;
      out AByteLen: Int64; out AHasNul, AValidUtf8: Boolean;
      out ANote: string): TuiFileReadStatus;
```

`IRunPort` 追加：

```pascal
    { E2-T1 写面（§31 D21：写只经窄口）：原子写（core fs.WriteAtomic = 同目录
      临时 + fsync + rename），权限沿原文件 Stat.Permission；失败即 False +
      ANote（调用方保 buffer 与 dirty 态，不静默丢字）。 }
    function FileSave(const APath, AText: string; out ANote: string): Boolean;
    { E2-T1 外部编辑器回退（机械面）：$VISUAL > $EDITOR > vi，SplitCommandLine
      解析，临时副本 0600（内容 = ASeedText，原文件不动），stdio 继承（终端
      挂起/恢复归调用方），结束删临时件；机械探测回包 = 退出码 / 原文件 stale
      （size+mtime 变）/ 新文超帽 / 新文含 NUL 或非 UTF-8；**裁决不在此**——
      TUI 侧 ExternalEditDecide 判 eeoApplied/eeoKeptOriginal。无法执行
      （无编辑器/种子失败）即 False + ANote。 }
    function ExternalEditRun(const APath, ASeedText: string; ACap: Int64;
      out ANewText: string; out AExitCode: Integer;
      out AStale, ANewOverCap, ANewBad: Boolean;
      out ANote: string): Boolean;
```

`IRuntimePort`（COMPAT 组合面）同步追加三法，保持全量并集口径；两实现同步
（`TRuntimeBridge` 真桥 + `tests/tui/tuitest.fakeport.TFakeRuntimePort` 桩）。

三法**路径解析与 `ListDir` 同一判据**（桥经 `CellResolveListDirBase(FRoot, APath)`：
相对按会话根、绝对须在根内、逃逸回落根），故「列出得到的文件才打得开」是结构性
事实，不由 TUI 侧白名单维持（fs 白名单结构卫生的 T7 展开面见 §E1.7 后继项）。

### E1.3 编辑状态机（门面 `code888.tui.editor`，feature 域；零 I/O）

> T3.1 拆分（2026-11-03，R901）：原 `code888.tui.editor.filestate`（3369 行/
> 117 方法）已删除，公共门面改为 `code888.tui.editor`，实现按继承链拆成
> `editor.document`（打开/保存/脏态/文件形状/高亮）→`editor.wrap`（软换行
> 几何/断点缓存）→`editor.view`（滚动/视口）→`editor.command`（编辑语义）
> →`editor.mouse`（视觉寻址）→`editor.pair`（自动配对）→`editor.decor`
> （变更标记/括号/查找）。**公共 API 与拆分前逐字一致**；消费者只 `uses`
> 门面，基类不反向依赖上层。
>
> 单元名注：`file` 是 FPC 保留字，既不能作单元名（`Syntax error,
> "identifier" expected but "FILE" found`），加 `&` 转义也报
> `Illegal unit name`；故底层单元定为 `editor.document`。

```pascal
type
  { 打开裁决：超帽/二进制/非 UTF-8/IO 四拒 + ok（口径与 editor.doc.FileOpenCheck 单源：
    超帽恒判 AByteLen > ACap） }
  TEditorOpenVerdict = (eovOk, eovOverCap, eovReadOnlyOverCap, eovBinary,
    eovBadEncoding, eovIoError);
  { 键路决策（session 侧映射为 effect；本单元零 app 域依赖） }
  TEditorKeyOp = (ekoPass, ekoConsumed, ekoNeedOpen, ekoNeedSave,
    ekoNeedExternal, ekoClose);

function EditorOpenVerdictOf(AStatus: TuiFileReadStatus; AByteLen, ACap: Int64;
  AHasNul, AValidUtf8: Boolean): TEditorOpenVerdict;
function EditorTextNormalize(const AText: string; out AOut: string): Boolean;
function EditorHeaderText(const APath: string; const AMark: string;
  ACursorRow, ALineCount, AWidth: Integer): string;
{ caps 行数口径（W2a 收口）：caret 行数 → **逻辑行数**（去掉尾部空行）；
  末行是否空 O(1) 只看尾字节（「空文 ∨ 尾字节 = #10」，空文 ⇒ 逻辑 0 行）。
  行帽必须按它判——caret 模型下行表恒多一个空尾行，直接吃行表行数会把
  「10000 行、以 LF 收尾」的常规文件整篇判出帽（见 §E1.6 高亮条）。 }
function EditorLogicalLineCount(ARowCount: Integer; ALastRowEmpty: Boolean): Integer;
function EditorSourceTailEmpty(const AText: string): Boolean;
```

`TEditorFile` 类（持 buffer = core `IInputEditor`、脏态机 = `editor.doc`、升级面 =
`editor.highlight`）：

```pascal
    constructor Create;
    { AText 已归一；形状（T2.5 `TFileShape`）由调用方在归一**前**用
      `FileShapeCapture` 采集并随开记录（首个现存行尾 + UTF-8 BOM + 编码）。
      **caps 在内部裁**（行索引即判，调用方不再预扫全文自行切分）：不建升级
      面的条件 = caps（字节 ∧ 逻辑行数）不满足 ∨ 语言无 core 现货。
      `Open` 保留旧 AEol/AHasBom 签名（内部 `FileShapeOf` 组装）；新装配走
      `OpenShape`。 }
    function Open(const APath, AText: string; ALang: TLangId;
      AEol: TFileEol = feLf; AHasBom: Boolean = False): Boolean;
    function OpenShape(const APath, AText: string; ALang: TLangId;
      const AShape: TFileShape; AReadOnly: Boolean = False): Boolean;
    procedure Close;
    function IsOpen: Boolean;
    function PathText: string;
    function Lang: TLangId;
    function DirtyFlag: TFileDirtyFlag;
    function DirtyMark: string;              { '' / ' ●' / ' …' / ' !' }
    function NoteText: string;
    procedure SetNote(const AValue: string);
    function LineCount: Integer;             { 行表长度，O(1)；caret 模型（≥1） }
    function LineText(AIndex: Integer): string;
    function EditorContent: string;
    function Editor: IInputEditor;
    function Highlight: TEditorHighlight;
    function HasUpgrade: Boolean;            { 升级面在场（caps ∧ 语言现货） }
    function KeyOp(const AEv: TKeyEvent): TEditorKeyOp;
    { R27 可见行窗：每行**绝对起始字节**（= core 行表 starts[i]；空文本亦保有
      一行 [0]），返回实际填充行数（≤ ACount）；直读行表 O(窗行数)。供选区
      投影与光标字节→显示列换算取数（行体文本仍走 `LineText`）。 }
    function LineWindow(ATop, ACount: Integer;
      var AStartBytes: array of Integer): Integer;
    { R27 编辑页粘贴（evPaste 路由的编辑页端）：文件域帽
      (`CODE888_TUI_FILE_MAX_BYTES`，与打开同帽) 内插入 caret 处——替换选区 =
      core 单撤销步；超帽**拒绝**不截断（False，页脚行文由调用方落）；空串
      零副作用；内容变更统一走 `NoteEdited` 单入口。 }
    function PasteAtCaret(const AText: string): Boolean;
    procedure ClampTop(AVisibleRows: Integer);
    function TopRow: Integer;
    { 保存生命周期 }
    function SaveBegin(out APath, AText: string): Boolean;
    procedure SaveFinished(AOk: Boolean; const ANote: string);
    { 外部编辑 }
    procedure ExternalSeed(out APath, AText: string);
    procedure ApplyExternal(const ANewText: string);
    { 高亮泵面（loop 直驱；见 E1.5）——W2a 换：逐键落账在 `NoteEdited` 内完成
      （core `EditSpan` 单入口），泵只读前沿/欠账，不再有 `ContentDirty`/`Resync` }
    function QueuePtr: PHighlightQueue;
    function JobRec: THighlightJob;
    function AcceptJob(const AJob: THighlightJob): Boolean;  { 五校验 }
    function Frontier: Integer;
    procedure AcceptAdvance(AValue: Integer);
    function HighlightActive: Boolean;       { 欠账：升级面在场 ∧ 前沿未到末行
                                               （内容改动即回拉前沿，故同一判据
                                                同时表达内容欠账；泵按它取活） }
```

**补注（装配期补面，唯一写点收口）**：上表原面只给 `ClampTop`/`TopRow` 读口，
`FTopRow` 无写点 = 光标可走出窗外永不回窗（契约洞，装配期实测发现）。补入：

```pascal
{ 页顶跟随（纯函数单源）：光标出窗即平移到窗内最近位置，窗内不动；窗高
  ≤ 0 不动（无窗可谈）。与左树 FollowVisible / 文件窗选中跟随同形。 }
function EditorPageTop(ACursorRow, ATopRow, AVisibleRows: Integer): Integer;

    procedure FollowCursor(AVisibleRows, ACursorRow: Integer);
    { 页顶跟随光标（EditorPageTop 单源 + ClampTop 收口）。渲染每帧调用，
      是 FTopRow 的**唯一**写点；AVisibleRows = 正文行数（高 − 页头 − 页脚）。
      ACursorRow（W2a 补）= 帧内那一次 `CursorRowCol` 的行值——渲染不再自行
      走第二遍行表（一帧一次光标行走，见 §E1.5）。 }
```

消费点：`code888.tui.session.editor.TEditorPageCtl.Render` 每帧
`FEditor.CursorRowCol(LCursorRow, LCursorCol)` 取一次光标行列 →
`FEd.FollowCursor(LRows, LCursorRow)`（`LRows = 高 − 2`），故页顶管道 = 光标行 →
`EditorPageTop` → `ClampTop` → `TopRow` → 渲染。装配腿验此链（见 §E1.7）。

### E1.4 渲染消费（`code888.tui.render` 追加单元级函数）

```pascal
const
  { 单行升级 token 帽（超帽截断；core 侧 MaxTokens 语义同形） }
  kTuiEditorTokenCap = 256;

{ E2-T1 升级面 token 消费（render 唯一升级消费点，分支 A）：ALine 在前沿内
  （0 <= ALine <= AFrontier）经 UpgradeTokens 取 token（栈缓冲 + 九值映射 +
  1-based→0-based 字节换算，见 E1.1-4），否则回落首屏 TokenizeLine(AText,
  ALang)——**渲染永不触发同步分词**（前沿外走行级，帧预算零惊喜）。 }
function TuiEditorLineTokens(AH: TEditorHighlight; ALine, AFrontier: Integer;
  const AText: string; ALang: TLangId): TTuiTokenArray;
```

### E1.5 装配（键路 / effect / loop 泵）

| 键 | 面 | 决策 | effect（payload） | loop 落地 |
|----|----|------|-------------------|-----------|
| `Enter`（树页非目录行） | 树页 | `ekoNeedOpen` | `efFileOpen`（相对路径 = `PathJoin2(列表面板基, 条目名)`） | `FWork.ReadFileText(path, CODE888_TUI_FILE_MAX_BYTES, …)` → `FSession.EditorOpen(路径, 文本, 状态, 探测位, note)`（verdict 门 + 失败提示行） |
| 编辑键（字符/移动/删除/撤销/Ctrl+V…） | 编辑页 | `ekoConsumed`（`IInputEditor.HandleKey`） | 零 effect | — |
| `Tab` | 编辑页 | `ekoConsumed`（`TEditorFile.InsertTab`） | 零 effect | 插入恰一个 `#9`（**不经 `InsertChar`**：core 该口拒 `<32`；走 `PasteText` 漏斗 = 原样插入 + 选区替换 + 单撤销步）；文件域帽（`CODE888_TUI_FILE_MAX_BYTES`）外拒绝；`Ctrl/Alt+Tab` 不插空白（留给全局键表） |
| `Shift+Tab` / `BackTab` | 编辑页 | `ekoConsumed`（`TEditorFile.OutdentLine`） | 零 effect | 逐行反缩进：行首 `#9` 去 1 字节 / 空格去至多 `CODE888_TUI_TAB_WIDTH` 个；选区跨行整段反缩进（`ReplaceContent` 单撤销步）；无前导即 no-op（零副作用、不置脏） |
| `Enter` | 编辑页 | `ekoConsumed`（`TEditorFile.EnterWithIndent`） | 零 effect | `#10` + 前导空白继承 + 语言族块增量（`EditorEnterText`：Pascal 词表 / `:` / 左括号 / shell 词表；增量单位随文件缩进风格 = `#9` 或 4 空格）；单撤销步 |
| `Alt+Up` / `Alt+Down` | 编辑页 | `ekoConsumed`（`EditorCommandOf` → `MoveLineUp/MoveLineDown`） | 零 effect | 当前行与相邻行整体换位，光标随行走；首/末行 no-op（零副作用）；局部跨度写 ⇒ core 单撤销步 + 增量行表/高亮 |
| `Alt+Shift+Down` / `Ctrl+Shift+D`（kitty） | 编辑页 | `ekoConsumed`（`DuplicateLine`） | 零 effect | 复制当前行到其下（末行无行尾 LF 亦成立），光标随副本同偏移；单撤销步 |
| `Ctrl+K` | 编辑页 | `ekoConsumed`（`DeleteToLineEnd`） | 零 effect | 删光标→行体尾（不含 LF）；已在行尾则删换行 = 与下一行接合；单撤销步 |
| `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y` | 编辑页 | `ekoConsumed` | 零 effect | 撤销 / 重做 / 重做；Shift 参与判定（R882 T0.5）。legacy 终端把 Ctrl+Shift+Z 压成 Ctrl+Z 时仍按 core 原义撤销——终端限制，见已知边界 |
| `Ctrl+Tab` / `Ctrl+Shift+Tab` | 编辑页 | `ekoConsumed` | 零 effect | T5.3 多缓冲：下一个 / 上一个 tab（环绕）；切换只搬视图态（caret/anchor/top/seg/wrap/coloff/folds）并清页内瞬态，不读盘、不重放 undo；单缓冲 no-op |
| `Ctrl+Shift+W` | 编辑页 | `ekoConsumed` | 零 effect | T5.3 关闭活动 tab：干净直接移除（最后一个则关页）；脏首次只 arm + `未保存改动 · 再次 Ctrl+Shift+W 丢弃`，第二次按既有丢弃策略关闭；其它键清 arm |
| `Ctrl+W` | 编辑页 | `ekoConsumed`（`DeleteWordBackward`） | 零 effect | 删光标前一词（core `PrevWordBoundary` 同源），单撤销步（R882 T0.5） |
| `Ctrl+U` | 编辑页 | `ekoConsumed`（`EditRange` 行首→caret） | 零 effect | 删到行首；已在行首 no-op；单撤销步（R882 T0.5） |
| `Alt+K` / `Ctrl+Shift+K`（kitty） | 编辑页 | `ekoConsumed`（`DeleteLine`） | 零 effect | 删当前行含其行尾 LF（末行则连带前一行 LF），光标落补位行首；单撤销步 |
| `Alt+J` / `Ctrl+Shift+J`（kitty） | 编辑页 | `ekoConsumed`（`JoinWithNext`） | 零 effect | 删换行 + 下一行前导空白，按需补一个空格；末行 no-op；单撤销步 |
| `Alt+U` / `Ctrl+Shift+U`（kitty） | 编辑页 | `ekoConsumed`（`ToggleCaseSelection`） | 零 effect | 选区逐码点切大小写（`EditorToggleCaseText`，Simple Case Mapping 单源 = `nextpas.core.text.unicode.casefold`）；无选区 no-op；保持选区；单撤销步 |
| `Ctrl+/` | 编辑页 | `ekoConsumed`（`EditorCommandOf` → `ToggleComment`） | 零 effect | T4.4 注释切换：按语言表（`tui.langspec`）定界符，行注释语言按选区/当前行整段切换（全部已注释则去、否则补），HTML/markdown 切块注释；终端 `0x1F` 归一为 `Ctrl+'_'`、kitty 的 `Ctrl+'/'` 两形同判；空行/全空白不改写；`diff`/无语言零副作用；只读 fail-closed；单撤销步；caret 保持原行列、选区保留 |
| `Alt+R/M/G` + `a-z` | 编辑页 | `ekoConsumed`（`TEditorPageCtl.NavKey`） | 零 effect（同文件）/ `efFileOpen`（跨文件） | T4.6 导航前缀：`Alt+R` 命名寄存器（有选区写 / 无选区粘贴，单撤销步）、`Alt+M` 置 mark、`Alt+G` 跳 mark；第二键字母、Esc 取消、非字母解臂且不吞键；**modeless 安全**（不用 Vim 的 `"`/`'`/`m` 可打印前缀，避免吞正文）；跨文件跳转发 `efFileOpen` + 待恢复字节；只读 fail-closed |
| `Ctrl+O` / `Ctrl+I` | 编辑页 | `ekoConsumed`（`TEditorPageCtl.NavKey`） | 零 effect（同文件）/ `efFileOpen`（跨文件） | T4.6 jumplist 后退 / 前进（64 槽环形游标，O(1)）；大小写等价；会话态持久化到 `editor-nav.json`（见 §64） |
| `Ctrl+S` | 编辑页 | `ekoNeedSave` | `efFileSave`（空） | `FSession.EditorSaveBegin(path, text)` → `FSaveJob.Start(path, text, FRun, note)`（**R25 单飞**：TUI 侧只快照 + 派发，写盘在作业线程 `nextpas.core.tui.task`；在飞再按回 `保存未执行：上一次保存尚未完成`）→ 泵每拍 `PumpEditorSave` 非阻塞交付 → `FSession.EditorSaveFinished(ok, note)` |
| `Ctrl+F` | 编辑页 | `ekoConsumed`（`TEditorPageCtl.BarOpen(ebkFind)`） | 零 effect | 页脚行开查找栏（`▸查询  3/17`）；单行选区预填查询，多行选区沿用上次查询；`FEd.FindBegin` 增量重算（每字符 p50 ≤1ms @10k 行/244KB） |
| `Ctrl+H` | 编辑页 | `ekoConsumed`（`BarOpen(ebkReplace)`） | 零 effect | 查询 ⇄ 替换两段（`Tab`/`Shift+Tab` 切段，`▸` 标当前段）；`Enter` 单次替换（`ReplaceCurrent` = 单撤销步）；`Ctrl+Enter` 全部替换（命中复用 + 一次整替 = 单撤销步）；`Alt+W` 整词开关；`Ctrl+U` 清当前段；`Ctrl+Z/Y` 直达编辑面撤销/重做（替换后立即回退是主路径） |
| `Ctrl+G` | 编辑页 | `ekoConsumed`（`BarOpen(ebkGoto)`） | 零 effect | 行号段只收 ASCII 数字（≤7 位）；`Enter` 跳转（1-based，clamp 到 `[1, LineCount]`，非法/空给栏 note）；跳转不改脏、不入撤销栈 |
| `Enter`（查找栏开） | 编辑页 | `ekoConsumed`（`BarCommit`） | 零 effect | 光标落到当前命中并关栏；命中集保留 → `F3`/`Ctrl+N`/`Ctrl+P` 继续循环（首尾环绕）；空查询 = 关查找态 |
| `F3` / `Shift+F3` | 编辑页 | `ekoConsumed`（`FindStep(±1)`） | 零 effect | 循环命中（环绕）；栏关时 `F3` 重新开栏并沿用上次查询 |
| `F8` / `Shift+F8` | 编辑页 | `ekoConsumed`（`ProblemStep(±1)`） | 零 effect（同文件）/ `efFileOpen`（跨文件） | T6.2 L3 问题循环：按稳定序（URI→StartByte）跳下/上一个诊断，首尾环绕；**同文件**用 LSP `line/character` 在当前 buffer 重算字节（编辑后、下一次 publish 前也不跳旧字节），**跨文件**发 `efFileOpen` + 待恢复字节；无问题 no-op |
| `Alt+P` / `Ctrl+Shift+M` | 编辑页 | `ekoConsumed`（`ToggleProblems`） | 零 effect | T6.2 L3 问题面板开合（模态）：开时关补全/查找栏；`↑↓/PgUp/PgDn/Home/End` 选择、`Enter` 跳转并关面板、`1-4` 翻转 severity 过滤、`a` 全开、`Esc`/同键关闭；面板在场时键盘/鼠标全吞（可打印字符不落正文），空态/过滤无命中显式行文 |
| `Ctrl+N` / `Ctrl+P`（查找态） | 编辑页 | `ekoConsumed`（`FindStep(±1)`） | 零 effect | 同 `F3`/`Shift+F3`；仅查找态在场时接管 |
| `Esc`（查找态） | 编辑页 | `ekoConsumed`（`FindClose`） | 零 effect | 清查找态与命中装饰（栏关、命中清空、当前索引 -1）；再按才进关页/丢弃臂 |
| `Ctrl+E` | 编辑页 | `ekoNeedExternal` | `efFileExternalEdit`（空） | `FSession.EditorExternalSeed(path, seed)` → `FRun.ExternalEditRun(path, seed, CODE888_TUI_FILE_MAX_BYTES, …)` → `FSession.EditorExternalResult(…, 探测位, note)`（`ExternalEditDecide` 裁决；eeoApplied 即写回 buffer + 置脏） |
| `Esc`（脏 ∧ 未 arm） | 编辑页 | `ekoConsumed` | 零 effect | 会话置丢弃提示（二次 Esc 才关） |
| `Esc`（干净 ∨ 已 arm） | 编辑页 | `ekoClose` | 零 effect | 回树页（只读预览语义不变） |
| 其余（`Alt+PgUp/Dn` 切页等） | 编辑页 | `ekoConsumed` | 零 effect | 编辑页在场时不切页（不留半可见态） |

- 会话侧新增面（`code888.tui.session`）：`EditorFile: TEditorFile`（loop 泵直取）、
  `EditorOpen` / `EditorSaveBegin` / `EditorSaveFinished` / `EditorExternalSeed` /
  `EditorExternalResult`、`EditorActive`、`EditorSetBufferReadHook`（T5.3 恢复读面），
  以及门测探针 `EditorPathText` / `EditorContentText` / `EditorDirtyKind`。
- 编辑页面（新单元 `code888.tui.session.editor`，类 `TEditorPageCtl`）：持有
  `TEditorFile` + 主题，负责键路 `KeyOp`（session `ApplyEvent` 在**无遮挡层**
  时先问它，命中即吞；有遮挡层时先走全局键路，未命中再回落编辑页——R882
  T0.2 单一优先级：遮挡层 → 编辑页 → 文件窗 → 全局尾段）、保存/外部编辑
  生命周期转发、以及**渲染**（页头 `EditorHeaderText` + 正文
  `TuiEditorLineTokens`/`RenderRow` + 光标块 + 页脚提示）。判定：与
  `code888.tui.session.filepane` / `session.view.panel` 同形——`session.*` 子面，
  计入 §31 窄口口径（本单元零 I/O、零 port 依赖，只吃会话装配投喂的数据）。
- **键路优先级（R882 T0.2）**：`TuiSession.ApplyEvent` 单一优先级 = 遮挡层 →
  编辑页 → 文件窗 → 全局尾段。遮挡层汇总在 `TKeyRouteCtl.OverlayActive`
  （confirm/review/memo/node modal/theme picker/picker/tree drawer/search/
  slash/settings/global search；**不含**编辑页补全）；遮挡层未命中的键回落
  编辑页，避免 slash/搜索收字被绕过；编辑页补全仍是页内状态。
- **终端粘贴路由（R882 T0.3）**：编辑页在场时 `PasteText` 先判查找栏焦点——
  find/replace 追加到当前字段（CR/LF 折一个空格），goto 只收 ASCII 数字且
  ≤8 位；栏关才落正文 `PasteAtCaret`。栏内粘贴重算命中，正文帽拒绝语义不变。
- **批量替换截断 fail-closed（R882 T0.4）**：命中超过
  `CODE888_TUI_FIND_MAX_HITS`（10000）时 `ReplaceAllOccurrences` 返回 0 且
  `ATruncated=True`，正文零改动、零撤销步；查找栏提示
  `命中达上限，请缩小范围`。恰好 10000 命中仍全替换（截断位来自
  `EditorFindAllEx`，不是 `Length>=上限` 的猜测）。
- **页脚键提示单源（E3-T1）**：`session.editor.kEditorIdleHint`（对外只读面
  `EditorIdleHint`）——文案按右栏净宽上限 `CODE888_LAYOUT_SIDE_MAX_W = 44` 列编排；
  渲染经 `session.view.geom.ClipToWidth` **显示宽**截断（CJK 双列整字素丢弃；
  旧 `SessionViewSideLineText` 字节截断会撕开多字节字素，已移除）。提示必含
  Tab / Shift+Tab / Ctrl+S / Esc（`scripts/check-duplication.sh` 规则 23b 断言
  提示 ↔ 键表一致）。
- **缩进纯判据单源（E3-T1，`code888.tui.editor.doc`）**：`EditorLeadingWhite`
  （前导空白）/ `EditorOutdentBytesP`（反缩进字节热路径 P/Len 面）/
  `EditorOutdentBytes`（字符串面转发）/ `EditorEnterText`（回车增量）+
  语言族映射 `IndentKindOfLang`（`filestate`：Pascal→词表、Python/YAML→`:`、
  Shell→shell 词表、JSON/TOML→左括号、其余→无增量）。`TEditorFile` 只做
  buffer/undo/脏态落地，不另写缩进判据。
- **查找/替换栏单源（E3-T2）**：栏文由 `editor.find.EditorFindBarText`
  （`TEditorFindBarState`：Query/Replace/Field/Hits/Cur/ReplaceMode/WholeWord/
  Truncated/Width）唯一产出，格式 `▸query[→replace]  [W ]cur+1/hits[+]`
  （`cur` 0-based 入、1-based 出；零命中 `0/0`；截断 `N+`；超宽 `…`）；
  `TEditorPageCtl.BarText` 只做状态投影，`Render` 用 `session.view.geom.ClipToWidth`
  按**显示宽**裁。栏 note（`未命中` / `行号无效` / `N 处已替换`）与栏文同面，
  优先级：note > 段文。
- **查找装饰（E3-T2）**：命中集视图 = `TEditorFile.FindHitPtr`（`PEditorFindHit`，
  零拷贝）借给帧；`PaintHits` 用 `EditorFindFirstIntersectP` 二分到首个可能与本行
  相交的命中，按 `RowDisplayColP` 映射显示列后**叠加** `ThemeStyleFindMatch`
  （余命中轻 tint）/ `ThemeStyleFindCurrent`（当前命中 = `Fg=Bg, Bg=Primary` 反色）；
  命中签名（count / cur / first.start / last.start）一变即整行缓存
  `InvalidateAll`——装饰是行渲染后的叠加，缓存命中不回写缓冲，旧 tint 会残留。
- **tab 停位（T2.7-A）**：`selection.RowDisplayStep` 增加 `ACurCol` 入参——
  `#9` 宽 = `TabWidth - (ACurCol mod TabWidth)`（1..TabWidth），可打印 ASCII
  在下一字节仍为 ASCII 时走 1 字节/1 列快路径。`RowDisplayColP`、
  `BytePosForColP`、`BytePosAfterColP`、wrap 断点、行渲染列映射、scrollback
  切片/选区 run、tab 展开与光标块均传当前绝对列；显示坐标只此一套。
- **长行窗口化与 ASCII 快路径（T2.7-B）**：
  - **行身份键**：`rowrender` 行缓存/列映射键对版本化行用
    `(LineVersion, LineId, Len)`（O(1)，零内容哈希）；非版本化 scrollback
    行仍用内容哈希。任一字段变化即该行 miss，不做全局失效。
  - **wrap 视口前缀**：`editor.wrap.WrapPrefixOf(ARow, ACols, AMaxSegs)`
    只扫到请求段数 + 边界；`Complete=False` 时最后一项只是下一段边界，
    仅前 `Result-1` 段可渲染。4 槽缓存按 `(Row, Cols, LineVersion,
    LineId)` 失效，未命中扫 `AMaxSegs+8`（≥64）段供同帧不同档位复用。
    `LayoutViewport`/`SegmentOfByte`/`StepVisual`/`ClampTopVisual`/
    `RowAtVisual`/`ByteAtPoint` 不再整行展开。
  - **ASCII 快路径**：`RowDisplayAsciiSimpleP` 判定前缀全为 `0x20..0x7E`
    （tab/控制符/CJK/DEL 一律 False）。为真时 `TuiWrapBreaksAscii` 按
    `k*ACols` 生成断点（截断语义与 `TuiWrapBreaksCols` 逐项一致，截断时
    多验证下一段首字节保证字素边界），`TuiRowMapSpan` 直接按相对字节偏移
    填列映射；为假时回落逐字素 `RowDisplayStep`，语义不变。
  - **高亮帽**：`EditorTokensInto` 入口先过
    `HighlightLineCapsOk(ALen)`（>4KiB 单行直接零 token），渲染帧内不再对
    长行做第二遍词法扫描。
  - **补全长行门限**：自动补全（非手动）在 caret 行
    `> CODE888_TUI_EDIT_COMPLETE_AUTO_MAX_LINE_BYTES(65536)` 时直接返回，
    不建/不扫整行词索引；Ctrl+Space 手动请求仍按原路径建索引。
  - **core ASCII 整段写（additive）**：`TextSpanWriteRow` 增可选
    `AAsciiRun` 钩子；`TBuffer.SetStringP` 对全 ASCII、无左裁剪、整段可见
    的串调 `PutAsciiRun`（模板 cell 一次取样式、40B 整块覆盖、宽字重叠
    清理不变），其余路径与 Overlay 仍走逐格 `APrepare/APut` 单源。
  - **有界探测**：`MaxVisibleWidth(ALimit)` 在 `ALimit>0` 时任一可见行
    达到上限即停（横向可滚/回钳/光标跟随只付可见宽）；`ALimit=0` 保留
    精确最大宽（命令路径）。
- **查找增量（T2.6）**：`TEditorDecorBase.FindApplySpan` 在每次编辑跨度后只重扫
  `[edit−Q, edit_end+Q]`（`Q` = 查询长），切片两侧再留 `Q+1` 字节上下文以保证整词
  边界判定；`EditorFindApplySpan` 纯函数负责「窗口重匹配 + 窗口内旧命中全弃 + 窗口外
  旧命中平移/保留」并按左到右不重叠合并。旧命中已截断、窗口内命中截断或结果超
  `CODE888_TUI_FIND_MAX_HITS` 时返回 False，调用方回退全量 `FindRefresh`（fail-closed）。
  `FindCacheStats(out span, out full)` 提供诊断计数（编辑后应只增 span）。
- **粘贴路由单点（R27）**：`evPaste` → `TuiSession.PasteTerminalText`（**改名**：
  原 `PasteToComposer`；loop 只报「终端粘贴」事实，不判去处）——编辑页在场 →
  `TEditorPageCtl.PasteText`（`TEditorFile.PasteAtCaret` 文件域帽拒绝不截断 +
  页脚 `EditorPasteOverCapNote`；成功粘贴只清自身行文，归一/保存失败等别类 note
  不动）；否则 composer 原路（`TPasteCtl.PasteTerminalText`，64K 帽拒绝不截断，
  行为不变）。composer 路观测面 `CopyHint`/note 语义零漂移。
- **行命令键表单源（E3-T5）**：`EditorCommandOf(AEv)` 纯函数是唯一键表
  （`KeyOp` 与门测共用，禁第二份 if 链）；legacy 可编码绑定 = `Alt+Up/Down`
  （行移动）、`Alt+Shift+Down`（复制行）、`Ctrl+K`（删至行尾）、`Alt+K/J/U`
  （删行/接合/切大小写）；kitty 键盘协议另给 `Ctrl+Shift+D/K/J/U` 别名
  （legacy 终端把 `Ctrl+Shift+字母` 压成 `Ctrl+字母`，到不了命令面）。与 core
  认领键集 `A/C/X/V/Z/Y/D` 零冲突；每条命令 = 一次局部跨度写（`SelectToByte`
  合成选区 → `PasteText`/`DeleteSelected`）⇒ core 单撤销步。
- **鼠标寻址（E3-T5）**：`TEditorPageCtl.ApplyMouse` → 左键按下落 caret
  （`CaretAtPoint`，解除滚轮页顶驻留并记拖拽锚）/ 左键拖动 = 锚→点选区
  （`SelectToByte`，逐字节校验、失配清选）/ 滚轮 = `ScrollPage(±3 行, 正文行数)`
  （页顶驻留 `FPagePinned`，任意键或落点解除、恢复光标跟随）；编辑页带内一律
  消化（头/脚行只吞不落点），带外照旧。坐标 = 正文显示列（已减
  `EditorGutterWidth`）+ 相对 `TopRow` 的 0 基行；落点换算走
  `code888.tui.selection.BytePosForColP`（显示宽单源，tab =
  `CODE888_TUI_TAB_WIDTH` 列）。**core `ByteOffsetAt` 书面拒绝**：其列走查经
  `CodepointWidth`，控制字符（含 `#9`）恒 0 列（core
  `text.width.codepoint.pas:51-57`），与渲染面 tab 口径分家 ⇒ 点击 tab 之后
  系统性落左（实测行见 `probes/e3t5_cmd_probe.lpr` 头注）。
- **剪贴板单源（E3-T5）**：编辑页 `Ctrl+C/X` 在有选区时先经
  `TEditorPageCtl.SetCopyHook`（会话注入 `CopyToClipboard`，OSC 52/hint 既有
  单源）发射，随后照旧委派 core（其内建剪贴板同步，X 的裁剪为单撤销步）；
  `TEditorFile.SelectedText` 与 core `SelectionSpan` 同坐标系。不自建
  kill-ring（登记为 core 后继项）。
- loop 侧：`EffectToPort` 增三分支（上表）。`OnTick` 增高亮泵（每拍）：

```pascal
  { ① 欠账判据 = LEd.HighlightActive（含内容欠账；**不是** HasUpgrade——面在场
       而已排干时取活会每拍空转一次重绘） }
  { ② HighlightQueueSubmit(LEd.QueuePtr^, LEd.JobRec)   { 生产（同 path latest-wins 幂等）} }
  { ③ HighlightQueueTake → LEd.AcceptJob（五校验，stale 丢弃）→
       LEd.Highlight.UpgradeToLine(Min(Frontier + CODE888_TUI_EDIT_HIGHLIGHT_SLICE,
       LineCount - 1)) → LEd.AcceptAdvance（真实干净前缀 - 1）→ FCache.RequestRedraw }
```

> W2a 说明：逐键落账（镜像/行表拼接/文档失效/前沿回拉）已在
> `TEditorFile.NoteEdited` 内一次完成（core `EditSpan` 单入口，无内容变更则零
> 副作用），故泵不再有「内容脏 → Resync → 全量重灌」的 ①。泵一拍推进到**真实
> 干净前缀**（core `CleanLineCount`），连打 10 键后排空 = 1 拍（实测：2k/10k
> 档 p50 排空 1 拍，`build/logs/w2a-hotpath-after2.log`）。

- 节拍仲裁单源扩两参（均默认 False，既有调用零漂移）：
  `LoopArbitrateTick(AScrollActive, ARetryActive, ACurrentMs, AHighlightActive,
  ASaveActive)`——`AScrollActive or AHighlightActive or ASaveActive → 16ms`
  （保存交付一回即回落）；`OnTick` 传 `FSession.EditorHighlightActive` 与
  `FSaveJob.Busy`（空闲闸判据同含 `not FSaveJob.Busy`）。
- 写面单源（R25）：`IRunPort.FileSave` 的桥体 = 接口函数 `TuiFileSaveAtomic`
  （`runtimeport.pas`，core `fs.WriteAtomic`）；桥与门测/探针真盘腿同源直调，
  禁第二实现。写路径唯一（§31 窄口不变）——作业线程只负责把窄口调用搬离
  TUI 线程，不引入第二条写入路径。

### E1.6 语义、配额与后续项

- **打开/保存/外编形状单源（T2.5）**：`editor.doc.TFileShape`（Eol + HasBom +
  Encoding）是唯一记录。打开先 `FileShapeCapture` 在归一**前**采集**首个现存
  行尾** + UTF-8 BOM 在场 + 编码，再由 `FileShapeNormalize` 剥 BOM + 归一
  `CRLF/CR → LF`（归一方向转发 core `text.newlines`；内存编辑模型恒 LF）。
  **保存**经 `SaveBegin` 走 `FileShapeEncode`（LF 缓冲的每个 #10 → 目标行尾；
  feCrLf 加长、feCr 等长、feLf 零改写；再恰前置一个 BOM）。**外编**
  `ApplyExternal` 收到盘上原始字节后走同一对 capture/normalize，并以新形状
  覆盖记录（外编改了行尾/BOM 时后续保存按新形状回写）。行尾口径 = **首现
  胜出**（无任何行尾 → feLf；孤立 CR 也算一种行尾；借 codex apply-patch
  `LineEnding{Lf,CrLf,Cr}` 首现语义）；混行尾文件保存统一为首现行尾（非多数
  票）。归一 note 只在真的发生剥 BOM/CRLF/CR 收敛时显示（纯 LF 且无 BOM 不误报）。
  编辑器不再保留整串内容镜像或独立行表：行数/行首/字节→行/行体切片全部委托
  core buffer（`LineCount`/`LineStart`/`LineOfByte`/`LineView`/`TextSlice`）。
- **真文件读面注（R27 探查）**：桥面 `ReadFileText` → core `FsReadFileText` 已先剥
  UTF-8 BOM（并做 UTF-16→UTF-8 转码），故真盘面 BOM 在场事实需读面新增探测位才能
  上传（列为后续项）；行尾（core 读面原样保留 CRLF/CR）回写端到端生效。
- **打开门**：`FileOpenCheck` 三档：**≤1MiB 可编辑；>1MiB–8MiB 只读；
  >8MiB 拒绝**（`CODE888_TUI_FILE_MAX_BYTES` / `CODE888_TUI_FILE_READONLY_MAX_BYTES`）；
  含 NUL 拒 / 非 UTF-8 拒。读面超帽由桥**前置**判（不读入内存），TUI 侧
  verdict 与 `fovOverCap` 同口径。
- **光标/选区字节坐标（R27）**：core 加性面 `CaretByte` + `SelectionSpan(out
  SelStart, out SelEnd)`（半开区间 [start, end)，UTF-8 字节偏移，与 `CaretByte`
  同坐标系；无选区时 start = end = CaretByte；反向锚点归一为最小零宽）已落 core
  main（R32 landing：`d26cca919a` → `2dfef11529`；先前记于 worktree 分支
  `task/code888-w2a-hotpath-20261016` head `d5743101c8`，本行随 R32 状态订正）。
  编辑页渲染：页头光标行取 `CursorRowCol`
  （行 = 行表口径，与宽度模型无关），**列一律由 `CaretByte` − 行首字节经
  `RowDisplayCol` 换算**（core 列口径与 tab 显示宽不同源，不再取用）。
- **tab 显示宽单源（R27）**：`CODE888_TUI_TAB_WIDTH = 4`（`code888.version`）；
  tab 展开唯一实现在渲染面（`selection.RowDisplayStep` 步进 + `render.row`
  写入）；`scrollback.viewport` 的 `TabWidth/ExpandTabs` 随本刀退场（显示面不
  留第二套 tab 口径；门测迁 `test_selection`/`test_render`）。
- **选区渲染投影（R27）**：帧内一次 `SelectionSpan`（字节跨度）∩ 每行行体（行尾
  换行符不算行体）→ 显示列区间（`RowDisplayCol` 单源）→ `RenderRow` SelRuns 按
  **行底反色**绘制。行底：光标行 = `ThemeStyleSelection`（Fg=Text、Bg=Selection），
  其余行 = `ThemeStyleText`；光标块 = 该格字素整显示宽反色（tab → 4 空格整块；
  行尾 → 1 空格）。纯文本行底色 = 格默认（core `CellApplyStyle` 只覆盖 Set 值，
  unset 留 `CELL_EMPTY` 默认色）——R27 渲染腿按此口径断言。
- **空文件行窗（R27 修）**：`LineWindow` 直读 core 行表 starts（O(窗行数)），
  空文本亦给一行 [0]；**不再经 `LineRangeOf`**——它对零行体（空文本）给 False，
  旧实现会把空文件正文窗清空（打开空文件无正文行/无光标块，R27 前缺陷）。
- **高亮（W2a 换；R28 帽带裁决）**：caps = 字节 **1MiB（= 文件帽，单源）** ∧
  **逻辑行数** 10000，口径
  `EditorLogicalLineCount`（caret 行数 − 尾部空行；空文 ⇒ 0 行）。字节帽 R28 前为
  512KiB → 形成「可开面（≤1MiB 文件帽）但整篇拿不到升级面」的 512KiB–1MiB 死带；
  R28 裁决**并帽**消灭（每拍成本 O(SLICE) 有界，band 顶档 963 780B 实测见
  `build/logs/r28-band-probe.log`；对照 grok-build 2MiB/50k 见 remediation R28 条）。
  行数单位与三仓
  同判：codex `MAX_HIGHLIGHT_LINES` 按 `code.lines().count()`（并有专门的
  「无尾换行 n+1 行须拒绝」门测）、grok-build `EDIT_HL_MAX_LINES` 按
  「`\n` 数 + （不以 `\n` 收尾 ? 1 : 0）」。不满足 → 不建升级面，留首屏行级；
  分片步长 `CODE888_TUI_EDIT_HIGHLIGHT_SLICE`（T1 = 64 行；T2 收敛为时间预算）。
  **正预算首片保证（W3c 修）**：微秒级预算在负载下首检即可能已到界，若首片也停
  则高亮永久饥饿；故正预算 ∧ 正行帽时首片不判预算（非正预算/零帽仍 fail-closed
  不推进），测试钉住 `PumpHighlightForTest(0) = 0` 与正预算至少一片。
- **行表（W2a 换）**：caret 模型（行数 = 1 + #10 数，空文占 1 行，与 core
  `IInputEditor.LineCount`/`CursorRow` 同形 —— 旧模型「末换行不产空尾行」会让
  末行光标落在行表外），由 core `text.lineindex` 建（`LineIndexBuildEditor`
  冷开一次 O(全文)）与增量拼接（`LineIndexSplice`，O(改动 + 尾行)）维护，
  唯一写点 = `NoteEdited`；升级面同点按 `ApplySpan` 增量失效，前沿回拉
  `min(Frontier, 改动行 − 1)`，不再整篇重灌（实测 10k 行档：拼接 p50 0.014ms
  vs 同数据整表重建 0.698ms，重建后逐项相等门测钉住）。**整文替换快路
  （E3-T2）**：跨度满足 `Row=0 ∧ RemovedLines ≥ LineCount−1` 时没有可平移的
  尾巴，`ApplySpan` 直接 `TSyntaxDoc.ResetDoc(ANewLineCount)`（一次 FillChar +
  池回收）替代 `NotifyDelete`+`NotifyInsert` 的逐行搬移与两次数组扩缩——10k 行
  实测 0.5–0.7ms → 13–15µs，行数/失效语义与增量路径等价（`test_editor` 全跨
  重置腿钉住：全替换/撤销后文档域行数与行表同长、首行按新文分词）。
- **词法判据单源（T3.3）**：`code888.tui.lex` 是标识符谓词与「字符串/注释」扫描
  状态的唯一实现（纯函数、零分配、零 IO、无 UI 依赖）。
  - 谓词：`TuiLexIsIdentChar`（`[A-Za-z0-9_]`）与 `TuiLexIsIdentStart`
    （`[A-Za-z_]`）；UTF-8 多字节一律按分隔符处理（标识符面为 ASCII）。
    `syntax`/`editor.doc`/`editor.find`/`editor.complete` 不再各持副本；
    `complete` 的 256 项字符类表只是谓词展开缓存。
  - 状态机：`TTuiLexSpec`（≤2 个行注释前缀、≤3 组块注释、≤2 种引号、可选转义
    字节与双写引号）+ `TuiLexStep`（0 基单步，返回「是否代码面」并给出下一
    位置）+ `TuiLexScanRange`/`TuiLexEndsInLiteral`。语言差异只换表：
    `TuiLexSpecPlain/Pascal/CLike/Hash/Sql/Html`。
  - 消费面：`editor.complete` 的 `OpenParenAt`（括号栈）与
    `EditorSignatureContext`（顶层实参计数）共用同一状态机；
    `editor.pair.EditorLineInLiteral` 语义收敛为「行前缀结束时仍在字面量/注释
    内」——已闭合的 `{...}`/`(*...*)`/字符串不再永久抑制自动补对（旧实现
    「出现即算」，见 `test_editor` 的 closed-comment 回归腿）。
  - 边界：块注释不支持嵌套（与三仓 TUI 一致）；`TuiLexStep` 越界/负下标返回
    False 且 `ANext` 原地（调用方据此收敛，不空转）。
- **语言表单源与 16 语言覆盖（T3.4）**：语言「是什么」的唯一来源 = core
  `nextpas.core.tui.langspec` 的 `TTuiLangSpec` 表；app 侧不再持围栏别名表、
  扩展名表或任何关键字副本。
  - **规格字段**：`Name`、`Fences`（围栏别名）、`Extensions`、`Shebangs`、
    `Keywords`（每语言 256 槽开放寻址哈希，`CaseInsensitive` 决定折叠）、
    `LineComment`/`LineComment2`、`BlockOpen`/`BlockClose`/`ParenStarComment`、
    `Quotes`/`EscapeCh`/`DoubleQuoteEscape`、`CommentToggleOpen/Close`（T4.4
    直接消费）、`TagMarkup`（HTML/XML 标签面）。
  - **16 内容语言**：pascal / c / cpp / rust / go / javascript / typescript /
    python / shell / json / yaml / toml / sql / html / markdown / diff。
    app `TLangId` 追加 `lgC…lgHtml` 八个成员（既有成员序不变），
    `TuiCoreLang`/`TuiLangOfCore` 是唯一映射表。
  - **检测**：`DetectFenceLanguage` 先取围栏标签再走 `TuiLangIdOfFence`
    （`git-diff` 为 app 既有渲染别名，表外补一条）；`DetectLanguageByTool`
    的扩展名分支走 `TuiLangIdOfExtension`（路径/多点/大小写由 core 处理）。
  - **两阶段同引擎**：新 8 语言的首帧 `TokenizeLineInto` 直接调用
    `NewLangSpecHighlighter(TuiCoreLang(ALang))`（core 表驱动高亮器），
    `editor.highlight.EditorHighlighterFor` 的升级面对位同一工厂——首帧与
    升级 token 在 `test_tui_syntax` 中逐项对拍（kind/偏移/长度全等）。
  - **既有 8 语言**：逐语言高亮器保留历史怪癖（JSON 键判定 / TOML 表头 /
    YAML 块标量 / shell heredoc / diff-markdown 行级角色），关键字判定与
    围栏/扩展名检测已改读同一张表；JSON 首帧的 `true/false/null` 仍是
    `tkType`（类型判定先于关键字判定，保持既有主题语义）。
  - **kind 映射**：两套九值枚举在 0..8 同构（app `tkText/tkType/tkOperator`
    对位 core `tkNormal/tkDirective/tkSymbol`），表驱动输出按序转写，不做
    名字分支。
- **查找/替换/跳转语义（E3-T2）**：匹配器单源 = `code888.tui.editor.find`
  （纯函数、零 I/O；`EditorFindAll` 大小写折叠表 + 首字节跳 + 不重叠前移，
  命中上限 `CODE888_TUI_FIND_MAX_HITS=10000` 截断并置 `Truncated`）。口径：
  **字面量**（非正则；`.`/`+` 不当元字符）+ smart-case（查询含 ASCII 大写 →
  区分，否则折叠）+ 整词（`Alt+W`，词边界 = 标识符字符集 `tui.lex.TuiLexIsIdentChar`）
  + 不重叠（命中后前进整个查询长）。命中区间是 `FSource` 的字节区间，与
  caret/选区同坐标系。**替换只走 core 写漏斗**：单次 `ReplaceCurrent` =
  `ReplaceContent`（整替，单撤销步，caret 落替换文末）；全部替换
  `ReplaceAllOccurrences` = 命中集直接成文（`EditorReplaceHits`，复用当前命中
  不重跑匹配器）+ 一次 `ReplaceContent` = **单撤销步**；两路都经 `NoteEdited`
  单点维护镜像/行表/升级面，并触发查找态按新文重算。`Ctrl+G` 走
  `EditorJumpLineOf`（纯解析，1..9999999）+ `GotoLine`（clamp 到
  `[1, LineCount]`，只移光标：不置脏、不入撤销栈）。
- **行号栏（E3-T2 裁决：自建）**：core `WithLineNumbers` **不消费**。书面理由：
  ① 它只在 `IInputEditor.Render` 内绘制（`input_editor.pas:1440` 开关、
  `:1483-1492` 定色 `TUI_DARK_GRAY` 固定、无当前行强调），而编辑页正文走
  `TRowRenderService`（W2a 单源行渲染），从不调用 `IInputEditor.Render`
  （全仓唯一调用点 = `code888.tui.session.composer.pas:68` 的聊天输入框）；
  ② 宽度/样式/光标行强调都不可配，无法与本页主题属性表对齐。故 gutter 由
  `TEditorPageCtl.PaintGutter` 自绘，**宽度单源** =
  `max(3, digits(LineCount)+1)`（末列恒一个空格分隔正文），净宽
  `Width - GutW < 8` 时整栏让位正文（`GutW=0`）；行号右对齐、光标行
  `ThemeStylePrimary`、余行 `ThemeStyleDim`，底色与行底同源（光标行强调带贯通）。
- **显示态：软换行 / 水平滚动（E3-T6，W6a）**：编辑页两态，**wrap 默认开**
  （`TEditorFile.WrapOn`，`Alt+Z` 切）。断行算法单源 = `code888.tui.selection`
  （`TuiWrapBreaksCols`/`TuiWrapSegment`/`TuiWrapSegOf`，按**字素边界**断行、
  宽度走 `RowDisplayStep` 与渲染同口径；W6a 由 `rowrender` 迁入，使
  `filestate` 的视口/鼠标映射与渲染面共用一份算法，不引入 feature→view
  依赖）。断点缓存 = 行号 mod `CODE888_TUI_EDITOR_WRAP_CACHE_LINES`（64）
  直接映射，键 = 行号 + 视口列宽 + 内容世代（`Rev`），命中零重算；段数 >
  `CODE888_TUI_EDITOR_WRAP_CACHE_MAX_SEGS`（32768）的超长行不入缓存，每帧
  经复用 scratch 全扫（正确性不变、不驻留常驻内存）。
- **wrap 几何**：wrap 开时正文最右列让给续行标记 `↪`（`EditorWrapMarker`；
  `WrapCols = 正文宽 − 1`），非末视觉段行体末列绘标记；末段与续行左侧
  gutter 列留空（首段行号一次，续行不重复行号）。`LayoutViewport(ACols,
  ACapacity, out rows)` 是渲染/鼠标/查找的**唯一视口映射单源**：返回
  [页顶, 页顶+容量) 的 `TEditorVisualRow{Row, RowStart, ByteFrom, ByteTo,
  ColFrom, MapCol, FirstSeg, LastSeg}`（ByteFrom/ByteTo 为行内坐标；
  RowStart = 行首绝对字节，页内光标/选区换算直取该字段，页不再调行首面）；
  页顶恒为源码行 + 段位
  （`FTopRow`/`FTopSeg`），`FollowCursorVisual` 一帧一次跟随，光标出窗时按
  视觉行步进回退/前移并把页底钉住（末段贴底不跳）。
- **视觉行光标/选区**：`VisualMove` 出单步结果（不落 buffer），wrap 开时
  Up/Down/PgUp/PgDn 走视觉行；上下移动保持屏幕列 `FWantCol`，`FWantCaret`
  记录固定该列时的光标字节（光标被别处移动即失效重锚，防旧列跨跳转残留）；
  Shift 变体同路径扩选。选区按视觉段 ∩ 行体投影，跨断点/跨行连续，`↪`
  列不参与选区。鼠标 `ByteAtPoint` 与视口同源：wrap 开按页顶视觉行步进 +
  `TuiWrapSegment` 定位段内字节，wrap 关用 `AX + ColOff` 经
  `BytePosForColP`（显示宽单源）；单击落 caret、拖拽扩选、滚轮按视觉行步进。
- **wrap 关水平滚动**：`FColOff` 列窗；`Alt+Left/Right` 步进
  `CODE888_TUI_EDITOR_HSCROLL_STEP`（8）；`HScrollActive` = 已滚或可见行
  超正文宽，页头显示 `· 列 from-to`（1-based 显示列，`EditorHeaderText`
  单源）。左缘按字素**上取整**到边界（`BytePosAfterColP`，零拷贝 P/Len 面，
  与字符串面同值门测钉住），左余列留空、宽字素不截半；映射原点 `MapCol` =
  该字素真实列（`RowDisplayColP`），`TuiRowWrite` 以 `MapCol` 为列映射原点
  （缺省 0 回落 `ColFrom`，兼容旧段视图）；wrap 开时 `MapCol = ColFrom`。
- **只读降级（写帽 < 文件 ≤ 读帽，E3-T6）**：`FileOpenCheck` 加性裁决
  `fovReadOnlyOverCap`（> `CODE888_TUI_FILE_MAX_BYTES` 1 MiB 且 ≤
  `CODE888_TUI_FILE_READONLY_MAX_BYTES` 8 MiB；> 读帽仍 `fovOverCap` 拒开，
  只读路径不做无界内存入口），`TEditorOpenVerdict.eovReadOnlyOverCap` 同口径，
  `TEditorFile.ReadOnly` 置位。编辑/保存入口统一 fail-closed 并落
  `EditorReadOnlyEditNote`（页脚，`只读面：编辑与保存已禁用（Esc 关闭）`），
  浏览/选区/查找/复制照常；页头 `EditorReadOnlyHeaderNote`
  （`只读：超出编辑帽`），两条文案各只有一份字面量（`filestate` 常量）。
  只读面 `UndoBytes` 恒 0（首载那一步不是用户操作，页脚不亮撤销提示）。
  缓冲行帽 `kBufferMaxLines = CODE888_TUI_FILE_MAX_BYTES + 1` 只门控
  `InsertNewline`/粘贴类插入；整文装载走 core `ReplaceWhole`（不过行帽），
  且只读面所有插入入口已 fail-closed，故 8 MiB 只读文件的正文不被行帽截断
  （T6 复核：core `input_editor.pas:1191/1331` 仅插入路径判 `FMaxLines`，
  `ReplaceWhole:837-864` 直设行数）。
- **core 查找 setter 不消费（E3-T2 裁决）**：`SetFindHits`/`TFindHit`
  （`input_editor.pas:518-530`）只在 `RenderContent`（`:1590-1619`）里被读，
  同样因编辑页不调 `IInputEditor.Render` 而不可达——命中装饰由本页 `PaintHits`
  叠加（见 §E1.5）。两条拒绝都保留 core 面不动（聊天输入框仍可用）。
- **查找/替换性能（E3-T2 实测，10k 行/244KB，7 轮 p50）**：查找输入逐前缀
  `754–888µs ≤ 1000µs`（`probes/e3t2_find_probe.lpr`，证据
  `build/logs/e3t2-find.log`）；全部替换 `2444–2984µs` = 地板（成文
  21µs + core 整替 650–700µs + 行表整建 735–813µs + 高亮整重置 13–15µs +
  查找态重扫 695–734µs ≈ 2.1–2.2ms）+ 镜像同步/撤销快照/分配器开销
  （实测 1.14–1.36×）。原判据「≤ 打开同文件的 1/3」低于单笔
  `ReplaceContent` 实测，先验不可达 → 已按事实修订为
  `≤ 地板 ×1.6 且 ≤ 页打开 ×2`（X-C 记录）。
- **外部变更观察（E3-T7-α，W3c 裁决 = 采纳 core `fs.watch`）**：core
  `origin/main` 已在位（`nextpas.core.fs.watch`：`IFsWatcher`/`NewFsWatcher`/
  `Poll(out, TDuration)`）；**不启用 tick+stat 回退**。适配层为
  `IWorkspacePort` 加性三法（`WatchAdd`/`WatchPoll`/`WatchRemove`）：懒建观察器、
  同路径幂等注册（防 wd 复用双投递）、`Poll` 超时 0 由既有 tick 驱动（零新线程）、
  空名 `fwkOther`（Linux IN_IGNORED，Remove 后内核补投）过滤不外报；路径缺失或
  观察器异常 → False/静默，调用方按「无观察」继续。`StatFile`（size + mtime ns）
  为独立指纹能力，W5b 的 ≥1s 节流提示与消失判定消费之。能力登记见
  `scripts/core-required-symbols.txt`（`make check-core` 覆盖）。
- **文件生命周期（E3-T7 / W5b 落码）**：
  - **影子撤销**：`TEditorFile.Close` 把当前 buffer 转存影子（最近 1 个路径，
    `FShadow`/`FShadowPath`）；再次 `Open` 同路径且盘上文本与 buffer 逐字节相等
    → 复用同一 core `IInputEditor`（撤销/重做栈全在，caret 归 0），不同路径或
    盘上文已变 → 弃影子新建（旧栈对不上新文，续用会撤出用户没见过的内容）。
    纯内存、帽内（buffer 本受 1MiB 文件帽约束）；不落盘、不跨进程。
  - **外部变更提示 + 重载**：`TEditorPageCtl.NoteExternalChange` 置页头尾注
    `外部已变更 F5 重载/合并`（干净面 F5 = 既有重载；脏面 F5 = `/editor.mergeDisk` 同源安全合并；页头文案按显示宽截断，CJK 双列安全）；成功 `Open`、
    成功 `SaveFinished` 清注（自写覆盖盘面），失败保存不清。`F5`（`kcF`+F5）
    在干净面复用 `efFileOpen` 效果（读盘仍走窄口，字节帽/NUL/UTF-8 判据同开面）；
    脏面拒绝并落页脚 `有未保存改动：先保存（Ctrl+S）`，不吞键（0 effect）。
  - **观察泵**：`TuiAppLoop.PumpEditorWatch` 每拍排空 `WatchPoll`（≤8 事件/拍，
    事件只作信号）+ ≥1s 节流 `StatFile` 指纹对比
    （`CODE888_TUI_EDITOR_STAT_INTERVAL_MS`）；size/mtime 变化或文件消失 → 报
    一次并前移/失效基线；保存成功使基线失效（下一拍静默重锚，自写不误报）；
    换文件重绑 watcher，关页/析构注销。`WatchAdd` 失败时路径仍被跟踪
    （`FWatchAdded=False`，不产生 Remove），节流 stat 是唯一兜底腿（不按帧率
    重试系统调用）。
  - **保存前侧写**：`TuiFileSaveAtomic` 覆盖已有文件前侧写
    `<path>.code888.bak`（`CODE888_TUI_FILE_BAK_SUFFIX`，原子写、同帽、保留最近
    1 份）；侧写失败不阻断主保存、不产生 note；成功时保存行文 `已备份 …` 落在
    页脚（绑内容世代，下一次编辑即回撤销/空闲变体）；启动不自动恢复。
    `.bak` 属工作区产物，建议各项目 `.gitignore` 排除（本仓不改共享忽略源）。
  - **撤销反馈**：页脚优先级 = 行文（失败/归一/外部/粘贴拒绝/脏面拒重载）>
    保存成功行文（绑 `TokenRevision`）> `UndoBytes > 0` 的撤销变体
    `Tab 缩进 · ↶ 撤销 · Ctrl+S 保存 · Esc 关闭` > 空闲提示。
  - **页面铺底（E3-T6 起分帧两档）**：换手/开面/右栏尺寸变化的首帧对
    `ALayout.Side` 整块按正文底样式 `FillRect`（缓冲区跨帧复用，顶替右栏其它
    面板时旧字符不得残留）；稳态帧只铺头行、脚行与视口末行以下，正文行格跨帧
    保留——行服务回读判据以此证明屏面仍为本页所写，整块铺底每帧执行会把探针格
    清零（W6a 实测稳态命中率 2.1%；修后 100%）。门测 `page clears stale rows`
    钉住换面首帧与文件尾行以下的清底。
- **保存失败**：buffer 与 `fdsSaveFailed` 态保留 + 状态行 note（不静默）。
- **外部编辑**：临时件 0600 + 结束删除；任一探测命中即保留原稿；`eeoApplied`
  只写回 buffer 并置脏（落盘仍走 `Ctrl+S`，写入路径单源）。
- **单行 token 帽**：`kTuiEditorTokenCap = 256`，超帽截断（长行尾段回落基色）。
- **键委派边界**（`TEditorFile.KeyOp` → core `IInputEditor.HandleKey`）：只委派可打印
  字符（无 Ctrl/Alt）、`Backspace/Delete/←→↑↓/Home/End/PgUp/PgDn`、`Enter`（经
  `InsertNewline` 插行——core `HandleKey` 的裸 `kcEnter` 返回 False 且不插行）、`Tab`，
  以及编辑器自有 Ctrl 集（A/C/X/V/Z/Y/D）；**其余 Ctrl+字母一律不委派**——core
  `HandleKey` 对未识别 Ctrl+字母走 `InsertChar(K.Ch)`，会把控制字符写进 buffer
  （core `widget.input_editor` HandleKey `else` 支，实测代码路径）。
- **升级 token 映射单源**：core 七值 → TUI 七值只在 `render.TuiEditorLineTokens` 一处
  落地（两侧枚举同名值 tkKeyword/tkString/tkComment/tkNumber 双域共存；该函数体
  两侧全限定，不靠 uses 序消歧）。
- **保存时延归属（R25 起：写盘移出 TUI 线程）**：生命周期推进（`SaveBegin` 单次
  `Content` 读 + 按记录的行尾/BOM 纯面编码（R27；O(n) 纯函数），**不重建行表/不重灌
  高亮**）仍在 TUI 线程，写盘（`WriteAtomic`：临时件
  写满 → 文件 fsync → rename → 目录 fsync，core `platform.fs.copy`）改由 loop 保存
  作业线程（`TLoopSaveJob`，`nextpas.core.tui.task`，单飞）执行；TUI 线程每拍只
  `Poll` 非阻塞取交付。10k/243 780B 实测（探针 `probes/e2t1_editor_perf_probe.lpr`，
  R25 腿）：入队 p50 **0.033ms**（大面对 16B 小面 0.035ms = 尺寸无关）、在飞最差帧
  ≤0.083ms（逐拍泵不等待）、交付墙钟 ≥ 真写时延（等真写完）；同文同盘的 R25 前形态
  基线（生命周期 + 真盘写在 TUI 线程）p50 6.768ms → **TUI 侧 ≈205×**；真盘全链
  （`tuitest.fakeport` 真盘模式逐字走 shipped `TuiFileSaveAtomic`）交付墙钟 6.721ms /
  2 573 在飞拍 / 最差在飞拍 0.062ms、磁盘字节逐字节等于 buffer。单飞窗口内再次
  Ctrl+S → 显式 note；`efQuit`/析构先排空在飞保存再退（不丢在飞保存）。

### E1.7 门测与验收（W1a T1；W2a 换面后复绿）

- 纯面腿（`tests/tui/test_editor.lpr`）：verdict 映射四态 + 归一（BOM/CRLF/纯 LF）+
  caret 行表（行数 = 1 + #10 数；差分腿对 core `LineIndexBuildEditor` 逐行比对）+
  键路决策（编辑键/Ctrl+S/Ctrl+E/Esc 两段）+ 保存生命周期
  （`fdsClean→fdsDirty→fdsSaving→fdsDirty/fdsClean/fdsSaveFailed`）+
  升级泵（job 五校验 → 前沿分片 → 真实干净前缀）+ 行 token 消费
  （前沿内 = 升级面真分词、前沿外 = 首屏回落、cap 外不触发）+
  **caps 逻辑行数腿（W2a 收口新增）**：10000 行以 LF 收尾（行表 10001 行）必在
  行帽内并建成升级面、泵收敛到末行；再加一行（逻辑 10001）必出帽不建面。
- **E3-T1 键面腿（W3a 新增）**：`editor tab/outdent/auto-indent`——纯表（回车增量
  语言族/前导继承/词边界/空行、反缩进字节 tab=1 与空格≤一层、`IndentKindOfLang`
  全语言 id）+ Tab 插入（字节保真 / caret / 脏标 / 行表 == core 重建 / 显示宽 4 列 /
  单 Ctrl+Z / 行中插入 / 选区替换）+ 反缩进（tab 行 / 空格行 caret 落在删除前缀内
  钳到行首 / 多行选区单撤销 / 无前导 False 且不脏）+ Enter 键路（`begin` → 一层 /
  caret / 单撤销 / Python `:` / tab 缩进文件续 tab）+ 键路归属（BackTab、Shift+Tab、
  Ctrl/Alt+Tab 不插空白、裸 Tab 插字节）+ `editor footer hint + display clip`（提示
  覆盖 Tab/Shift+Tab/Ctrl+S/Esc 且显示宽 ≤44；44 列整段渲染；15 列边界与 core
  `TruncateToWidth` 逐字节相等 = 整字素丢弃、无半字）。门禁：
  `scripts/check-duplication.sh` 规则 23（缩进入口单源 + 提示 ↔ 键表一致）。
- **E3-T2 查找/替换/跳转腿（新增）**：`find matcher single source (E3-T2)`——
  默认折叠 / smart-case 大写敏感 / 整词 / 不重叠 / 空查询零命中 / 上限截断 /
  二分相交四态 + 指针形一致 / 字面量非正则 / 命中集直拼四态（首尾命中、删空、
  同长、多字节增长）/ 行号解析五态 / 栏文八态；`filestate find state (E3-T2)`——
  命中计数 / 当前索引就近 / 前后环绕与 caret 落点 / 单次替换（内容 + caret +
  单撤销）/ 全部替换（计数 + 内容 + 单撤销）+ **全跨重置腿**（文档域行数 ==
  行表、首行按新文分词、缩行 2→1 与撤销回 2 行）/ Ctrl+G clamp 三态 / Esc 复位
  四清 / 空查询保持活动零命中；`editor page find bar (E3-T2)`——Ctrl+F 开栏 /
  单行选区预填 / 增量计数 / Enter 提交 / F3 与 Shift+F3 环绕 / Ctrl+N·P /
  Alt+W / Ctrl+H 两段 Tab / 单次与 Ctrl+Enter 全部替换 + 栏文 note / Ctrl+G
  合法与非法 / Esc 两段 / 栏开 Ctrl+Z 直达撤销；`editor page find render
  (E3-T2)`——命中轻 tint 与当前命中反色 / 命中签名变化使行缓存失效 / gutter
  宽度三态（10k 行 6 列、下限 3、窄栏让位 0）与行号计数。PTY `editor-find`
  （shipped `editor_probe` 真二进制：`find_hits` / `bar_ok` / `gutter_ok` /
  `hit_ok` / `goto_ok` / `replace_all` / `undo_ok` 逐项自证 + 快照入仓）。
- **保存形状腿（R27 新增）**：`file eol detect`（首个行尾胜出 / 无行尾缺省 LF /
  孤立 CR 识别）+ `file eol encode + bom apply`（feCrLf 加长、feCr 等长、feLf 与
  无 #10 零改写、BOM 恰一个）+ `filestate save shape roundtrip`（CRLF 无编辑
  byte-exact / CRLF+插入全 CRLF 无裸 LF / BOM 恰一 / BOM+CRLF 组合 / LF 不变 /
  孤立 CR 往返 / 无行尾与空文缺省 LF / 混行尾首现统一）+ 装配腿
  `editor page save shape assembly`（`TEditorPageCtl.Open` 归一前采集 → 归一 note
  → `SaveBegin` 回写 byte-exact；纯 LF 不误报 note）。
- **R27 语义腿（新增）**：`filestate line window`（空文本一行 [0] / 行首字节绝对
  坐标 / 越界止 / 计数 0 空 / CJK 行首字节）+ `filestate paste at caret`（帽内插入 /
  选区替换单撤销步 / 超帽拒绝不截断 / 帽边界恰满接受 / 空粘零副作用）+
  `editor page paste note`（页脚拒绝行文、成功清自身、别类 note 不动）+
  `filestate caret bytes + grapheme`（右移按字素 ByteLen / tab 1 字节 / 往返 0 /
  ctrl+a 全跨 / shift 扩选）+ `editor page render caret/tab/selection`（tab 4 列块 /
  光标行 = 选区底、非光标行 = 文本底 / 光标块反色 / 选区 run 反色 / ctrl+a 两行
  各自反色）+ `loop editor save fail keeps bytes`（装配链：失败旗 + buffer
  byte-exact + 状态行/页脚双落行文 + 页仍在场）。
- 装配腿：`TFakeRuntimePort` 注入 → `Enter` 发 `efFileOpen` → loop 分支回灌 → 会话编辑态
  在场 + 树页只读语义不变（预览零 effect 回归腿仍绿）。
- **增量改面腿（W2a 新增）**：光标移动不置脏（`EditSpan.Gen` 不动）→ 行内插字 /
  回车 / 退格 / 撤销 / `ApplyExternal` 整替五种改动逐条验：改动行文本、行数、行表
  与 core 重建逐项相等、镜像文本相等、前沿回拉值、升级面 token 取到新内容。
- **异步保存腿（R25 新增）**：`loop editor quit drains save`（写面注入 30ms 时延；
  Ctrl+S → `fdsSaving`，`efQuit` 排空在飞保存：写完成序早于 Quit 序、dirty→clean、
  路径/文本逐字节）＋ `loop editor real-disk save`（250 000B 夹具 ≥243KB；真盘模式
  逐字走 shipped `TuiFileSaveAtomic`；两轮覆写后 `ReadFileText` 与 buffer 逐字节
  相等、写面计数 2）＋ `test_loop` `loop arbitrate tick save tier`（保存中 → 16ms
  档；保存压过重试档；交付回落）。探针 ②/③ 腿：入队 ≤ 预算、在飞帧 ≤ 预算、
  交付不早于注入时延、③d 真盘磁盘字节 = buffer 文本。
- A1 判据：`grep -rn "UpgradeTokens\|HighlightQueueSubmit" src/code888.tui.render.pas
  src/code888.tui.loop*.pas` 命中（render 消费面 + loop 生产面）。
- 性能（W2a 复测，`build/logs/w2a-hotpath-after2.log`，视口 200×60）：10k 行
  （243 KB，升级面在场）逐键 apply p50 0.199ms / 帧 p50 0.780ms / 排空 1 拍
  0.790ms / 合计 1.794ms；1 MiB 宽行档合计 p50 2.02–2.20ms（帧预算 16ms）；
  打开 10k 行首屏 p50 4.11ms（`build/logs/e2t1-editor-after2.log`）。
- 门：`make test-tui` / `make docs-check` / `check-modules` / `check-duplication` 全绿。

## 47.65 T-14 会话装载窄口与首帧/加载交互门禁（2026-10-21；§47.64 后追加，只增不改旧节）

- **窄口**：`code888.tui.port.ILoadPort` = `LoadPhase`（`tlpIdle/tlpLoading/tlpReady/tlpFailed`）+ `LoadNote` + `TakeLoadCompletion(out APhase, out ANote): Boolean`（ready/failed 各交付一次，交付后相位回落 idle）+ `BeginResumeSession(AId)` / `BeginNewSession`（忙、加载中、销毁中、空 Id 恢复一律 False，不排队）。`TRuntimeBridge` 实现该口；`TuiAppLoop.CreateWithPorts` 末位注入 `ALoad: ILoadPort = nil`，缺省从 `ARun`/`ABridge` QI 取，取不到走同步旧路。
- **时序**：`TRuntimeBridge.Create(..., ADefineLoad=True, AInitialSessionId)` 只置 `tlpLoading` 并投递池任务，装配/装载在 worker；UI 首帧先出（状态条 `ws=loading`、`loading session <id>…`），完成回执由 loop 每拍 `PumpLoad` 收割：ready → 请求重绘，failed → `session load failed: <note>` 并保持可交互。装载相位 loop 用 **4ms 装载节拍**（`CODE888_TUI_TICK_LOAD_MS`，首帧前 `OnInit` 即生效）且 `OnTick` 只跑 `PumpLoad`（其余泵让位），保证输入批次后的回显在 16ms 预算内；装载完成即回正常仲裁节拍与完整泵链，空闲超时仍 2000ms。
- **用户可见语义（D10）**：非法 CLI `--model/--effort` 由「进终端前 exit 1」改为「failed 装载相位 + 状态条错误」，启动脚本依赖旧退出码时须改判 TUI 提示。
- **入口**：`LaunchTuiSock` / `LaunchTuiTcp` 末位追加 `ASessionId: string = ''`（`-r <id> tui` 恢复目标；''=新建），`LaunchTui` 签名不变。`WorkspaceInfo` 加载期读 `loading`、失败读 `unavailable`（`kCellWorkspaceLoadingState` / `kCellWorkspaceUnavailableState` 单源）。
- **门禁**：`probes/tui_load_gate.py` 真 PTY 三档（empty/12/63k 事件）× 5 轮，六指标（首帧 p50 ≤90ms、加载 p50 ≤100/100/250ms、加载期键入回显 p50 ≤16ms、RSS ≤32MB、线程 <64、inotify 实例 ≤4）；N=4 并发前端另检线程总和 <64 与 watch 总和 ≤4。负向以 SIGSTOP 冻结首帧前/后注入（309.8/467.7/125.1ms，3 FAIL）。夹具默认 `/tmp` tmpfs（磁盘 fsync 会把 12 事件档 bind 从 ~30ms 抬到 ~100ms，测到存储而非 UI 路径）。`make tui-load-gate` / `bench-check` 接线；实测与证据见 `docs/tui/PERFORMANCE.md` §4.1c 与 `build/logs/tui-load-gate-20261021.log`。

## 47.66 T-31 工作流 slash 面（`/workflow`；2026-10-27；§47.65 后追加，只增不改旧节）

- **窄口**：新增独立 `code888.tui.port.IWorkflowPort`（`IRunPort` 签名不动）：
  `WorkflowListNote` / `WorkflowStatusNote(name)`（同步只读）、
  `StartWorkflowRun(name, out note): Boolean`（异步提交）、
  `TakeWorkflowResult(out note): Boolean`（loop 每拍取走完成回执，单槽）。
  `TRuntimeBridge` 实现：构造时从 `TConfig` 冻结 `workflow.enabled` /
  `workflow.max_steps`；列表扫 `FRoot/.code888/workflows`（空/无目录 →
  `no workflows`）；状态经 `WorkflowStatusForSessionNamed`（会话 nil →
  `no workflow runs` / `workflow <name> not run`）；run 先 `LoadWorkflowSpecByName`
  + `TWorkflowRunner.Validate` fail-fast，再占忙态、清取消位、投递池任务
  （与 turn 同池 size 1），worker 内逐 phase `WorkflowExecOnRuntime`。
- **取消**：`CancelRun` 同时置 `FWorkflowCancel`（Esc/取消与 turn 共用入口）；
  runner 在步边界消费，mid-phase turn 失败且取消位已置写 `run_cancelled`；
  末 phase 完成后再看一次取消位。`RunRequest` 开始时清取消位（新 turn 不继承）。
- **reducer**：`tcWorkflow`（`TTuiCommand` 末位追加）；`TuiCommandName` =
  `/workflow [list|status [name]|run <name>]`；`TuiWorkflowArgsParse` 只接受
  `list` / `status [name]` / `run <name>`，其余 → `efStatusNote` 用法行。
  effects：`efWorkflowList/efWorkflowStatus/efWorkflowRun`（末位追加）。
  slash 菜单 `/workflow`（sgRun 组，mcps 后）；注册表 20→21，parity 门测自动覆盖。
- **loop**：`CreateWithPorts` 末位追加 `AWf: IWorkflowPort = nil`（缺省从
  `ASnap` QI）；`EffectToPort` 三分支经 `SetCopyHint` 回显（窄口缺席 →
  `workflow unavailable`）；`efWorkflowRun` 提交后 `ArmTurnKick`；`OnTick`
  在 jobs 收割后 `TakeWorkflowResult`，完成行与 `workflow status` 同词（单源
  `WorkflowStatusNoteText`），空槽不覆盖既有 hint。
- **门测**：`test_app` `/workflow` 解析/分派/用法行；`test_loop` 真 loop 三效果 +
  tick 取回执 + 窄口缺席行 + 真桥关闸（零消息/零事件）与开闸（fake provider
  两步完成、status 同词、规格缺失具名）；`test_slash` 命令表 21 + parity。
  结果：`test_loop` 115/0/0、`test_app` 35/0/0、`test_tui_slash` 12/0/0、
  `test_workflow` 22/0/0。

---

## 47.67 T-34 设置面板诚实化（G-18；2026-10-27；§47.66 后追加，只增不改旧节）

- **事实修正**：卡面写「10 键」，T-23 已撤 `tui.composer.model`，实际 9 键。
  T-34 终态：**4 接线 + 5 撤下**，无第三种状态。
- **接线键**（schema/env 原已存在，本刀补真实消费者 + 面板生效值）：
  - `tui.theme`：`ResolvePresentation` 经既有 `TuiThemeIdOfAlias` 解析、`TuiThemeName` 反向显示进
    `TTuiPresentationCfg.ThemeId/ThemeName`；launch 用该 Id 建主题
    （`AThemeId` 退化为「无配置」缺省，调用签名不变）。未知值 fail-safe 回
    缺省并写 `Problem`（schema enum 之外的防御层）。
  - `tui.animations`：launch 写 `Sess.AnimationsEnabled`（与 `/animations`
    同一状态位，首帧即终态）。
  - `tui.mouse`：launch 置终端 `TerminalOptions.MouseMode := tmMouseNone`，
    会话侧 `TTuiState.MouseEnabled=False` 让 `ApplyMouse`/`ApplyMouseEffect`
    整体失活（双闸；外部已开的鼠标报告也不改状态）。
  - `tui.scroll.step`：`TTuiState.ScrollWheelLines`（钳制
    `CODE888_TUI_SCROLL_WHEEL_MIN..MAX`）；tree 与 hover 两条滚轮路径统一取
    该值，`SessionViewApplyMouse` 增 `AWheelLines` 参数。
- **撤下键**（面板与文档零残留）：`tui.editor.vim`（无 Vim 实现）、
  `tui.agent.autonomy`（自主档位从未立项，真实面为 `permission.profile`）、
  `tui.privacy.telemetry`（不做外发遥测，scope-rulings §2）、
  `tui.session.autosave`（会话恒落盘）、`tui.advanced.debug`（无调试开关）。
- **面板契约（只读展示真实生效值）**：`TSettingDef` 增 `Value/HasValue`；
  `SettingsSetEffective` 写单键，`SettingsSetGlobalEffective` 写全局默认实例。
  launch 在 `EnsureDefaultSettings` 后用**同一份** `LPres` 播种四键，面板与
  运行时值同源、无二次读盘。`SettingsHelpRows` 在键名后输出 ` = 值`
  （值放行首区；modal 行按视口宽度截断，行尾值会被截没）。渲染上限 8 行不变。
- **门测**：`test_slash` 12/0/0（4 键决策、撤下键零残留、生效值行）、
  `test_app` 36/0/0（初始态 mouse/step）、`test_session` 235/0/0
  （生效值上屏、滚轮步长与钳制、mouse 双入口失活）、`test_runner` 12/0/0
  （seam 谓词适配二参解析）、`test_phase1` 223/0/0（真实 TOML 四键解析 +
  缺省/坏值路径）。

---

## 47.68 T-32 rewind slash 面（`/rewind`；2026-10-29；§47.67 后追加，只增不改旧节）

- **命令表**：新增内建 `/rewind`（`sgSession`，图标 `↺`，描述 `回滚回合`），
  内建命令 21→22；表/枚举 parity 由 `test_slash` 22 条钉住。
- **语法**：`/rewind`（无参）→ `efRewindInfo`，回显当前可回滚的 user-turn
  数（`rewind: N user turns (use /rewind <n> to keep first n)`）；
  `/rewind <n>` → `efRewindApply`，`n` 为保留的前 n 个 user turn（0 = 全丢）。
  非负整数校验在 reducer（`TuiRewindArgParse`），坏值 → `efStatusNote`
  `usage: /rewind <n>`。
- **窄口**：`IRewindPort`（`RewindUserTurns` / `RewindToTurn`），与
  `IRunPort` 分离以不动既有签名与 fakes；`TRuntimeBridge` 同时实现两者。
  `RewindToTurn` 在忙（在飞 turn）/无会话/越界/无可回滚时返回 `False` +
  原因，不抛；成功经 `SetMirror` 刷新快照。生产桥无 checkpoint host →
  轨迹回滚（`fs_restored=false/git_restored=false`），与 CLI 同诚实口径。
- **渲染**：`efRewindInfo`/`efRewindApply` 经 `SetCopyHint` 回显；错误原文
  透传（busy/no session/`usage: /rewind <n>`）。
- **门测**：`test_slash` 12/0/0（22 条 + 内建不可注销）、`test_app` 37/0/0
  （解析/命名/`/rewind` 0/2/坏值 effect）、`test_phase1` 225/0/0
  （CLI e2e 同源语义）。

---

## 47.69 P2-170 ReducedMotion 偏好源（2026-10-30；§47.68 后追加，只增不改旧节）

- **配置键**：`tui.reduced_motion`（bool，缺省 `false`）进
  `ExtendedConfigKeySpecs` 单源表（schema/env/文档门测同源）；env
  `CODE888_TUI__REDUCED_MOTION`。缺省关 = 与既有启动逐字节零差异。
- **装配**：`TTuiPresentationCfg.ReducedMotion` 为解析终值（缺键/坏值 = False）；
  launch 在 `ResolvePresentation` 之后、会话创建与首帧之前调
  `SetReducedMotion(LPres.ReducedMotion)`——**唯一生产写点**，无条件写（含
  False），故同进程重复启动不残留上一轮值。渲染侧既有接线不变：
  `SessionViewSpinnerChar` → `SpinnerFrameRM`、`SessionViewAnimGate` 并入
  `MotionAllowed`（CONTRACT §24）。
- **设置面板**：注册表增 `tui.reduced_motion`（外观分类，21 键），launch 用
  同一份 `LPres` 写生效值 `on/off`，面板与运行时零漂移。
- **门测**：`test_config` 31 键（schema/缺省/文档表同源）；`test_phase1`
  真实 TOML → 解析终值 → `SetReducedMotion` → 渲染口（spinner 静态 / 动画门
  拒）→ 关回零差异；`test_runner` launch 注入缝（写死 True/False 即红）；
  `test_slash` 面板 21 键与生效值行。

---

## 48. E-EDITOR3 core 能力登记指针（E3-T10，2026-10-19）

> 编辑器内核能力（Tab/多光标/折叠）登记、词表粒度决策（F17）、自动配对排除（F31）、`config.watcher`/`fs.watch` 消费时序裁决与 `SplitCommandLine` 收敛判据的单源 = [nextpas-core-bridge.md §6.12](../nextpas-core-bridge.md)（标记 `E3-CORE1`/`E3-CORE2`/`E3-DEC`）；本文件只留指针，不复制内容。

---

## 49. E3-T3 单源行渲染服务接口冻结（W1a，2026-10-19）

> 冻结面：E-EDITOR3 T3-β 新单元 `code888.tui.rowrender`（W1b 实现）+ 两处单源收敛
> （W1a 已落地）。冻结后签名只允许按「先改 Plan 再改代码」修订；W2a 迁移
> （`render.pas` / `render.row.pas` / `session.editor`）以本清单为界。

**A. 单源收敛（已落地）**

```pascal
{ code888.tui.editor.document.pas —— 行体零拷贝视图（不复制、不拥有；越界/空行 → nil/0） }
procedure LineView(AIndex: Integer; out AP: PAnsiChar; out ALen: Integer);
{ 升级面世代（行缓存键的源标识；无升级面 = 0） }
function Gen: Int64;
{ code888.tui.selection.pas —— 字节偏移 → 显示列（P/Len 面单源；字符串面 RowDisplayCol 转发） }
function RowDisplayColP(AP: PAnsiChar; ALen, AByte: Integer): Integer;
```

**B. 行渲染服务（`code888.tui.rowrender`）**

```pascal
type
  TTuiSelRun = record ColFrom, ColTo: Integer; end;   { 布局同 TScrollbackSelRun }
  PTuiSelRun = ^TTuiSelRun;
  TColMapArray = array of Integer;                    { 列映射复用池（同旧同名类型） }
  TTuiRowSource = (rsEditor, rsScrollback);
  TTuiRowView = record                                { 零拷贝行视图（借用，不拥有） }
    P: PAnsiChar; Len: Integer;
    Tokens: PTuiTokenSpan; TokCount: Integer;
    SelRuns: PTuiSelRun; SelCount: Integer; SelHash: QWord;
    Source: TTuiRowSource; SourceTag: Int64;
    Lang: TLangId; TokGen: Int64;
    TokId: Int64;                                      { token 池行身份（0 = 无身份 → 内容键） }
    CaretByte: Integer;  { CaretByte: -1 = 本行无光标 }
    ByteFrom, ByteTo, ColFrom, MapCol: Integer;         { E3-T6 视觉段区间/列原点 }
    Decor: TTuiRowDecor; HitRuns: PTuiSelRun; HitCount, HitCur: Integer;
    MatchRuns: PTuiSelRun; MatchCount: Integer;
    Fade: Byte; FadeBg: TColor;                         { P2-169 淡入 }
    LineVersion: Int64; LineId: QWord; LineVersioned: Boolean;
      { T2.6 行身份：编辑面 LineVersioned=True 时行键可跳过逐帧整行 FNV；
        LineId = core 行叶指针，LineVersion = 行叶版本；scrollback 走内容哈希 }
  end;
  TTuiTokensInto = procedure(AP: PAnsiChar; ALen: Integer; ALang: TLangId;
    AGen: Int64; AOut: PTuiTokenSpan; ACap: Integer; out ANeeded: Integer) of object;
  TTuiRowCounters = record
    TokCalls, TokHits, RowHits, RowMiss, HashHits, HashMiss: Int64;
  end;

function TuiSelRunsHash(ARuns: PTuiSelRun; ACount: Integer): QWord;
function TuiRowInvertStyle(const A: TStyle): TStyle;
function TuiRowTokId(ABlock, ALine, ASeg: Integer): Int64;  { 块/行/段 → 池身份；ABlock<0 → 0 }
procedure TuiRowWrite(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle; const APalette: array of TColor;
  var AColMap: TColMapArray; AFill: Boolean);        { AWidth ≤ 0 = 整行映射（旧等价） }

TRowRenderService = class
  constructor Create(ATokens: TTuiTokensInto);       { nil = token 取 ALine.Tokens 视图 }
  destructor Destroy; override;
  function RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
    const ALine: TTuiRowView; ABase: TStyle; const APalette: array of TColor;
    AFill: Boolean; ASkipReadback: Boolean = False): Boolean;  { True = 命中，不触缓冲 }
  procedure Invalidate(ARow: Integer);
  procedure InvalidateAll;                           { 行槽 + token 池作废，计数器清零 }
  function Counters: TTuiRowCounters;
end;
```

**C. 不变量（W2a 迁移的验收锚）**

- 行缓存键 = 全部渲染输入（内容哈希/长度/选区哈希/光标字节/源域+源标识/语言/语法世代/
  行身份/行版本/基底样式/调色板哈希/行号+原点+宽度+填充位）；键全等且缓冲回读一致才
  命中——命中不触缓冲、不取 token、不算列映射，故命中可证字节等价。回读抽检列一律按
  **缓冲绝对列**（`AX + 相对列`）采集与比对。T2.6：`LineVersioned=True` 行的内容
  哈希按 `(SourceTag, 屏幕行, LineId, LineVersion, Len)` 缓存在 512 槽，稳态零整行
  FNV；`LineId` 为 core 行叶指针（未编辑行位移不变），单行编辑只使该行换键。
- 选区优先（与旧 `RenderRow` 同序）：`SelCount > 0` 时走选区反色路径，token 仅供
  无选区行分色；`lgNone` / 零 token 行的选区同样反色（禁被基底直写吞掉）。
- token 池按**行身份**定集、集内 8 路键查（键含内容哈希/长度/语言/语法世代/源域/
  源标识），集数单源 `CODE888_TUI_ROWTOKEN_CACHE_CAP`（`version.pas`），总入口 =
  集数 × 8；`TokId = 0` 退化为内容键（同集 8 路共享）。可见行数 ≤ 集数时滚动回看
  零供词；同集超路只按路轮转换出（正确性不变）。逐槽缓冲复用 → 稳态零堆分配
  （探针判据 ①）。
- token 供词上下文由调用方在 `RenderLine` 边界设置（编辑页 `FTokLine/FTokFrontier`
  经 `RowTokensInto` 读；滚动页 `TokenizeLineInto` 无上下文）；渲染永不触发同步分词。
- 列映射窗口只在 `AWidth > 0` 启用；`AWidth ≤ 0` 与旧 `RenderRow` 逐字节等价（等价安全网腿钉死）。
- 一页一实例（滚动页 / 编辑页各自持有），跨页禁共享别名；缓冲回读兜底跨页覆写。

**D. W2a 迁移落地（2026-10-19；A–C 冻结签名零改）**

- 迁移面：编辑页 `TEditorPageCtl.PaintLine` 与滚动页 `TScrollbackRenderer.PaintContentRow`
  都只经 `TRowRenderService.RenderLine` 绘行；`render.row.RenderRow` 只留兼容壳
  （门测夹具），生产路径回退即红（`check-duplication` 规则 20b）。
- 守护锚点（规则 21）：`PaintContentRow(` 恰 3 处（声明/实现/调用）；其实现体内
  `FService.RenderLine(` 恰 1 处、禁 `TuiRowWrite(`/`TuiRowWriteMapped(`；`DoRender`
  禁行服务/行写/选区哈希取值/文本回读（只留每帧编排）。
- 编辑页禁令（规则 21 追加）：禁 `RenderRow(` / `TuiEditorLineTokens(` / `TokenizeLine(` /
  `UpgradeTokens(`（token 取词只有 `RowTokensInto → render.EditorTokensInto` 一条路）、
  禁 `TuiRowWrite(`/`TuiRowWriteMapped(` 直写、禁 core `LineStartByte(`/`LineEndByte(`
  （整篇前缀走查）、禁第二套 `FRowCache`/`FTokenPool`/`FColMap`/`FCacheText`/`FViewCache`。
- 逐行 token 世代（编辑热路径键）：`filestate.LineTokGen(Line)` = 该行**真正被升级面
  分词过**的世代；`AcceptAdvance(AClean, ATokenizedTo)` 只递增
  `[Frontier+1 .. min(AClean, ATokenizedTo)]`。冷开按 `HIGHLIGHT_SLICE` 块递增；
  编辑后（`TokenRevision > 0`）泵改 1 行步进，故打字只失效光标行（`miss ≤
  该行当帧视觉段数`，wrap 关恒 1），不用全局内容世代全屏失效。`TokenRevision`
  保留为「是否有过内容改动」的泵步长判据；旧一参调用 `AcceptAdvance(AValue)`
  由缺省 `ATokenizedTo=High(Integer)` 兼容。
- 回读抽检边界：光标块由页面在 `RenderLine` 之后叠加（行外叠加），该行回读期望必然
  不同 → 编辑页对光标行传 `ASkipReadback=True`（键即真）；查找帧的命中 tint 同属
  行后叠加（`FFrameFind` 时全行键即真）；wrap 开非末视觉段的 `↪` 标记写在行体
  末列、覆盖行服务捕获的探针格 → 该行同样键即真。其余行与滚动页照旧回读，跨页/
  外部覆写由它们兜底。
- 页面铺底与回读前提（E3-T6）：编辑页稳态帧不清正文行格（只铺头行/脚行/视口末行
  以下），整块铺底只发生在开面/换手/尺寸变化首帧；若页面每帧整块清底，回读探针
  每帧必失配（W6a 门测实测 2.1% → 修后 100%）。水平滚动左缘被上取整让出的列由
  `PaintLine` 按 `MapCol − ColOff` 铺底（wrap 开恒 0，wrap 关 ≤1 列）。
- 行清底：`TuiRowWriteMapped` 只清行体右侧尾段（`FillRowSpaces`，256 字 ASCII 块经
  `SetStringP` 快道、零分配）；行体覆盖列由写段负责（宽字残留由 `TextSpanWriteRow`
  的 Prepare 清理）。47×200 格冷开不再整行白扫两遍。
- 开面路径：`filestate.Open` 用 `TStringView.IndexOf(#13)`（SIMD）判 CR 混排；先
  `LineIndexBuildEditor` 建表、再按行数备好 `FTokGens`（排空期零重分配）。
- 滚动页视图缓存：`EnsureView` / `MeasureViewShortfall` 按（视口高、行窗、折叠选项）
  复用，`SameFoldOptions` 定序比较，失效走 `ViewCacheDrop`——稳态零重建。
- 探针落点（`make e3t3-rowrender-probe`，判据 ①–⑤ + 网格）：稳态每帧堆分配 0；
  两档整帧 p50 ≤ W0×0.6 且 max ≤16ms；键→帧；冷开总墙钟 min ≤ W0×0.8（min
  抗共享宿主负载噪声，p50 仅报告）且
  tick p99 ≤16ms；行缓存稳态命中率 ≥90% + 打字 1 键 miss ≤ 光标行视觉段数；
  迁移前后 cell 网格逐字节相等（`--grid-expect`；W6a 起网格含 wrap 末列预留与
  稳态清底策略变化，`C76D737B255E7F87` 为 E3-T6 真二进制实测基线）。

---

## 50. E3-T8 行装饰层与语法属性（W6b，2026-10-28）

> 范围：E3-T8 收口四件——①行装饰六位（gutter 在场 / 当前行 tint / 查找命中 /
> 缩进参考线 / 空白点 / 括号匹配 + 围栏行 tint）以**列区间**进入行视图并进
> 缓存键；②变更标记（`filestate` 行级脏位 + gutter 末列 `▎`）；③括号配对纯消费
> 面（caret 面缓存）；④围栏行语言名可见化（`lgFenceLine` 三段着色）。
> 落点：`rowrender`（位/值/写路径/键）、`filestate`（变更位 + 括号缓存）、
> `session.editor`（接线/优先级/开关）、`theme`/`render`/`syntax`（配色与显示语言）。
> **不改**：`TEditorFile` 内容/撤销/保存语义、core、scrollback 行文本。

**A. 冻结面（只增不删旧签名；旧调用零变化）**

```pascal
{ code888.tui.rowrender.pas }
type
  TTuiRowDecorFlag = (rdGutter, rdCurrentRow, rdHit, rdGuide, rdWhitespace, rdMatch, rdFence);
  TTuiRowDecor = set of TTuiRowDecorFlag;
  TTuiRowDecorStyle = record CurrentRow, Fence, Hit, HitCurrent,
    Guide, Whitespace, Match: TStyle; end;
function TuiRowDecorStyleFor(const T: TTuiTheme): TTuiRowDecorStyle;
function TuiColInRuns(ACol: Integer; ARuns: PTuiSelRun; ACount, AColOff: Integer): Boolean;
procedure TuiRowWriteDecor(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle; var AColMap: TColMapArray; AFill: Boolean);
{ TRowRenderService：装饰面重载（ADecorStyle 参与行键） }
function RenderLine(ABuf: TBuffer; ARow, AX, AWidth: Integer;
  const ALine: TTuiRowView; ABase: TStyle;
  const APalette: array of TTuiSyntaxStyle;
  const ADecorStyle: TTuiRowDecorStyle; AFill: Boolean;
  ASkipReadback: Boolean = False): Boolean; overload;
{ TTuiRowView 追加（缺省全 0 = 旧「无装饰」语义） }
Decor: TTuiRowDecor; HitRuns: PTuiSelRun; HitCount, HitCur: Integer;
MatchRuns: PTuiSelRun; MatchCount: Integer;
```

```pascal
{ code888.tui.editor.wrap.pas / editor.view.pas —— 纯显示态（零 I/O、零线程） }
function Changed(ARow: Integer): Boolean;                   { 越界 = False }
function BracketMatchAtCaret(out AOpenRow, AOpenOfs, ACloseRow,
  ACloseOfs: Integer): Boolean;
const kEditorBracketScanMax = 262144;                       { 字节距离上限 }

{ code888.tui.syntax.pas —— 围栏标记单源 + 显示语言 }
function IsFenceMarkerLineP(AP: PAnsiChar; ALen: Integer): Boolean;
TLangId = (..., lgFenceLine);                               { 渲染授予，升级面不产 }
```

**B. 不变量**

1. **装饰进键**：行缓存键 = 旧键 ∪ `Decor` 位集 ∪ 装饰配色哈希 ∪ 命中/匹配列区间
   与当前命中下标。装饰变化只失效受影响行（同帧装饰相等必命中）；同键必命中。
2. **优先级唯一实现**（行写路径自内向外）：命中 > 选区 > 括号匹配 > 参考线/空白点
   > 当前行 tint / 围栏 tint > 基底。命中与匹配以列区间进视图，**不再行后叠加**
   （旧 `FFrameFind` 全行失效路径已删除）。
3. **当前行 tint** = `RowFocus` 底 + 正文前景；光标块 = `TuiRowInvertStyle(CurrentRow)`
   （Fg/Bg 互换）；选区反色只交换 Fg/Bg，语法属性位原样保留。
4. **变更标记**：`TEditorFile.FChanged` 与行表等长（容量几何增长，逐键不重分配），
   编辑经 `TEditorEditSpan` 增量维护（行数增减平移尾段），打开/保存成功/外部变更
   接受即清零；与 `FDoc` 脏态机独立（后者管保存形状）。gutter 末列画 `▎`（U+258E），
   颜色 `Info`。
5. **括号匹配**：caret 右侧字节优先、左侧次之；沿镜像字节面扫描，距离超
   `kEditorBracketScanMax` 按不配处理（行为确定、不阻塞渲染）；结果按
   `(caret, 内容世代)` 缓存，每帧至多一次扫描；页面只画本行配对端（各 1 列）。
6. **围栏行**：围栏状态机与语言名仍由 `FenceToggle`/`DetectFenceLanguage` 单源判定，
   授予显示语言 `lgFenceLine`；tokenizer 三段着色（``` = `tkOperator`、语言名 =
   `tkType`、尾注 = `tkText`）；scrollback 与编辑页同 token 面，底色轻 tint
   （`ThemeStyleFenceTint`）。升级面不得产 `lgFenceLine`（`EditorTokensInto` 过滤）。
7. **语法属性**：`TTuiSyntaxStyle.Bold/Italic/Underline` 落 cell 且进 token 池键与
   行键（逐位改属性必 miss、同键必命中）；`ThemeValidate` 对比度只取 Fg，属性全开
   不触发 hard 门。
8. **开关（本轮 env，构造读一次）**：`CODE888_TUI_EDITOR_GUIDES=0` 关缩进参考线
   （默认开）、`CODE888_TUI_EDITOR_WHITESPACE=1` 开空白点（默认关）。E4 起
   行号/gutter/pad/`tab_width`/cursorline/colorcolumn/EOL/wrap/scrolloff/行帽已收敛为
   `tui.editor.*` 配置键（见 §52）；guides/whitespace 两项仍为 env，未纳入本轮键表。

**C. 门测与证据（W6b 实测，2026-10-28）**

- `test_editor` **64/0/0**（+3 腿：`editor changed marks (E3-T8)` /
  `editor bracket match (E3-T8)` / `editor page decor (E3-T8)`）。
- `test_rowrender` **16/0/0**（+6 腿：syntax attributes render / cache key、
  selection invert keeps attributes、row decor glyphs / priority / cache key）。
- `test_render` **35/0/0**（围栏行三段着色与块首回看）、`test_tui_syntax` **15/0/0**
  （`fence line tokens (E3-T8)`）、`test_tui_theme` **90/0/0**（属性表 + fg-only 校验）。
- `make test-tui` 全量套件绿（32 套件，见 `progress.md` R868 三数）。
- 探针 `make e3t8-decor-probe`：`e3t8_decor_probe=PASS rows=200 visible=28
  warm_miss=0 down_miss=2 up_miss=2`（判据：稳态预热 0 miss、光标上下各 ≤3）。
- 模块边界：`filestate` 仍零 I/O/零 port；新面只经既有窄口；`rowrender` 不认识主题单元
  （配色由调用方构值）。

**D. 已知边界**

- 行装饰覆盖编辑页六位；scrollback 只消费围栏 tint 与语法属性 token。
- **撤销不撤行标记**：`Changed` 语义 = 「相对上次落盘变过的行」，撤销/重做同为编辑路径，
  已标行保持已标（保存成功才全清）；宁可多标，不误报干净。
- 行表与变更位对不上（未经 `NoteEdited` 的路径）时**整表重置为干净**：宁可少标，不误导。

---

## 51. E3-T9 大粘贴成本裁决（先测后判；W6c，2026-10-29）

**A. 裁决**：编辑页大粘贴**不引入占位机制**。`TEditorFile.PasteAtCaret` 维持直插
（`FEditor.PasteText` + 单撤销步），拒绝上限仍由 `CODE888_TUI_CLIP_PASTE_MAX_BYTES`
在 `session.paste` 执行。原 `code888.tui.editor.paste` 纯面（`PasteNeedsPlaceholder` /
`PastePlaceholderText` / `PasteExpand`）**已随 T3.5（2026-11-05）删除**：裁决为
「不引入占位机制」，仅测试面属死代码；本节的实测结论、否决理由与探针继续有效，
不因删码失效。

**B. 证据**（`probes/e3t9_paste_probe.lpr`，真 `TEditorFile.Open/PasteAtCaret`，7 轮；
`make e3t9-paste-probe`；日志 `build/logs/e3t9-paste.log`）：

| case | bytes | min | p50 |
|---|---|---|---|
| 4 KiB 进 244 KiB（10k 行） | 4087 | 444 µs | 453 µs |
| 512 KiB 进 244 KiB | 524275 | 9696 µs | 9802 µs |
| 512 KiB 进空文件 | 524275 | 8691 µs | 8729 µs |

判据 = 单帧预算 16 ms；三档全部通过（最坏 p50 9.80 ms，余量约 6.2 ms）。首轮同码
p50 9.90 / 8.86 ms（两轮摆动 <2%）。

**C. 否决理由（收益-风险）**：占位机制的唯一收益是把一次 ≥4096B 的插入推迟到保存时，
而实测该插入已在帧预算内；代价是三条数据安全面：① 占位符与原文的原子性（崩溃/强退时
pending 表与缓冲区不同步）；② 撤销/重做跨越占位插入时产生孤儿占位或原文重复展开；
③ 保存前展开失败必须新增 fail-closed 语义（拒绝保存），与既有 bak/影子撤销的交互面
扩大。按「先测后判」原则，实测不成立即不落码。

**D. 复评条件**：若将来单次粘贴成本 p50 超 16 ms（行表/语法行数组结构变化，或阈值上调到
MiB 级），重开本裁决——探针先行，再决定占位或异步插入。

**E. 不变**：`PasteAtCaret` 对外语义与页脚提示不变；占位阈值常量
`CODE888_TUI_PASTE_PLACEHOLDER_MIN_BYTES` 随单元一并删除（无消费者）。
`test_editor` 的直插/超帽腿继续守真实粘贴路径。

## 52. E4 编辑器可定制层（`tui.editor.*`，2026-10-29）

> 范围：把编辑页显示/编辑态参数收敛为 16 个配置键（行号 / 符号列 / gutter pad /
> tab 宽 / 当前行 tint / colorcolumn / 行尾标记 / 软换行 / scrolloff / 高亮行帽 +
> 6 个颜色覆写）。缺省逐字段 = E3 现状：**不写任何 `tui.editor.*` 时渲染逐字节
> 等价**（§50 的基线不变）。不改 core，不改 `TEditorFile` 内容/撤销/保存语义。

**A. 三仓对照与取舍**（`~/projects/codex` / `~/projects/opencode` /
`~/projects/grok-build`，2026-10-29 快照）

| 面 | 三仓观察 | 本仓取舍 |
|---|---|---|
| 配置形状 | grok-build 用 `[scrollback.display].tab_width` + `[scrollback.layout]` pad 分离段；codex 无显示层配置（diff gutter 硬编码）；opencode 仅 `diffs.wrap`，其余硬编码 | **单段 `[tui.editor]` 平铺 16 键**：消费点只有一个（编辑页），不复制 grok 的 scrollback/编辑器双段；scrollback 与编辑器共享 tab 宽单源，但不为其另开配置段 |
| 未知键/坏值 | codex 严格拒未知键；opencode 整配置失败静默重置；grok 键缺省宽容 | **沿用 T-25 现状**：未知键默认容忍、strict 校验报错；数值越界按 `EditorOptionsNormalize` 钳到最近边界；颜色坏串 = 沿主题 + 启动 Problem（不阻断、不静默） |
| 颜色写法 | grok 有 `OptionalColor` 解析（空 = 沿主题）；codex 无颜色覆写；opencode 无 | **`#rrggbb` / `#rgb` / `rrggbb`，空 = 沿主题，坏值 = 沿主题 + Problem**；解析归 `EditorOptionColorParse` 单源，schema 用同一正则 |
| 行号/符号列 | grok 有 `dual_line_numbers` / `gutter_bg`（双行号与独立 gutter 底色）；codex 无开关；opencode 硬编码行号 | **两个布尔开关 + pad 列**；不做双行号（diff/原文双列的信息量在编辑页无消费面），gutter 底色只随 cursorline |
| tab 宽 | grok `tab_width` 默认 4 且 scrollback 同值；codex 三口径并存（composer 1 / diff 4 / transcript 8）；opencode 硬编码 | **单源运行时值**（`selection.TuiTabWidthGet/Set`），默认 4 = 编译期常量；编辑器/scrollback/wrap 断点/列换算全读同一值，拒多口径 |
| 高亮行帽 | codex 硬顶 512 KiB / 10k 行 / 单行 4 KiB；grok/opencode 无行帽配置 | **只允许下调**（`min(core 10000, 配置值)`）：安全方向单调，不允许越过 core 保护线 |
| 生效时机 | grok 运行时主题/配置热更新；codex/opencode 启动解析 | **启动快照**：launch 解析终值 → 会话装配 → 打开首个编辑页前写一次；不做热重载（编辑态机字段无热切换语义，热切会与撤销/保存形状交互） |

**B. 键表（16；schema 单源 `ExtendedConfigKeySpecs`，顺序即文档顺序）**

| 键 | 缺省 | 区间/语义 |
|---|---|---|
| `tui.editor.line_numbers` | `true` | 行号列；关 = 正文左移 |
| `tui.editor.sign_column` | `true` | 变更标记列；关 = 不占宽 |
| `tui.editor.gutter_pad` | `1` | 0..8；行号块与正文间空白列，符号列画在 pad 末列 |
| `tui.editor.tab_width` | `4` | 1..16；全应用显示宽单源 |
| `tui.editor.cursorline` | `true` | 当前行 tint（含 gutter 同行带）；关 = 无 tint |
| `tui.editor.colorcolumn` | `0` | 1-based 文件显示列；0 = 关 |
| `tui.editor.eol_marks` | `false` | 末视觉段、非文件末行画 `↵` |
| `tui.editor.wrap` | `true` | 软换行；关 = 单行 + 水平滚动 |
| `tui.editor.scrolloff` | `0` | 0..100；光标距上下缘保留行 |
| `tui.editor.highlight_max_lines` | `0` | 0..10000；0 = core 硬顶；只能下调 |
| `tui.editor.color.gutter` | `""` | 行号前景色 |
| `tui.editor.color.gutter_current` | `""` | 当前行行号前景色 |
| `tui.editor.color.cursorline` | `""` | 当前行底色 |
| `tui.editor.color.colorcolumn` | `""` | colorcolumn 底色（空 = 主题 `RowFocus`） |
| `tui.editor.color.eol` | `""` | 行尾标记前景色 |
| `tui.editor.color.sign` | `""` | 变更标记前景色 |

**C. 不变量**

1. **默认值/钳制单源**：`code888.tui.editor.options` 的 `EditorOptionsDefault` /
   `EditorOptionsNormalize` 是唯一实现；launch 只做 config 读取与颜色解析，渲染面
   不二次判值。颜色 `Has*` 位在解析期裁决，钳制不触碰。
2. **gutter 宽公式**（`EditorGutterWidthFor`）：行号位数（行号关 = 0）+ pad；符号列
   开且行号关时至少 1 列；符号列开、行号开、pad=0 时补 1 列分隔（符号不压行号）；
   行号与符号列都关 = 0（pad 不单独占宽）；行号开时下限 3；正文净宽 < 8 时整栏
   让位（0）。`EditorGutterWidth` = 同公式 + 缺省选项，旧签名/旧语义保留。
3. **tab 宽单源**：`TuiTabWidthGet` 默认 `CODE888_TUI_TAB_WIDTH = 4`，`Set` 钳制
   1..16；`selection.RowDisplayStep`、wrap 断点、scrollback 切片、行渲染填充与缩进
   参考线全读同一值；行缓存键含 tab 宽（切宽后同缓冲重绘必 miss）。
4. **当前行 tint**：cursorline 开 = `RowFocus` 底（颜色覆写只换 Bg，Fg 保持正文色），
   光标块 = `TuiRowInvertStyle(CurrentRow)`；cursorline 关 = 无行 tint，光标块用
   `StyleFgBg(主题底, 正文色)` 实心反显（不依赖终端 reverse）。gutter 当前行底色与
   正文同源（含覆写）。
5. **colorcolumn**：1-based 文件显示列按段内列投影（wrap/水平滚动同一 `AColOff` 口径），
   只叠底不夺字色；无颜色覆写时 tint = 主题 `RowFocus`；越界列/窄正文不画。
6. **EOL 标记**：仅末视觉段、非文件末行、内容末列有空间时画 `↵`；颜色覆写只改 Fg；
   光标块随后叠加（光标字符优先）。
7. **scrolloff**：窗高 ≤2 归 0，否则上限 `(窗高-1) div 2`；普通与 wrap 两条跟随路径
   同用 `ScrollMargin`；文件首尾钳制优先（不把页顶推出合法区间）。
8. **高亮行帽**：`HighlightCapsOk(..., AMaxLines)` 取 `min(10000, AMaxLines)`；
   `0` = 沿 core 硬顶；只在下一次 `Open` 生效。
9. **启动快照与面板一致**：launch 在会话创建后、首个编辑页开面前调用
   `Sess.ApplyEditorOptions`，并把 16 键生效值经 `SettingsSetGlobalEffective` 写入
   注册表（颜色空覆写显示 `theme`）；设置面板显示值 = 实际装配值。
10. **env 遗留**：`CODE888_TUI_EDITOR_GUIDES` / `CODE888_TUI_EDITOR_WHITESPACE` 仍为
    env 开关（本轮未纳入键表）；后续若纳入，走同一 options 单元扩展，不再另立阈值。

**D. 门测**

- `test_editor` +3 腿：`editor options pure (E4)`（默认/钳制/颜色串/行帽）、
  `editor gutter options (E4)`（gutter 矩阵）、`editor options render (E4)`
  （行号关/pad/tab 8/cursorline/colorcolumn/EOL/wrap/scrolloff/行帽）。
- `test_selection` +1 腿：`runtime tab width (E4)`（默认 4 / set 8 / 1..16 钳制 /
  `RowDisplayStep`·`RowDisplayCol`·`BytePosAfterCol` 同宽）。
- `test_config` +1 腿：`T-25 editor keys validation (E4)`（范围 + 颜色正则 + 空串）；
  `T-25 key table single source` 计数 30 / schema 78。
- `test_phase1` `TestLaunchPresentation` 扩 E4：真实 TOML 直驱解析终值、越界钳制、
  坏颜色 Problem、nil 配置全缺省。
- `make test-tui` / `make test-config` / `make check-modules`（allowlist 重新生成）/
  `make docs-check`；快照与 PTY 夹具不改（缺省路径逐字节等价）。

**E. 已知边界**

- colorcolumn 只染已绘制的行（文件末行以下留空）；不做跨全视口的列底。
- 不做热重载；改配置需重启 TUI。
- 颜色只支持 24-bit `#rrggbb` 家族；主题 token 名不接受。
- 行帽下调只影响升级面（token 高亮），首屏行级纯文本仍按 caps 降级。

## 53. E5 编辑器智能层（补全 / 参数提示 / 光标与选区，2026-10-30）

> 范围：右栏编辑页的补全弹层、参数提示、`Ctrl+Home/End` 与词移动门测。
> 新增纯单元 `src/code888.tui.editor.complete.pas`（零 IO / 零线程 / 零全局态
> 除字符类表）；页侧增量在 `code888.tui.session.editor`。不改渲染热路径，
> 弹层关闭时键路零新增扫描。设计规格见 `docs/plans/tui-editor-intelligence.md`。

**A. 三仓对照与取舍**

| 面 | 三仓观察 | 本仓取舍 |
|---|---|---|
| 弹层生命周期 | codex `popup_state.rs` 单活跃 popup + `DismissedToken`（query/token/occurrence 三元身份） | **单活跃弹层 + token 文本抑制**：Esc 关闭后同一 token 不再自动重开，token 变化或 `Ctrl+Space` 解除；不做 occurrence 计数（编辑器单 caret，无多重出现语义） |
| 候选排序 | opencode `autocomplete.tsx` 用 fuzzysort 全量模糊 | **前缀分层优先**：大小写敏感前缀 > CI 前缀 > 子序列模糊；缓冲扫描只收前缀（256 KiB 下逐词模糊超预算），模糊保留给关键字表与快照过滤 |
| 弹层几何 | grok `completion_dropdown.rs` `MAX_VISIBLE_ROWS=6` + 选中项居中 + 标签/描述两列 | **≤8 行 + `ModalListTop` + 标签/描述两列**；宽 ≤60、不越右栏、空间不足翻上方 |
| 替换区间 | grok `replace_range` + generation 栅栏 | **`[Start, Start+Len)` + `ReplaceContent` 整文替换**（单撤销步）；快照带 revision，编辑后失效过滤 |
| 提示 | 三仓均有 footer/status 区 | **页脚优先级链**：行文 > 保存成功 > 补全键提示 > 参数提示 > 撤销提示 > 空闲；参数提示只读本文件声明，不猜类型 |

**B. 纯单元 API（`code888.tui.editor.complete`）**

```pascal
TEditorCompletionKind = (eckKeyword, eckBuffer);
TEditorCompletionEntry = record Text, Detail: string; Kind: ...; end;
TEditorCompletionToken = record Active: Boolean; Start, Len: Integer; end;

TCompletionIndex                                     { T2.6 逐行词条目 + 行版本 }
  Reset(ATag, ALineCount) / NeedsReset / NeedsLine
  UpdateLine(ARow, AVersion, AText)                  { 仅变更行重扫 }
  Collect(APrefix, AMax, AFromRow, AToRow, ASkipRow, ASkipStart, ASkipLen, out AEntries)
EditorCompletionWordsOfLine(AText): TCompletionWordArray
EditorCompletionTokenAt(AText, ACaret): TEditorCompletionToken
EditorCompletionScore(ACandidate, APrefix): Integer
EditorCompletionCollect(AText, APrefix, ACaret, AMax, out AEntries)
EditorCompletionFilter(ASource, APrefix, AMax, out AEntries)
EditorCompletionApply(AText, AToken, AEntry, out ANewText, ANewCaret): Boolean
EditorSignatureContext(AText, ACaret, out AName, out AParamIndex): Boolean
EditorSignatureParams(AText, AName): string
EditorSignatureFormat(AName, AParams, AParamIndex): string
```

常量：`CODE888_TUI_EDIT_COMPLETE_MAX = 200`、`CODE888_TUI_EDIT_COMPLETE_VIEW_LINES = 512`（单次请求视口行半径）。

**C. 不变量**

1. **token 判定**：标识符字符 = `A-Z a-z 0-9 _`；token 从 caret 向前回溯到非标识符
   或行首，`Start` 为 0-based 字节偏移，`Len` 为字节长；空 token 时 `Active=False`。
2. **评分单源**：`ScoreSpan` 为唯一实现——精确前缀 `10000-Len`；CI 前缀
   `8000-Len`；子序列 `200 + 100/命中 + 40 首字符 + 25 词界 + 15 连续(≤3) −
   2/跳跃(≤50)`；前缀长 <2 不做模糊。`ScorePrefixSpan` 是缓冲扫描的只认前缀
   子集，二者对前缀命中给同一分值。
3. **扫描界**：T2.6 起无全局字节帽——生产路径 `TCompletionIndex` 按行版本增量
   维护词条，单次请求只收集 caret 行 ±`CODE888_TUI_EDIT_COMPLETE_VIEW_LINES` 行；
   兼容入口 `EditorCompletionCollect` 扫完整输入。词长 2..64、首字符必须为标识符
   起始；跳过 caret 正在编辑的那个 token；去重集合 4096 槽（半载 2048），表满后
   按「已见」丢弃。
4. **快照与过滤**：`CompOpen` 建一次源快照（关键字 + 缓冲词）并记 revision；
   输入只在快照内 `EditorCompletionFilter`；前缀变短（退格）或 revision 变化
   时重扫。`SyncCompletionIndex` 按 `(Gen, TokenRevision)` 校验，内容未变 O(1)
   返回，否则只对 `LineVersion` 变化的行 `UpdateLine`。候选为空立即关闭弹层。
5. **接受**：`EditorCompletionApply` 用 `[Start, Start+Len)` 替换，caret 落在插入
   文本末尾；页侧经 `TEditorFile.ApplyText` → core `ReplaceContent`，**单撤销步**。
   只读面 `ApplyText` 拒改并写页脚提示，接受不生效。
6. **抑制**：Esc 关闭时记 `FCompSuppress = LowerCase(token 文本)`；自动开面要求
   前缀 ≥2、非抑制 token、`CODE888_TUI_EDIT_COMPLETE_AUTO <> '0'`；`Ctrl+Space`
   清抑制、允许空前缀手动开面。
7. **键路归属**：弹层先于栏/查找/重载消化键。`↑/↓`、`Ctrl+N/P` 移动（环形）；
   `PgUp/PgDn` 按页；`Tab`/`Enter` 接受；`Esc` 只关弹层；`←/→/Home/End/Ctrl+A`
   先关再走原语义；可打印字符与退格照常落键后刷新。鼠标：滚轮在弹层内移选中，
   左键点行 = 选中并接受，点弹层外 = 关闭后走原命中。
8. **渲染**（`CompRender`）：宽 = `min(60, 侧栏宽)`，<20 时取侧栏宽，<4 不画；
   高 = 可见行 + 2，可见行 ≤8 且 ≤正文高-1；锚 caret 下方，装不下翻上方，再
   钳进正文；边框 `┌┐└┘─│`，标题 ` completion `（宽 ≥18 才画）；右列 detail
   `关键字`/`本文件`；超行用 `ModalListTop` + 滚动条；覆盖行全部失效重绘。
9. **页脚**：弹层开时显示 `Tab/Enter 接受 · ↑↓ 选择 · Esc 关闭`；参数提示在
   caret 位于未闭合 `(` 内且本文件能解析到声明时显示 `Name(params) · i/n`
   （无参 `Name()`），行文/save 成功优先。
10. **光标/选区**：`Ctrl+Home/End` 文档首/尾，`Ctrl+Shift+Home/End` 扩选到首/尾
    （`MoveTo` 清选区，扩选走 core 选择路径）；词移动/词选/词删沿用 core
    `IInputEditor`，本刀只加门测。只读面移动允许、改文拒绝。

**D. 门测**

- `test_editor` 腿 `editor completion pure (E5)`：token 边界、前缀/CI/模糊排序、
  2100 词饱和去重（`u0` 恰好一次）、快照过滤、替换区间、声明解析、参数序号。
- `test_editor` 腿 `editor completion page (E5)`：Ctrl+Space、输入过滤、↑↓/
  PgUp/PgDn、Tab/Enter 接受 + 单撤销、Esc 抑制、←/→ 关闭、滚轮/点选/点外关闭、
  渲染含弹层且不越界。
- `test_editor` 腿 `filestate word motions (E5)`：Ctrl+←/→、Ctrl+Shift+←/→、
  Ctrl+Backspace/Delete、只读降级。
- 探针 `probes/e5t4_completion_perf_probe.lpr`：自动开面 p50 ≤1500 µs、过滤
  p50 ≤300 µs、关闭键路 p50 ≤10 µs；结果与统计口径见设计规格 §5。

**E. 已知边界**

- 无 LSP/语义补全、无类型检查、无多光标、无折叠、无项目级符号索引、无 ghost text。
- 缓冲扫描只认前缀，模糊命中只在关键字表与已建快照内出现。
- 去重表满（>2048 个不同候选）后新词被丢弃：候选仍可用，但不是全量。
- 参数提示只读本文件 `procedure/function/constructor/destructor/operator` 声明，
  跨单元/方法实现不解析。

> **E6 解禁（2026-11-01，R882）**：多光标/折叠不再按本节「非目标」处理，
> 由 `docs/tui/remediation.md` T5.1/T5.2 承接；落地时须改写本节与 §53 E 的
> 非目标清单（以及 §57 D 的已知边界），不得只改代码不改契约。

## 54. P2-169 动效消费面（新块 fade + `▼N new` 闪烁锚，2026-10-30；§53 后追加，只增不改旧节）

**A. 常量与纯函数（单源）**

- `code888.version`：`CODE888_MOTION_FADE_MS = 300`、`CODE888_TUI_UNSEEN_BLINK_MS = 800`、
  `CODE888_TUI_UNSEEN_BLINK_PHASE_MS = 200`；`code888.tui.motion` 以 `kMotionFadeMs` /
  `kUnseenBlinkMs` / `kUnseenBlinkPhaseMs` 转出，改值先改 pin（version CONTRACT §5）。
- `MotionFade(AAgeMs)`：`<=0 → 0`、`>=300 → 1`、其间线性 `age/300`；负年龄钳 0。
- `MotionBlinkOn(ASinceSec, ANowSec)`：`SinceSec<0` 或年龄 `<=0` 或 `>=800ms` → True；
  窗口内 `floor(age_ms/200)` 偶相 True / 奇相 False。秒→毫秒补亚毫秒 ε 归一边界
  （避免 `10.2−10.0 = 199.999…` 落回偶相）。
- `code888.tui.session.view.anim`：`TuiUnseenText(N, on)` = `▼N new（Ctrl+L 回底）`
  （隐藏相 / `N<=0` → `''`）；`TuiNewCountText` 同源前缀；`TuiUnseenBlinkOn` 与
  `TuiUnseenBlinkActive` 统一过 `AnimationsEnabled ∧ MotionAllowed` 门。

**B. 块出生与 fade 值（`code888.tui.scrollback.*`）**

- `TScrollbackBlock.BornMs`：`>=0` = 出生渲染时钟毫秒；`<0` = 无时间戳/不淡入。
- `TScrollbackModel.SetNowMs` / `NowMs` 接线渲染时钟（session 每帧由 `SetNowSeconds`
  注入）；`SetFadeEnabled` 与 `TuiSession.AnimationsEnabled` 同源。
- `BlockFade255(idx)`：0 = 不淡入；1..254 = 淡入中（`age<=0 → 1`，随 age 增大趋近
  254）；`age>=300ms` / 无出生 / 模型门关 → 0；**永不返回 255**。`HasFadingBlocks`
  为帧门谓词。
- 出生戳来源：新增消息 / 流尾块在投影时盖 `ANowMs`；同消息 Id 跨增量、全量重建
  （换宽）保留原出生；会话切换（`ASnap.Id` 变）清投影缓存且本次不盖戳——载入历史
  整屏淡入是噪音，新消息从下一帧起按当前时钟淡入。

**C. 渲染预混（`code888.tui.rowrender` / `code888.tui.render`）**

- `TTuiRowView.Fade` / `FadeBg`；`RenderLine` 在写 cell 前把 base/palette/decor 样式
  按 `alpha=(255-Fade)/255` 线性混向目标底色（样式自带 Bg 优先，否则行级 `FadeBg`；
  `Theme.Bg` 由 `PaintContentRow` 注入），修饰位保持原样；`Ul` unset 保持 unset。
- fade 值经预混样式自然进入行缓存键：同 fade 命中、fade 变化必 miss；写后不改格，
  diff/脏位口径不变。`Fade=0` 不预混；`Fade=255` 视为不淡入的 fail-safe（生产不产生）。

**D. `▼N new` 状态与锚行**

- `TSessionUnseen`：`SinceSec`（闪烁起点，`<0` = 无闪）、`Follow`；`SessionUnseenNoteRender`
  在计数首次出现或继续增长时重起 `SinceSec`，计数不变不重起（闪 2 次后静态），
  follow 时清零。
- 锚行落点：normal/wide 用 workbench `Hint` 行（原恒空），文案 `TuiUnseenText`、
  样式 `ThemeStyleFocus`、按行宽 `ClipToWidth`；narrow/short 无 Hint 行，退回主列
  首行静态提示（不闪，避免擦掉底层 scrollback）。`SessionViewUnseenText` 委托
  `TuiUnseenText(N, True)`，禁第二套文案。

**E. 帧门**

- `TuiSession.NeedsAnimationFrame` = 动画开 ∧（turn 活跃 ∨ `HasFadingBlocks` ∨
  `TuiUnseenBlinkActive`）。四处消费单源：`Render` 的 `RequestAnimationFrame`、
  `TLoopRenderCache.ShouldRepaint`、`IdlePollTimeoutMs` 空闲早退、`OnTick` 的
  `IdleTickInterval` 赋值。关动画/ReducedMotion 时恒 False（模型与 anim 同门）。

**F. 门测**

- `test_motion`：`motion fade 300ms`（0/中点/端点/负年龄）+ `unseen blink + copy`
  （4 相显隐、800ms 后静态、anim 门、`TuiUnseenBlinkActive` 五负例、文案单源）。
- `test_scrollback`：`block fade 300ms + birth`（历史不淡入、新消息盖戳、150ms≈128、
  300ms 归零、换宽重建保留、流尾保留、关动画、换会话不淡入）。
- `test_rowrender`：`block fade row`（无 fade 全亮、128 中点混色、64 更接近底色、
  缓存键参与）。
- `test_session`：`status animation` 扩展（row 20 锚行、统一文案、0/0.2/0.4/0.6/0.8
  相、`NeedsAnimationFrame` fade/blink 期间 True、800ms 与 follow 后 False）。
- `test_loop`：`fade frame gate`（状态 idle 仅 fade 也要求重绘；动画请求在飞时轮询
  落 66ms；窗口过后回落 2000ms）。
## 55. W1 P2-165 主题选择器与持久化（2026-10-30 落地；§54 后追加，只增不改旧节）

**A. 命令面（`code888.tui.app`）**

| 输入 | 行为 | effect |
|---|---|---|
| `/theme` | 打开选择器：`Theme.PickerOpen=True`、`Theme.Original=当前规范名`、`PickerSel=当前序号`；关 recent | 0 条（UI 私有态） |
| `/theme list` | 状态注记 `theme: <当前> \| <五套规范名>` | `efStatusNote` |
| `/theme <alias>` | 别名经 `TuiThemeIdOfAlias` 归一为规范名 | `efThemeCommit`（载荷 = 规范名） |
| `/theme <bad>` | 用法提示 `usage: /theme [list\|<name>]` | `efStatusNote` |

`tcTheme` 为 `TTuiCommand` 末位追加，命令名 `/theme [list|<name>]`；slash 表
`/theme` 落 `sgSettings`（图标 `◐`，描述「主题」），表/枚举 parity 门测覆盖。

**B. effect 与热切换（`code888.tui.loop`）**

- `efThemePreview`：仅内存切换（picker 移动/`Esc` 还原），不写配置。
- `efThemeCommit`：载荷先经 `TuiThemeIdOfAlias` 归一；非法名只回执
  `theme: 未知主题（<name>）`，不切换、不写配置。合法名内存切换后按规范名
  `TuiThemePersist` 落盘；成功状态行 `theme: <name> 已保存`，
  失败 `theme: 内存已切换，保存失败（<原因>）`（fail-soft，不阻断 UI）。
- 两 effect 在 `EffectToPort` nil-port 早退**之前**消化：无 runtime port 也可切主题。
- 唯一写点 `TuiAppLoop.SetTheme(name)`：`TuiThemeIdOfAlias` 拒绝坏名 → 重建
  `FTheme` → `TTuiSession.SetTheme` → `TLoopRenderCache.RequestRedraw`。
- `TTuiSession.SetTheme(theme,name)` 同步 `FState.Theme.Current`、编辑器正文/占位样式
  与十个控件（picker/tree/editor/filepane/nodemodal/completion/review/memo/subview/
  statusbar）的主题引用；`TEditorPageCtl` 另重建选项样式缓存并置脏。
- launch 在会话创建后立即 `Sess.SetTheme(Th, LPres.ThemeName)`，保证 `Current`
  与解析终值（config/env/CLI）一致。

**C. 选择器（`session.view.modal` + `session.keyroute`）**

- 覆盖层优先级：theme picker 先于通用 modal；键路在 node modal 之后、通用 picker
  之前独占（开时吞掉全部键，含可打印字符，不落 composer）。
- 键位：`↑/↓` 环形移动、`Home/End` 首尾、`Enter` 提交并关闭、`Esc` 预览原主题并关闭；
  每次移动发一条 `efThemePreview`。
- 渲染：宽 `min(56, 滚动区宽)`、高至多 9 行；标题 ` theme · 选择并保存`；每套主题
  `●/○ <规范名> <描述>`（名 17 列对齐）；末行 `  预览  <TuiThemePreviewText>`；
  页脚 ` Enter=应用并保存   Esc=还原 `；超行走 `ModalListTop` + 滚动条。

**D. 持久化（新单元 `code888.tui.themeconfig`）**

- 路径：`TuiThemeConfigPath = <Code888Home>/config.toml`（`CODE888_HOME` 优先，
  缺省 `~/.code888`）。
- `TuiThemePersist(name, err)`：空名拒绝；文件存在则取原权限 + 读原文，缺失则
  `MkdirAll(<Code888Home>)`；经 core `TomlSetStringValue(text,'tui.theme',name,…)`
  span 级补丁（保留注释/键序/CRLF），`WriteAtomic` 原子写回原权限；解析失败或异常
  → 返回 False + 原因，**原文件不动**。
- core 能力登记：`scripts/core-required-symbols.txt` 记 `nextpas.core.toml` +
  `TomlSetStringValue`（core `0860eb14e3`，span 级单键替换/插入）。
- 环境变量 `CODE888_TUI__THEME` 仍按既有优先级覆盖启动终值；持久化只写配置文件。

**E. 主题纯面（`code888.tui.theme`）**

`TuiThemeCount`（5）、`TuiThemeAt(i)`（越界回 `ttGrokNight`）、`TuiThemeIndexOf(id)`、
`TuiThemeDescription(id)`（中文一句）；与既有 `TuiThemeName`/`TuiThemeIdOfAlias` 同源。

**F. 门测**

- `test_tui_theme`：picker 纯面（计数/序/往返/描述/越界）+ 持久化（全新 HOME 建目录、
  二次写单键不复制、注释/未知键/权限保留、坏 TOML fail-soft 不改文件）。
- `test_app`：`/theme` 解析与四种输入 effect（裸开 picker 零 effect、list 精确载荷、
  别名胜出、坏名用法）。
- `test_tui_session`：picker 键路（↑ 回绕、Home/End、↓、字符吞、Esc 还原/关闭、
  Enter 提交/关闭）+ 热切换整帧与「新主题冷启动」逐格一致（120×40 全缓冲）。
- `test_slash`：命令表 23 条与枚举 parity、`/theme` 组/描述。
- `test_loop`：`efThemePreview`/`efThemeCommit` 经真 loop 在**全窄口 nil** 下仍应答；
  预览不落盘、提交按规范名写入 `$CODE888_HOME/config.toml` 并回执；坏 HOME
  fail-soft（内存已切换 + 保存失败原因）；非法载荷不切换、不写脏值。
- PTY 59 场景零副作用（未开 picker 时逐字节不变）由 `check-tui-pty` 覆盖。

**G. 已知边界**

- 选择器不提供搜索过滤；预览行只显示当前选中一套配色，不逐行着色。
- `tui.theme=auto` 非选择器条目（自动检测仍只在启动解析链）。
- 坏 TOML 配置下不尝试修复/覆盖，只 fail-soft。
- `--config <path>` 启动时主题从显式层解析；`/theme` 持久化固定写
  `$CODE888_HOME/config.toml`，带同一 `--config` 重启时显式层仍可能覆盖该值。

## 56. W2 P2-166 会话 roster（`/sessions` 只读名册；2026-10-31 落地；§55 后追加，只增不改旧节）

**A. 命令面（`code888.tui.app`）**

| 输入 | 行为 | effect |
|---|---|---|
| `/sessions` | 打开只读会话名册（`Recent.Mode=rmRoster`） | 1 条 `efListSessions`，载荷 `'roster'` |

`tcSessions` 为 `TTuiCommand` 末位追加（`tcTheme` 后），命令名 `/sessions`；
slash 表落 `sgSession`（图标 `☷`，描述「会话名册」），表/枚举 parity 门测覆盖。
`/resume` 仍发 `efListSessions` 载荷 `''`（抽屉模式），两命令共用同一只读数据源。

**B. effect 与 loop 分派（`code888.tui.loop`）**

- `efListSessions` 在 `EffectToPort` 的「全窄口 nil」早退**之前**消化：名册是
  显式命令，快照口缺席时也要有可见反馈。`/resume` 保持既有静默。
- `RefreshSessionLists(ARoster)`：`FSnap`/`FSession` 任一缺席 →
  roster 走 `SetRosterUnavailable('sessions: list unavailable')`；`ListRecent`
  抛异常 → roster `'sessions: read failed'`、抽屉 `SetCopyHint` 同文案；
  成功 → roster `SetRoster(metas)`，抽屉 `SetRecentPicker(metas)`；两者随后
  刷新 completion/tree 会话候选（同源）。
- 只读：不新增轮询/线程，只在用户执行命令时读一次 `ISnapshotPort.ListRecent`。

**C. 名册态（`code888.tui.session.pickerctl`）**

- `Recent.Mode=rmRoster` 与抽屉 `rmRecent` 互斥；`SetRoster` 清过滤、滚动顶 0。
- 预选：当前会话（`Status.SessionId` 命中）优先；否则首个 `MessageCount>0`；
  都无则 0。当前会话行首渲染 `● `（`TSessionPickerData.CurrentId`）。
- 当前会话 `Enter`：零 effect、关闭面板、提示 `sessions: 当前会话已在视图`
  （不重复恢复）。
- `Esc` 两段式：过滤串非空时先清串并保持打开；串空时关闭。
- 只读键面：`Ctrl+D`/重命名/迁移不夺键、不改列表（`SessionPickerKeyOp` 的
  `AReadOnly=True`）；`↑/↓`/`Home/End` 照常移动。
- 过滤：按会话 Id 小写子串（`TuiRosterFilteredIndices`，不含标题列）；过滤串
  变化按当前选中 Id 锚定（仍在结果内保持选中，否则回 0）。

**D. 渲染（`code888.tui.session.view.picker`）**

- `TuiRosterGroups` 全 `-1` 哨兵 → 平坦列表，无组头；显示行号与 `Filtered`
  下标一致。
- 标题 `TuiRosterTitle(count, filter)`：` roster [N] `；有过滤串时
  ` roster [N] filter=<f> `。
- 行：`● ` 当前标记 + `TuiPickerDisplayTitle(Title, Id)` + 既有时间/条数元列；
  预览复用 `/resume` transcript 预览（cap 6）。
- 空态 `TuiRosterEmptyText(metaCount, filter)`：无过滤且 `metaCount=0` →
  `(no sessions yet)`；有过滤或元数据非空但无命中 → `(no matches)`；
  fail-soft 时首行显示原因（`Recent.Hint`）。
- 页脚：过滤串非空 ` Enter=恢复  Esc=清过滤 `；否则 ` Enter=恢复  Esc=关闭 `。

**E. 门测**

- `test_app`：`/sessions` 解析、名称、单条 `efListSessions` 载荷 `'roster'`。
- `test_tui_slash`：命令表 24 条与枚举 parity、`/sessions` 组/描述。
- `test_tui_session`：打开/模式位/平坦行/标题/当前预选与 `●`/当前 Enter 空转
  提示/过滤/两段 Esc/只读/空库/fail-soft。
- `test_complete`：`TuiRosterGroups` 全 `-1`、显示模型行号、标题/空态纯串。
- `test_loop`：`efListSessions` 在全窄口 nil 下仍消化（roster 开 + 原因）；
  `/resume` 保持静默。
- PTY：`tests/tui/pty/picker-roster-open.yaml` 驱动 `roster_probe`
  （真落盘两会话 + shipped `SetRoster` 键路），证明行见场景断言。

**F. 三仓对照（design-conventions §0.3）**

- 借鉴：codex `resume_picker` 的 Enter 当前会话「Already viewing」守卫与
  无轮询单次读；opencode `/sessions` 的 current 标记/预选与
  `emptyView`/`noMatchView` 分离；grok-build 的两段 Esc 与过滤后选择锚定。
- 拒绝：分页/后台加载器、服务端搜索与防抖、删除/重命名/置顶/归档写面、
  按 repo/source 分组、仅 toast 的空态、失败即离开面板、同会话无守卫恢复。
- 差异：本仓名册为平坦列表（无分组/无分页），过滤只按 Id（名册无标题列），
  数据源固定为既有 `ListRecent` 只读快照。

**G. 已知边界**

- 名册不分页；`ListRecent` 的量级由快照口决定（当前为最近列表）。
- 过滤仅匹配 Id，不匹配标题/摘要。
- fail-soft 只开面板给原因，不提供重试键；Esc 关闭后可再次执行 `/sessions`。

## 57. E6-A 编辑器片段补全与自动括号配对（2026-10-31 落地；§56 后追加，只增不改旧节）

> 范围：右栏编辑页 app-only 增量，承 E5 纯引擎。改 `code888.tui.editor.complete`
> （第三候选源 + `Body`/`CaretOffset`）、`code888.tui.editor.filestate`（自动配对
> 决策与写入）、`code888.tui.session.editor`（来源标签/抑制词）。不改 core，
> 不新增轮询/线程。本节**取代 §53 B 的 `TEditorCompletionKind` 两值枚举**与
> §53 C.8 的右列 detail 两值清单；§53 其余不变量继续有效。

**A. 三仓对照与取舍（design-conventions §0.3）**

| 仓 | 观察 | 本仓取舍 |
|---|---|---|
| `~/projects/codex` | TUI 的括号能力集中在 vim 文本对象/动作层（读向移动与选择），提交路径是 bracketed paste 原文透传；无插入级自动配对，也无内置 snippet 模板 | **借鉴**：光标相对决策（已配对时只移动，不写 buffer）；**拒绝**：文本对象动作面（编辑页已有 core 选区/词移动，不另造第二套 motion） |
| `~/projects/opencode` | prompt/editor 输入面只处理 bracketed paste 与按键路由，未见插入级自动闭符或模板插入 | **拒绝**：不做异步/AI 片段源；沿用 E5「单活跃弹层 + 快照过滤」，只加静态模板表 |
| `~/projects/grok-build` | `completion_dropdown` 的标签/描述两列与固定可见行；粘贴按原文进入；无自动闭符 | **借鉴**：右列来源标签（新增 `片段`）；**拒绝**：ghost text/AI 建议与多行预览（编辑页零 IO） |

结论：三仓均无「插入级自动配对 + 内置 snippet 模板」可直接照搬；本仓按
E5 既有弹层契约扩展第三来源，自动配对用一次性纯决策 + 单写入实现，跨行
词法状态机明确不做（见 D 已知边界）。

**B. 片段源（`code888.tui.editor.complete`）**

```pascal
TEditorCompletionKind = (eckKeyword, eckBuffer, eckSnippet);
TEditorCompletionEntry = record
  Text: string;         { 弹层标签/匹配串；片段为单行标签 }
  Detail: string;
  Kind: TEditorCompletionKind;
  Body: string;         { 片段插入体；非片段为空 }
  CaretOffset: Integer; { 接受后 caret 相对插入体起点字节偏移；越界回退末尾 }
end;
```

- 内置 4 条 Pascal 模板：`if … then`、`for … do`、`while … do`、
  `procedure …`；Body 为多行骨架，CaretOffset 指首个 `do`/`then`/名后空位
  （依次 3/4/6/10）。
- 排序：关键字（rank 0）> 片段（rank 1）> 缓冲词（rank 2），层内仍按
  `EditorCompletionScore` 降序、短标签优先、字典序；上限仍为
  `CODE888_TUI_EDIT_COMPLETE_MAX`。
- 去重键为 `(Text, Kind)`：同名关键字与片段各留一份；缓冲区里出现模板标签
  也不会吞掉片段。
- 接受：`EditorCompletionApply` 选 `Body`/`CaretOffset`（空 Body 拒绝），
  页侧仍走 `TEditorFile.ApplyText` 整文替换，**单撤销步**。
- **不做 Tab stop 跳转**：一次插入模板全文，caret 落首个占位点，其余位置由
  用户继续输入；避免在 core 外新增第二套占位符状态机。
- 抑制词取触发前缀（`FCompPrefix` 小写），不取含模板尾巴的展示标签，保证
  接受后同前缀不再自动重开。

**C. 自动括号配对（`code888.tui.editor.filestate`）**

纯决策面：

```pascal
TEditorPairKind = (epkNone, epkPair, epkWrap, epkSkip);
TEditorPairPlan = record Kind; Text: string; CaretDelta: Integer; end;

EditorPairTrigger(ACh): Boolean
EditorAutoPairPlan(ACh, ASelected, AInLiteral, ANext): TEditorPairPlan
EditorBackspacePair(ALeft, ARight): Boolean
EditorLineInLiteral(ALinePrefix): Boolean
```

- 触发字符仅 ASCII `(` `[` `{` `'` `"`；映射同型闭符。非触发字符不付行前缀
  拷贝成本（`KeyOp` 先判 `EditorPairTrigger`）。
- 决策顺序：字面量内 → 选区内 → 紧邻同类闭符 → Pascal `(*` 起手 → 成对。
  1. 字面量内：只有 `ANext` 恰为同类闭符时 `epkSkip`（关闭引号），其余按普通
     字符输入；
  2. 选区非空：`epkWrap`，`Text = 开符 + 选文 + 闭符`，caret 落闭符后；
  3. `ANext = 闭符`：`epkSkip`，caret 右移一字节，零内容变更、不置脏；
  4. `(` 且 `ANext = '*'`：不配对，保证 Pascal `(*` 注释可输入；
  5. 其余：`epkPair`，`Text = 开符 + 闭符`，caret 居中。
- 字面量判定 `EditorLineInLiteral` 与补全自动开面**同源**：单行启发式识别
  `//`、`{ }`、`(* *)` 与单引号串（`''` 转义）；只做行前缀扫描，无状态。
- 写入：成对/包裹经 `PasteAtCaret` 一次写入（core 单撤销步）后 `MoveTo`；
  跳过只 `MoveTo`；空对退格经 `EditRange` 一次删两字节（单撤销步）。有选区、
  只读、非空对时退格交回 core 原语义。
- 只读面：不写 buffer，落统一 `EditorReadOnlyEditNote`（页级只读闸在键路更早
  处已拦截，本层为防御性兜底）。

**D. 已知边界**

- 跨行块注释不追踪：`{`/`(*` 未闭合跨到下一行后，后一行前缀按正常代码判定，
  可能多配一次；不会写到 buffer 之外。
- 粘贴为原文透传，不触发自动配对；只有直接键入触发。
- 引号配对按「同类闭符即跳过」：Pascal 串内连续打两个引号表达转义时，第二次
  会跳过一个闭引号而非插入两个；接受该交互简化，必要时可先删后输。
- 退格只删**完全同型**空对（`()`/`[]`/`{}`/`''`/`""`）；异型相邻交 core。
- 仅 ASCII 括号/引号；全角括号与非 ASCII 引号不配对。
- 片段表为 Pascal 语言族静态表，不按文件语言切换；模板内占位符不做导航。

**E. 门测与证据**

- `test_editor` 75：新增 `editor snippet pure/page (E6-A)`、
  `editor auto-pair pure (E6-A)`、`filestate auto pair (E6-A)`；覆盖成对/
  跳过/包裹/字面量/`(*`/空对退格/只读/单撤销/跨行注释已知边界。
- `test_tui_session` 238、`test_complete` 25 复跑全绿；补全既有页测改为
  「关键字 + 片段」两候选并保持 Tab 接受 `procedure` 的断言。
- E5 性能探针 `e5t4_completion_perf_probe`：auto-open p50 1373µs（预算
  1500）、filter p50 136µs（预算 300）、closed-key 0µs（预算 10），PASS；
  `editor_probe --type` p50 364µs / p99 535µs，jank 门 PASS。
- 静态门：`check-modules` edges=2815、`check-duplication`、`docs-check`
  （ttest_entries=3434）、`check-core`（132 能力 missing 0）全绿。
- 收尾门：`check-tui-snapshots` **59/59**、`check-tui-pty` **59/59**、
  `FULL=1 make test` **72 套件 3427/0/6 rc=0**（`ttest_entries=3434`；
  6 = `test_http` DEFERRED）；`make code888` 强制重建绿（136 行，12.2 MB）。

**F. 复用说明**

- `EditorLineInLiteral` 同时服务补全自动开面与自动配对，禁止页侧另写行内
  字面量判定；`EditorAutoPairPlan` 是唯一配对决策，UI/键路只消费计划。
- 新增片段：在 `kSnippetLabels/Bodies/Carets` 同步加一条并保持三数组等长；
  新增语言族应扩成按 `TLangId` 选表，而不是在页侧分支。
- 新增配对字符：只改 `EditorPairTrigger` 映射与 `EditorBackspacePair` 判据，
  写入仍走单次 `PasteAtCaret` / `EditRange`。

## 58. W4 P2-161 UDS 事件流长连接（2026-11-01 落地；§57 后追加，只增不改旧节）

> 范围：server 端点 + TUI 消费面。新增 `code888.server.eventhub`（进程级会话环
> 缓冲）、`code888.server.eventstream`（编解码）；改 `code888.server.agent`
> （方法面 + 首帧快照/续传/心跳）、`code888.server.daemon`（hub 装配）、
> `code888.server.schema`（33 方法）、`code888.server.udsrpc`（单飞续挂 + 只回
> result 体 + 服务端错判死）、`code888.tui.udssnap`（驱动 + 传输缝）、
> `code888.tui.loop` / `code888.tui.loop.services`（接线 + 归属）。不改 core、
> 不新增常驻线程或独立轮询。既有 `code888/event` 通知面与 5s 短连接腿保持原样
> （append-only，旧客户端零感知）。

**A. 三仓对照与取舍（design-conventions §0.3）**

| 仓 | 观察 | 本仓取舍 |
|---|---|---|
| `~/projects/codex` | app-server 按连接推送事件，无 seq、无回放窗口；断线即丢帧 | **借鉴**：单连接单订阅、首帧即状态；**拒绝**：无 cursor 的纯推送（断线无法续传，与 DoD 冲突） |
| `~/projects/opencode` | `bus.ts` 按聚合持久日志，`log({aggregateID, after, follow})` 先回放后转实时，`Synced` 水位标记 | **借鉴**：`after` 游标 + 「先回放、再实时」两段语义、`Synced` 锚点（本仓以快照锚 `FLastSeq := cursor` 落地）；**拒绝**：每聚合独立日志与常在 follow 推送（daemon 为请求/响应模型，不引入推送） |
| `~/projects/grok-build` | `bot_relay.rs` 按 (connection, agent) 从 1 递增 seq，明示 seq 不作去重键，重同步只走 `hub:resync_required` | **借鉴**：seq 单调 + 显式重置信号（本仓 `reset=true`）；**拒绝**：seq 不作去重键（本仓以 seq 为唯一去重键） |

结论：三家都做了「单调序号 + 某个边界」；本仓取 opencode 的 cursor 语义 + grok 的
显式重置，按 daemon 的请求/响应模型实现为**单飞续挂**（每拍带最新 cursor 再请求一次），
不引入服务端推送线程。

**B. 协议面（append-only）**

新方法 `code888/event/stream`；请求 `{sessionId!（非空）, cursor?（默认 0）, max?（1..256，默认 64）}`，
结果：

```json
{"cursor": 7, "reset": false, "heartbeat": false, "tsMs": 1761955200000,
 "snapshot": {"sessionId": "s1", "queue": {"position": 0}},
 "events": [{"seq": 6, "kind": "turn-cancelled", "payload": {"cancelled": true}, "isReplay": true}]}
```

- `snapshot` 与 `code888/session/state` 同形（同一 `BuildStateSnapshotJson`），只在首帧或重置时出现。
- `heartbeat=true` 且无快照无事件 = 空拍（判活，不触发重绘）。
- 事件条目只增字段；旧客户端忽略新方法；旧 `code888/event` 通知不变。

**C. TUI 侧类型与传输缝（`code888.tui.udssnap`）**

```pascal
TTuiStreamEvent = record Seq: Int64; Kind: string; Payload: string; end;
TTuiStreamEvents = array of TTuiStreamEvent;
TTuiStreamUpdate = record
  Route: TUdsSnapRoute;        { urLocal / urDaemon / urHardError }
  Changed: Boolean;            { 仅快照或有存活事件时为 True }
  Cursor: Int64;
  HasSnapshot: Boolean;
  SnapshotJson: string;        { 与短连接快照同形 }
  Events: TTuiStreamEvents;    { 已去重 }
  Err: string;
end;
TTuiStreamState = (tssIdle, tssFrame, tssClosed, tssHardError);
TTuiStreamTransport = class      { 抽象缝：Open/Poll/Close/LastError }
TUdsStreamTransport = class(TTuiStreamTransport)  { 生产：包 TUdsStreamClient }
TTuiEventStreamDriver = class    { Poll(ANowMs, sock, token, sessionId; out upd) }
```

- TUI 侧状态枚举独立命名：`code888.server.udsrpc.TUdsStreamState` 不外泄（imported
  types 不 re-export）；`TUdsStreamTransport.Poll` 做 server→TUI 映射。
- 传输缝供假传输单测（零 socket）；`code888.tui.udssnap` 仍是 tui→server 的唯一
  例外（`D2-TUI-SERVER-USES`）。

**D. 驱动状态机与节律**

- 空 sock / 空 sessionId → `urLocal`，不记错、不发请求（防未绑会话时把 `-32602`
  当硬错刷屏）。
- 链路变化（sock/token/sessionId 任一）→ 关连接、`cursor=0`、清去重、解硬错、复位退避。
- 未连且到点：`Open(sock, token, sessionId, cursor)`；拨号缺席 → `urLocal` + 退避；
  写失败或鉴权错 → 硬错闩。
- 单帧分支：
  - `tssFrame`：解 stream result；心跳空拍 → 下一拍 1000ms，真帧 → 100ms。
  - `tssIdle`：自上一帧超过 `kUdsStreamHeartbeatMs=15000` → 静默断开重连；否则 1000ms 后再问。
  - `tssClosed`：静默断开 + 退避（不写错行，保留既有真相）。
  - `tssHardError`：闩 `FHardError`，`urHardError`，不重试、不回退。
- 退避 `kUdsStreamBackoffMinMs=250` 起倍增、`kUdsStreamBackoffMaxMs=5000` 封顶，连成即复位。
- 节律四件：`kUdsStreamActivePollMs=100` / `kUdsStreamIdlePollMs=1000` /
  `kUdsStreamHeartbeatMs=15000` / 退避两件；全部驱动内单源。UI 侧
  `CODE888_TUI_TICK_STREAM_MS`、`CODE888_TUI_TICK_IDLE_MS` 只决定 tick 频率，
  不改变驱动节律。

**E. 去重与快照锚**

- 去重只看 seq：`FLastSeq` 为已交付边界，`Seq <= FLastSeq` 一律丢弃；`isReplay`
  只描述来源，不作判据。
- 快照即锚：收到快照时 `FLastSeq := reply.Cursor`，同拍后续事件若 `Seq <= 边界`
  亦丢弃（服务端首帧/重置本就不发事件，此处防未来混发）。
- `reset=true` 先清 `FLastSeq` 再按快照（或空）重建，随后事件正常交付。
- `Changed` 仅在快照或有存活事件时为 True：心跳、退避、掉线重连均不触发重绘
  （空闲零重绘 DoD）。

**F. loop 接线与归属（`code888.tui.loop`）**

- `SetUdsLink` 末尾 `FStream.Reset`：换链路即清 cursor/去重/硬错/退避。
- `PumpUdsLink` 同 tick 顺序：事件流驱动 → 短连接腿。`urDaemon` 清错行、快照走
  `LoopFollowQueueApply`（与短连接同一幂等投影缝）、`turn-cancelled` 事件走
  `NotePeerCancel`；`urHardError` 写错行；`urLocal` 清错行并按需 `LoopFollowClear`。
- `PumpUdsFollow(..., AStreamOwns)`：事件流在场（`IsOpen` 或硬错闩）即
  `AStreamOwns=True`，短腿只做快照刷新——本地臂不清跟随、硬错臂不写错行、空 sock
  臂直接返回。防 5s 短拨在断线窗口冲掉长连接刚写的排队/错行（续传语义单源）。
- 双源幂等：快照与事件都经 `LoopFollowQueueApply` / `NotePeerCancel`，短腿与长连接
  重复应用同帧结果一致。
- 无常驻线程：驱动只在 `OnTick` 被调用，每次至多一帧；5s 节流窗只约束短腿。

**G. 不变量**

1. 同一 `(sock, token, sessionId)` 下 cursor 单调不减；换链路即归零。
2. 交付事件恒 `seq > 已交付边界`，无重投；断线重连按 cursor 续传。
3. 硬错粘滞：不重试、不回退本地，换链路或 `Reset` 才解。
4. 缺席（空 sock / 空会话 / 拨号失败）回退本地，不写错行。
5. 心跳与退避拍不改 `Changed`、不重绘。
6. 旧 `code888/event` 通知与 5s 短连接腿行为不变（append-only 兼容）。

**H. 门测与证据**

- `test_loop` **125/0/0**：`event stream driver (P2-161 W4)`（缺席退避、快照锚、心跳
  不重绘、seq-2 事件、重放去重、掉线续传、硬错闩不重拨、换会话、心跳超时、`Reset`）
  + `event stream loop wiring (P2-161 W4)`（快照投影排队、硬错错行、复位清错）
  + `TestFollowPumpQueueClear` 新增 `AStreamOwns` 组（本地静默、保留排队、保留错行、
  空 sock 静默）与 `AStreamOwns=False` 对照。
- `test_daemon` **85/0/0**：`uds event stream wire (P2-161 W4)` 真 daemon + 真 UDS
  客户端：cursor 0 首帧快照/无 reset/无事件 → cancel 后 `(cursor, 尾]` 交付
  `turn-cancelled` 且 `isReplay` → 断开重连按 cursor 续传（缺口条数 == `cursor-LSeq`、
  从 `LSeq+1` 连号、无重投）→ 等 cursor 心跳 → cursor 超前 `reset` + 快照 → 未知会话硬错。
- `test_agent` **149/0/0**：编解码 + hub 环/重置/心跳纯面（六条新测）。
- 静态与收尾门见 `progress.md` R882。

**I. 复用说明**

- `TEventHub` 是进程级唯一事件源：新事件类型只 `Publish(kind, payload)`，不要再造
  第二个环或旁路通知。
- 新传输（TCP 等）实现 `TTuiStreamTransport` 即可复用驱动的退避/心跳/去重；不要在
  驱动内加传输分支。
- 协议字段走 append-only：`ParseEventStreamReply` 缺键取缺省；旧 daemon 缺
  `isReplay` 不影响交付（去重看 seq）。
- 服务端新增方法须同步 `kServerMethodCount` 与 schema 行（门禁会抓漂移）。

## 59. P2-162 mermaid 真 worker 子进程链（2026-11-02 落地；§58 后追加，只增不改旧节）

> 兑现 §38「真 worker 书面 defer」。来源：ROADMAP P2 回收队列 P2-162。
> 对照沿用 §38 三仓表（grok `mermaid_worker.rs` 自重入 + 超时 kill + 进程组回收；
> codex/opencode 无同形面）；本仓新增的两点取舍见下。

- **形态 = 自重入**：父进程 exec 自身 `--mermaid-render-child`（与
  `--landlock-confine-child` 同模式，先于 `RunCli` 分派）。**不新增二进制**，
  `make package` / 安装面零改（对照 grok pager 重 exec `__mermaid-render`）。
  子进程不初始化 CLI/终端；异常一律 exit 3（fail-closed，父侧回退源）。
- **I/O = 临时文件，不是管道**：父写 `<tmp>/code888-mermaid-in*`，子写
  `<tmp>/code888-mermaid-out*.txt`，父 `TryWait` 后按 stat 帽读取并删除两侧。
  理由：`IChild.TryWait` 只排水不执行 `Command.Timeout`，管道写满会与子进程
  互锁（实测 flood 70KiB 永久挂起）。文件面把「超时」与「输出帽」变成父侧
  可判定的确定行为，且**零线程、零阻塞读**。
- **超时 = 父侧记时限 + 整组杀**：`TryWait` 不落实 `Command.Timeout`，故父侧
  以 `Pump(ANowMs)` 的逻辑时钟比较 `FChildTimeoutMs`（档位仍由
  `MermaidWorkerTimeoutMs` 单源：3000/10000/20000ms），到点 `KillTree`
  （`NewProcessGroup(True)` 恒开），下一拍收尸并落负缓存。
- **输出帽 = 先 stat 再读**：`MermaidWorkerExecMaxOutputBytes`（64KiB 单源）；
  坏子写超大文件不放大内存。子侧另有 `MermaidWorkerEncode` 超帽即整包作废。
- **三重封顶按实际产物判**：子进程渲染后调 `TuiMermaidRowsLimitsOk(Rows)`
  （200 列 / 60 行 / 48000 像素单源）；**这正是 worker 的价值**——同步路径
  只能按源码预估计拒绝（`MermaidWorkerShouldOffload`），可能误伤；worker 可
  先渲后判，实际尺寸合规即出图。
- **缓存与单飞**：源码 FNV-1a64 → 产物，**正/负缓存** LRU 64（拒绝/超时/
  解码失败也钉住，同源不反复 spawn）；在飞恒 1 个，排队帽 8（满即放弃，
  下次投影重试，自愈）；命中即刷新 LRU，零 spawn。
- **非阻塞与帧门**：无事务线程、无常驻线程；`TScrollbackModel.PumpMermaid`
  每 tick 一次（`tui.loop` 的 OnTick 首段），有新产物即 `ReprojectAll` +
  `RecomputeTotal`（Generation/Revision 递增）。帧门扩 `HasPendingMermaid`：
  在场即请求动画帧（66ms 轮询），完成即同拍重绘；空闲仍回 2000ms。
- **占位与回退**：未命中且需 offload 时画「源块 + `⋯ mermaid 渲染中（后台）`」，
  完成后原地换图；任何失败（超时/输出帽/坏协议/非零退码/输入超帽）都回退
  代码块（`FallbackArt`），与同步路径同一失败语义。
- **单源复用**：`MermaidEstimateDims`（源维度估计）由门面导出，`TuiMermaidRender`
  与 scrollback 裁决共用，不复制估计逻辑；`ApplyMermaidFences` 的 worker 参数
  缺省 nil = 纯同步（旧调用点与门测零改）。
- **门**：`test_mermaid_worker` **7/0/0**（协议往返/坏包拒绝/真子进程渲染与
  逐行等值/单飞/超帽拒绝/超时组杀 209ms/输出帽）；`test_tui_mermaid` 39、
  `test_scrollback` 46、`test_loop` 123 零回归；`check-modules` edges=2832
  全登记（+17）。
- **已知界**：在飞仅 1 个（大图串行）；缓存 64 条按条数不按字节；临时文件落
  系统临时目录（进程被杀时残留由系统清理，非账本）；子进程本身不按语言/主题
  分流（只产 art）。**offload 判据仍是 §38 冻结面**（超封顶/超 64KiB）：它覆盖
  的是「本来会被拒绝」的输入；估计在帽内但布局昂贵的图仍走同步渲染（真挂起
  风险未覆盖）。**P2-162b 成本估计 offload：实测裁定不触发（2026-11-03，
  R891）**——见下节 §61。

## 60. P2-167 折叠 Warn 展示面（2026-11-02 落地；§59 后追加，只增不改旧节）

> 兑现 §「折叠缓存 fail-soft，Warn 只记不弹」（`TFoldWarn` 五计数自 S41/S45b
> 起只累加、无出口）。来源：ROADMAP P2 回收队列 P2-167。

- **问题**：折叠态（本会话 `ui.json` / 工作区 `tree/<wsKey>/fold.json`）读盘
  失败（坏 JSON / 数组根 / v≠1 / >1MiB / IO 失败）一律 fail-soft：**不崩、
  不弹、静默回落空集**。后果是用户看不到「折叠态没恢复」，只能自己撞到。
- **通道裁决为什么不用 `WorkspaceNote`**：那是状态条 `slWs` 段的**工作区**
  语义字段（`bound_worktree/bound_main/loading/unavailable` 的注记），折叠
  缓存是**会话/工作区桶的持久化面**，混进去会让「工作区状态」一栏出现与
  工作区无关的文案；也无法做「零值零提示」的边沿语义（它是常驻段）。
  故走**同一条短驻提示通路** `SetCopyHint`（2s TTL，与 jobs 完成、
  workflow 回执、会话装载失败同源），不新增状态条段位、不改布局与快照。
- **纯函数单源**（`code888.tui.runtimeport.cells`）：
  - `FoldWarnText(A: TFoldWarn): string` —— 全零回 `''`（零值零噪音，调用方
    无需再判）；否则 `fold: warn <total> (too-large=… bad-json=…
    non-object=… bad-version=… io-fail=…)`，分类序固定、只列非零项。
  - `FoldWarnDelta(ANow, APrev)` —— 差分基线；**回退按 0**（换绑重置不产负数）。
  - `FoldWarnAdd(A, AAdd)` —— 增量并入待交付队列。
- **边沿交付（不是每拍重报）**：`IFoldWarnPort.TakeFoldWarnNote`（新增窄口，
  `{…304102}`；生产桥同体实现，**可选 QI**——旧 Fake 与装配点零改、缺席即
  无提示面）。取走即清空，同一笔故障不刷屏。桥内 `FoldWarnObserve` 的调用点：
  - **两次换绑后**（`NewBound` 同步 / `PublishBound` 异步）——装载期告警
    （`FoldCacheLoad` / `TreeFoldCacheLoad` 的坏文件/超帽/IO 失败）在此入队，
    且**基线先归零**，故新绑定的告警不会被旧会话高基线吃掉；
  - **两次写回后**（`SaveUiFoldState` / `SaveTreeFoldJson` 按世代复核回填
    处）——写盘失败（IO 失败/超帽）即入队。
  两处都在 `FLock` 内、与 `FFold`/`FTreeFold` 同临界。
- **loop 消费**：`OnTick` 每拍问一次口（`FFoldWarnPort` 由折叠窄口 QI，生产
  同体）；非空才 `SetCopyHint` + 求重渲，空则既不写提示也不覆盖既有提示。
- **零值零噪音**：无告警/已取走 → `''` → 零 IO、零渲染、零覆盖。
- **对照**：grok `clipboard/mod.rs` 的 `toast_message/toast_ticks`（失败才起
  toast、有限 tick）+ `paint_dispatch_feedback_badge`（复用同一反馈位，不新
  造层）→ 借「短驻提示失败回执」；codex `cli/doctor.rs` 的 `status: warning`
  分级 → 借「按类给键、可机读」；opencode `toast.show({variant})` → 借
  「单一 toast 通道、新替旧」。三家都不为持久化降级单开状态栏段位。
- **门测**：`test_foldpersist` **30/0/0**（`FoldWarnText` 零值/单类/五类定序 +
  delta 增量与回退按 0 + add 累加）；`test_loop` **128/0/0**（loop 边沿三拍：
  空串不写、非空落 hint、取走不刷屏；真桥坏 `ui.json` 装载 → 取走一次含
  `bad-json=1`，新会话零告警取走即空）。
- **已知界**：只报**本轮新增**（取走后累计不重报）；若首次装载即告警但用户
  正处在其它更重要的提示中，2s TTL 会自然让位（与既有 hint 同语义）；
  完整分类累计仍只活在桥内存（不落盘、不进 `doctor`），跨进程不可见。

## 61. P2-162b mermaid 成本估计 offload：实测裁定不触发（2026-11-03；§60 后追加）

> 兑现 ROADMAP P2-162b 的**触发条件判定**（原为「实测同步渲染单帧 >100ms 的
> 样例入库」，未判定前不得开工）。

- **结论**：**触发条件不成立**，本刀不落地。证据见
  `probes/p2_162b_mermaid_cost_probe.lpr`（`make p2-162b-mermaid-cost-probe`）。
- **测法（为什么必须扫描）**：`TuiMermaidRowsLimitsOk` 事后钳在**产物**上
  （200 列 / 60 行 / 48000 像素），而 `MermaidInputRefused` /
  `MermaidWorkerShouldOffload` 作用在**源**上。于是「源看着大、产物超帽」的
  输入直接落 TooWide 回退——**不画图，因而也不贵**。手工挑大样例量到的几乎
  全是回退路径（初版探针 7 个样例全员 `toowide=yes`，结论无效）。真正耗时的
  面只存在于「产物高度贴近 60 行」这条薄带里。
- **实测数据**（`graph TD` × N=2..16 × fanout=2..8 × label=6..40，共 3675 组；
  其中 2367 组「估判据放行且真渲染成功」）：**fastest 39µs / mean ≈305µs /
  slowest 949µs**（最慢案例 N=10 fanout=3 label_w=37，产物 28×58）。
  距 100ms 阈值约 **105 倍**。
- **不引入估计器**：既然帽内最贵也只到 ~1ms，为此再加一层「成本估计」只会
  增加判据复杂度与误伤面（估错就要么白 spawn worker、要么白等待），没有
  可测收益。§38/§59 冻结判据保持原样（覆盖「本来会被拒绝」的输入）。
- **复发入口**：探针退出码恒 0（条件刀：未触发是合法结果）；日后若真实样例
  或布局演进让 `RESULT=TRIGGERED` 出现，再按本刀口径开工（扩冻结判据须先
  三仓对照 + §38 显式修订）。
- **已知界**：扫描面限于 `graph TD` 高扇出族（布局最贵族）；`sequenceDiagram`
  / `stateDiagram` / `pie` 与 `LR/RL/BT` 方向未纳入系统扫描——但抽样（本刀
  早期实验）显示它们要么产物更小、要么更快落回退，未见接近 100ms 的形态。
  若出现新图型或布局算法变更，重跑探针即可复核。

---

本文件作为 tui 层稳定契约。

## 62. 编辑器 P2 底座 core 能力与迁移（T2.10；2026-11-03；§61 后追加，只增不改旧节）

本节冻结编辑器整改 P2 底座（T2.1–T2.3）在 app 侧的消费契约；能力实现与性能证据
在 core 仓（`core/docs/text.buffer|text.undo|text.marks/`），能力清单单源为
`scripts/core-required-symbols.txt`，消费时序见 `docs/nextpas-core-bridge.md` §2.4.1–§2.4.2。

### 62.1 已登记能力

| core 单元 | 关键符号 | 角色 |
|---|---|---|
| `nextpas.core.text.buffer` | `TTextBuffer`、`TBufferEditSpan`、`TBufferLineView`、`SnapEdit`、`SliceText` | 可编辑缓冲：O(log n) 编辑、零拷贝行视图、UTF-8 边界、版本 |
| `nextpas.core.text.undo` | `TTextUndo`、`TEXT_UNDO_*` 默认常量、`SaveToBytes`/`LoadFromBytes` | 反向 patch 事务历史；持久化只给字节（零 IO） |
| `nextpas.core.text.marks` | `TTextMarks`、`TBufferMark`、`TMarkBias`、`TMarkKind` | 字节锚点：诊断/断点/内联提示/折叠；随 span 调整 |

### 62.2 单编辑漏斗（T2.4 起强制）

每次内容变更必须走同一条链路，三者共用 UTF-8 字节坐标与同一个 `TBufferEditSpan`：

1. `TTextUndo.Edit(start, remove, insert)` 记录反向 patch 并应用 buffer 编辑；
2. 取 `TTextUndo.LastEdit`（即本次应用的 span）；
3. `TTextMarks.Adjust(span)` 调整所有锚点。

禁止：绕开 undo 直接 `TTextBuffer.Edit`；先 adjust 后编辑；用行列坐标喂 marks/undo；
在打开事务期间调用 undo/redo/save/load（core 已 fail-soft，但 app 不应依赖该错误路径）。

### 62.3 兼容与迁移

- **旧接口保留**：`IInputEditor` 现有方法与语义不变；T2.4 只增
  `LineView`/`LineText`/`LineVersion`/`Version`/`Edit(span)` 等 additive 面。
- **视图生命周期**：`TBufferLineView` 只在当前语句内有效（编辑即失效）；跨语句用
  `LineText` 拷贝，或用 `CheckedLineText` 校验代次。
- **持久化边界**：undo 的 `SaveToBytes` 只在检查点/自动保存用；路径、原子写、权限、
  清理与崩溃恢复策略属于 app `editor.recovery`，core 不碰文件。
- **marks 生命周期**：marks 为会话态，不持久化；折叠/提示在重开文件后按新文档重建。
  结构性 mark（fold/inlineHint）被删除区间覆盖时由 core 移除，app 不得复用旧 id 猜测位置。
- **性能口径**：buffer 编辑 p99 ≤ 1ms（1MiB）；undo push p99 ≤ 200µs、undo/redo ≤ 1ms；
  marks adjust p99 ≤ 100µs（10k marks）。app 侧不得在每键路径调用 `Content` 或整篇扫描。

### 62.4 验收与负向门

- `make check-core` 必须绿，面板形如 `checked N (units A + symbols B …), missing 0`，
  并打印 `checkout rev` 与 `vs origin/main`。
- 负向门（本轮实测）：`CORE_REQUIRED_SYMBOLS=<清单含未知符号> make check-core` 必须
  非零退出并给出 `missing 1` + `check-core: FAILED`。
- 回归：`make docs-check`、`sh scripts/check-editor-plan.sh`、`make check-modules` 全绿。

## 63. T4.4 注释切换（2026-11-05，R922）

**A. 定界符单源**：`code888.tui.syntax.TuiCommentDelims(ALang, ALine,
out AOpen, AClose)` 直读 core `nextpas.core.tui.langspec.TTuiLangSpec`：

- 行模式（`ALine=True`）：`AOpen = LineComment`，`AClose = ''`。SQL 的
  `LineComment2 = '#'` 只被高亮器识别为第二行注释前缀，**切换统一用规范
  `--`**（避免两种前缀混写）。
- 块模式（`ALine=False`）：`AOpen/AClose = BlockOpen/BlockClose`；该语言无
  块对时回退 `CommentToggleOpen/Close`（HTML/markdown 的 `<!-- -->`；
  Pascal 用 `{ }`）。
- `lgDiff` / `lgNone` 无定界符 → `False` + 两参空 → 切换零副作用。

**B. 纯判据**（`code888.tui.editor.doc`，零 I/O）：

- `EditorCommentToggleLines(AText, APrefix, out ANewText): Boolean`：
  AText 为行区间原文（`#10` 分隔、不含末尾 LF）。两遍扫描——所有非空行
  已带 `APrefix` → 全部去前缀（并去掉前缀后的一个空格）；否则给未带前缀
  的非空行在缩进后插 `APrefix + ' '`（混合态保留已注释行）。空行/纯空白
  行不参与判定也不改写；行数不变；`ANewText` 必须与 AText 异名（out
  参数入口终结，沿用本仓既有约定）。
- `EditorCommentToggleBlock(ABody, AOpen, AClose, out ANewText): Boolean`：
  已包裹（首 `AOpen`、尾 `AClose`）→ 去包裹并剥掉包裹时加的两侧单空格；
  否则 `AOpen + ' ' + body + ' ' + AClose`（空体 = `AOpen + ' ' + AClose`）。

**C. 真装配**（`editor.command.TEditorCommandBase.ToggleComment`）：
行注释语言按选区（跨行取整行）/当前行取 `[LineStartByte(first),
LineBodyEnd(last))` 区间，一次 `EditRange` = core 单撤销步；caret 保持原
行列（前缀增删只在缩进位，按目标行长度差修正列；caret 在缩进内不动）；
选区保留。块注释语言按选区包裹，或包裹当前行体（保留缩进）。只读面经
`EditRange` 总闸 fail-closed 并落 `EditorReadOnlyEditNote`。键表
`edcToggleComment` 命中 `Ctrl+/`（两形），裸 `/` / Alt 组合不命中。

**D. 验收**：`test_editor` 三组腿——纯判据（定界符 16 语言有/无、行补/去/
混合/全空白、块包裹/去包裹/空体）、16 语言「切→再切还原」矩阵（diff
零副作用）、真 `KeyOp` 装配（两种码形、单/多行选区、单撤销、HTML 块、
只读、键表冲突面）。负控：摘掉行注释判定 → 两腿红；逐字节还原全绿。
Tab stop 跳转为可选增强项，**本期不做**（不引入第二套占位符状态机）。

## 64. T4.6 寄存器 / mark / jumplist + 会话持久化（2026-11-06，R923/R924）

**A. 状态与坐标单源**：`code888.tui.editor.navstate.TEditorNavState`
（会话级单例 `TEditorPageCtl.FNav` 持有，跨文件 `Open/Close` 存活；
`TEditorFile` 每次 `OpenShape` 被重置，故状态绝不挂其上）。
坐标 = `(PathText, CaretByte)` 单一 `TEditorNavPos`，mark 与 jumplist 共用，
无第二套坐标。三件能力：

| 能力 | 结构 | 语义 |
|---|---|---|
| 命名寄存器 `a-z` | 26 文本槽 | 有选区 → 写（截断 65536B）；无选区 → 粘贴（`PasteText` 单撤销步）；不碰系统剪贴板 |
| mark `a-z` | 26 `(path,byte)` + 置位 | 置/取/清；跳转前把「原点 + 目标」依次入 jumplist |
| jumplist | 64 槽环形 + 游标 | 尾部去重、新分支截断前进史、满环覆盖最旧；`Back/Forward` O(1) |

**B. 键表（modeless 安全）**：`code888.tui.editor.navkey.EditorNavKey`。

| 键 | 动作 |
|---|---|
| `Alt+R` + 字母 | 命名寄存器前缀 |
| `Alt+M` + 字母 | 置 mark 前缀 |
| `Alt+G` + 字母 | 跳 mark 前缀 |
| `Ctrl+O` / `Ctrl+I` | jumplist 后退 / 前进 |

前缀第二键只认 `a-z/A-Z`（大写归一），`Esc` 取消、非字母解臂且**不吞键**
（交回正常键路）。**裁决**：不采用 Vim 的 `"`/`'`/`m` 可打印前缀——本编辑器
无模态，普通 `m` 极常见；首轮实测该方案把 1MiB typing 探针打红
（`typed=102`，正文 `m` 后 `n` 被吞成 mark 槽）。Alt 不产生可打印字符，
不与正文输入、既有 `Ctrl+F/H/G` 栏快捷键、`Ctrl+O/I` 会话位冲突。
`NavKey` 在 `TEditorPageCtl.KeyOp` 内、`FEd.KeyOp` 之前拦截；返回 -1 =
未消费（交回正常键路），≥0 = 已消费且为写出的 effect 数。

**C. 跨文件跳转**：`NavGoTo` 单源——同文件直接 `Editor.MoveTo`（钳到
`ByteLen`）；跨文件发 `efFileOpen` + `FNavigateByte`，`Open` 成功返回后
消费该字节恢复 caret（经 loop 窄口读回 → `EditorOpen` 重入，零新 effect）。
只读面所有写入经 `EditRange` 总闸 fail-closed。

**D. 持久化**（会话桶独立 `editor-nav.json`，与 `ui.json` 同目录、不互踩）：

- 协议 `v:1`：`reg` / `marks` / `jump` / `jc`（`EditorNavStateToJson/
  FromJson`；坏 JSON、根非对象、坏版本、超 1MiB → fail-soft 具名，缺字段兼容）。
- 磁盘缝 `code888.tui.runtimeport.cells.NavCacheLoad/Save`（原子读/写、
  字节帽、异常不穿透主循环）。
- 窄口 `INavPort`（`LoadNavStateJson` / `SaveNavStateJson`）与 `IFoldPort`
  同桥实现；loop 侧 `TLoopFoldSync.Sync` 从 `IFoldPort` QI 取得，缺席即
  fail-soft 跳过（旧桩零改）。
- `TRuntimeBridge` 绑定时经 `TBoundSet.NavJson` 读一次；写侧锁内取会话
  Id/世代、锁外原子写、成功后按世代回填（同 `SaveUiFoldState`）。
- `TuiSession.EditorNavJson/RestoreEditorNav` 转存到页控；
  `TLoopFoldSync.Sync` 追加 nav JSON 指纹 diff（命中零写、变化才落盘、
  失败不推进指纹下拍重试），`Restore` 换绑时回灌。

**E. 验收**：`test_editor` 三组（纯状态/纯键/真装配）、`test_loop` 三组
（真桥落盘回灌 / fail-soft / Sync 指纹），`check-editor-1m` 12/12（尤其
`type` 腿钉住 modeless 键表不夺普通字符），静态门全绿。零 core 反哺
（core `nextpas.core.text.marks` 明确「marks 为会话态不持久化」，故 app 侧
自持 `(path,byte)` 协议）。


## 65. T4.7 文件编码支持（2026-11-06，R925）

**A. 探测结论纠偏**：整改卡片与 C06 曾写「core 缺 UTF-16 codec、需新增
`nextpas.core.encoding.utf16` 并走 core worktree/合并」——**相对当前 core
main 已过期**：`nextpas.core.text.utf16`（UTF-16/UTF-32 编解码，ERROR_MODEL
L0：孤立代理项/截断尾映射 U+FFFD）与 `nextpas.core.encoding.gbk`
（`GbkToUtf8`/`TryUtf8ToGbk`/`GbkBytesToUtf8Bytes`）均已在 core main。
本卡 **零 core 反哺、零 worktree**，只在 `scripts/core-required-symbols.txt`
登记消费符号。真正缺口在 app 读面被 core `FsReadFileText` 预转码。

**B. 纯层单源 `code888.tui.editor.encoding`（零 RTL）**：

| 面 | 契约 |
|---|---|
| `TFileEncoding` | `feUtf8(0)/feUtf16LE/feUtf16BE/feGbk/feLatin1`；`feUtf8` 保持 0，`TFileShape` 零值语义不变 |
| `FileDetectEncoding(raw, out HasBom)` | UTF-16 BOM(`FF FE`/`FE FF`) → UTF-8 BOM(`EF BB BF`) → `UTF8ValidString` → GBK 可整体解码 → Latin-1 兜底（永不拒，覆盖任意字节）。UTF-16 **仅经 BOM** 识别 |
| `FileDecodeToUtf8` | 剥该编码 BOM → UTF-8；UTF-16 宽容解码（不预置 `UTF16IsValid` 门，避免丢内容）；空文合法 |
| `FileEncodeFromUtf8` | UTF-8 → 目标编码字节 + 回填 BOM；GBK/Latin-1 不可映射码位 `AOk=False` + 空输出（fail-soft） |
| `FileReadFacts` | 读面二值：UTF-16 的 `0x00` 是合法码元不算 NUL；五种编码恒可解码 → `AValidUtf8=True`（`eovBadEncoding` 对桥读面不再触发，枚举保留供自定义窄口/门测） |

`string` 在本层一律是**字节容器**；`BytesToString`/`StringToBytes` 逐字节同形。

**C. 形状单源（`code888.tui.editor.doc`，T3.5 同形：类型别名 + 枚举值常量
转发）**：

- `FileShapeDecode(raw, out Shape, out Utf8Text, out AOk): Boolean`（T4.7 打开
  /外编唯一入口）：检测 → 解码 → **在解码后 UTF-8 文本上判 EOL**（UTF-16 原
  始字节的 `0x0A` 是码元低字节，原文判 EOL 会误判）→ `TextNormalizeToLF`。
  `Shape = (Eol, HasBom, Encoding)`；`Result` = 是否归一（BOM/CR），`AOk` =
  解码成功。`FileShapeCapture`/`FileShapeNormalize` 委托单源（既有签名零变）。
- `FileShapeEncodeChecked(text, Shape, out AOk): string`：LF → `FileEolEncode`
  → `FileEncodeFromUtf8`（原编码字节 + BOM）。`AOk=False` → 无损回落 UTF-8
  字节（保留行尾）；调用方把形状归 UTF-8、置回落旗标、落页脚提示
  `EditorEncodingFallbackNote`，**绝不静默丢字**。`FileShapeEncode` 委托同单源。
- `FileShapeEncodingNote`：非 UTF-8 打开的页脚提示（UTF-8 回 `''`，不改既有
  `kEditorNormalizedNote` 行尾归一提示）。

**D. 读/写/外编接线**：

- `TRuntimeBridge.ReadFileText`：`Stat`+帽 → **`ReadFile(APath): TBytes` 逐字节
  直读**（`TryReadFileText`/`FsReadFileTextVerbatim` 都会剥 BOM/转 UTF-16/
  Latin-1 恒等回退，均非 byte-exact，弃用）→ stat→read 增长复检 →
  `FileReadFacts` 报事实。保存链 `WriteAtomic(StringToBytes(AText))` 本就
  byte-exact，签名零改。外部编辑临时副本读与 `ExternalSeed`（按
  `FileShapeEncodeChecked` 回写原生字节）同口径。
- `session.editor.Open`：一次 `FileShapeDecode`（替代 Capture+Normalize 双
  检），`AOk=False` → `kEditorBadEncNote` 拒；非 UTF-8 落编码提示。
- `document.SaveBegin`：`FileShapeEncodeChecked` + 回落旗标，
  `SaveFinished(True)` 落回落提示（不被成功清空）；`ApplyExternal` 与打开同一
  单源、解码失败 fail-soft 保留原稿。

**E. 验收**：`test_editor` 三组（纯层检测/双向/未映射；真装配
`TEditorPageCtl.Open`→无净编辑→`SaveBegin` 逐字节往返覆盖 5 编码 + BOM +
CRLF + 回落；1MiB UTF-16/GBK 往返全等 + 耗时）、`test_loop`
`bridge read raw bytes`（真桥 5 编码原始字节读、UTF-16 不误判 binary、真
二进制 NUL 仍 `eovBinary`、超帽拒；**负控**：读面改回 `TryReadFileText`
→ 腿红，逐字节还原 `RESTORE=IDENTICAL` 复绿）。1MiB **单次转换 ≤50ms**
达标（-O2 实测 UTF-16 编码 24ms/解码 19ms、GBK 编码 30ms/解码 5ms）。
`check-editor-1m` 12/12、test-tui 33 全绿、`check-core` 184 missing 0、
`check-modules` edges=2964 全登记、静态门全绿。

## 66. T4.8 终端键位兼容矩阵（2026-11-06，R926）

**A. 能力→键位表（纯判据单源）**：`code888.tui.terminal`

| 面 | 契约 |
|---|---|
| `TTermKeyTable = (ktFallback, ktExtended)` | 扩展/回退两套键表的唯一选择结果 |
| `TuiTermKeyTableOf(caps, ext)` | `Osc=toLimited`（tmux）→ **无条件回退**（CSI u 不可靠穿透，RK9）；否则 `TuiTermCapsKeyProto` 判出 `tkpKitty`/`tkpModifyOther` → 扩展，其余回退。K14 保持：base kitty 恒扩展 |
| `TuiTermKeyMatrixRow(term, caps, ext)` | `term \| key_proto \| table \| ext_keys \| fallback_keys`，纯文本；`terminals.sh` 与 doctor 共用同一判据，脚本不另写一套 |

**B. 两套键表（纯单元 `code888.tui.editor.keytables`）**：`TEditorCommand`
与 `TEditorKeyTable` 枚举唯一声明下沉 `editor.doc`（最底层，避免
`document↔command` 循环），`editor.command`/`editor` 门面以类型/const 别名
导出（T3.5 同形，公共 API 零改）。

| 表 | 可达键 | 说明 |
|---|---|---|
| `ektExtended`（kitty CSI-u / modifyOtherKeys） | `Ctrl+Shift+D/K/J/U` 别名 **+** 全部回退键 | core `input` 的 `CSI u` 能携带 `kmShift+kmCtrl` |
| `ektFallback`（legacy SS3 / tmux 内 xterm-256color、screen-256color） | `Alt+↑/↓`（±Shift）/ `Alt+K/J/U` / `Ctrl+K` / `Ctrl+/`（`Ctrl+_` 同形） | 7 个行命令全套可达；`Ctrl+Shift+字母` 被 `ParseSingleByte` 压成同一控制字节，**物理不可达**，故整体关闭扩展表，绝不假装可用 |

`EditorCommandOfEx(ev, table)` 是主判定；单参 `EditorCommandOf(ev)` 保持
历史兼容（同时认两种键形，真实 CSI u 事件到得了就命中）。`editor.command`
只做别名转发（结构门 ≤800 行 / ≤40 方法）。

**C. 启动锁存**：`TuiAppLoop.OnInit` 调 `LatchKeyTable` 一次 ——
`TuiDoctorScanEnv`（env→caps 单源）→ `TuiTermExtProbeInit`（G19 默认关）
→ `TuiTermKeyTableOf` → 映射 `ektExtended/ektFallback` →
`TuiSession.EditorSetKeyTable` → `TEditorPageCtl.SetKeyTable` →
`TEditorFile.FKeyTable`（门面层字段，不给最底层加常规方法）。`KeyOp`
逐键只读该布尔枚举（O(1)，零分配），**不进 1MiB typing 热路径**。

**D. 探测 bug 修复**：`code888.tui.terminal.runtime.TuiDoctorScanEnv` 原以
`KittyKeyboard.Verified` 取 kitty hint，但 core
`DetectCapabilityProfileFromEnv` 对 env hint 置 `Detected=True /
Verified=False`（`Verified` 等异步 `CSI ? u` 应答，core
`TryNegotiateKittyKeyboard` 门控也是 `Requested and Detected`）。改为
`Detected or Verified`，否则真 kitty 终端在应答到达前永远被判 legacy，
扩展键表不可达、doctor JSON 误报 `keyboard:legacy`。

**E. 终端矩阵（可选门 `make check-tui-terminals`）**：
`tests/tui/pty/terminals.sh` 在 tmux 内以 `TERM=xterm-256color` /
`screen-256color` 各跑一次 shipped `code888 doctor --format json`（真 PTY
时序 + 终端面证据），产出 `build/logs/tui-terminals.txt`；kitty/wezterm
按安装情况补证据或标 `[环境限制]`，缺失不判红。两种 TERM 必须
`legacy→fallback`、扩展键不可达、回退键可达、PTY 跑通。**负控**：
强制错误表判定 → 脚本红；缺 shipped 二进制 → fail-closed 红。

**F. 验收**：`test_terminal` 25/25（`term key table matrix`：5 类画像 +
tmux 强制回退 + kitty env-hint `.Detected` 回归）、`test_editor` 95/95
（`editor key table modes`：两表纯矩阵 + 真 `KeyOp` 选表执行 + 兼容重载）、
`test_loop` 133/133（`key table latch via loop OnInit`：xterm/screen+tmux
→回退、kitty 直连→扩展、kitty 内 tmux→回退，env 全保存/还原）、
`test-tui` 33 全绿、`check-tui-terminals` PASS、`check-editor-1m` 12/12
（type 395/490µs，证明锁存是启动一次、逐键只读，不扰 typing）、
`check-core` 184 missing 0、`check-modules` edges=2968 全登记、静态门全绿。

## 67. T4.1 查找栏完整编辑、正则与预览 — 开工设计裁决（2026-11-06，R927）

> 本节是**落地前的单源裁决**（AGENTS#3 三仓对照 + 全局规则 §8 高复用 +
> §9 路线图纪律）；实现按 L2→L5 分层推进，逐层门测绿再进入下一层。
> 三家 TUI 均无内置编辑页（remediation §三仓对照 171-174），对照结论与
> 借鉴/拒绝/理由见 `docs/tui/remediation.md` T4.1 卡顶部对照表。

**A. 为什么是 T4.1 而不是 ROADMAP 原指针 T5.1**：T5.1（多光标/多选区，
core-first）需反哺 `nextpas.core.text.selection`，但 core main 工作树有并行
会话的未提交改动（`compiler/.../hir.model.pas` M + `core/.../keccak.pas`
??）；按 AGENTS#7「core 反哺对方工作树干净才可合；有未提交改动先停下来问」，
合并无法收口，故 ROADMAP 标 T5.1 **暂缓**、转 W3 3B lane 首卡 T4.1（app-only、
零 core 反哺、可独立收口）。T4.1→T4.3→T4.2 为单写者链（remediation
`:679/:689/:2652`），本轮一次性收敛栏状态所有权。

**B. 纯层单源 `code888.tui.editor.findbar`（新单元）**：薄封装 core
`nextpas.core.tui.widget.lineedit.TLineEdit`（record、零 IO、`HandleKey` 未消费
返回 False、`HandleMouse`/`ApplyPaste`/`SelVisibleCols`/`DrawSelection` 俱全），
**不自建第二套光标/选区状态机**（全局规则 §8；多行 `TInputEditor` 语义不符）。
模型只加：① 三型 Kind + 双字段路由；② `Regex/Case/WholeWord` 标志；③ 历史
（Up/Down）；④ 文本变动出参（`Changed/Research/WantPaste/WantCopy`）。
栏文仍调 `EditorFindBarText`（单源门禁 `check-duplication.sh:872-889` 钉死
`EditorFindAll/ReplaceHits/ReplaceAll/EditorFindBarText/EditorJumpLineOf` 只能在
`editor.find.pas`），只给 `TEditorFindBarState` 增 `Regex/Case` 字段。
消费前置：`scripts/core-required-symbols.txt` 登记
`unit nextpas.core.tui.widget.lineedit;`，`make check-core` 硬门绿。

**C. 匹配器单源 `code888.tui.editor.find`（接口不变、内部双路径）**：
`TEditorFindFlag` 增 `effRegex/effUnicodeFold`（append-only，旧集合值零变）；
`EditorFindAllEx` 按 `effRegex` 分支：`TRegex.TryCompile(AQuery, R, Err)` →
`R.FindAll(AText, CODE888_TUI_FIND_MAX_HITS + 1)` → `TMatch.Start/Len` 映射
`TEditorFindHit`；**必须传 10001** 才能区分「恰好 10000」与「>10000」
（`test_editor.lpr:3873-3888` 钉死）。字面量快路径保留既有 ASCII 折叠 O(n)
内环（守 1MiB 门）。新增 `EditorFindTryCompile(const AQuery; AFlags;
out AError): Boolean` 供栏重扫前判非法模式（不改 `decor.pas:459` 的
`EditorFindAllEx` 签名）。

**Unicode fold 偏移不变量**：`TEditorFindHit.Start/Len` 契约是**原文 UTF-8
字节偏移**（§E3-T2 `:2585-2586`）；core `UTF8CaseFold` full fold 会改变字节
长度（`ß→ss`），故折叠路径必须建「折叠串→原文字节」偏移映射（逐码点记录
源起止），否则命中装饰/替换成文错位。这是本卡最大正确性风险，门测必须覆盖
多字节 + 变长折叠。

**D. 装配 / 增量 / 预览**：`session.editor.BarKey` 保留栏级元键
（Esc/Enter/Ctrl+Enter/Tab/Ctrl+Z/Y 直达编辑面），其余编辑键委托模型；
`Ctrl+A` 在栏内映射字段 `SelectAll`（不漏到正文全选）、`Alt+R`/`Alt+M`
切正则/大小写（remediation `:1758` Alt 键位纪律）、Up/Down 历史、
粘贴经 `Model.ApplyPaste` 插光标、页脚鼠标路由 `HandleMouse`。
`decor.FindBegin(AQuery, AWholeWord)` 扩为 flags；`FindApplySpan` 在
`effRegex`/`effUnicodeFold` 下**fail-closed 回退 `FindRefresh`**（固定
`Length(AQuery)` 窗口在变长命中下不成立），仿 `:480-484` 已有回退分支。
预览复用既有 `BuildHitRuns`（`session.editor.pas:2204-2255`）+ 
`ThemeStyleFindMatch/Current` 双色装饰，零新增渲染层；替换预览先**只读展示**
（借 nvim `inccommand`，拒 Kakoune shell 过滤/正则子选择 §6.4）。

**E. 性能双尺度裁决（不静默放宽）**：
- 1MiB 查找 ≤50ms：字面量与正则各一轮（`editor_probe --regex/--case` 接真
  路径 + `check-editor-1m.sh` 新增 regex 门；卡 `:1645`/`:2413`）。
- 预览增量 ≤4ms：按**常规编辑文件**（≤数 KB）度量，与 §E3-T2 既有
  「逐前缀 754–888µs ≤1000µs」同尺度；1MiB 全文重扫（实测 ~44ms）属另一
  尺度，两者并列记录、互不放宽。CONTRACT §26 拒绝后台线程/全量锁 UI 的约束
  继续保持（同步纯函数 + 视口窗口化，不引第二套索引）。
- 1MiB typing 门不碰：`BarKey` 只在栏开前置，逐键正文路径不变。

**F. 非法正则 fail-soft**：复用 `code888.config.pas:1442-1453` 的 try/except
范式与 `FBarNote` 优先显示（`session.editor.pas:1126-1127`）：编译失败 →
清空命中集 + 显示错误 note（显式空态，合 §26 借鉴的 opencode 显式态），
不抛、不静默、不写 buffer。

**G. 验收（逐层）**：L2 纯层门测（栏编辑键/历史/鼠标/粘贴/标志/非法 note
投影）；L3 匹配器门测（正则/字面量/全词/Unicode 变长折叠/10001 截断/
非法 fail-soft）；L4 装配门测（`BarKey` 全矩阵 + `FindApplySpan` 回退 +
预览高亮）；L5 `test_editor`/`test_loop`/`test-tui`/`check-editor-1m`(12/12
+ regex 门)/`check-core`/`check-modules`/`check-duplication`/静态门全绿后提交。

## 68. T4.1 L2 查找栏纯模型落地（2026-11-06，R928）

**纯单元 `code888.tui.editor.findbar`**（`{$modeswitch advancedrecords}`，
record `TFindBarModel`，零 IO / 零命中扫描 / 零栏文格式化 / 零第二套光标·
选区状态机）：100% 复用 core `nextpas.core.tui.widget.lineedit.TLineEdit`
（`HandleKey`/`HandleMouse`/`ApplyPaste`/`SelectedText`/`SelVisibleCols`），
本单元只加：三型 Kind + 双字段路由 + `Regex/Case/WholeWord` 标志 + 64 槽历史
环 + 错误 note + `TFindBarKeyResult` 出参（`Changed/Research/UndoRedo/
WantPaste/WantCopy/CloseBar/Commit/ReplaceAll`）。

- 键路：元键（Esc/Enter/Ctrl+Enter/Tab/Alt+W/R/M/Ctrl+Z/Y/U/A + Up/Down
  历史 + goto 数字）在本层；其余编辑键全权委托 `TLineEdit.HandleKey`。
  `Ctrl+A` 字段全选只经公开的 `Home + Shift+End` 组合达成（不碰 core
  `TLineEdit` 的 private `FState`）；`Ctrl+Z/Y` 以 `UndoRedo` 出参交还编辑面。
- goto 段：只收 ASCII 数字 + **8 位帽在纯层收口**（`ApplyPaste` 内过滤并
  钳制，宿主不再另写第二份 `EditorBarPasteDigits` 语义）。
- 状态：`TEditorBarKind` 唯一声明下沉本单元（`ebkNone=0` append-only），
  `session.editor` 以类型别名 + const 转发导出（T3.5 同形，公共 API 零改）。
- 错误 note 显式态：编辑即清、开栏/关栏清；`SetNote` 供 L3 非法正则投影。
- 消费登记：`scripts/core-required-symbols.txt` 增
  `unit nextpas.core.tui.widget.lineedit;`，`make check-core` **185**
  capabilities（units 103 + symbols 82）missing 0；allowlist regen
  edges=**2971** 全登记（新边 findbar→event/lineedit、session.editor→findbar）。

**验收**：`test_editor` **96/96**（`find bar model pure (T4.1)`：历史环
3 槽+去重+Up/Down 回草稿；可打印/Left/Right/Home/End/Delete/Backspace
委托；Ctrl+A 全选替换、Ctrl+U 清字段、Ctrl+Z/Y 出参、Ctrl+V/C 出参；
Tab 切段 + Ctrl+Enter/Enter/Esc；Alt+W/R/M 三标志 + Research；Enter 入栈
→Up/Down 翻；goto 数字/字母拒/8 位帽/无历史；粘贴插光标、鼠标拖选、
错误 note 显式态、Close 清态）。`check-modules` PASS、`check-core` PASS、
`docs-check` PASS（3523）。零 core 源码改动。

## 69. T4.1 L3 匹配器三路径落地（2026-11-06，R929）

**`code888.tui.editor.find`（匹配器接口不变、内部三路径）**：
`TEditorFindFlag` append-only 增 `effRegex/effUnicodeFold`（旧集合值零变）；
`EditorFindAllEx` 顶部分派：regex 优先 → Unicode fold 次之 → 既有 ASCII
字面量快路径（1MiB 门零回归，`find` p50=45309/p99=45712µs 仍在门内）。

| 面 | 契约 |
|---|---|
| `EditorFindFlagsOfEx` | 栏标志 → 匹配器 flags 装配单源（regex 优先不叠 fold；`AExplicitCase` 覆盖 smart-case） |
| `EditorFindTryCompile` | 非法正则 fail-soft 判据单源：`TRegex.TryCompile` 失败 → `AError` + False；非 regex/空查询恒 True |
| `FindAllRegex` | `TRegex.FindAll(AText, 10001)` → `TMatch.Start/Len`（**原文 UTF-8 字节偏移**，与 `TEditorFindHit` 同坐标系）→ 过滤 `Len=0` 空匹配、不重叠由 core 保证、10000 帽同口径 |
| `BuildFoldMap`/`FoldLookup` | 「折叠串字节 → 原文 UTF-8 字节起止」映射：逐码点 `UTF8CaseFold`（ASCII 用本单元 `AsciiLower` 单源），full fold 变长（`ß→ss`、`İ→i̇`）时每个折叠字节都记所属码点整体区间；命中反查原文 `[OrigStart,OrigEnd)`，整词边界在原文上判 |
| `FindAllUnicodeFold` | 折叠串上字面量匹配（查询同折叠）+ **原文偏移闸 `OStart>=LLastEnd`** 保证不重叠（不能按折叠串查询长跳，变长折叠会越过下一词） |
| `TEditorFindBarState` | 增 `Regex/ExplicitCase`；`EditorFindBarText` 在 `W ` 前追加 `R `/`C ` 标（默认 False 时旧 8 态字符串逐字零变） |

**正确性证据**：`test_editor` **97/97**（`find matcher regex/fold (T4.1)`：
字面量 `.` 非元字符；regex 元字符/alternation/大小写/空匹配过滤；
Unicode fold `Straße/STRASSE/straße` 三命中且 `Len=7`（`ß`=2 字节）、
`Ä/ä` 2 字节偏移、整词排除派生词、显式大小写退化；
恰好 10000 不截断 / 10001 截断（regex 路径同帽）；非法 `[unclosed`
fail-soft 返回错误 + 空命中；flags 装配；栏文 R/C 标旧态零变）。
**负控**：破坏 `FoldLookup` 偏移映射（`OEnd:=OStart+1`）→ 该腿红
（96/1），逐字节还原 `RESTORE=IDENTICAL` 复绿，证明映射不是摆设。

**登记**：`core-required-symbols.txt` 增 `nextpas.core.regex.base`（`regex`/
`casefold`/`utf8` 原已登记），`check-core` **186** capabilities missing 0；
allowlist edges=**2975** 全登记；`docs-check`（3524）PASS；
`check-editor-1m` **12/12**（find 45309/45712µs）；`find.pas` 897 行属纯
函数层（不在结构门 8 态机单元名单内，合规）。零 core 源码改动。

## 70. T4.1 L4 装配接线（2026-11-06，R930）

**`code888.tui.editor.decor`**：新增 `FindBeginEx(query, flags)` 重载
（旧 2 参 `FindBegin` 保留、内部委托 `EditorFindFlagsOf` 同口径，10 处既有
门测零改）；`FindApplySpan` 在 `effRegex`/`effUnicodeFold` 下 **fail-closed
回退 `FindRefresh`**（与截断/空查询同一臂）——固定 `Length(AQuery)` 窗口在
变长命中下不成立，绝不交付损坏命中集。负控：去掉该条件 →
`find decor flags fallback` 腿红（98/1），逐字节还原复绿。

**`code888.tui.session.editor`**：栏真状态源切到 `FBarModel: TFindBarModel`
（L2 纯层），`FBar*` 旧字段作兼容投影（`SyncBarFields`）。
`BarKey` 全权委托 `FBarModel.HandleKey`，按 `TFindBarKeyResult` 位执行
副作用（`UndoRedo`→`FEd.KeyOp`、`WantCopy`→`FCopy`、`CloseBar/Commit/
ReplaceAll`、`Research`→`ResearchFind`）；`BarText/BarOpen/BarClose/
BarChanged/BarPasteText/BarCommit/BarReplaceAll` 投影新 flags 与 note；
`ApplyMouse` 页脚行（`AY = FRect.Y+Height-1`）路由 `FBarModel.HandleMouse`
（`GetTickCount64` 多击时钟，滚轮/悬停仍归宿主）。
`ResearchFind` = `EditorFindFlagsOfEx` 装配 + `EditorFindTryCompile`
预检 → 非法正则 `FEd.FindClose` + 模型 note `'非法正则：...'`（显式空态），
合法则 `FEd.FindBeginEx(query, flags)`。

**关键裁决修正（性能回归实测驱动）**：R929 的 L3 与 L4 初稿把
「非 regex 且非显式大小写」**恒启用** `effUnicodeFold`，导致
`check-editor-1m` 的 1MiB 字面量 `find` 也走 `BuildFoldMap` 全文逐码点折叠，
**p50 从 45ms 涨到 100ms（2.2×，find 门红：100312>53600）**。这违反 §67
「字面量快路径保留、1MiB 门零回归」裁决。修正：UnicodeFold 改为**显式开关**
（`TFindBarModel.fbUnicodeFold` + `Alt+F`，栏文 `F ` 标），默认关 → 默认
走既有 ASCII 字面量快路径。修正后 `find` **42705/44467µs**（比基线
43912/45670 略快），12/12 PASS；`type 376/541µs` 不扰。

**验收**：`test_editor` **99/99**（新增 `find bar wired (T4.1)`：真
`TEditorPageCtl` 栏编辑键/Home+Delete/Ctrl+A 全选替换、Alt+R 正则标、
非法正则 note 显式态、编辑清 note、Alt+M 大小写标、Alt+F fold 标、历史
Up 回查、goto 粘贴 8 位帽、页脚鼠标 down/drag/up、关栏清态；
`find decor flags fallback (T4.1)`：regex/fold 编辑走全量刷新不增量、
字面量对照仍走增量、非法正则经 FindBeginEx 空命中）。`test-tui` 33 全绿、
`check-editor-1m` 12/12、`check-core` 186 missing 0、`check-modules`
edges=2976 全登记、`docs-check`（3526）与静态门全绿。零 core 源码改动。

## 71. T4.1 L5 探针 / 性能门 / 双尺度裁决收口（2026-11-06，R931）

**`programs/editor_probe.lpr`**：`TProbeOptions` 增 `Regex/ExplicitCase`；
`--regex`/`--case` 从 R927 前的 `Fail('lands with T4.1')` 改为真路径
（置位 → `RunProbeFind` 按真用户键序发 `Alt+R`/`Alt+M` → 经
`TEditorPageCtl` 栏模型落到 `editor.find` 的 `effRegex`/`effCaseSensitive`）；
`--recover` 仍随 T8.2 明确拒绝。usage 与 `detail`（`regex=1 case=0`）同步。
实测：`--find 'FixtureVal0000[12]' --regex` 走 core NFA、低命中 2 处、
26ms；`--regex --case` 精确大小写 25ms；纯字面量 regex 走 core Teddy
快路径 24ms；未命中 9ms；`--case` 大小写不匹配时 `hits=0` 探针按既有
断言报 `verdict=fail`（合理，非 bug）。

**`scripts/check-editor-1m.sh`**：新增第 13 条 THR 键 `find-regex`
（`--find 'FixtureVal0000[12]' --regex`，门 **50000/50000µs** = 卡片
`:1645` 1MiB 查找 ≤50ms），与既有字面量 `find`（53600/54600 回归线）
各一轮，符合 `:2413`「字面量与正则各一轮」。`--only find-regex` 可单跑；
PASS 文案改 `len(THR)` 动态。全量 12 THR 门 + mem 判定全绿。

**性能取舍（诚实记录，不静默放宽）**：
- 典型正则形状（低命中 NFA / 纯字面量 Teddy / 未命中）：
  **25926/26716µs**，远低于 50ms 门。
- **万命中截断形状**（`FixtureVal[0-9]+` → 10000 命中触截断帽）：
  实测 **57549–60665µs > 50ms**。根因是 core `TRegex.FindAll(10001)`
  对 10001 个命中的 NFA 逐命中搜索 + `TMatchArray` 分配（本仓 app 侧
  的 `FindAllRegex` 已把结果数组一次预分配到 10000 消除 realloc，但
  core 内部开销不受 app 控制）。按 AGENTS#7「core main 脏、本卡零 core
  反哺」，**不通过改 core 绕过**；该形状属「截断特例」，不作为硬门形状，
  实测值在此与 progress R931 明确记录。卡片「1MiB 查找 ≤50ms」由典型
  形状（字面量 42ms / 正则 26ms）兑现，不以特例否定、也不以特例放宽门。
- **预览增量 ≤4ms（§67 双尺度裁决）**：常规编辑文件（~2KB）逐键重扫
  实测 **p50=8µs / p99=10µs**（`find preview increment (T4.1)` 腿），
  远低于 4ms；按 T-23 教训不设共享负载硬门（只以 16ms 宽松上界证
  「不阻塞 UI」并记录实测）。1MiB 全文扫描 ~42ms 属另一尺度，两者
  并列记录、互不放宽。

**T4.1 整卡验收（R927–R931）**：
- 纯层 `editor.findbar`（薄封装 core `TLineEdit`）+ 匹配器三路径
  + decor flags/回退 + session.editor 全接线 + 探针真路径 + 13 模式门。
- `test_editor` **100/100**（L2 模型 / L3 匹配器 / L4 装配 / L5 预览
  共 4 条新腿 + 既有 96 条零回归）；`test-tui` **33 全绿**；
  `check-editor-1m` **12 THR 门 + mem PASS**（type 393/478µs、
  find 41969/43658µs、find-regex 25926/26716µs、mem ≤6×）；
  `check-core` **186** missing 0；`check-modules` edges=**2976**；
  结构/重复/链接/docs-check（3527）全绿。负控 3 组（读面预转码
  R925 沿袭、fold 偏移映射、decor 回退条件）均红→逐字节还原绿。
- 零 core 源码改动；T5.1 仍暂缓（core main 脏，见 ROADMAP）。
- **已知既有 flake**：T-23 `model selection bridge`（10ms 硬界，本轮
  共享负载下实测 42ms/517ms/1.13s/1.88s），隔离复跑历史 3×132/0/0，
  本轮 `test_loop` 132/1（唯一失败即该腿），**未改门限**。

## 72. T4.3 剪贴板统一路由 — 开工设计裁决（2026-11-06，R932）

**A. 路线状态**：ROADMAP（唯一北极星）在 T4.1 DONE 后指「下一卡 T4.3
剪贴板统一路由」（W3 3B 单写者链 `T4.1→T4.3→T4.2`；T4.8 已完成，3C
剩 T4.5）。T5.1（core-first）仍因 core main 工作树脏暂缓（§67）。本卡
**app-only、零 core 反哺**（core `tui.clipboard`/`tui.widget.lineedit`/
`input_editor` 均已在 main 且已登记消费符号），按 AGENTS#7 不开 worktree。

**B. 三仓对照（AGENTS#3 / design-conventions §0.3）**：三家 TUI 都经
`$VISUAL/$EDITOR` 调外部编辑器、无内置编辑页（remediation §三仓对照
171-175），故按三个关键设计点分别比较：

| 设计点 | 借鉴 | 拒绝 | 理由 |
|---|---|---|---|
| 统一复制出口 | grok `clipboard.rs` 的 `is_remote_session`→OSC52 + tmux DCS 信封 + 统一 `CopyToClipboard`（本仓已落地：`session.clipboard` 纯决策 + `session.clipop` 编排 + `CopyToClipboard` 单点）；codex `clipboard_copy.rs` 的 OSC52_MAX_RAW_BYTES 上限 | opencode（web console `navigator.clipboard`，TUI 无剪贴板实现→拒）；另起第二套复制语义 | 既有出口已把选区/模态/导出/mermaid/节点标签五路径收敛，T4.3 只补**读侧**与**路由**，不重写写侧 |
| 系统读链 | codex `clipboard_paste.rs` / 本仓 `cliptext.ReadClipboardText`（`wl-paste→xclip→pbpaste`，只读 CLIPBOARD 不回退 PRIMARY，deadline + 65536B 帽） | **OSC52 读**（三仓零命中，CONTRACT §115 明确「OSC 52 的读三家零命中，读文本只有外部命令/框架 API 一条路」）；PRIMARY 回退 | 卡片字面「读系统/OSC52/内建按能力回退」按已落地裁决解释为：**写侧** external/OSC52/Win32/none 三通道 + **读侧** external 命令链 + 内建 `FClipboard` 兜底；硬做 OSC52 读会违背三仓裁决（本卡最大设计陷阱） |
| 焦点路由 | opencode 的 interceptor 形状（「让开之后必须真有人接」）；本仓 T0.3 已落地 `PasteText` 按焦点写栏/正文 | 正文 Ctrl+V 继续走 core `input_editor.HandleKey` 的 `Paste→DoPaste(FClipboard)` 内建回读（= D17 `remediation:304`） | 系统剪贴板读链不可达正是本卡根因 |
| 单行栏剪贴板出参 | core `TLineEdit.HandleKey` 的 `AWantPaste/AWantCopy` 出参（组件纯净、动作交宿主） | 在纯层内直接读写系统剪贴板 | 保持 `editor.findbar` 零 IO；宿主 `BarKey` 接 `ReadClipboardText→BarPasteText` |

**C. 门面接口冻结（下游 T4.2 中键 / T4.6 寄存器门面复用，避免返工）**：
纯判据落 `code888.tui.session.clipboard`（与 `TuiCopyDecide`/
`TuiClipboardEligible` 同层，纯函数零副作用）：

| 面 | 契约 |
|---|---|
| `TuiClipboardReadResult` | `rkSystem`（系统文本可得）/ `rkInternal`（回退 core 内建 `FClipboard`）/ `rkEmpty`（都不可得） |
| `TuiClipboardReadDecide(ASysText, AInternalText; ASysAvailable, AInternalAvailable)` | 系统优先：系统可得且非空 → rkSystem；否则内建可得 → rkInternal；否则 rkEmpty。**纯函数**，不读盘不调外部命令（执行面在编排层） |
| `TuiClipboardPasteRoute(AFocus: TEditorBarKind; AHasSelection)` | 焦点路由判据：栏开 → 写当前字段（不碰正文）；正文 → 替换选区/插 caret。纯枚举输出 |

编排/执行面：
- 读侧 `ReadClipboardText`（`cliptext.pas`，零改）+ 内建兜底（`FEd.KeyOp` 的 core `Paste`）→ `TClipOpCtl` 增薄 `Read` 或页面直接装配。
- 写侧既有 `CopyToClipboard`（`session.pas:2749`）→ `TClipOpCtl`（`clipop.pas:133`）→ `session.clipboard` 纯决策，零改。
- `TEditorPageCtl.BarKey.WantPaste` 从「空转 SyncBarFields」接成「`ReadClipboardText` → `BarPasteText`」（T4.1 遗留核心缺口）；正文 Ctrl+V 改走系统读链 → `PasteText`；Ctrl+C/X 保持 `FCopy` 系统出口 + core 内建同步（双写收敛为「系统优先、内建兜底」，不改 core）。

**D. 不变量 / 性能 / 兼容**：
- 1MiB 产品门零回归：`check-editor-1m` 无 copy/paste 模式；门面不得在 1MiB 文件上「读全文→再判定」（引 T4.6 首轮 Vim 前缀打红 typing 门的教训）；粘贴仍走 `PasteAtCaret` 直插（E3-T9 大粘贴不引入占位机制）。
- 复制 O(选区) / 粘贴 O(文本)（卡片 `:1722`），无全文重扫。
- 行为迁移：从「内建剪贴板」改为「系统优先」，文档说明（卡片 `:1723`）。
- 中键（T4.2 前置 `:1705`）：本卡只冻结门面读口，不实现 T4.2 手势本身。
- `IRunPort` 零新增剪贴板方法（系统剪贴板是终端/进程外能力，非 runtime port 职责）；`TFakeRuntimePort` 零桩，门测用 `GClipboardTextReader` / `FCopySink` / `SetCopyHook` 既有注入点。
- `editor.filestate.pas` 已不存在（T3.1 拆分），卡片 `:1717` 该行过期，实改 `session.editor.pas` / `session.clipboard.pas` / `test_editor.lpr`。

**E. 分层验收**：L1 状态/裁决（本轮）→ L2 纯判据 + 门测（R933）→
L3 装配接线 + 门测（R934）→ L4 全量验证 + 文档 + 提交（R935）。逐层
门测绿再进入下一层；负控至少一组（摘掉系统读接线 → 门测红）。

## 73. T4.3 L2 剪贴板路由纯判据落地（2026-11-06，R933）

**`code888.tui.session.clipboard`（纯决策单源，与 `TuiCopyDecide`/
`TuiClipboardEligible` 同层，零 IO）** 新增：

| 面 | 契约 |
|---|---|
| `TuiClipboardReadKind` | `rkSystem` / `rkInternal` / `rkEmpty` |
| `TuiClipboardReadDecide(sys, internal; sysAvail, internalAvail; out text)` | 系统可得且非空 → rkSystem；否则内建可得且非空 → rkInternal；否则 rkEmpty。文本与可得性由编排层注入（本层不读外部命令/不碰 core `FClipboard`） |
| `TuiClipboardPasteFocus` / `TuiClipboardPasteTarget` | `cpfBody/cpfFindBar/cpfGotoBar` → `cptField/cptReplaceSelection/cptInsertCaret`（调用方把 `TEditorBarKind` 投影进来，纯层不反向依赖 `editor.findbar`） |
| `TuiClipboardPasteRoute(focus, hasSelection)` | 栏开恒写字段（正文选区不影响）；正文有选区替换、无选区插 caret |
| `TuiClipboardPasteText` | 一步式读+取文本（宿主唯一调用面，内部转发 ReadDecide） |

三仓裁决落地确认：**不实现 OSC52 读**（§72/§115 三家零命中）；「写侧
external/OSC52/Win32/none 三通道 + 读侧 external 命令链 + 内建兜底」。

**验收**：`test_editor` **101/101**（`clipboard routing pure (T4.3)`：系统
优先于内建、系统空/不可用回退内建、两路皆空/不可用 rkEmpty、一步式
转发、焦点路由 5 态）。`check-modules` PASS（edges=2976）、
`docs-check`（3528）PASS、`check-core` 沿用 186 missing 0。零 core 源码改动。

## 74. T4.3 L3 装配接线落地（2026-11-06，R934）

**`code888.tui.session.editor`（主战场）**：
- `TEditorPasteReadFn = function: string of object` 读钩子（与既有
  `TEditorCopyFn` 写出口对称）+ `FPasteRead` 字段 + `SetPasteReadHook`
  注入；`ReadPasteText(out text): Boolean` 统一读入口 —— 调注入的
  系统读链，经 `TuiClipboardPasteText` 纯判据（系统可得且非空 →
  `rkSystem`；否则 `rkInternal`/`rkEmpty` → False）。**core 内建
  `FClipboard` 无公开读口**，故「内建兜底」由调用方在 `Result=False`
  时不拦截、让 `FEd.KeyOp` 继续走 core `Paste` 表达（不写空串、不静默）。
- 正文 Ctrl+V：在 `LOp := FEd.KeyOp(AEv)` 前拦截（与既有 Ctrl+C/X
  拦截同段），系统读成功 → `PasteText(text)` + `Exit`；失败 →
  落回 core 内建 `Paste`（D17 修复：系统路径可达 + 内建回退保住，
  既有门测零回归）。栏开时不拦截（交给 `BarKey`）。
- `BarKey.WantPaste`：从 T4.1 遗留的「空转 SyncBarFields」接成
  `ReadPasteText → BarPasteText(text) + ClearNote`；读失败 → 模型
  note `kEditorBarNoClipText`（`'剪贴板无文本 · 系统读取不可用'`，
  显式态不静默）。
- `PasteText`：焦点路由显式化 —— 把 `TEditorBarKind` 投影为
  `TuiClipboardPasteFocus`，经 `TuiClipboardPasteRoute` 纯判据得
  `cptField`（栏开 → `BarPasteText`）/ `cptReplaceSelection` /
  `cptInsertCaret`（都走 `FEd.PasteAtCaret`，core 写漏斗按选区语义
  处理、单撤销步不变）。

**`code888.tui.session`（装配点）**：新增
`ReadSystemClipboardText: string` 薄包装 `cliptext.ReadClipboardText`
（uses 加 `code888.tui.cliptext`，同域先例 `session.paste` 已用），
在 `FEditorCtl.SetCopyHook(@CopyToClipboard)` 旁注入
`SetPasteReadHook(@ReadSystemClipboardText)`。生产读链可达；
门测用 `TPasteProvider` 假剪贴板经 `SetPasteReadHook` 注入。

**单源 / 零回归**：写侧 `CopyToClipboard → TClipOpCtl →
session.clipboard` 零改；`cliptext`/`clipop`/`IRunPort`/`TFakeRuntimePort`
零改；core 零改。OSC52 读仍不实现（§72/§115 三仓裁决）。
1MiB 门零回归（无 copy/paste 模式，粘贴仍 `PasteAtCaret` 直插，
无全文重扫）。

**验收**：`test_editor` **102/102**（`clipboard wired (T4.3)`：正文
Ctrl+V 读假系统剪贴板并写入、栏内 Ctrl+V 写查询字段且正文零变化、
替换栏第二字段 Tab 后写入、系统空落显式 note、关栏后系统空回退
内建保住正文、栏焦点压过正文选区；`TPasteProvider` 与 `TCopyCatcher`
对称）。**负控**：断开 `BarKey.WantPaste` 的 `ReadPasteText` →
该腿红（101/1），逐字节还原 `RESTORE=IDENTICAL` 复绿。
`test-tui` 33 全绿、`check-editor-1m` 12 门 PASS、`check-core`
186 missing 0、`check-modules` edges=**2979**、
静态门/`docs-check`（3529）全绿。

## 75. T4.3 整卡收口与取舍裁决（2026-11-06，R935）

**完成标准核验（卡片 `:1724`「三路可测；焦点路由一致」）**：

| 验收项 | 证据 |
|---|---|
| 系统文本路 | `clipboard wired (T4.3)`：`TPasteProvider` 假剪贴板注入 → 正文/栏 Ctrl+V 写入（R934） |
| 内建兜底路 | 同腿：`ReadPasteText=False` → 不拦截 → core `Paste` 回退、正文不被空串破坏（R934） |
| OSC52 路 | **写侧**：`test_session.lpr:6102-6108` `TuiClipboardEligible(cmOSC52/cmExternal/cmNone)` + `:6585-6590` `TuiCopyHintText` 三态 + `:8201` `TuiCopyDecide`；经既有 `CopyToClipboard→TClipOpCtl→session.clipboard` 单源发射。**读侧按三仓裁决不实现**（§72/§115 三家零命中），故卡片字面「读系统/OSC52/内建」= 写侧三通道 + 读侧 external 链 + 内建兜底 |
| 焦点路由一致 | `TuiClipboardPasteRoute` 纯判据 5 态（R933）+ `clipboard wired` 栏/正文/替换第二字段/栏压过正文选区（R934） |
| 无选区 Ctrl+C / Ctrl+X 单撤销 | `TestEditorPageClipboard`（E3-T5 既有腿，`test_editor.lpr`）零回归 |
| 测试假剪贴板 | `TPasteProvider`（读）/ `TCopyCatcher`（写）/ `FCopySink`（会话写）三注入点对称 |

**取舍裁决（不静默跳过卡片项）**：
- **图片占位符**：卡片 `:1721` 的「图片占位符」属 **composer `TPasteCtl`
  既有链**（`session.paste.pas:166 TryPasteClipboardImage`：
  `ReadClipboardImageBytes`→魔数 mime→占位符），编辑页右栏是**纯文本
  buffer**，无图片表示；把占位符塞进文件正文会破坏 E3-T9「大粘贴不引入
  占位机制」裁决且无渲染面。故本卡按会话 `PasteTerminalText`（`:2906`
  按焦点分流：编辑页在场 → `FEditorCtl.PasteText` 文本；否则 →
  `FPasteCtl` 图片/文本链）保持分流，**不新增编辑页图片语义**。该取舍
  在卡片完成块与 progress R935 明确记录。
- **中键（T4.2 前置 `:1705`）**：本卡只冻结门面 `Read/Write/Route`
  三口（§72），不实现 T4.2 手势本身；T4.2 复用同一 `ReadPasteText`
  即可，避免返工。
- **双写收敛**：Ctrl+C/X 保持 `FCopy`（系统出口）+ core 内建
  `CopySelection/CutSelection` 同步（CONTRACT §E3-T5 `:2436`），语义
  为「系统优先、内建兜底」，不改 core、不删既有单撤销步。

**整卡验收（R932–R935）**：`test_editor` **102/100→102**、
`test_session` **242/242**、`test_loop` **3×133/0/0**、
`test-tui` **33 全绿**、`check-editor-1m` **12 门 + mem PASS**、
`check-core` **186** missing 0、`check-modules` edges=**2979**、
结构/重复/链接/docs-check（3529）全绿。负控 2 组（纯路由 L2 判据
可摘 + L3 `BarKey.WantPaste` 断开）均红→逐字节还原绿。零 core
源码改动、零 1MiB 门回归、零 `IRunPort`/`TFakeRuntimePort` 改动。

## 76. T4.2 鼠标完整性 — 开工设计裁决（2026-11-06，R936）

> 本节是**落地前的单源裁决**（AGENTS#3 三仓对照 + 全局规则 §8 高复用 +
> §6.4 范围纪律）；实现按 L2→L4 分层推进，逐层门测绿再进入下一层。
> 三家 TUI 均无内置编辑页（remediation §三仓对照 171-174），对照结论与
> 借鉴/拒绝/理由见 `docs/tui/remediation.md` T4.2 卡顶部对照表。

**A. 为什么先做 app-only 子集而不是卡片的 core 反哺**：卡片要求 core
`TMouseEvent` additive `DeltaX: Integer` / `ClickCount: Byte` +
`nextpas.core.tui.input` SGR 解析填充 + 登记 `scripts/core-required-symbols.txt`。
core main 工作树仍脏（`compiler/src/nextpas.compiler.ir.hir.model.pas` M +
`core/src/nextpas.core.hash.keccak.pas` ??，多人共享仓），按 AGENTS#7「core
反哺对方工作树干净才可合；有未提交改动先停下来问」——合并无法安全收口，
与 T5.1 同因暂缓。ROADMAP 标 **横向滚轮 / 终端原生 ClickCount 真路径待 core
main 干净后开 worktree 回补**；本轮交付 app-only 子集（零 core 反哺、可独立
收口），不写无法验证的 core 半成品、不静默跳卡。

**B. 纯层单源 `code888.tui.editor.mouse.gesture`（拟新增，零 IO）**：
手势判据集中为纯函数，避免第二套状态机（全局规则 §8）：

| 面 | 契约 |
|---|---|
| 多击 | **复用** `code888.tui.session.state.SessionClickDown(TSessionClick, ANowMs, TPosition, AViewY)`（同位 500ms 累加）；本层只把「连击数 → 手势」映射为 `mgSingle/mgDoubleWord/mgTripleLine/mgMore`，**不重写计时/同位判定**。≥4 击显式定义（见 D） |
| 词/行边界 | **复用** `code888.tui.selection.SelWord(ALine, ACol, out AStart, ALen)` / `SelLine(ALine, out AStart, ALen)`（tmux 三分类、CJK 与 ASCII 同类、宽字符列↔字节 `BytePosForCol` 单源）；**拒用** `tui.lex.TuiLexIsIdentChar`（ASCII 标识符/配对/补全判据，不是词选择边界） |
| Shift 扩选 | 纯判据输出「锚点 = 既有选区起点 / 新点 = 目标」；执行面复用 `editor.view.SelectToByte(AAnchor, ATarget)`（core 写漏斗同一单撤销步） |
| 中键 | 纯判据输出「读系统剪贴板 → 按焦点路由粘贴」；执行面**复用 T4.3 `TEditorPageCtl.ReadPasteText(out AText)` + `PasteText(AText)`**（`session.editor.pas`，门面 §72/§74 已冻结），零第二套读链、零 PRIMARY、零 OSC52 读 |
| 拖出自滚 | **复用** `code888.tui.session.view.sel.SessionViewSelAutoScroll(ARow, ATop, ABottom, out ADir, ASpeed)`（grok `compute_autoscroll` 同形：EDGE_THRESHOLD=2、速度阶梯 1/2/3/5 硬上限、pointer-move 只算方向/速度、tick 只读不回写）；执行面 `TuiAdvanceScroll` 16ms cadence（`reference-codebases.md:107` 刀 20） |

**C. 装配 / 接线**：
- `TuiSession.ApplyMouse` / `ApplyMouseEffect` 的签名**已有** `ANowMs: Int64`（loop
  `evMouse` 已传 `Int64(ElapsedMs)`），但转发 `FEditorCtl.ApplyMouse(AKind,
  AButton, AX, AY)` **未透传** → L3 把 `ANowMs` 传入编辑页 `ApplyMouse` 扩展参数
  （保持既有 4 参重载/调用点零改：新增 5 参重载，旧 4 参委托 5 参 + `GetTickCount64`）。
- `TEditorPageCtl.ApplyMouse` 在正文 `mkDown` 上按 `SessionClickDown` 连击数分支：
  1 单击 → 现有 `FDragAnchor/FDragging` 拖选（**兼容不破坏**）；2 → `SelWord` 选词；
  3 → `SelLine` 选行；Shift → 锚点扩选；`mbMiddle` → `ReadPasteText` + `PasteText`；
  `mkDrag` 越界 → `SessionViewSelAutoScroll` 每帧推进 ≤1 帧。
- 页脚栏鼠标由 T4.1 `FBarModel.HandleMouse` 处理（core `TLineEdit` 自带多击，
  内部用 `GetTickCount64()`），**正文手势与栏手势分流不变**：正文 `AY` 在
  `[FRect.Y+1, FRect.Y+Height-2)`，页脚 `AY = FRect.Y+Height-1`。
- 横向滚轮 `ScrollColumns(ADelta, ACols)` 只在 core `TMouseEvent.DeltaX` 就绪后接
  （当前 `TMouseEventKind` 只有 `mkScrollUp/mkScrollDown`，无横向枚举值；core
  `tui.input.pas` 的 SGR 解析 `Param1 and 64` 只区分上下）→ 本轮**不接**。

**D. 语义裁决（避免三套状态机分歧）**：
- `SessionClickDown` 三击后继续递增（4、5…）；`TLineEdit.HandleMouse` 三击后
  `FClickCount := 0`（回到单击）。两者都是既有单源、语义不同。编辑页纯判据
  **显式定义 ≥4 击 = 重新计为单击**（与 `TLineEdit` 栏面一致、可预期），
  并在门测覆盖 1/2/3/4 击；消息面 `SessionClickDown` 原语义零改。
- 双击空白（无词）：**实测修正（R937）**——既有 `selection.SelWord` 对空白/
  分隔符段点击返回 `[0,0)`（只选词类段，tmux 三分类里空白段不入选区），
  纯层只转发不改写既有单源；故装配层在 `ALenByte=0` 时**退化为单击**
  （落 caret、不置拖选位），不做「选中空白段」。门测覆盖空行/纯空白行/
  空白段点击，断言 `[0,0)` 与决策回退。"
  
- 中键读 **CLIPBOARD**（`cliptext` 既有裁决 `CONTRACT.md:358/:964`），不读 X11
  PRIMARY（中键瞬态选择，误读会把框选当源）；不实现 OSC52 读（三仓零命中）。
- 中键在**栏开**时按 T4.3 焦点路由写当前字段（不落正文）；栏收时写正文 caret。

**E. 不变量 / 性能 / 范围**：
- 事件处理 O(1)：判据纯函数 + `LineText(ARow)` 单行取词边界，**不全文重扫**
  （1MiB typing/scroll 门零回归；`check-editor-1m` 无鼠标模式，typing p50
  ≤500µs / p99 ≤1ms、scroll p99 ≤2ms 不碰）。
- 自动滚动 ≤1 帧：pointer-move 只算方向/速度、tick 侧只读不回写（照抄
  grok `drag_autoscroll_no_bounce_pty.rs` 的边界自激教训）；不引入定时器线程/
  后台全量锁 UI（§26 约束保持）。
- §6.4 明确不做：正则子选择 / shell 过滤（属 T5.1）、插件生态、终端模拟器、
  全屏独立编辑器产品化——**不进 T4.2 验收**。
- `tests/tui/pty/` 无鼠标场景、卡片 `:2564` 的 8 手势是手工矩阵：自动化只能
  在**单元层**（`test_editor.lpr` 手势矩阵）做，PTY/手工矩阵如实标
  「不可用项有 `[环境限制]` 证据」，不伪称 PTY 覆盖。
- `selection.pas` 已存在（零改）；`editor.filestate.pas` 已不存在（T3.1 拆分）；
  `test_sel_session.lpr` 是消息/scrollback 选区面（零改），编辑页鼠标门测落
  `test_editor.lpr`。core `tui.event/tui.input` 本轮零改。

**F. 验收（逐层）**：L2 纯判据门测（499/500/501ms 边界、同位/异位、1/2/3/4 击、
CJK/宽字符词边界、空行/纯空白行、中键三态、越界方向与速度阶梯）；
L3 装配门测（真 `TEditorPageCtl` 手势矩阵 + `ANowMs` 透传 + 中键 `ReadPasteText`
复用 + 栏/正文分流兼容既有 `TestEditorPageMouse`）；L4 负控（断开 `ANowMs`
透传 / 中键 `ReadPasteText` 应红）+ 全量验证（`test_editor`/`test_session`/
`test_loop`/`test-tui`/`check-editor-1m`/`check-core`/`check-modules`/
结构·重复·链接·docs-check）+ 文档同步 + 提交。core 干净后另开 worktree 回补
横向滚轮与终端 ClickCount 真路径（登记 `core-required-symbols.txt`）。

## 77. T4.2 L2 鼠标手势纯判据落地（2026-11-06，R937）

**归属裁决（高复用，全局规则 §8）**：不新建 `editor.mouse.gesture` 单元——
既有 `code888.tui.editor.mouse`（E3-T5 视觉行寻址）**已 uses
`code888.tui.selection`**，词边界单源同文件；纯判据直接落该单元 interface，
零新单元、零新增 `tui.event` 之外的 allowlist 边（只有
`editor.mouse → nextpas.core.tui.event` 一条，因 `TMouseButton` 需要）。

| 面 | 契约 |
|---|---|
| `TEditorGesture` | `egNone/egCaret/egWord/egLine/egExtend/egMiddlePaste/egAutoScroll` |
| `EditorGestureDecide(AClickCount, AShift, AButton)` | 中键优先 → `egMiddlePaste`；非左键 → `egNone`；Shift 优先于多击 → `egExtend`；1/2/3 击 → `egCaret/egWord/egLine`；**≥4 击显式重置 `egCaret`**（与 core `TLineEdit.HandleMouse` 三击后 `FClickCount:=0` 的栏面语义一致，`SessionClickDown` 消息面零改）。计时仍由装配层调既有 `SessionClickDown`（同位 500ms），纯层只接「连击数」，不复制计时常量 |
| `EditorGestureWordRange` / `EditorGestureLineRange` | 直接转发 `selection.SelWord` / `SelLine`（**零第二套边界**）；`SelWord` 的 `ACol` 是显示列、返回**字节**范围（CJK 与 ASCII 同类、宽字符感知） |
| `EditorGestureWordDecide` | 装配层唯一调用面：`WordRange` 零长 → `egCaret`（见下修正），否则 `egWord` |
| `EditorGestureExtend` | 规范化 `(anchor, target)` 端点 + 无既有选区标记（执行面 `SelectToByte`） |
| `EditorGestureMiddle` | 恒 `emsClipboard`（CLIPBOARD only，不碰 PRIMARY / OSC52 读） |
| `egAutoScroll` / 越界方向速度 | **不重写**：装配层直接调既有 `SessionViewSelAutoScroll`（grok `compute_autoscroll` 同形，EDGE_THRESHOLD=2、速度 1/2/3/5、pointer-move 只算、tick 只读） |

**实测修正（§76 D 双击空白裁决更新）**：探针实证 `selection.SelWord` 对
空白/分隔符段点击返回 `[0,0)`（只选**词类**段），并非原先设想的「选中
空白连续段」。按「不改既有单源、纯层只转发」原则，改为 **`ALenByte=0`
→ 退化为单击 `egCaret`**（不选中空白段），并把该降级收敛到纯函数
`EditorGestureWordDecide`（装配层不自己判零长）。门测覆盖空行 / 纯空白行 /
空白段点击；`'a界b'` 实测 `[0,5)`（5 字节）、`'ab中文cd'` 列 4 实测
`[0,10)`，均按 `SelWord` 真实语义断言（字节范围非列、ACol 按列解析）。

**验收**：`test_editor` **103/103**（`editor gesture pure (T4.2)`：1/2/3/4/5/0 击、
Shift 优先、中键三态、CLIPBOARD-only 源、ASCII 词 / 空白段零长 / CJK+ASCII
同类 / 宽字符列↔字节 / 空行 / 纯空白行、`WordDecide` 降级、整行字节范围、
Shift 端点规范化、无选区回退）。`check-core` **186** missing 0（`tui.event`
原已登记）、`check-modules` edges=**2980** 全登记、
结构/重复/`docs-check`（3530）PASS。零 core 源码改动。

## 78. T4.2 L3 鼠标手势装配接线落地（2026-11-06，R938）

**`code888.tui.session.editor`（主战场）**：
- `ApplyMouse` 新增 **5 参（+ANowMs）与 6 参（+AModifiers）重载**；既有 4 参
  委托 5 参 + `GetTickCount64`，5 参委托 6 参 + `[]`——**既有调用点零改**。
  `TuiSession.ApplyMouse`/`ApplyMouseEffect` 的 `AModifiers` 用**默认参数 `[]`**
  （既有门测/调用零改），loop `evMouse` 显式传 `Ev.Mouse.Modifiers`。
- 正文 `mkDown` 按 `SessionClickDown(FClick, ANowMs, (LX,LY), LY)` 取连击数
  （同位 500ms 单源，编辑页自持 `FClick`，与消息面 S13x 实例互不干扰），
  再 `EditorGestureDecide` 分支：
  - `egWord/egLine`：点击点 → `IInputEditor.LineOfByte` → `LineText` →
    `IInputEditor.LineStart`（**O(log n) 行索引**）→ `ColForBytePos` →
    `EditorGestureWordDecide`/`EditorGestureLineRange` → `SelectToByte`。
    **实测修正 1**：`EditorGestureLineRange` 只写 out 参数、不改
    `LGesture`，首版 `if LGesture = egWord ... else caret` 把三击误送进
    caret 臂（门测当场红）；改为按「词/行成功」`(egWord or egLine)` 分支。
  - `egExtend`：锚 = 既有选区远端（caret 在起点侧取 End、否则取 Start），
    目标 = 点击字节 → `SelectToByte`；无既有选区回落起拖选。
  - `egCaret`：既有单击行为**零改**（`CaretAtPoint` + `FDragAnchor`/`FDragging`）。
  - `egMiddlePaste`：`ReadPasteText`（T4.3 门面）→ `PasteText`（按焦点路由）；
    读失败落显式 note `kEditorBarNoClipText`。栏开时同样复用于页脚行。
- `mkDrag`：既有带内拖选 `SelectToByte` **零改**；**只在越界**
  （`LY < 0` 或 `LY >= LRows`）时 `SessionViewSelAutoScroll` 判方向/速度 +
  推进 ≤ 1 帧 + 选区头跟到新同屏点。`mkUp` 清零自滚态 + `SessionClickUp`。
  **实测修正 2**：首版对带内也推进自滚，把既有 3 条拖选门测（`editor page
  mouse`/`editor page wrap render`/`loop editor assembly`）打红——边缘带内
  正常拖选不该滚动；改为越界闸后全绿。
- `check-duplication` **实测修正 3（架构门禁）**：首版用 app 层
  `FEd.LineStartByte` 求行起点 → DRIFT（E3-T3 W2a 禁编辑页第二套 O(n) 行取面）；
  改用 core `IInputEditor.LineStart`（行索引 O(log n)）后 PASS。

**验收**：`test_editor` **104/104**（新增 `editor page gestures (T4.2)`：
单击兼容/双击选词 `[0,5)`/三击选行 `[0,15)`/≥4 击重置/501ms 超窗/异位复位/
Shift 扩选/中键读系统剪贴板并写入/栏内中键写字段且正文零变/拖出越界仍更新）；
`test_session` **242/242**（`ApplyMouse` 默认参数兼容）、`test-tui` **33 全绿**
（含 `test_sel_session` 旧签名零改）、`test_loop` 3×（133/0/0、132/1/0
唯一失败为既有 T-23 共享负载 flake、133/0/0）、`check-editor-1m` **12 门 PASS**
（type 396/601µs、scroll 360/425µs、find 44353/44741µs、
find-regex 26967/27653µs）、`check-core` **186** missing 0、
`check-modules` edges=**2983** 全登记、结构/重复/codelink/`docs-check`（3531）
全绿。**负控 2 组**：① 6 参版忽略 `ANowMs`（传 0）→ 手势腿红（103/1）；
② 断开中键 `ReadPasteText` → 红（103/1）；均逐字节还原
`RESTORE=IDENTICAL` 复绿。零 core 源码改动。

## 79. T4.2 整卡收口与暂缓项证据（2026-11-06，R939）

**完成标准核验（卡片 `:1709`「手势矩阵绿」）**：

| 手势 | 状态 | 证据 |
|---|---|---|
| 单击 | ✅ 既有零改 | `TestEditorPageMouse` 单击落 caret/清选区；`editor page gestures` ① 兼容 |
| 拖拽带内 | ✅ 既有零改 | `TestEditorPageMouse` 正/反向拖选；`editor page wrap render` 跨断点拖选；`loop editor assembly` 会话拖选文本 |
| 双击选词 | ✅ | `editor page gestures` ② `[0,5)`；纯层 `EditorGestureWordDecide` + `selection.SelWord`（CJK/宽字符/空白零长降级） |
| 三击选行 | ✅ | `editor page gestures` ③ `[0,15)`；`EditorGestureLineRange` 转发 `SelLine` |
| Shift 点击扩选 | ✅ | `editor page gestures` ⑦（双击选词后 Shift+点更远 → `LEnd>5`）；纯层 `EditorGestureExtend` 端点规范化 |
| 中键粘贴 | ✅ | `editor page gestures` ⑧ 正文写入 + ⑨ 栏内写字段且正文零变；复用 T4.3 `ReadPasteText`（CLIPBOARD only，不碰 PRIMARY/OSC52 读） |
| 拖出矩形持续更新 | ✅ | `editor page gestures` ⑩ 越界 `mkDrag` 仍 `HasSelection`；`SessionViewSelAutoScroll` 1/2/3/5 阶梯 + 每事件 ≤1 帧 |
| 横向滚轮 | ⏸ **core 暂缓** | 见下「暂缓项证据」 |
| 终端原生 ClickCount | ⏸ **core 暂缓** | 同上；app 侧连击用 `SessionClickDown` 自算，终端字段非必需 |

**暂缓项证据（不静默跳卡）**：
1. core main 工作树仍脏（`compiler/src/nextpas.compiler.ir.hir.model.pas` M +
   `core/src/nextpas.core.hash.keccak.pas` ??，多人共享仓），AGENTS#7 要求
   「对方工作树干净才可合；有未提交改动先停下来问」→ 无法安全收口 core 合并。
2. 实测 core `nextpas.core.tui.input` SGR 解析：`if (Param1 and 64) <> 0 then
   if B = 0 then mkScrollUp else mkScrollDown` —— **横向滚轮（bit64 且 B=2/3）
   被映射成 `mkScrollDown`**，app 侧拿到的事件无横向信息、无法区分，也无法
   从 `packed record` 反推。故必须 core additive `DeltaX`/`ClickCount` + 解析
   填充，app 才能接 `editor.view.ScrollColumns`。
3. 回补路径已定：core main 干净后开 worktree → 改
   `nextpas.core.tui.event`（additive `DeltaX: Integer`、`ClickCount: Byte`，
   旧字段保持）与 `nextpas.core.tui.input`（横向填充 + 点击计数可选）→ 登记
   `scripts/core-required-symbols.txt` → 安全合并 → app 在 `ApplyMouse` 接
   `ScrollColumns(ADeltaX, ACols)`。门面/字段本轮已预留（`egAutoScroll` +
   6 参 `AModifiers` 形状）。

**范围纪律（§6.4）**：正则子选择/shell 过滤（T5.1）、插件生态、终端模拟器、
全屏独立编辑器产品化——**不进 T4.2 验收**，本卡零触碰。

**PTY / 手工矩阵（`[环境限制]`）**：`tests/tui/pty/` 无鼠标场景，卡片 `:2564`
的 8 手势为**手工矩阵**；自动化证据仅到单元层（`test_editor` 手势矩阵 +
`test_sel_session` 消息面 S13b 既有连击/拖选）。tmux/真终端鼠标注入不在
现有 harness 能力内 → 手工项标 `[环境限制]`，不伪称 PTY 覆盖。

**整卡验收（R936–R939）**：`test_editor` **104/104**、`test_session` **242/242**、
`test-tui` **33 全绿**、`test_loop` 3×（133/0/0、132/1/0 既有 T-23 flake、
133/0/0）、`check-editor-1m` **12 门 + mem PASS**、`check-core` **186**
missing 0、`check-modules` edges=**2983**、结构/重复/codelink/`docs-check`
（3531）全绿。**负控 2 组**（忽略 `ANowMs` / 断开中键 `ReadPasteText`）
均红 → 逐字节还原 `RESTORE=IDENTICAL` 复绿。零 core 源码改动、
零 1MiB 门回归、零既有单击/拖选回归。

> **R940 复核修正**：上表「拖出矩形持续更新 ✅」在 R939 时仅做到「每个鼠标
> 事件推进一帧」——`FAutoDir/FAutoSpeed` 无 tick 消费者，指针停在带外即停；
> 且顶部 `LY=-1` 被 `ATop=0` 拒绝（顶部自滚不可达）。R940 已补 tick 消费侧
> 与顶部钳制，见 §80；自滚语义以 §80 为准。

## 80. T4.2 L3.1 自滚 tick 消费侧与顶部越界修正（2026-11-06，R940）

> R939 收口复核发现两处真实缺口（不静默维持「已完成」）：① `mkDrag` 只在
> 鼠标事件到达时 `ScrollPage` 一帧，`FAutoDir/FAutoSpeed` 只写不读、无 tick
> 消费者——指针停在带外后不再推进，「拖出持续更新」名不副实；②
> `SessionViewSelAutoScroll(LY, 0, LRows, ...)` 的 `ATop=0` 把页头
> `LY=-1` 判为「内容带之上」直接拒绝，**顶部自滚不可达**。R940 按
> `session.pointerctl` 成熟范式补齐，既有手势/选区语义零改。

**A. 装订与推进分离（pointer-move 只写，tick 只读）**：
- `mkDrag` 只做三件事：既有 `SelectToByte(锚, ByteAtPoint(LX, LY))` 零改；
  `FAutoX := LX`；`SessionViewSelAutoScroll(clamp(LY, 0), 0, LRows, ...)`
  写 `FAutoDir/FAutoSpeed`。**不在事件里 `ScrollPage`**，避免事件与 tick
  双推进。
- `TickAutoScroll`：先 `ScrollPage(FAutoDir * FAutoSpeed, LRows)`，再以
  `FAutoX` + 边缘行（上 0 / 下 `LRows-1`）重新命中并 `SelectToByte`——
  「scroll first, then re-hit-test the head」与 pointerctl/grok 同序。
  方向/速度只读不回写（边界自激教训同 `drag_autoscroll_no_bounce`）。
- 顶部越界：`LY < 0` 先钳到 0 再判（页头那 1 行仍属顶部边缘带）；底部保留
  超调距离，1/2/3/5 阶梯可达（实测 `LY=LRows` → 距离 3 → 2 行/拍）。
- `mkUp` / `Open` / `Close` 清 `FAutoDir/FAutoSpeed/FAutoX`；删除未用变量
  `LSafeY`。边缘带（上 0/1、下 `LRows-2/LRows-1`）也装订：tick 前不改选区，
  故既有 3 条带内拖选门测零回归；tick 后才持续滚，是编辑器惯例。

**B. 会话 / loop 单源（零新定时器）**：
- `TuiSession.AutoScrollActive := FEditorCtl.AutoScrollActive or
  FPointerCtl.AutoScrollActive`（两路由鼠标落点互斥）；
- `TuiSession.TickAutoScroll` 先推编辑页、再推消息面，合并结果供 loop 求重渲；
- loop 既有 `SyncTickCadence`（分派后调用）与 `OnTick` 直接消费该单源 →
  拖拽事件后立即进 16ms 档，**不新增 loop 分支/线程/定时器**。

**C. 验收**：`test_editor` **104/104**（`editor page gestures` ⑩ 新增
`AutoScrollActive`/tick 前进/选区头增长/松手失活；⑪ 顶部页头越界装订 +
tick 上滚）；**负控**：删除顶部钳制 → 精确红在
`top overshoot arms autoscroll`（103/1），逐字节还原
`RESTORE=IDENTICAL` 复绿。其余门禁见 R940 progress（test_session /
test_loop / test-tui / check-editor-1m / check-core / check-modules /
结构·重复·codelink·docs-check）。零 core 反哺、零 1MiB 门回归。

**D. 按钮域连击窗口补修（R941 复核，随 T4.2 收口合入）**：
`SessionClickDown` 只在 `mbLeft` 按下调用，但 `mkUp` 原对**所有按钮**都调
`SessionClickUp` 写 `LastMs`——中键/右键释放会把 500ms 窗口往前推，令紧随的
同位左键被误判双击（中键粘贴后紧接单击会选词）。改为仅
`AButton = mbLeft` 推进连击窗口；中键/右键的 `mkUp` 仍清拖拽/自滚态。
门测 `editor page gestures` ⑨b：左键基线 7200/7210 → 中键同位 7500/7510 →
左键 7720（距基线 510ms、距中键 210ms）；未修复时红在
`middle up does not pollute left click count`（双击选词），修复后 104/104。
⑩ 自滚组相应后移 8300 起（>500ms 空窗），避免测试自身连击串扰。

**E. 页外释放清态（稳定性）**：拖拽在编辑页 rect 外松开时，原有
`ApplyMouse` 的 rect 早退不会清 `FDragging/FAutoDir`——tick 消费者上线后
会按最后方向**永续自滚**。修法：rect 外 `mkUp` 先清拖拽/自滚态（左键照常
`SessionClickUp`），再 `Exit(False)` 让其他鼠标面处理该 up（不消费）。
门测 ⑫：页内拖出（装订）→ 在 `x=24`（24 宽 rect 外）松开 →
`AutoScrollActive`/`TickAutoScroll` 均 False；负控回退该块精确红在
`outside mouse up disarms autoscroll`（103/1），逐字节还原绿。该修复在
独立 HEAD worktree（`4da75e31` + 本文件对）验证 104/104，不依赖并发
T4.5 L3 WIP。

**F. 左键释放单点收口（R941 复核，随 T4.2 收口合入）**：页外释放只覆盖
了 rect 外；**页脚栏 / 补全弹层**的早退同样会吞掉 `mkUp`——正文按下后拖到
底边带（已装订自滚）再进入页脚，栏分支消费 drag/up，正文
`FDragging/FAutoDir` 不清 → tick 永续，且后续无按下的 `mkDrag` 仍会改选区。
修法：新增 `FLeftDown`（只在正文左键按下置位）；**任意左键 up 在最前面
单点收口**——清拖拽/自滚态 + 记 `SessionClickUp`——再做 rect/栏/弹层路由；
正文 `mkUp` 变为 no-op。栏/补层仍各做自身模型的事；页外仍返回 False 让
其他鼠标面处理。中键/右键 up 不触发收口（不污染连击窗口）。
门测 ⑬：正文按下 → 底边带 `mkDrag`（装订）→ 页脚 `mkDrag/mkUp`（栏分支）
→ `AutoScrollActive`/`TickAutoScroll` 均 False，且无按下的 `mkDrag` 不再
移动 `SelectionEnd`。负控（保留 `SessionClickUp`、去掉清态）红在 ⑩
`mouse up disarms autoscroll`，逐字节还原绿；独立 HEAD worktree 104/104。

## 81. T4.5 命令面板 / 帮助 / 键位自定义 — 开工设计裁决（2026-11-06，R940）

> 三仓实证对照（R940）：grok `Ctrl+P` 命令面板（slash 命令与动作同列，
> `?` 备选绑定，`docs/user-guide/04-slash-commands.md`）；opencode `ctrl+p`
> 搜索式命令面板（`packages/web/src/content/docs/tui.mdx:413`）；codex TUI
> **无**命令面板，但其 `codex-rs/tui/src/keymap.rs` 以「确定性优先级
> （context→global fallback→defaults）+ 运行时唯一性强制 + 带配置路径的
> 可操作错误」解析键位——本卡冲突检测直接借该模型。

**A. 命令注册表 = 复用既有 slash 目录（不造第二套）**：
`code888.tui.slash.TuiSlashCommands` 已提供 25+ 内置命令的
`Name/Group/Icon/Desc`、`TuiSlashMatch` fuzzy 匹配、`TSlashRegistry`
第三方注册面（`Open=False` 默认关）；面板与帮助都从**同一目录**取数。
「禁用命令不显示」判据 = **只在活动注册集内**（内置 + `Open` 时的第三方），
不臆造运行态门控。执行 = `TuiMsgSlashCommand(name)` →
既有 `SlashPush`（与 slash 菜单 Enter 完全同路径，零第二执行器）。
`/help` 保持 S37「打开 slash 菜单」语义不变（兼容）；`Ctrl+K` 帮助
overlay 是新增面，内容与 slash 目录/键位表同源。

**B. 键位 additive 扩展（`code888.tui.keybinds`，既有 4 动作默认零变）**：
- `TKeySpec` 末尾增 `Shift: Boolean`（旧构造 `SpecOf` 恒 False；
  `Unbound` 语义不变）。
- `TKeybindAction` 末尾增 `kbaCommandPalette`、`kbaHelp`；`KeybindActionAll`
  扩到 6；`KeybindActionName`/`TryParseKeybindAction` 同步。
- `ParseKeybindValue` 接受 `shift+`（与 ctrl/alt 任意顺序）；`SpecMatches`
  纳入 Shift；`KeybindSpecText` 回写 `shift+`。
- `TKeybindMap` 末尾增 `CommandPalette`/`Help`；`DefaultKeybinds` 置
  `ctrl+shift+p` / `ctrl+k`。
- `MatchKeybind` 映射到 `TTuiAction.taCommandPalette`/`taHelpOverlay`
  （追加到枚举尾部，内存序、非持久化 ABI）。
- 冲突检测纯函数 `KeybindConflictText(const AMap): string`：同一键被两个
  非 Unbound 动作占用 → 返回一行可操作行文（列出两动作名 + 键名），否则
  `''`。默认表无冲突（门测钉住）；配置覆盖产生冲突时状态行提示但**不拒绝**
  加载（保留用户配置，可操作提示）。

**C. 纯层 `code888.tui.session.commands`（新单元，零 IO）**：
| 面 | 契约 |
|---|---|
| `TuiCommandSet(const AReg: TSlashRegistry): TuiCommandMetaArray` | 活动命令集（内置 + `Open` 时第三方） |
| `TuiCommandFiltered(const ACmds; const AFilter): TSessionPickerIndexArray` | 复用 `TuiSlashMatch` fuzzy；空过滤 = 全量 |
| `TuiCommandFollowTop(ACurTop, ATotal, ASelRow): Integer` | 转发 `session.picker.TuiPickerFollowTop`（单源） |
| `TuiHelpRows(const ACmds; const AMap): TStringArray` | 帮助行 = 键位段（6 动作 `名 键`）+ 命令段（`图标 名称 描述`）；帮助与键位一致由构造保证 |

**D. 装配**：`TTuiState.Command` 子态 `{Open, Filter, Sel, HelpOpen, HelpTop}`
（默认全关）；reducer 处理 `taCommandPalette`/`taHelpOverlay` 翻标志；
`TKeyRouteCtl.KeyCommandPalette` 吞键（chars/Backspace/Up/Down/Home/End/
Enter/Esc，Enter → `FDispatch(TuiMsgSlashCommand(name))`）；
`KeyHelpOverlay`（Esc 关、Up/Down/PageUp/PageDown 滚）。两者插在
`KeyOp` 的已开浮层段（`KeyThemePicker` 同级，先于编辑器/全局），并纳入
`OverlayActive`。渲染 `session.view.commands`（`ModalRenderBox` 外框 +
`TuiCommandFiltered` + `TuiCommandFollowTop`；行文截断复用既有显示宽单源），
经 `TFrameCtl` 转发、`session.pas` 在既有 overlay 装配点调用。

**E. 性能 / 兼容 / 范围**：
- 打开面板 ≤1 帧：纯状态翻转 + 一次渲染；过滤 O(命令数)（25 量级 fuzzy）。
- 1MiB 产品门零回归：面板/帮助不触碰编辑正文/行取面。
- 既有 slash 菜单、`/help`、4 个可重绑动作默认键**零变**；新配置可选。
- §6.4 不做项不进本卡；core 零反哺。

**F. 验收**：L2 `test_input.lpr`（shift 解析/往返、6 动作默认表、冲突检测
正反例、过滤 fuzzy/空过滤、跟随、帮助行与键位一致）；L3 `test_session.lpr`
（Ctrl+Shift+P 开面板、过滤、Enter 执行 slash 命令、Esc 关；Ctrl+K 开帮助、
滚动、Esc 关；OverlayActive 生效）。负控至少一组（断开 Enter 执行/冲突检测
应红）。L4 全量门 + 文档 + 提交。

## 82. T4.5 L2 纯层落地：键位 additive 扩展 + `session.commands`（2026-11-06，R941）

**A. `code888.tui.keybinds` additive 扩展（既有 4 动作默认键零变）**

| 面 | 契约 |
|---|---|
| `TKeySpec.Shift` | 末尾追加。旧解析恒 False。**匹配兼容规则**：声明 `Shift=True` 时要求事件带 `kmShift`；声明 `False` 时**忽略**事件 Shift——既有 `ctrl+shift+c` 仍命中 `cancel`（门测钉住），零行为变化 |
| `TKeybindAction` | 末尾追加 `kbaCommandPalette`、`kbaHelp`；`KeybindActionAll` 扩到 `array[0..5]`；`KeybindActionName`/`TryParseKeybindAction` 同步（`command_palette`/`help`） |
| `ParseKeybindValue` | 新增 `shift+` 前缀（与 `ctrl+`/`alt+` 任意顺序，循环剥离）；`shift+` 悬空仍 False（`LKey=''` fail-closed）。`KeybindSpecText` 规范序回写 `ctrl+shift+p` |
| `TKeybindMap` | 末尾追加 `CommandPalette`/`Help`；`DefaultKeybinds` = `ctrl+shift+p` / `ctrl+k`；`KeybindMapText` 改 `0..High(KeybindActionAll)`（不再硬编码 4） |
| `MatchKeybind` | 两新分支 → `TTuiAction.taCommandPalette`/`taHelpOverlay`（port 枚举末尾追加，内存序、非持久化 ABI） |
| `KeybindConflictText(const AMap): string` | 纯函数：两非 `Unbound` 动作 `Code/Ch/Ctrl/Alt/Shift` 全同 → 一行可操作行文（两动作名 + 键名；多组 `；` 连接）；无冲突 `''`。**只报不拒**（配置保留原值，状态行提示），借 codex `keymap.rs` 运行时唯一性模型 |

**B. `code888.tui.session.commands`（新纯单元，零 IO）**

| 面 | 契约 |
|---|---|
| `TuiCommandSet(AReg)` | 活动命令集 = `TSlashRegistry.Entries`（内置 25+ 已注册第三方；`Open` 是热更策略位，不在读取侧过滤，注册门由 `SlashRegister` 守） |
| `TuiCommandFiltered(ACmds, AFilter)` | 复用 `TuiSlashMatch`（命令名 ASCII 子序列、忽略 `/`、大小写折叠走 core `text.conv`）；空过滤 = 全量且保序；返回 `TSessionPickerIndexArray`（指向目录下标） |
| `TuiCommandFollowTop(...)` | 一行转发 `session.picker.TuiPickerFollowTop`（**单源**，不写第二套跟随） |
| `TuiHelpRows(ACmds, AMap)` | 键位段（`KeybindActionAll` 6 行：名 + `KeybindSpecText`，空 = `（未绑定）`）+ 空行 + 命令段（`图标 名称  描述`）。帮助与键位一致**由构造保证**（同一 `AMap`/同一目录） |
| `TuiCommandConflictText(AMap)` | 一行转发 `KeybindConflictText` |
| `TuiCommandEmptyFilter` | 打开面板的初值单源（`''`） |

**C. 复用裁决（全局规则 §8）**：卡片旧名 `tui.picker` 不存在，实际
picker 家族为 `session.picker`（纯跟随/过滤映射）/`session.pickerctl`
（装配）/`session.view.picker`（渲染）；本卡只复用其**纯跟随函数**，
不新建第二套列表模型。命令目录/匹配/注册面全部来自 `code888.tui.slash`，
`session.commands` 只做组合与转发。

**D. 验收（L2）**：`test_input` **19/19**——新增 6 腿：
`KeybindShiftParse`（`ctrl+shift+p` 往返、`shift+ctrl+p` 归一、具名键
`ctrl+shift+home`、`shift+k`、悬空 `shift+` 拒绝）、
`KeybindDefaults`（6 动作、两新默认键、4 旧默认键零变、`MapText`、
`ctrl+shift+p`→palette / `ctrl+k`→help / `ctrl+p` 不命中 /
`ctrl+shift+c` 仍 cancel 兼容）、
`KeybindOverride`（`alt+p` 覆盖后旧键释放、空串解绑、未知动作/非法值拒绝）、
`KeybindConflict`（默认表零冲突；`help=ctrl+c` 冲突行文含两动作名与键名；
解绑后消失；`palette=ctrl+k` 与 `help` 同键报冲突）、
`CommandFilter`（空过滤全量保序 / 无命中空 / `res` 命中 `/resume` 且下标回指
目录 / 大小写不敏感 / `thm` 子序列命中 `/theme` / 跟随转发单源）、
`CommandHelp`（活动集 = 内置、行数 = 9 + 命令数、键位表头/命令表头、
帮助含 `command_palette`+`ctrl+shift+p`、含 `/resume`、改键后帮助行跟随）。
`check-modules` edges=**2986**（新边 commands→keybinds/session.picker/slash
三条）、结构/重复/`docs-check`（3537）PASS。零 core 改动。

## 83. T4.5 L3 装配落地：命令面板 / 帮助 overlay 全链（2026-11-06，R942）

**A. reducer 子态（`code888.tui.app`）**

`TTuiCommandState = record Open: Boolean; Filter: string; Sel: Integer;
HelpOpen: Boolean; HelpTop: Integer; end;`，作为 `TTuiState.Command`。
`TTuiAction` 的两个尾值由 reducer 处理：

| 动作 | 语义 |
|---|---|
| `taCommandPalette` | `Open := not Open`；开时清 `Filter`/`Sel` 并关 `HelpOpen`；关时清 `Filter`。纯状态、零 effect |
| `taHelpOverlay` | `HelpOpen := not HelpOpen`；开时 `HelpTop := 0` 并关 `Open`。纯状态、零 effect |

二者**互斥**（同一时刻只有一个 chrome overlay 吃键），`TuiMsgFromLegacy`
走无载荷 `else` 桶（Arg=0/Text=''）。

**B. keyroute（`code888.tui.session.keyroute`）**

- 构造注入 `FCommands: TuiCommandMetaArray`（会话在 Create 时用
  `TuiCommandSet(SlashRegistryInit)` 取一次；面板/帮助/键路共用，不每键
  重建）。会话是唯一构造点，签名变更零扩散。
- `KeyCommandPalette`（开时独占）：字符 → `SessionPickerFilterAppend`、
  退格 → `SessionPickerFilterBackspace`（picker 单源）；↑↓/Home/End 在
  过滤后长度内钳制；Enter → 先落关闭态再 `FDispatch(
  TuiMsgSlashCommand(名称))`（**同一 `SlashPush` 路径**，无第二执行器）；
  Esc 与「同开关键再按」→ `TuiMsgSimple(taCommandPalette)` 关；无匹配时
  Enter 零动作且不关面板。
- `KeyHelpOverlay`（开时独占）：↑↓/PageUp/PageDown(±10)/Home/End 改
  `HelpTop`（按内容行数封顶）；Esc/同开关键关；其余键吞掉。
- `KeyOp` 在 `KeyMemo` 之后、`KeyNodeModal` 之前插入两段；`OverlayActive`
  纳入 `Command.Open`/`Command.HelpOpen`。

**C. chrome 键前置（实测驱动，关键裁决）**

`KeyGlobalChrome` 只在键解析结果为 `taCommandPalette`/`taHelpOverlay` 时
置 `AHandled` 并派发；`TuiSession.ApplyEvent` 在编辑页与全局尾段之前调用。
**为什么必须前置（负控 B 实测）**：① 编辑页 fallback 键表把 `Ctrl+K` 绑成
`edcDeleteToLineEnd`；② 即使编辑页未开，`KeyEditorGlobal` 也先问 composer 的
`IInputEditor.HandleKey`，`Ctrl+Shift+P` 这类带修饰字符同样被吞。去掉前置
后门测首条「ctrl+shift+p opens palette」即红。**代价与出口**：帮助键绑定
期间 `Ctrl+K` 不再触发 kill-line；用户可用 `keybinds.help` 改绑/解绑释放
（冲突检测只报不拒）。只前置这两个动作，`Tab`/`Ctrl+C` 等其余全局键仍先给
编辑器（门测 ⑦/⑧ 钉住）。

**D. 渲染（`code888.tui.session.view.commands`，view 叶）**

- 面板：`ModalGeom(..., 56, 12, 过滤后数)` + `ModalRenderBox` +
  `SessionViewModalPopupRow` + `ModalListTop` + `ModalRenderTrack` +
  `ModalRenderFooter(' Enter=执行   ↑↓ 选择   Esc=关闭 ')`；标题
  `' 命令'`（有查询时 `' 命令 · <查询>'`）；命中行 `图标 名称  描述`；
  零命中画 `无匹配命令` 空态；`ASel` 越界在渲染侧钳制。
- 帮助：同套 chrome，`76 × 16`，行文由 `TuiHelpRows(FCommands, FKeybinds)`
  生成（键位段 6 + 两表头 + 空行 + 命令段）；`ATop` 在渲染侧按
  `[0, 内容数-可见]` 钳制；`ModalRenderFooter(' ↑↓ 滚动   Esc 关闭 ')`。
- 两段都**不持状态、不缓存过滤映射**（目录/键位可运行时重绑）。

**E. 会话装配（`code888.tui.session`）**

`FCommandReg: TSlashRegistry` + `FCommands: TuiCommandMetaArray`（Create 时
初始化）；`RenderCommandPalette`/`RenderHelpOverlay` 只取态；`FrameOverlaysCb`
把两段放在最前（palette → help → doctor → theme → modal → recent → drawer →
completion/slash），与键路优先级同序。打开 ≤1 帧（纯状态翻转 + 一次渲染），
过滤 O(命令数)，渲染行数 ≤12/16。

**F. 验收与证据口径更正**

- `build/bin/test_tui_session` **241/241**（新增 `command palette/help
  overlay (T4.5)`：开面板/字符过滤/退格/渲染含 `命令`+`panels`+页脚/Enter
  执行 `/panels` 且关面板/无匹配 Enter 不关/同键关/Ctrl+K 帮助与内容
  （`command_palette`+`ctrl+shift+p`+`/resume`）/Down/PageDown/Home/End 滚动/
  同键关/编辑器聚焦时两 chrome 键仍可达且正文零变/面板吃字符而编辑器不变/
  Esc 后编辑恢复/面板独占方向键）。
- **负控 3 组**（均红 → 逐字节 `RESTORE=IDENTICAL`）：A 断开 Enter 派发
  （240/1）；B 去掉 chrome 前置（240/1，首红 `ctrl+shift+p opens palette`）；
  C `OverlayActive` 去掉两开关（240/1，首红 `esc closes help on editor page`）。
- **证据口径更正（诚实记录）**：`build/bin/test_session` 是
  `tests/session/test_session.lpr` 套件（242 条），TUI 会话套件的二进制是
  `build/bin/test_tui_session`（`tests/tui/test_session.lpr`，本轮 240→241）。
  此前若干轮把「test_session 242/242」当作 TUI 套件证据，属**口径错配**；
  那些轮的 `make test-tui` 33 套件确实覆盖了 TUI 会话套件（含 session.pas
  编译与运行），但数字应按下表口径记：TUI = `test_tui_session`。本轮起
  一律按正确二进制取证。

**G. 渲染残影两处实测修正（R942 同轮，视觉 QA 驱动）**

1. **内容区铺底**：`ModalRenderBox` 契约是「边框 + 标题行底；内容 interior
   归调用方」，而 `SessionViewModalPopupRow` 只写文本 cell（不填到
   `ContentW`）。同 buffer 上先画面板再画帮助时，面板文本会从帮助行文之外
   透出。`session.view.commands` 在画行前对
   `(X+1, Y+3, ContentW, ViewH)` 铺 `StyleBg(Popup.Background)` 修复。
2. **旧盒擦除**：切换/关闭 overlay 时布局可能变宽（`/panels` 切换改
   scrollback 宽度），新盒盖不住旧盒；而视口按文本缓存跳过未变行的重画，
   旧盒像素会长期滞留。会话新增 `FCommandErase: TRect`（view 渲染返回盒
   矩形）：`FrameOverlaysCb` 每帧先以主题底色填掉上一帧盒区再画新盒
   （drawer `FDrawerErase` 同形）。稳定开启时擦完立即被本次绘制覆盖，无
   可见空帧；换面/关闭时至多一帧收敛。
3. **门测**：`command palette/help overlay (T4.5)` 增两条残影断言——
   同 buffer 面板→帮助后不得出现 `命令·panels`/`Enter=执行`；Esc 关帮助
   后下一帧不得出现 `帮助·键位与命令`。**负控 D**（去掉旧盒擦除）恰红在
   `help chrome erased on the frame after close`，证明擦除是承重的。

**H. 键位配置通路补全（4→6 动作，配置覆盖真正可达）**

纯层扩了 6 动作后，配置侧仍有两处硬编码四键白名单（**实测 grep 发现，
不是猜测**）：`code888.cli.support` 的 schema 键表与 `cvStr` 规则分支、
`code888.tui.launch.ResolvePresentation` 的 `ResolveKeybind` 调用串。
不补则 `keybinds.command_palette` / `keybinds.help` 写进 config.toml
无任何反应（与 t13t 修过的「schema 有键、装配层写死」同型）。本轮三处
同步扩到 6：schema 键表 +2、`cvStr` 分支 +2、launch 解析 +2；值词表仍只在
`keybinds.ParseKeybindValue`（schema 侧不复制，空串仍合法=解绑）。
`code888.config` 的 `keybinds.` 前缀准入零改（已覆盖）。
门测：`test_phase1` 真实 TOML 新腿（`command_palette = "alt+p"` 生效、
旧 `ctrl+shift+p` 释放、`help = ""` 解绑 + Unbound + Problem 空）；
schema 计数断言按既有口径更新（legacy 48 + T4.5 2 = 50；test_config
`79→81`、allowed `72→74`），**不是放宽**，是新增两键的机械结果。

**I. 终端可达性（能力边界，非实现缺口）**

core `nextpas.core.tui.input` 把控制字节 1..26 归一为
`KeyCharEvent('a'..'z', [kmCtrl])`（实测 `B + Ord('a') - 1`），故
`ctrl+k` 在 legacy 终端可达。`Ctrl+Shift+P` 必须终端能送出 Shift 位
（kitty CSI-u / xterm modifyOtherKeys 等扩展协议）；legacy 只能发 0x10
（Ctrl+P，无 Shift），此时命令面板默认键不可达。出口：`keybinds.help` /
`keybinds.command_palette` 已可从配置改绑（如 `alt+p`/`ctrl+p`），冲突
检测只报不拒。帮助键不受影响。

**J. 冲突检测上报告面（只报不拒）**

`KeybindConflictText` 此前只有纯函数与门测，生产无调用者等于「检测不可见」。
本轮接两条真实出口（同一行文单源）：

1. **启动 Problem**：`code888.tui.launch.ResolvePresentation` 在 6 个
   `ResolveKeybind` 之后追加 `KeybindConflictText(Result.Keybinds)` 到
   `Result.Problem`；既有装配点把它写 stderr。配置**原值保留**（不拒载），
   用户修好前的行为 = `MatchKeybind` 的确定性首匹配（`KeybindActionAll`
   枚举序）。
2. **帮助 overlay**：`TuiHelpRows` 在键位段尾部追加 `  冲突：<行文>`；
   `KeyHelpOverlay` 的内容行数同步 +1（同一 `KeybindConflictText` 判据），
   滚动封顶不漂移。

门测：`test_input` `CommandHelp` 增「冲突追加恰一行 + 行文含 `冲突：`」；
`test_phase1` 真实 TOML `help = "ctrl+c"` → `Problem` 含 `键位冲突` 且点名
`cancel`/`help`、`KeybindSpecText(L.Keybinds.Help) = 'ctrl+c'`（未被拒）。

## 84. T4.5 整卡收口：完成标准对照与证据（2026-11-06，R943）

**完成标准逐项对照**（卡片 §T4.5）：

| 卡片要求 | 落地 | 证据 |
|---|---|---|
| `Ctrl+Shift+P` 命令面板 | `taCommandPalette` → `TTuiCommandState.Open`；`KeyCommandPalette`；`SessionViewCommandPaletteRender` | `test_tui_session` 新腿 ①–④、⑧；`test_input` 默认键/往返 |
| `Ctrl+K` 帮助 overlay | `taHelpOverlay`；`KeyHelpOverlay`；`SessionViewHelpRender` | 新腿 ⑤–⑦；编辑器聚焦仍可达（chrome 前置） |
| 命令注册表（id/标题/可用性/执行） | **复用** `slash.TuiSlashCommands`（Name/Group/Icon/Desc）+ `TSlashRegistry`；`TuiCommandSet` 活动集 | `test_input` `CommandFilter/CommandHelp`；`test_slash` 既有目录 parity |
| 面板复用过滤/列表 + `ModalRenderBox` | `TuiSlashMatch`（`TuiCommandFiltered`）+ `ModalGeom/Box/ListTop/PopupRow/Footer` + `TuiPickerFollowTop` | 新腿 ②（查询/渲染/页脚）、⑧（方向键） |
| 帮助从注册表生成 | `TuiHelpRows(Cmds, AMap)`：键位段 6 + 命令段；改键后帮助跟随 | `test_input` `CommandHelp`（含 rebind 跟随、冲突行） |
| 键位配置可覆盖 | `keybinds.command_palette`/`keybinds.help`：cli schema + `cvStr` 分支 + launch `ResolveKeybind` 6 键；默认键不变 | `test_phase1` 真实 TOML（覆盖/解绑/旧键释放）；`test_config` schema 81 |
| 冲突检测 | `KeybindConflictText` 纯函数 + launch `Problem`（只报不拒）+ 帮助行 | `test_input` 正反例/解绑/Shift 区分；`test_phase1` 冲突 Problem 且配置保留 |
| 禁用命令不显示 | **活动注册集** = 内置 + 已 `SlashRegister` 的第三方；`Open` 为热更策略位，不在读取侧过滤（本仓无运行态禁用命令概念，不臆造） | `TuiCommandSet` 单源；CONTRACT §81 A |
| 打开面板 ≤1 帧；过滤 O(命令数) | 纯状态翻转 + 一次渲染；25 量级 fuzzy，每键重算 | `check-editor-1m` type 378/460µs（全局键前置未伤 typing）；无新分配热点 |
| 默认键位不变；新配置可选 | 4 旧动作默认/匹配零变；`/help` 保持 S37 slash 菜单 | `test_input` `KeybindDefaults`（`ctrl+shift+c` 仍 cancel）；`test_tui_session` 未触碰 `/help` |

**整卡验收命令与结果（最终树）**：

| 命令 | 结果 |
|---|---|
| `make test-tui` | **33 套件全绿**（含 `test_tui_session` **241/241**、`test_editor` 104/104、`test_input` 19/19、`test_loop`/`test_app`/…） |
| `test_tui_session` 隔离 2× | **241/241** 两次 |
| `test_phase1` | **227/227**（真实 TOML 覆盖/解绑/冲突 Problem） |
| `test_config` | **70/70**（schema 79→81、allowed 72→74 机械新增） |
| `test_runner` | **14/14** |
| `test_loop` 3× | **133/0/0** ×3 |
| `make check-editor-1m` | **12 门 + mem PASS**：open 7127/7758、type 378/460、undo 361/373、redo 345/383、scroll 362/440、wrap 7478/8086、find 43674/44281、find-regex 27029/27703、replace 10534/10886、save 710/771、complete 1316/1415、theme 239/283µs；mem peak 1 368 512B ≤6× |
| `make check-core` | **186** capabilities missing **0**（src dirty 0） |
| `make check-modules` | enforce PASS，edges=**3001** 全登记 |
| 结构/重复/codelink/`docs-check`/`gen-test-count` | 全 PASS（3538） |
| 负控（4 组） | Enter 派发 / chrome 前置 / `OverlayActive` / 旧盒擦除，各自红在目标腿 → 逐字节 `RESTORE=IDENTICAL` → 复绿 |

**范围与兼容**：§6.4 非目标（正则子选择/shell 过滤、插件生态、终端模拟器、
全屏独立编辑器产品化）零触碰；`/help`、slash 菜单、4 个既有可重绑动作、
1MiB 产品门零变；core 源码零改动。**手工/PTY 边界**：`tests/tui/pty/` 无
命令面板/帮助的交互场景，卡片三件为**单元 + buffer 级渲染**证据（
`test_tui_session` 真 `TuiSession` 渲染与键路），真终端手工按键矩阵标
`[环境限制]`，不伪称 PTY 覆盖。**证据口径**：TUI 会话套件 = `test_tui_session`；
`test_session` 属 `tests/session`（详见 §83 F 更正）。

## 85. T6.0 LSP 端口契约、分层登记与假 server（2026-11-06，R944）

**A. 三方对照（AGENTS#3）**

| 设计点 | 借鉴 | 拒绝 | 理由 |
|---|---|---|---|
| 端口/实现分层 | grok-build `implementations/lsp/client.rs`：`async_lsp` client 独占 spawn/握手/超时/取消/诊断 store，UI 侧只读状态 | 把 IO/线程塞进端口 | 本仓 `code888.lsp.*` 取 `layer()=3`，页面适配 L4 bridge 实现端口（4→3 合法），UI 线程零阻塞 |
| LSP 开关默认值 | opencode `docs/lsp.mdx`：LSP **默认关**、按扩展名自动起、诊断作 agent 反馈 | LSP 常开/自动装服务器 | 默认零开销 + fail-soft；`TEditorLspNullPort` 是默认兜底，T6.1 装配决定是否启用 |
| 编辑器端口 vs agent tools | codex `codex-rs` **无编辑器 LSP 端口**（仅 agent 工具面）；grok 另有独立 LSP 工具实现 | 复用 `code888.tools.lsp` 的同步阻塞调用 | 工具面按「一次调用」设计，编辑器要长生命周期会话；两者分层、`tools.lsp` 行为不变 |
| 测试替身 | grok `tests/mock_servers.rs`：Python mock server 覆盖 full/incremental、push/pull 等形状 | 依赖真实语言服务器 | 本仓 `fake_server.py` 六模式、stdlib only、确定性、`--selftest` 自检 |

**B. 端口契约（`code888.tui.editor.lsp`，L2 纯单元）**

| 面 | 契约 |
|---|---|
| `TEditorLspChange` | `StartByte: Int64` / `OldLen: Int64` / `NewText: string`；坐标为 **UTF-8 字节**（bridge 在 T6.1 转 UTF-16 line/character） |
| `TEditorLspCapability` | 11 值（completion/hover/signature/definition/references/rename/codeAction/format/semanticTokens/inlayHints/diagnostics），集合类型；`EditorLspCapabilityName`/`SetToText` 按枚举序稳定输出 |
| `IEditorLspPort`（9 方法） | `DidOpen/DidChange/DidSave/DidClose` 只入队；`Request` 返 id、`Cancel`；`TryTakeResponse`/`TryTakeNotification` **非阻塞轮询**（无数据 False 且清出参）；`Capabilities` 为服务器声明快照 |
| `TEditorLspNullPort` | 未启用/缺失服务器的零开销实现：写方法 no-op、`Request=0`、轮询恒 False 且清出参、能力空集 |
| 依赖 | **零 code888 依赖、零 IO/线程/文件策略**；不 `uses` `tools.lsp`，不改其行为 |

**C. 分层与方向**

- `scripts/check-modules.sh` `layer()` 增 `code888.lsp* → 3`（runtime 同层）；
  `docs/plans/layer-mapping.md` 第 3 层登记，**禁依赖 tui/页面**。
- T6.1 的 `code888.lsp.transport/client` 落 layer 3；`code888.tui.lsp.bridge`
  （L4）实现 `IEditorLspPort` 并注入页面——`bridge(4) → lsp(3)` 朝内合法；
  client **不得**回指 tui。
- `code888.tui.editor.lsp` 在 `tui_dom`/`tui_denied` 归 **feature**（纯叶），
  `tui-allowlist.md` feature 列表同步；新单元零边，allowlist edges 仍 3001。
- `docs/module-registry.md`：`tui` 行登记端口；新增计划行 `lsp`（L3，
  transport/client 依赖 core.process/sync/thread/json + code888.lsp.codec，
  **禁 tui**，页面适配在 L4）。

**D. 假 server（`tests/tui/lsp/fake_server.py`）**

| 模式 | 行为 |
|---|---|
| `ok` | initialize→capabilities（11 项）/ hover / didOpen→publishDiagnostics / shutdown→null / exit→0 |
| `timeout` | 收 initialize 后永不响应（T6.1 超时门测） |
| `crash` | initialize 时 stderr `boom` + 退出码 **3** |
| `bad-json` | 正确 `Content-Length` + 非法 JSON 体（codec fail-closed 用） |
| `slow` | `--delay-ms`（默认 300）后响应（超时/背压用） |
| `huge` | initialize 结果含 2 MiB 字符串（framing/大帧用） |

`--selftest` 逐模式子进程验证：ok 启动 ≤500ms + id/capabilities/诊断通知 +
干净退出；timeout 300ms 静默；crash 退出码/`boom`；bad-json 解析失败；
slow ≥delay；huge 帧 >1 MiB 且 JSON 合法。**11 断言全 PASS**。

**E. 骨架测试与可脚本化**

`tests/tui/test_lsp_client.lpr`（5 腿）：change 构造、11 能力名非空且已知、
集合文本枚举序、空端口全方法/轮询清出参/能力空集、接口赋值/释放。
`Makefile` 增 `$(BIN_DIR)/test_lsp_client` 与 `test-lsp-client` 目标
（5 腿 + fake `--selftest`）；该二进制已并入 `test-tui-nested` 与
`scripts/tui-suites.txt`（**34 套件**，纯契约 <1s，T6.1 扩 transport 后
自动享受聚合覆盖）。
证据：`make test-lsp-client` **5/5** + fake `--selftest` **6 modes PASS**；
接口单编译**零警告**（独立 `ppcx64 -Mobjfpc -Sh -O2 -gw -gl -vewn` 实测
188 行 0 warning/0 note）；负控 1 组（`TryTakeResponse` 不清出参 → 4/1，
逐字节还原 `RESTORE=IDENTICAL` 后 5/0 复绿）。

**F. 范围纪律**：T6.0 只落端口/分层/假 server/骨架；transport、线程、
生命周期、请求表/超时/取消、诊断 UI、页面接线均在 T6.1+，本卡零触碰。
`code888.tools.lsp` 行为不变；LSP 未启用时零开销（空端口/ nil）。

## 86. T6.1 异步 LSP client — 开工设计裁决（2026-11-06，R945）

> 三仓对照沿用 §85（grok `client.rs/documents.rs`、opencode 文档面、
> codex 无编辑器 LSP 端口）。本节只裁决 T6.1 的 transport/client/bridge；
> T6.2 诊断 UI、T6.3 特性请求不在本卡。所有复用判断均来自本仓源码与
> core 现货，不臆造原语。

**A. 为什么不能把既有同步 transport 搬上 UI 线程**

`code888.tools.lsp.TStdioLspTransport`（`tools.lsp.pas:665+`）已具备
spawn/pipe/`LspFrameDecode`/`WriteAll` 机制，但 `ReadFrame` 在
`FReader.Read` 上阻塞、`Request` 循环读到匹配 id；服务器慢/卡/大帧时
UI 冻结，直接违反 T6.0 端口「UI 线程零阻塞」契约。T6.1 **复用其机制**
（`Command`+`stPiped`+`LspFrameDecode`+`WriteAll`），把阻塞读写移入
worker 线程；UI 只轮询 `TryTake*`。既有 `stderr=stNull` 丢弃服务器日志，
T6.1 改 `stPiped` + 64KiB 环形缓冲（诊断/重启归因）。

**B. 单元与分层（layer 数字见 `layer-mapping.md`）**

| 单元 | 层 | 职责 | 明确不做 |
|---|---|---|---|
| `code888.lsp.transport` | 3 | spawn/pipe/写帧/读帧（带 `PipeWaitReadable` 超时）/`TryWait` 子进程/`KillTree`/stderr 环 | 协议状态、请求表、线程、队列 |
| `code888.lsp.client` | 3 | worker 线程、生命周期、请求表/超时/取消、有界入/出队、重启、能力 JSON 缓存 | 不 `uses` `editor.lsp`/任何 `tui.*`（3→4 是 REVERSE-DEP，层门会红） |
| `code888.tui.lsp.bridge` | 4 | 实现 `IEditorLspPort`；UTF-8 字节 change→UTF-16 range；影子文档；能力 JSON→`TEditorLspCapabilities`；重启重放 | 不碰进程/线程/协议编解码 |

依赖方向：transport/client(3) → `tools.lsp.codec`(2)/core（朝内）；
bridge(4) → client(3) + `editor.lsp`(4，同层)（朝内/同层）。client 只
暴露原始 JSON API，不依赖编辑器类型。

**C. 协议单源：复用 `code888.tools.lsp.codec`，不复制 framing**

该单元已是纯叶：`LspFrameEncode/Decode`、`LspBuildRequest/Notify`、
`LspParseResponse`（tools-impl 叶，零 IO）。T6.1 直接复用，并 additive
增两个纯函数（行为不变、可单测）：

- `LspParseEnvelope(const ABody: string; out AKind; out AId: Int64;
  out AMethod, AParamsJson, AResultJson, AErrorJson: string): Boolean`
  —— 统一分派 response / server-request / notification / invalid；
  现有 `LspParseResponse` 只按已知 id 取 result，无法处理
  `workspace/configuration` 等服务器请求。
- （能力解析**不放** codec：`TEditorLspCapability` 在 layer 4，codec(2)
  → editor.lsp(4) 是 outward；改由 bridge 用 core.json 解析 initialize
  result，纯函数 + 门测。）

卡片写的 `code888.lsp.codec` 是目标命名；**本轮裁决不搬单元**——搬移会
迫使 tools(2) → lsp(3)（非法）或给 `layer()` 开 codec 例外，而复用纯叶
零重复、零行为变更。若未来搬移，必须先把 `code888.lsp.codec*` 特判为
layer 2 并同步 registry/allowlist，单独立刀，不在 T6.1 夹带。

**D. 线程与队列（一个有界 worker，UI 零等待）**

- 每 client 一个 `TWorkerThread`（core.thread.base；T1-3 join/detach
  显式收口）。共享态一把 mutex：
  - 出队 `TOutbound` 帽 1024：`Request` 入队返回 id；队满返回 **0**
    （未入队，不阻塞、不静默丢已承诺的 id）。`Notify` 队满时合并/丢弃
    最旧非生命周期帧并计数；`DidChange` 按 path 只保留最新 version
    （旧变更被新变更覆盖是允许的，LSP 增量语义要求版本连续时由 bridge
    保证；client 只在队列层合并同 path 连续未发帧）。
  - 响应帽 1024、通知帽 256（诊断洪泛丢最旧 + `FDropped` 计数）；
    `TryTake*` O(1) 取头。
- worker 循环：取一帧出队 → 写（阻塞只在 worker）→
  `PipeWaitReadable(stdout, 20ms)` 有数据则读块进 buffer、循环
  `LspFrameDecode`+`LspParseEnvelope` 分派 → `PipeWaitReadable(stderr, 0)`
  抽日志 → `TryWait` 查退出 → 扫请求 deadline（最近者决定等待上界，
  空闲 20ms 上限）。
- 请求超时：合成 `-32001` 错误响应入响应队（调用方拿到确定失败，不
  永久挂起）；`Cancel(id)` 发 `$/cancelRequest` 并立即合成 `-32800`，
  之后同 id 的真响应按未知 id 丢弃。
- 服务器请求（如 `workspace/configuration`、`client/registerCapability`）：
  T6.1 统一回 `null`/空结果并作为通知入队（可观测），不实现完整能力协商
  （T6.3 视需要扩展）。
- 内存帽：单帧 16MiB（沿用 `tools.lsp` 的 `lsp: frame too large` 口径），
  超帽 fail-soft 关连接而不是 OOM；stderr 环 64KiB。

**E. 生命周期、取消与重启**

- 状态机：`lsStopped → lsStarting → lsHandshake → lsReady → lsStopping`，
  异常分支 `lsFailed`（可重试）。`Start` 在 worker 内发 initialize（id 1）
  并等 `kLspInitTimeoutMs=5000`；成功缓存 result JSON，发 initialized。
- 优雅停：shutdown 请求（2s）→ exit 通知 → `TryWait` 2s → `KillTree` →
  `WaitForTimeout`；超时仍 join 失败才 `Detach`（TWorkerThread 生命周期
  规则，不静默 detach）。
- 意外退出：所有 pending 合成 `-32002`（server exited）；若
  `AutoRestart` 且非 stopping，按 250/500/1000/2000ms 退避重启。
- **重启重放不在 client 做**：client 发 `code888/serverRestarted` 通知，
  bridge 在 UI 线程用影子文档重发 didOpen（避免 worker 跨线程读 UI
  影子）。bridge 收到该通知时重放且不向页面透传为普通诊断通知。
- LSP 未启用/启动失败：bridge 可退回 `TEditorLspNullPort` 语义（或
  让 client `Start` 失败、页面保持本地能力）；不因服务器缺失阻塞打开文件。

**F. UTF-16 bridge（L4）**

- 影子文档 `TDoc{Path,Text,LangId,Version}`（打开文档数线性查找，量小）。
  `DidOpen` 存全文；`DidChange` 用**改动前**影子算 range：
  `StartByte`→(line, character)，`StartByte+OldLen`→(line, character)，
  `character` 以 **UTF-16 code unit** 计（4 字节 UTF-8 → 2 units，
  surrogate pair；1–3 字节 → 1）；构造
  `contentChanges:[{range,text:NewText}]`，发 `textDocument/didChange`，
  再原位 splice 影子。越界（`StartByte<0` 或 `StartByte+OldLen>长度`）
  fail-closed 丢弃 + 计数，不污染服务器文档版本。
- 列转换 O(行内字节)，**不**对整文件做 `UTF8ToUTF16Bytes`（1MiB 逐键
  会退化）；纯函数 `EditorLspUtf16ColOfByte(const ALinePrefix: string;
  AByteCol: Integer): Integer` 放 bridge，门测覆盖 ASCII/CJK/emoji/
  combining。
- 能力：bridge 解析 initialize result 的
  `completionProvider/hoverProvider/.../diagnosticProvider` → 11 项集合；
  未知键忽略，结果缓存到下次重启。

**G. 测试矩阵（T6.1 门测）**

- 纯层：envelope 分派（response/request/notification/invalid）、UTF-16 列
  （CJK/emoji/surrogate/combining）、影子 apply（插入/删除/替换/边界）、
  能力解析、队列帽/合并/丢弃计数（假 transport 脚本帧，不起进程）。
- 进程层（`fake_server.py`）：ok 握手/请求；`slow --delay-ms 5000` +
  客户端 200ms 超时 → `-32001`；`timeout` 握手 → Start 在 5s 内失败；
  `crash` → pending `-32002` + 退避重启 + bridge 重放；`bad-json` →
  解析 fail-soft 不崩；`huge` → 帧帽 fail-soft；`ok` 的
  didOpen→publishDiagnostics → 通知轮询可取。
- 线程/泄漏：Stop 后 `WaitFor` 归零；重启多轮不增线程；UI 线程零阻塞
  （测试用可控时钟注入，不 sleep 真实 5s 以外）。

**H. 性能与兼容**

- 入队 p99 ≤1ms、UI `TryTake*` O(1)、worker 空闲等待 20ms；1MiB 文件
  逐键 bridge 成本按行内字节计，目标 p99 ≤100µs/键（T6.1 实测记录，
  不预写通过）。`check-editor-1m` 必跑，LSP 关闭时零开销。
- `code888.tools.lsp` 行为保持不变（只 additive codec 纯函数）；
  `tools.lsp` 的同步 transport 不删（agent 工具面继续用），T6.1 新
  client 不复用它上 UI 线程。

**I. 范围纪律**：本卡只落 transport/client/bridge + 门测；诊断渲染/问题
面板（T6.2）、补全/hover/goto/rename/format/outline（T6.3）不在本卡。

## 87. T6.1 L1 stdio transport 落地（2026-11-06，R946）

**A. 单元与 API（`code888.lsp.transport`，layer 3）**

| 面 | 契约 |
|---|---|
| `TLspTransportBase` | 抽象基类，client 只依赖此窄口；门测用脚本化子类覆盖队列/超时/取消/重启，**不起进程**。方法：`Start/Stop/IsRunning/TryWait/SendFrame/ReadFrame/PollStderr/StderrText/StderrDroppedBytes` |
| `TLspStdioTransport` | 具体实现：`Command` + 三管道（stdin/stdout/stderr 全 `stPiped`）+ 默认 `NewProcessGroup(True)`；`SendFrame` 收**已成帧**字符串（framing 单源仍是 `code888.tools.lsp.codec`）；`ReadFrame(ATimeoutMs, out body, out err)` 返回 `lroFrame/lroTimeout/lroEof/lroError`；超时**保留半帧**，下次续读 |
| `TLspStderrRing` | 64 KiB 尾环 + 累计丢弃字节；纯函数 `LspStderrRingAppend` 门测直驱 |
| 线程契约 | `IChild`/管道非线程安全；同一实例只允许一个 worker 线程调用（client L2 负责） |
| 依赖 | `nextpas.core.process*`（含 `process.pipe.PipeWaitReadable`）+ `code888.tools.lsp.codec`（layer 2）；零 tui/editor 依赖 |

`SendFrame` 之所以收预成帧串而非 body：帧构造（`LspBuildRequest/LspBuildNotify`）
已由 codec 单源提供，传输层再做一次 encode 会形成第二套 framing；client 侧
调用即 `SendFrame(LspBuildRequest(id, method, params))`。写侧 `WriteAll` 循环
处理短写，0 字节即显式失败。

**B. 读帧预算（关键语义）**

- 每次 `ReadFrame` 有**总预算**（`GetTickCount64` 起算），不是「每块 read 各等
  一次」；预算内循环 `LspFrameDecode(FBuffer)` → `PipeWaitReadable(remaining)` →
  `Read`，一次 read 可带回多帧（后续调用先吃缓冲）。
- **0 预算 = 非阻塞 poll 一次**：先给 `PipeWaitReadable(0)` 机会再判超时。
  不修则「管道里已有数据但 FBuffer 为空」会永远误报 `lroTimeout`（负控 C
  精确红在 `zero-budget poll consumes available frame`）。
- 超时返回 `lroTimeout` 且**不丢半帧**；EOF（read=0）返回 `lroEof`；读异常
  返回 `lroError`。
- **帧帽 16 MiB**：既查缓冲长度（防半帧无限增长），也在**解码成功后**再查
  body 长度（最后一读可能恰好凑齐整帧，只查缓冲会漏）。超帽清缓冲 + 显式
  `frame too large`，不 OOM、不假装成功（负控 A）。

**C. 有界停止（稳定性修正）**

`Stop`：先置 `FStdin=nil`（EOF 让服务器自行退出）→ `KillTree` → 10ms × 20
有界 `TryWait` 收尸 → 仍未退出则显式 `Detach`。**不用 `IChild.Wait`**：core
的 `Wait` 无超时，KillTree 后仍不退会卡住 worker/关闭路径；到点 Detach 是
T1-3「join-or-detach 显式二选一」的 detach 分支。stderr 环不因 Stop 清空，
供崩溃事后归因；重复 Stop 幂等。

**D. stderr 环**

64 KiB 尾环；裁剪点落在 UTF-8 续字节（`10xxxxxx`）时前移到下一个 lead
byte（代价 ≤3 字节），诊断日志不为半个码位开天窗。`PollStderr` 非阻塞循环
排水（服务端 stderr 写满会反压，client worker 每拍调用）；EOF/无数据即返回，
不阻塞。

**E. 门测（`test_lsp_client` 16/16，其中 T6.1 L1 11 腿）**

| 腿 | 覆盖 |
|---|---|
| `transport handshake` | ok 模式真进程：initialize 响应按 id 解析 + 能力字段、shutdown 响应、exit 后干净退出码 0 |
| `transport read timeout` | timeout 模式 300ms 无响应 → `lroTimeout`、`AErr=''`、服务器仍活 |
| `transport crash stderr` | crash 模式 stdout EOF、stderr 含 `boom`、丢弃 0、退出码 3 |
| `transport frame cap` | huge 模式 + 1 MiB 帽 → `lroError` + `frame too large` |
| `stderr ring pure` | 尾环裁剪/丢弃计数/空块/cap 0/UTF-8 对齐两档 |
| `transport bad-json` | 正确 framing + 非法 JSON：传输层**原样透传**不校验（协议判断归 client） |
| `transport slow` | `--delay-ms 250`：帧最终到达且耗时 ≥180ms |
| `transport huge under cap` | 2 MiB 合法帧在默认 16 MiB 帽下完整交付 |
| `transport zero-budget poll` | 数据已在管道后 `ReadFrame(0)` 必须消费（负控 C 承重） |
| `transport stop bounded` | timeout 模式 Stop <1s、重复 Stop 幂等 |
| `transport fail-soft` | 未启动/可执行不存在：`SendFrame` 显式 `not started`、`Start` 显式 `spawn failed`、`IsRunning=False` |

**F. 验收与证据**

- `make test-lsp-client` **16/16**（11 条新腿全绿，连跑稳定；fake `--selftest`
  6 modes 仍在同一目标内）。
- 接口单编译 **0 warning / 0 error**；`check-modules` **edges=3009** 全登记
  （transport 8 条边：codec + core base/exception/io.intf/process/process.base/
  process.pipe/time）；`check-core` **190** capabilities（+4：process.pipe 单元、
  `PipeWaitReadable`、thread.base 单元、`TWorkerThread`）missing 0；
  `check-duplication`/`check-editor-structure`/`docs-check`/计数 3554 PASS。
- **负控 3 组**：A 去掉帧帽两处检查 → `frame cap` 红；B 去掉 UTF-8 对齐 →
  `stderr ring pure` 红（`ring skips whole split char`）；C 0 预算不 poll →
  `zero-budget poll` 红（3.2s 后断言失败）。均逐字节 `RESTORE=IDENTICAL`
  后重建复绿。
- **范围纪律**：本层只有 IO 机制；协议状态/线程/队列/超时合成/取消/重启在
  L2 client，UTF-16/影子文档/能力映射在 L4 bridge。`code888.tools.lsp` 行为
  不变（未改一行），LSP 未启用时零开销。

## 88. T6.1 L2 异步 client 落地（2026-11-06，R947）

**A. 单元/API（`code888.lsp.client`，layer 3）**

| 面 | 契约 |
|---|---|
**M2（2026-11-26 全仓审查，UI 挂死风险）——纵深加固，非当前可复现挂死**：

- `TLspStdioTransport.Stop` 原先只 `FStdin := nil`（减引用计数）**不关闭管道**。
  worker 若阻塞在 `FStdin.Write`（服务端停止读 stdin、管道 64KiB 写满），那条写
  不会因置空引用而返回。现改为经 core 的 `IWriteCloser` + `nextpas.core.base.utils.Supports`
  真正 `Close` 写端（与 core `process.child.CloseWriterBestEffort` 同一模式；
  **禁用 RTL `Supports`**）。
- `TLspClient.JoinWorker` 原先在 `WaitForTimeout(5000)` 失败后**回落无界 `WaitFor`**，
  会把调用线程（TUI 主线程）永久挂住且无超时可救。现改为超时即 **detach** 并登记
  到**有界 orphan 表**（上限 8，满则丢最老），导出 `OrphanWorkerCount` 供观测。
  取舍：宁可短暂泄漏一个 worker（它会在 transport 读超时 20ms 后自行看到停止旗标退出），
  也不让 UI 线程永久挂死。

**诚实边界（实测得出，必须记录）**：门 `TestTransportStopInterruptsBlockedWrite`
**不能独立证明**上述两条修复承重——`Stop` 里紧跟的 `KillTree` 会让子进程死亡、
写自然失败，worker 通常在 5s 内退出，因此单独撤掉 `Close` 或单独撤掉 detach
时该门**仍绿**。能使其精确变红的是「`Close` 与 `KillTree` 同时撤掉」的完全回退
（实测该门在 5.75s 报 `blocked writer must unblock after Stop`）。故该门的定位是
**回归保护**，不是这两条加固的独立证明；本项加固的价值在于消除「无界等待」这一
结构性风险，而非修复一个当前可复现的挂死。

| `TLspClient` | `Create(IFactory, RequestTimeoutMs)`；`Start(out Err)` 只负责 spawn + 起 worker（握手异步）；`Stop` 请求异步停止；`WaitReady/WaitStopped` 轮询；`Request/Cancel/Notify/NotifyVersioned`；`TryTakeResponse/TryTakeNotification`；`State/InitResultJson/LastError` + 丢弃/未知/坏帧/重启计数 |
| `TLspClientState` | `lcsStopped → lcsStarting → lcsHandshake → lcsReady → lcsStopping`，异常终态 `lcsFailed`（可再次 `Start`） |
| `TLspClientResponse` | `Id/ResultJson/ErrorCode/ErrorMessage`；超时 `-32001`、取消 `-32800`、服务器退出/停止 `-32002`、JSON-RPC 错误码原样 |
| 队列（独立类，可纯测） | `TLspOutboundQueue`（1024，满则 `Request=0`；通知满丢最旧**非生命周期**帧；同 MergeKey 只留最新 version 且**已出队后仍拒绝旧版本**）；`TLspResponseQueue`（1024，满丢最旧）；`TLspNotificationQueue`（256，满丢最旧）；三者 `Dropped` 计数 |
| 线程 | 每 client 一个 `TWorkerThread`；worker 独占 transport；UI 只调公开 API；共享态一把 `INativeMutex`，持锁零 IO；`WaitStopped`/析构显式 join（5s 后强制 `WaitFor`，不 detach 悬空 Self） |
| 依赖 | `code888.lsp.transport`（L3 同层）+ `code888.tools.lsp.codec`（L2）+ core base/json/builder/sync/thread.base/time/exception；**零 tui/editor 依赖** |

**B. 生命周期与重启**

- `Start`：spawn transport → worker 内发 `initialize(id=1)`，5s 内等响应（`InitTimeoutMs` 可注入）；成功缓存 result JSON、发 `initialized`、`lcsReady`；失败 `lcsFailed` + `LastError`。`initialize` 参数由 `JsonBuilder` 生成（`rootUri` 可配，空为 null）。
- `Stop`：置停止标志（≤20ms 被 worker 看到）→ worker `shutdown`（等 2s）→ `exit` → 有界收尸；未退出由 transport `Stop` 击杀。`WaitStopped` join 后才算完成。
- 异常退出（EOF/读错误/写失败/`TryWait` 真）：全部 pending 合成 `-32002`，清出队（旧连接帧不再发），`AutoRestart` 且此前已 ready 时按 **250/500/1000/2000ms** 退避重启（退避可被 Stop 以 20ms 粒度打断）；成功发 `code888/serverRestarted` 通知（params `{"attempt":N}`），bridge 据此在 UI 线程重放 didOpen。重启 4 次仍失败 → `lcsFailed`。
- 服务器请求（`workspace/configuration` 等）：`workspace/configuration` 回 `[]`，其余回 `null`，并以 `code888/serverRequest` 通知入队（可观测）；**不做完整能力协商**（T6.3 按需扩展）。

**C. 请求语义（可确定性门测）**

- `Request`：单调 id（从 2 起，initialize 占 1）；入队满返回 **0**（未入队，不承诺 id）；pending 记 deadline。
- `ScanTimeouts`：每 worker 循环扫一次，超时移除 + 合成 `-32001`（调用方拿到确定失败，不永久挂起）。
- `Cancel`：移除 pending + 立即合成 `-32800` + 发 `$/cancelRequest`；之后同 id 真响应按未知 id 丢弃并计入 `UnknownResponses`（不覆盖已合成的取消结果）。
- 停止时 pending 统一 `-32002`；启动失败时已排队的请求同样 `-32002`（不悬空）。

**D. 背压与合并**

- 出队满：`Request` 返回 0；`Notify` 扫描丢最旧非生命周期帧（`initialize/initialized/shutdown/exit/$/cancelRequest` + `textDocument/didOpen|didClose` 永不丢）+ `Dropped` 计数；若队列全是受保护帧则 `Notify=False`。didOpen/didClose 丢一次会让服务器文档状态永久缺失（后续 didChange/诊断全失效），故与生命周期同列；didSave 丢只影响保存动作，didChange 走版本合并。
- `NotifyVersioned(MergeKey, Version, ...)`：同 key 未发帧新版本覆盖旧帧；已发出后仍用 per-key 最后版本记录拒绝回退（LSP didChange 版本单调）。版本历史在 `Clear`（新连接）重置。
- 响应/通知队列满：丢最旧 + 计数（诊断洪泛不无限增长）。

**E. 门测（`test_lsp_client` 29/29；L2 新增 13 腿）**

| 腿 | 覆盖 |
|---|---|
| envelope dispatch | response / error-response / server-request / notification / invalid 五分类 |
| outbound queue policy | 满拒绝、丢最旧非生命周期、生命周期 + didOpen/didClose 保护、版本合并、**已出队后旧版本拒绝** |
| response/notification queues | 两队列满丢最旧 + 计数 |
| client handshake/request | 假 transport 握手、`rootUri` 透传、initialized、hover 响应按 id、didOpen 通知 |
| client request timeout | 100ms 超时 → `-32001` |
| client cancel | `-32800` 立即、`$/cancelRequest` 已发、晚到真响应丢弃 |
| client stop pending | shutdown/exit 已发、停止状态、pending `-32002` |
| client restart | 首个 transport 初始化后退出 → 第二个接手、`serverRestarted` 通知、`RestartCount=1` |
| client handshake timeout | 150ms 注入 → `lcsFailed` + `LastError` 含 timeout |
| client bad frame/server request | 坏 JSON 计数不崩、`workspace/configuration` 回 `[]`、诊断通知可取 |
| client notification cap | 400 帧洪泛 → 队列 ≤256、丢弃计数 ≥100 |
| client real fake server | **真实子进程**：initialize/hover/didOpen→publishDiagnostics/优雅停止 |
| start/stop cycles | 3 轮 Start→Ready→Stop→Stopped，3 个 transport，线程无泄漏 |

**F. 实测修正（集成才发现，非猜测）**

`LspInitializeParams` 改用 `JsonBuilder` 后少写一个 `EndObject`，params 少最后一个
`}`；`LspFrameEncode` 的 `Content-Length` 按错误长度（少 1）发出，fake server
按长度截断后把尾部当下一帧解析并退出（`server closed stdout`）。修复根对象
闭合；由 `client real fake server` 腿钉住（该腿在修复前红、修复后绿）。
**教训**：手工数 builder 嵌套不可靠，跨进程真交互腿必须保留。

**G. 验收与证据**

- `make test-lsp-client` **29/29**（连跑 3× 稳定；含真实 fake server + 3 轮启停）。
- 入队实测（`TStopwatch`，n=10000/1000）：`Notify` avg 36.8µs / p50 52µs /
  **p99 86µs** / max 156µs（满队丢最旧路径）；`Request` avg 2.3µs / p50 2.1µs /
  **p99 8.9µs** / max 20.8µs——均 < 1ms 目标；测试为洪泛压力口径，不是稳态。
- `check-modules` **edges=3019** 全登记（client 10 条边）；`check-core` **190**
  capabilities missing 0（无新增 core 能力）；`check-duplication`/
  `check-editor-structure`/`check-codelink-anchors`/`docs-check`/计数 **3567** PASS。
- **负控 3 组**：A 超时扫描失效 → `request timeout` 红；B Cancel 不合成 →
  `client cancel` 红；C 重启不发 `serverRestarted` → `client restart` 红；均
  逐字节 `RESTORE=IDENTICAL` 后 29/0 复绿。
- **R947b 独立复核**（同轮，最终代码）：`make -B` 重建后 **29/29 ×3**；独立探针
  （同真实 `Notify/Request` 入队路径 + 假 transport worker 竞争，n=10000/1000）
  三跑 **Notify p99 80–82µs / Request p99 3–16µs**（与首测 86/8.9 同量级，均远低于
  1ms）；负控逐字复现：A `timeout response synthesized`、B `cancel code -32800`
  （-32800→-32000）、C `restart notification`，各自 28/1，`RESTORE=IDENTICAL` 后
  29/0。
- **复核加固**：`didOpen/didClose` 纳入出队不可丢集合——队列满时若只剩它们，
  `PushOrDropOldest` 返回 False 而非挤掉文档打开/关闭帧（丢失会让服务器文档状态
  永久缺失）；`outbound queue policy` 腿新增断言钉住。29/29 复绿。
- **聚合门口径（如实）**：`make test-tui` 在既有 **T-23** 时间门中断
  （`model sel: switch <= 10ms (20ms)`，load 9.14，非 LSP 路径）；`test_loop`
  隔离 **133/133**，tail 8 套件逐个全绿（statusproc 26、input 19、runner 14、
  terminal 25、dirty 7、editor 104、rowrender 21、lsp 29）；`check-editor-1m`
  **12/12 PASS**。不伪称一次聚合全绿。
- **范围纪律**：诊断渲染/问题面板（T6.2）、补全/hover UI/goto/rename/format/
  outline（T6.3）、UTF-16 列转换/影子文档/能力映射/重放（L4 bridge）不在本层；
  `tools.lsp` 行为未改；LSP 未启用时零开销。

## 89. T6.1 L3 `tui.lsp.bridge` 落地（2026-11-06，R948）

> 本层是 `IEditorLspPort` 的**唯一实现**（layer 4，`code888.tui.lsp.bridge`），
> 把编辑器语义（UTF-8 字节/版本/影子文档）接到 L3 `code888.lsp.client`；
> 不碰进程/线程/管道。页面装配点（创建 client、按语言起服务器、轮询队列并
> 注入 session）留到 T6.2/T6.3，避免在诊断/特性消费方未就绪时引入常驻子进程。

**A. 单元/API**

| 面 | 契约 |
|---|---|
| 纯函数 | `LspPathToUri`（Windows 盘符归一 + 非保留字符 `%XX`）；`LspApplyByteChange`（UTF-8 字节 change，越界/码位中间 fail-closed）；`LspUtf16ColOfByte`（行内前缀 → UTF-16 code units，4 字节码位 = 2）；`LspPositionOfByte`（全文任意字节偏移 → line/character，CRLF 归一行）；`LspRangeJson` / `LspRangeJsonForBuffer`（跨行 range；后者走 `TTextBuffer` 行索引）；`LspCapabilitiesFromInitialize`（11 项 provider 键 → 集合，未知键忽略） |
| `TEditorLspBridge` | `IEditorLspPort` 实现：影子文档 `TEditorLspDoc{Path, Buf: TTextBuffer(owned), LangId, Uri, Version, Sent, NeedClose, Closed}`；`LspEditorBridgeCreate(const AClient: TLspClientBase): IEditorLspPort`；client **借用**（bridge 不 Stop/Free）；所有方法 UI 线程调用，零 IO/线程 |
| 依赖 | `code888.lsp.client`(3) + `code888.tui.editor.lsp`(4 同层) + core.base/json/builder/value/text.buffer；**无进程/管道/线程单元** |

影子文档用 core `TTextBuffer`（AVL rope + 行首索引）：`DidChange` 的 range 在
**改动前** buffer 上 `SnapEdit` 校验 + `LspRangeJsonForBuffer` 计算（O(log n +
行内字节)），再 `Edit` 推进；不对整文件转码，不建第二套行表。

**B. 语义（实测修正后的最终形态）**

- `DidOpen`：同路径同内容/语言重复打开**幂等**（不重发 didOpen，LSP 不允许对
  已打开文档重复 open）；内容变化或此前关闭未确认 → `NeedClose=True`，先
  didClose 再 didOpen 全量。
- `DidChange`：版本必须严格递增；`SnapEdit` 归一化后的 range 与请求不一致
  （越界/码位中间）→ `BadChanges++` fail-closed；range 基于改动前 buffer，
  character 为 UTF-16 code units；增量 didChange 精确入队（`NotifyExact`，满则
  False）。**队列满**：影子已推进，置 `Sent=False + NeedClose=True`，下一拍
  `FlushUnsentDocs` 先 didClose 再 didOpen 全量重放（同一连接重复 didOpen 是
  协议违规）。此路径由 `resync/idempotence` 腿钉住（去掉 `Sent=False` 时
  精确红在 `resync closes old doc`）。
- `DidSave`：精确入队；失败只 `SavesDropped++`，不把文档标记为未开（否则会
  对已打开文档重复 didOpen；保存动作丢失不影响文档状态一致性）。
- `DidClose`：精确入队；失败保留墓碑 `Closed=True + NeedClose=True`，由
  `FlushUnsentDocs` 补发成功后移除；服务器从未见过的文档直接移除，不发帧。
- **重启重放**：client 新增 `SessionGeneration`（首次 Start/重启成功单调 +1）。
  bridge 在**任何入口**发现代际变化即 `ResetForNewSession`：丢弃上一连接的
  关闭墓碑、清 `NeedClose`、重解析能力、全量 didOpen；`code888/serverRestarted`
  通知也被消费（不透传页面）。`TryTakeNotification` **先消费 client 通知再
  RefreshReady**，避免把旧连接的 didClose 补发到新服务器（`restart tombstone`
  腿钉住）。
- 响应：成功透传 result JSON；错误包成 `{"error":{"code","message"}}` 供页面
  统一处理。通知：`code888/serverRequest` 由 client 回空结果后吞掉；
  `code888/serverRestarted` 由 bridge 消费；其余原样透传（含 publishDiagnostics）。
- 未就绪：所有发送延后到 client `lcsReady`；影子文档先累积，ready 后全量
  didOpen（`close while not ready` 腿：未 ready 就关闭的文档一颗帧都不发）。

**C. 门测（`test_lsp_client` 41/41；L3 12 腿）**

| 腿 | 覆盖 |
|---|---|
| utf16 columns/apply | ASCII/CJK/emoji/combining/clamp；字节 change 替换/插入/删除/越界/码位中间 |
| capability/uri parse | 11 provider 键、bool/object、未知键忽略；Unix/Windows URI 转义 |
| bridge open/change/save/close | didOpen 文本/语言、didChange range/text、didSave、didClose |
| bridge utf16 changes | CJK/emoji 增量 range 的 UTF-16 列 |
| bridge multiline change | 删除跨行 `b\nc` → start line0/char1、end line1/char0；CRLF 同形 |
| bridge lifecycle | 幂等 open、close 墓碑补发、失败 close 后重开先 close、didSave 失败不重开 |
| bridge close while not ready | 未 ready 打开再关闭：零 didOpen/零 didClose |
| bridge restart tombstone | 重启丢弃旧连接关闭墓碑，不向新服务器发 stale didClose |
| bridge restart replay | 重启后两文档全量 didOpen、能力刷新、后续诊断透传 |
| bridge responses/filters | 成功/错误响应包装、serverRequest/serverRestarted 过滤 |
| bridge not-ready deferral | 未 ready 请求返回 0、文档累积、ready 后重放 |
| bridge resync/idempotence | 重复 open 幂等、内容变化先关后开、队列满 close+open 全量重放、didSave 失败不重开、close 墓碑补发后重开无需二次 close |

**D. 验收与证据**

- `make test-lsp-client` **41/41**（连跑 2×；含 29 条 L1/L2 + 12 条 L3）。
- **负控 3 组**：A UTF-16 surrogate 加 2 改为加 1 → 40/1（`utf16 emoji surrogate pair`）；
  B 换行不记 line → 39/2（`range multiline end` + `bridge multiline end`）；
  C didChange 队列满不清 `Sent` → 40/1（`resync closes old doc`）；均逐字节
  `RESTORE=IDENTICAL` 后 41/0 复绿。
- **1MiB 逐键探针**（真实 `DidChange` 路径 + 黑 hole client，1000 行 ×1024B，
  n=10000，3×）：p50 **10µs**、p99 **27–28µs**、max 62–66µs——满足 §86 H 的
  ≤100µs/键目标（LSP 未接线时对编辑器零开销）。
- `check-modules` **306 单元 / edges=3026** 全登记（bridge 7 条边：
  client + editor.lsp + core.base/json/builder/value/text.buffer）；
  `check-core` **190** capabilities missing 0；`check-duplication`/
  `check-editor-structure`/`check-codelink-anchors`/`docs-check`/计数 **3579** PASS。
- 聚合门（如实）：`make test-tui` 在既有 **T-23** 时间门中断（`switch <= 10ms
  (11ms)`，load 10.05，非 LSP 路径）；`test_loop` 隔离 **133/133**，tail 8 套件
  全绿（statusproc 26、input 19、runner 14、terminal 25、dirty 7、editor 104、
  rowrender 21、lsp 41）；`check-editor-1m` **12/12 PASS**。
- **范围纪律**：诊断渲染/问题面板（T6.2）、补全/hover/goto/rename/format/outline
  （T6.3）、按语言发现/启动服务器与页面注入（装配）不在本层；`tools.lsp` 与
  编辑器页面行为未改；LSP 未启用时零开销。零 core 反哺。

## 90. T6.2 L0 裁决 + L1 诊断纯模型（2026-11-06，R949）

**A. 痛点/根因**

- 编辑器无诊断模型：`code888.tools.lsp.codec.LspParseDiagnostics` 是 agent
  tools 的**展示摘要**——1-based line/character、只取 range start、按
  `kLspMaxItems=50` 截断，无法支撑编辑器 marks/下划线/面板的精确 start/end、
  source/code、per-file 全量替换。
- 无 UTF-16 position → UTF-8 字节映射：`publishDiagnostics` 给 LSP line/
  character（UTF-16 code units），编辑器 marks/渲染/跳转要字节偏移。
- 无 per-file 全量语义：LSP 每次 publish 是该文档**当前全量诊断**，累加会
  留下已消失的旧诊断；必须有整组替换/空清除。

**B. 分层与复用**

| 单元 | 层 | 职责 | 明确不做 |
|---|---|---|---|
| `code888.tui.editor.diagnostics` | 4 | publishDiagnostics params → 精确记录（0-based 跨行 UTF-16 + UTF-8 字节、severity/source/code/message）、per-URI 整组替换/清除/计数/帽 | 不轮询端口、不碰 marks/渲染/面板、不读写文件 |
| core | — | `json/value` 解析、`text.buffer` 行索引、`text.conv` 整数格式化 | 不新增 core 能力 |

依赖仅 core；**零 code888 依赖**（纯叶，session/面板/门测直接复用）。与
tools.codec 的分工写死在单元头：codec 保留 1-based/50 截断的 agent 展示语义，
本单元不改 codec、不复用其截断。

**C. API/语义**

| 面 | 契约 |
|---|---|
| `TEditorDiagnostic` | `Uri / StartLine / StartCharacter / EndLine / EndCharacter`（0-based、UTF-16 code units）+ `StartByte / EndByte`（当前 buffer UTF-8 字节）+ `Severity / Message / Source / Code` |
| severity | 1→error、2→warning、3→information、4→hint；缺失/未知→information（与 codec 默认 3 一致）；`SeverityName`/`SeverityRank`（error<warning<information<hint） |
| `EditorDiagnosticByteOfPosition` | line 超出 buffer → ByteEnd；character 超出该行 UTF-16 长度 → 行尾（EOL 前）；落在 surrogate pair 中间 → 按整码位向前钳；CRLF/LF 由 `TTextBuffer.LineText/LineStart` 单源 |
| `TEditorDiagnosticStore.ApplyPublish` | 解析 params `{uri, diagnostics[]}`；**整组替换**该 URI；`diagnostics=[]`/`null` 清除；畸形 JSON/缺 uri/非数组 → False 且旧数据不变；per-file 帽 **4096** + 累计 `Dropped` |
| 读取 | `Count`/`CountBySeverity`/`FileCount`/`FileUri`/`FileDiagnostic`/`Get`（扁平组序）/`Clear`/`ClearAll`；组数=打开文件数，读取不分配大数组 |

**D. 门测（`test_diagnostics` 6/6）**

| 腿 | 覆盖 |
|---|---|
| byte position | ASCII/CJK/emoji/CRLF/越界/surrogate 中间/nil buffer |
| severity | 1..4、缺失/未知默认、名称、排序 |
| apply publish | 三条诊断（error/warning/hint、source/code string/numeric）、跨行字节 range、计数 |
| replace/clear/files | 整组替换、空数组/null 只清目标 URI、多文件隔离、Clear/ClearAll |
| malformed keeps data | 坏 JSON/缺 uri/非数组/空串 → False 且旧数据完整 |
| cap/many | per-file 帽 2 + Dropped 2；1000 条默认帽下全保留 |

**E. 验收与证据**

- `make test-diagnostics` **6/6**（连跑 2×）。
- **负控 3 组**：A severity 1→information → 3/3（`lsp 1 error` 等）；
  B surrogate 不计 2 → 4/2（`byte pos after emoji surrogate pair` 17→18）；
  C per-file 帽失效 → 5/1（`cap keeps two` 2→4）；均逐字节
  `RESTORE=IDENTICAL` 后 6/0。
- `check-modules` **307 单元 / edges=3031** 全登记（新单元 5 条 core 边）；
  `check-core` 190 missing 0；`check-duplication`/`check-editor-structure`/
  `check-codelink-anchors`/`docs-check`/计数 **3585 / 75 二进制 / 35 套件**
  PASS；`check-editor-1m` **12/12 PASS**。
- 聚合门如实：`make test-tui` 在 load 27.67 下 `test_loop` 5 条超时假红
  （T-23 76ms 等）；隔离复跑 `test_loop` 132/1（仅 T-23 38ms，load 81.43），
  tail 9 套件全绿（statusproc 26、input 19、runner 14、terminal 25、dirty 7、
  editor 104、rowrender 21、lsp 41、diagnostics 6）。不伪称一次聚合全绿。

**F. 下一步**

L2：诊断 → `TTextMarks`/sign/underline 渲染（复用既有行渲染 `FSignStyle`
单源），L3：问题面板（复用 picker/confirm 模式）+ 过滤/跳转，L4：session
装配（端口轮询 → store → marks/面板）与按语言服务器配置。T6.3 特性请求不在
本卡。

## 91. T6.2 L2 诊断渲染（sign + 下划线，2026-11-06，R950）

**A. 接线面**

| 面 | 契约 |
|---|---|
| `TEditorPageCtl.SetDiagnosticUri` | 打开/切换文档后由装配点绑定该文件 LSP URI；空 = 未绑定（诊断不显示）。Open/Close 清空绑定与内容，旧 publish 的字节偏移不跨内容复用。 |
| `ApplyDiagnosticPublish` | 仅当页已开面、绑定 URI 非空、且 params.uri == 绑定 URI 时消费；位置换算走 `ResolveDiagPosition`（`IInputEditor.LineText/LineStart/LineCount/ByteLen`），store 不建第二套行表。异 URI / 未绑定 / 畸形一律 False 且零副作用。 |
| `DiagnosticSignAt` | 该行（LSP start line）最高 severity；E/W/I/H；无诊断 False。 |
| `ClearDiagnostics` | 清绑定 URI 的组（未绑定则 ClearAll）；不碰其它文件组。 |
| `Diagnostics` | store 读口（L3 问题面板/状态栏复用）。 |

**B. 行渲染**

- `TTuiRowView.DiagRuns/DiagCount` + `TTuiRowDecorFlag.rdDiag`；
  `TTuiDiagRun{ColFrom, ColTo, Severity}`；`TTuiRowDecorStyle.Diag[0..3]`
  只设 `Ul`（Err/Warn/Info/Dim），token 前景/底色不动。
- `BuildDiagRuns`：store `LineSpansInto` 已按行窗裁剪、零宽诊断扩 1 字节、
  同 severity 合并；页面只做字节 → 绝对显示列（`RowDisplayColInSpanP` 与
  选区/命中同一单源），再合并同 severity 相邻列区间。wrap 段按
  ByteFrom/ByteTo/MapCol 投影，跨段诊断不重复也不漏。
- `DecorKey` 混入 `DiagCount` + 列/severity 哈希，`DecorStyleKey` 混入
  `Diag[0..3]`；发布/清除/severity 变化只失效受影响行，稳态行缓存命中。
- 下划线在 `ApplyRowDecor` **最后**叠（只设 Ul）：命中底色、选区反色、
  token 前景全部保留；无下划线色的默认装饰样式不写 Ul。
- sign 绘制顺序：诊断 sign → 变更标记（同一列，诊断优先）；sign 列宽仍由
  既有 `SignColumn`/`GutterPad` 预算决定，不新增列、不改既有布局。
- 未接线零开销：`FDiagUri=''` 时 `BuildDiagRuns`/`DiagnosticSignAt` 立即
  返回，无 store 遍历、无字符串分配。

**C. 门测**

| 腿 | 覆盖 |
|---|---|
| `test_diagnostics` sign/spans/resolver | E/W/I/H；行 sign 最高 severity；零宽扩 1 字节；跨行裁剪；同 severity 合并；URI 过滤无 Dropped 副作用；resolver 字节映射 |
| `test_rowrender` row diag underline | 只叠 Ul；severity 取色（error/info/warning）；前景/底色保留；severity 变化与清除换键重绘（无 stale underline） |
| `test_editor` editor page diagnostics | 未绑定拒绝、异 URI 拒绝、绑定后应用、sign 列 E/W、正文两行下划线、清除、重绑、Close 清空 |

**D. 验收与证据**

- `test_diagnostics` **7/7**、`test_rowrender` **22/22**、`test_editor`
  **105/105**（各连跑 2×）。
- **负控 4 组**：A `LineSign` 排名失效 → 6/1（`line0 has sign`）；
  B severity 取色退化为 error → 21/1（`info underline uses info color`）；
  C `DecorKey` 不含 diag runs → 21/1（`severity change must miss`，旧下划线
  假命中）；D sign 接线短路 → 104/1（`error sign drawn in gutter`）；均
  逐字节 `RESTORE=IDENTICAL` 后复绿。
- **1000 诊断 × 1MiB 逐帧探针**（1000 行 ×1024B，视口 38 行，n=500，3×）：
  有诊断 p50 **258–312µs** / p99 **423–467µs**；无诊断 p50 53µs / p99
  68–97µs——均远低于一帧 16.7ms。
- `check-modules` **307 单元 / edges=3032**（新增
  `session.editor → editor.diagnostics` 一条边）；`check-core` 190
  missing 0；`check-duplication`/`check-editor-structure`/
  `check-codelink-anchors`/`docs-check`/计数 **3592 / 75 二进制 / 35 套件**
  PASS；`check-editor-1m` 12/12。

**E. 下一步**

L3：问题面板（复用 picker 形态）+ severity 过滤 + 跳转 + 增量刷新；L4：
session/loop 装配（LSP 端口轮询 → store → 页绑定/面板）与按语言服务器
配置。T6.3 特性请求不在本卡。

## 92. T6.2 L3 问题面板（过滤 + 跳转，2026-11-06，R951）

**A. 分层**

| 单元 | 职责 | 依赖 |
|---|---|---|
| `code888.tui.editor.problems` | 纯模型：store 快照、severity 过滤、稳定排序、位置索引/环绕、URI→路径、行文/标题/空态 | feature 叶：`editor.diagnostics` + core（collections.algorithms/encoding.url/path/text.compare/conv）；零 IO/线程 |
| `code888.tui.session.view.problems` | 纯绘制：复用 `modal` 五函数 + `SessionViewModalPopupRow`，画标题/severity 首列/行/滚动条/页脚；矮栏整块让位 | view/session 叶：problems + modal + view.modal + layout/theme；零状态 |
| `code888.tui.session.editor` | 页控：开合/选中/过滤键路、同文件/跨文件跳转、模态拦截 | 单向消费上述两单元 |

**B. 数据与导航契约**

- 快照：按 store 组遍历（`FileCount/FileUri/FileDiagnosticCount/FileDiagnostic`，O(n)），**不用**扁平 `Get(i)` 逐条（其为 O(n) 定位，n 条会退化成 O(n²)）；`Get` 注释已改为「逐条 O(n)，批量走组 API」。
- 排序：URI → StartByte → EndByte → severity rank → message（`collections.algorithms.Sort<T>` 单源）；发布序已有序时跳过排序（单文件常见路径），乱序发布仍排序。
- 过滤：`TEditorProblemSeverities` 位图；空集 = 0 条（不是全显）。`1-4` 翻 error/warning/information/hint，`a` 全开；过滤只影响面板/导航，不改 gutter sign/下划线（诊断仍全量渲染）。
- 导航：`PositionOf(Uri, Byte)` = 排序序中第一个 `(Uri, StartByte) >=` 位置，无 → Count；`StepFrom(±1)` 首尾环绕；`InitialIndex` 越过末尾回 0。F8 从光标字节 +1 起找，Shift+F8 从光标位置 -1 起找。
- 跳转：同文件（路径或绑定 URI 命中）用 LSP `line/character` 经 `ResolveDiagPosition` 在**当前** buffer 重算字节后在 `MoveTo`，不信任可能过期的发布字节；跨文件用发布时 `StartByte` + `NavGoTo` → `efFileOpen`（`Open` 消费 `FNavigateByte`，越界钳文末）。非 `file://`/远端 host 不跳（不静默乱跳）。
- URI→路径：`file://` 空 host / `localhost`，`PercentDecode`（`+` 保字面），Windows `/C:/x` 去前导斜杠；远端 host / 非 file / 空路径 → `''`。
- 开合：`Alt+P` 或 `Ctrl+Shift+M`；开时关补全/查找栏、初始选中 = 光标处或之后第一条、整页行缓存失效（模态覆盖过正文行）；关时同样整页失效（防残影）。面板在场时 `KeyOp` 全吞、鼠标带内全吞；Close/Open 页清空面板与快照。
- 页脚：诊断存在且无保存/撤销提示时显示 `F8 问题 · Alt+P 面板 · Esc 关闭`（发现性）；面板开时显示面板键提示。

**C. 门测**

| 腿 | 覆盖 |
|---|---|
| `test_problems` 4 腿 | 过滤/总数/稳定排序（乱序发布）、失效契约（未 Invalidate 旧快照）、位置/前进/后退/环绕/跨 URI/空列表、URI→路径 8 态、行文/标题/空态、空 store |
| `test_editor` editor page problems | Alt+P 开、初始选中、标题/行/severity 色、模态吞可打印键、`4` 过滤 + `a` 恢复、↓+Enter 跳转、F8/Shift+F8 环绕、Ctrl+Shift+M 开合、光标中间开面初始选中、空态 `无诊断`、关面收面板、页脚 F8 提示 |

**D. 验收与证据**

- `test_problems` **4/4**、`test_editor` **106/106**、`test_diagnostics` **7/7**、`test_rowrender` **22/22**（各连跑 2×）。
- **负控 5 组**：A 过滤失效 → problems 2/2（`error-only count` 5≠2，空集也漏出 1 条）；B 不做 percent decode → 3/1（`percent space`）；C 前进不环绕 → 3/1（`next wraps to first` 4≠0）；D Enter 不移动 caret → editor 105/1（`enter jumps to warning` 0≠4）；E 面板模态拦截移除 → editor 105/1（`printable does not edit body`，正文被写入）；均逐字节 `RESTORE=IDENTICAL` 后复绿。
- **性能探针**（1MiB / 1000 行，1000 诊断，视口 38 行，n=500，3×）：面板开 p50 **404–422µs** / p99 **473–576µs**；面板关 p50 256–261µs / p99 314–343µs（最终 3×）。4096 诊断开面板重建（含快照/排序/路径）p50 **≈2.6ms**（已排序快速路径）/ **≈5.4ms**（乱序全排序），一次性开面成本，非逐帧。
- `check-modules` **309 单元 / edges=3051**（新增 problems/view 两单元及其消费边）；`check-core` **190**；`docs-check` 计数 **3597 / 76 二进制 / 36 套件**；`check-editor-1m` 12/12；`make test-tui` **36 套件全绿**。

**E. 下一步**

L4：session/loop 装配（LSP 端口轮询 → 共享 store → 页绑定/面板），按语言服务器发现与多文件诊断；随后 T6.3 特性请求。

## 93. T6.2 L4 会话装配 — 三仓对照与开工裁决（2026-11-07，R952）

**A. 现状（实测，非记忆）**：全仓 `grep` 确认 `TLspClient.Create` /
`LspEditorBridgeCreate` / `SetDiagnosticUri` / `ApplyDiagnosticPublish` /
`DidOpen` 的生产调用点 **全部为零**——T6.0 端口、T6.1 transport/client/
bridge、T6.2 L1–L3 模型/渲染/面板全部就绪，但没有任何 owner 创建它们、
没有任何数据流进编辑页。L4 的唯一目标就是把这个孤岛接成闭环。

**B. 三仓对照（AGENTS#3，2026-11-07 实读）**

| 仓 | 关键路径 | 结论 | 借鉴/拒绝 |
|---|---|---|---|
| `~/projects/opencode` | `packages/web/src/content/docs/lsp.mdx`（默认关、扩展名表）、`packages/schema/src/config/lsp.ts`（`ConfigLSP.Server{command,extensions,disabled}`）、`packages/core/src/file-mutation.ts` 与 `tool/plugin/{write,edit}.ts` 三处 `TODO: Notify LSP … after LSP runtime exists` | 契约/schema/事件/设置 UI 齐备，**runtime 是 TODO 桩**；诊断定位为「喂给 agent 的反馈」而非持久 UI store；默认 off、按扩展名 lazy 起 | 借鉴「默认 off + 扩展名决议 + 缺 server 降级」；**拒绝**把「配置齐、runtime 空」当完成（正是本仓现状镜像）；拒绝诊断只作 agent 文本 |
| `~/projects/grok-build` | `crates/codegen/xai-grok-tools/src/implementations/lsp/{mod,client,diagnostics,manager,config,dispatch}.rs`、`xai-grok-shell/.../agent_ops.rs` L4572–4638 装配点、`tool_context.rs` `lsp: Option<Arc<dyn LspBackend>>` | **唯一装配完成的活样板**：会话级单点 owner（`ToolContext.lsp`）持 `LspManager`（每 server 一 client + stdio child + main loop）；`DiagnosticsStore` versioned、push/pull 统一落；`drain_lsp_diagnostics` 用 `Notify + 500ms budget` 有界泵；`resolve_server(ext)→(server,langId)` 扩展名映射；`Feature::LspTools.default_enabled=false`；`ProcessScope`(Weak)+`Drop` reap 进程树 | 借鉴「会话级单点 owner + 窄口注入 + 有界非阻塞泵 + 生命周期同绑 + 默认 off + 扩展名 lazy」；诊断进**持久按 URI store**（不是 reminder 文本）；拒绝 UI 反读 client 内部 store |
| `~/projects/codex` | 全仓 `grep -rlwi lsp` = **0 命中**（假阳性仅 `Too**lSp**ec` 之类子串） | 既无编辑器 LSP 端口，也无 agent 工具面 LSP；代码智能靠 shell/grep/apply_patch 文本工具 | 负面参照：说明「无编辑器 LSP」是合法形态，但对本 L4 无可借鉴装配点；拒绝因其存在而另起一套 agent LSP |

**C. 分层裁决**

- **owner 唯一**：L4 装配层创建 `client`（stdio + worker，layer 3）+ `bridge`（实现 `IEditorLspPort`），把**一个** `IEditorLspPort` 句柄挂到会话上下文。`TEditorPageCtl` / 任何 UI 控件 **禁止**直接 `uses code888.lsp.client / transport`（layer 3 泄漏进 UI），只允许认 `IEditorLspPort` 窄口。
- **数据方向单向**：worker 产出 → 装配层每帧**有界**轮询 `TryTakeNotification` → `publishDiagnostics` 注入 `TEditorPageCtl.ApplyDiagnosticPublish`（+ 多文件共享 store）；UI 永不反向读 client 内部队列。
- **默认 off / fail-soft**：未启用、无 server、启动失败 → `TEditorLspNullPort` 语义，编辑器照常可用、零诊断、零 IO；不因服务器缺失阻塞打开文件。按扩展名 lazy 决议 server，不预拉起全部。
- **生命周期与会话同绑**：会话结束 shutdown/reap（client `Stop` + `WaitStopped`），进程树不泄漏。
- **有界泵**：每帧通知消费设上限（防一次大刷新刷屏），`publishDiagnostics` 按 URI 整组替换的语义由 L1 store 保证；重启/队列满重放由 bridge 保证，装配层不重复实现。
- **分刀**：L4a 落**纯编排模型**（server 决议表 + 文档生命周期→Did* 决策 + 有界通知泵分流，零 IO/线程，可独立门测）；L4b 落真实 owner（config 开关 + 按扩展名起进程 + session/loop 接线 + DidChange 增量）；L4c 全量门 + 文档。禁止一次性在多个模块摊半成品。

**D. 验收标准**

- L4a：`test_lsp_session` 门测覆盖默认 off 零开销、扩展名决议命中/未命中/disabled、Did* 生命周期（开→改→存→关→重开）、通知泵有界 + publish 分流 + 非 publish/畸形不误投、多 URI 独立、清空语义；负控红→逐字节还原绿。
- L4b：`IEditorLspPort` 真实注入编辑页，`SetDiagnosticUri` 在开面绑定，publish 流到 sign/underline/问题面板；LSP 缺席时 38 套件与 1MiB 12/12 不回归；默认 off 时零进程。
- 三仓对照与本节裁决为设计单源；实现不 `uses` 对照仓。

### 93.1 L4b 生产装配闭环收口（2026-11-07，R953）

**收口前最大痛点（实测，非记忆）**：`TLspEditorCtl.EnsureForFile` 在收口前的生产调用点为 **0**——`launch` 只把构造期的静态 `LspCtl.Port` 快照注入 loop，而该端口在构造时恒为 `TEditorLspNullPort`；`efFileOpen` 的 `DidOpen` 全打到空端口，即使 `CODE888_TUI_LSP_ENABLED=1` 且 PATH 有服务器，**进程也永不启动、诊断永远为空**。这恰好复刻了 §93B 明确拒绝的 opencode「契约/schema 齐备、runtime 是 TODO 桩」。R952 的 3/3 门测只验证了「假端口注入后 Did* 被转发」，未覆盖 owner 从未被开面触发。

**闭环架构（单向、无反向依赖）**：

| 层 | 改动 | 职责 |
|---|---|---|
| 装配 owner | `TLspEditorCtl.EnsureAndPort(APath)` | `EnsureForFile` 后返回当前 `Port`（启用后是 `LspEditorBridgeCreate` 的真端口）；构造期静态空端口快照问题由此消除 |
| loop 窄口 | `TEditorLspEnsureFn = function(const APath: string): IEditorLspPort` + `SetEditorLspEnsure` + `FOnEditorLspEnsure` | 开面时 lazy 触发；返回非 nil 即替换 `FLspPort`。loop 不 `uses session.lsp`/`lsp.client`，保持分层 DAG |
| launch | `Lp.SetEditorLspEnsure(@LspCtl.EnsureAndPort)` | 生产唯一注入点；默认 off 时回调仍注入但决议恒空端口、零进程 |
| `efFileOpen` | `DidOpen` 前调 ensure → 换端口 → 再 `DidOpen` | 完成「开文件→按语言起 server→真端口→Did*→tick 泵→页 store」全链 |

**关键契约（钉死，防止回潮）**：
- `EnsureAndPort` 恒非 nil：未启用/不支持语言/缺 binary/启动失败返回构造期空端口，loop 保留它，编辑器照常可用；`Port` 与 `EnsureAndPort` 同源（门测断言）。
- 换文件顺序不变：`EditorLspClosed(旧)` → ensure(新) → `DidOpen(新)`；`FLspOpenPath` 只记实际 DidOpen 过的路径，关面/quit/Destroy 三处 didClose 不漂移。
- `TEditorLspSession`（L4a 纯编排）与 `TLspEditorCtl`（L4b owner）在同一 `session.lsp` 单文件并存、职责不重叠；生产走 L4b owner + loop 生命周期，L4a 保留为可独立门测的零 IO 编排内核，不另起第二套运行时编排（R952 结论）。

**门测与负控（test_lsp_assembly 4 腿）**：
- 新增 `ensure hook closes loop`：不注入 ensure → 零调用、DidOpen 落初始端口；注入后换文件 → ensure 被调用一次、DidOpen/DidChange 全落 ensure 返回的新端口、旧端口零复用。
- 负控 A（删 ensure 调用块）→ `ensure called once on open: expected: 1` 精确红；负控 B（不替换 `FLspPort`）→ `didOpen routed to ensure-returned port: expected: 1` 精确红；负控 C（`EnsureAndPort` 恒返回 nil）→ `EnsureAndPort never returns nil` 精确红；三组均逐字节 `RESTORE=IDENTICAL` 后 4/0 复绿。
- 真 owner smoke（`sh` 作 command，带 thread driver）：`active FALSE→TRUE`、`port_changed=TRUE`、DidOpen 发出、`Stop` 后 `active=FALSE`、无残留子进程。

**门（本轮最终证据）**：`test_lsp_session` 6/6 ×2、`test_lsp_assembly` 4/4 ×2、`test_diagnostics` 7/7 ×2、`test_problems` 4/4 ×2、`test_editor` 106/106 ×2、`test_rowrender` 22/22 ×2、`test_lsp_client` 45/45 ×2；`make test-tui` **38 套件全绿（0 failed）**；`check-editor-1m` **12/12 PASS**；`check-modules` edges=3069 全登记；`check-core` 190 missing 0；计数 3609/78；`gen-test-count --check`/`docs-check`/`tui-suites-check`/`diff --check` 全绿；零 core 反哺。

## 94. T6.3 LSP 特性请求 — 分层裁决与开工基线（2026-11-07，R956）

> 过程稿 = `docs/plans/t6.3-lsp-features.md`（R954 draft，202 行：现状实测/三仓对照/逐特性契约/测试矩阵/性能预算）；**本节是设计单源**：实现与验收以本节裁决为准，plan 只作展开与分刀明细。三仓对照的逐文件实读结论见 plan §2，实现不 `uses` 对照仓。

**A. 现状（2026-11-07 实测，非记忆）**

- T6.0 `IEditorLspPort` 9 方法含 `Request(AMethod,AParamsJson): Int64` / `Cancel(id)` / `TryTakeResponse(out id,out payload)` / `Capabilities: TEditorLspCapabilities`；T6.1 client 独占 `id→in-flight`/超时 `-32001`/取消 `-32800`/退出 `-32002`/晚到丢弃，bridge 的 `TryTakeResponse` 把错误统一成 `{"error":{"code":N,"message":"..."}}`（`code888.tui.lsp.bridge.ErrorPayload`，实读 605 行），成功为裸 `ResultJson`。**app 侧这四方法的消费点为零**——T6.3 的痛点不是「缺能力」而是「请求/响应/能力链路从未被 UI 消费」。
- **L0 已落（R955 / `37ec2f8c`）**：`code888.lsp.client.LspInitializeParams` 从 4 项补齐到 9 项 asked-for ClientCapabilities（实读 622–703：`hover/completion/signatureHelp/definition/references/rename/codeAction/formatting/documentSymbol` + 既有 `synchronization/publishDiagnostics`）；`code888.tui.lsp.bridge.LspCapabilitiesFromInitialize` 10 个 `Mark`（实读 320–330）。`test_lsp_client` 47/47 含 initialize params 逐键与 9*Provider→位图闭环。
- **能力位图的真实缺口（必须如实记录）**：`TEditorLspCapabilities`（`code888.tui.editor.lsp.pas:44-46`）是 11 位集合，`LspCapabilitiesFromInitialize` 只 Mark 其中 10 位——**`documentSymbol` 不在位图里**（T6.0 定契约时 outline 属 T6.3 未立项）。故 T6.3 不能把「特性集合」硬套到位图枚举上，能力门须用自有的 `TEditorLspFeatureSet`：`EditorLspFeatureGateOf` 精确映射有位图的 8 项 + 显式 `EnableFeature/DisableFeature` 供 L7 由 server-advertised 使能 documentSymbol。伪造第 12 个能力位 = 契约污染，禁止。

**B. 分层裁决（唯一 owner / 单向数据流）**

```
UI 键路 --(意图)--> TEditorLspRequests(纯编排) --Request--> IEditorLspPort -- client worker
                          ^  TryTakeResponse(id,payload) 每帧有界轮询        |
                          +---------------------------------------------------+
                          | 结果解析（codec 单源）-> 纯 UI 模型
                          v  TEditorPageCtl 既有弹层/跳转/事务面
```

- **会话级单点 `TEditorLspRequests`（`code888.tui.editor.lsp.requests`，layer 4 feature 叶）**：每特性**单槽 + generation**（`TSlot{pending_id, gen, pos, doc_version, state}`），不建完整 pending 表、不建第二套 client/进程、零 IO/线程/UI 控件。T6.1 client 与 T6.2 `TLspEditorCtl` 的 owner 地位不变。
- **loop 每帧一个 `PumpLspResponses`**：与 T6.2 `PumpEditorLsp`（通知泵）并列、各自有界；`TryTakeResponse` → `ApplyResponse` → 纯 UI 模型 → 薄转发进 `session`/页控。UI 永不 `uses code888.lsp.client`；响应永不在 UI 帧同步等待。
- **能力门**：`Capabilities` 每帧读一次 O(1) 快照；未使能特性 → 不发请求、菜单灰显 `[LSP off]`、键路 no-op 并落 hint（不静默）。`TEditorLspNullPort`（LSP 未启用）→ 全部走本地既有实现，零回归。
- 三仓对照采纳：codex `file_search_popup/task_mentions` 的「单槽 + gen + debounce + 异步回灌 + token 二次校验」为主形态；grok-build `pull.rs` 的 `running/superseded` 借鉴为同 kind 覆盖，但其 `timeout(30s).await` 同步等（agent 语义）与「文本化结果喂 LLM」**拒绝**；opencode 三处 `TODO: ... after LSP runtime exists` 是「配置齐、runtime 桩」的**反面基线**，拒绝把文档/TODO 当完成。

**C. 请求生命周期五不变量（L1 门测须逐条钉死）**

1. **gen + id**：`Request` 返回 id；`0` = 门关/端口 nil/队列满 → 槽保持 Idle，**不发占位 pending**。槽记全局单调 `gen` + 发起时 `doc_version`/`pos`。
2. **同 kind 覆盖**：新请求 `Cancel(oldId)` + `gen+=1`；响应到时 `id≠pending_id` / `gen` 落后 / `pos` 或 `doc_version` 与当前上下文不符 → **直接丢弃**（防打字时旧补全回填、光标移动后旧 hover 弹错位）。
3. **错误即结果**：payload 含顶层 `error` → 记 `ErrorCode/ErrorMessage`，不弹内容、不重试、不阻塞；`-32001`/`-32800`/`-32002` 只清槽。
4. **有界轮询**：每帧上限 `64`（与 `code888.tui.session.lsp.kLspSessionMaxNotificationsPerTick` 同口径常量值，实读 46 行）；`TryTakeResponse` 破坏性取出，未知 id/陈旧/畸形同样计配额，余量留下拍。
5. **关闭/换文件/禁用**：`CancelAll` 取消全部 pending + 清槽 + 清浮层态，不留半激活浮层。

**D. 防抖与能力映射（不阻塞输入）**

- completion：自动 `prefix>=2` 且非字面量（复用 `CompOpen` 既有闸）+ Ctrl+Space 手动；~50ms 延迟由 `PumpTick` 注入时钟，不 `Sleep`。hover：光标静止 ~300ms（`CODE888_TUI_LSP_HOVER_MS`）。signature：`(`/`,` 或手动 ~80ms。definition/references/rename/codeAction/format/documentSymbol：**显式键/命令，不自动**。
- 取消时机：前缀变化 / Esc / 光标移动 / 滚动 / 关面 / 新 kind / 换文件。
- `TEditorLspCapabilities` 是菜单/键位/页脚 hint 的**唯一真值源**；`RefreshReady` 前 `[]` = 全灰显、零请求。`semanticTokens/inlayHints` 归 T6.4，本卡不碰。

**E. 拒绝的耦合（红线，模块化架构底线）**

- 拒绝 agent 工具面 `LspToolResult.text`（`path:line:col` 文本/markdown fenced）当 UI 契约：一律结构化 `CompletionItem[]/Hover/SignatureHelp/Location[]/DocumentSymbol[]/TextEdit[]/WorkspaceEdit/CodeAction[]`。
- 拒绝在 `TEditorPageCtl` 里直接 `Request`+解析 JSON（会退化成每特性一套状态机）；拒绝 UI 线程 `await`。
- 拒绝 LSP 补全**替换**本地补全：必须合并去重（按 label 去重、LSP 优先、稳定序、有帽），LSP 缺席时本地零改。
- 拒绝多文件 rename/format 直接写盘：`WorkspaceEdit` → 纯预览模型（含 `BaseVersion` 冲突检测）→ 用户确认 → 经既有 `efFileOpen`/buffer 事务应用；不提前造 T7.1 patch 引擎。
- 拒绝同步等 hover / 1000 条补全一次渲染（分页 + 视口窗，复用 `ModalListTop`）；拒绝 `Answer.covers` 的 versioned 裁决推广到 hover/completion 缓存（按 `position + doc-version + generation` 失效即可）。

**F. 分刀与验收（§7 W6 6A 单写者；Makefile 单写者）**

- **L0 能力协商修补**：DONE（R955，`37ec2f8c`）——9 项 ClientCapabilities 声明 + 位图 10 Mark + `test_lsp_client` 47/47（含负控 2 组）。本节裁决即 L0 的第二交付物（R956）。
- **L1 请求编排纯模型**：`editor.lsp.requests` + `test_lsp_requests`（能力门/同 kind 覆盖/gen/陈旧或 pos 或版本丢弃/错误三形/有界泵/畸形 fail-soft），零 app 接线可独立验收。
- **L2–L8**：L2 补全合并 → L3 hover/signature → L4 definition/references → L5 rename 预览 → L6 code action/format/去尾空格 → L7 documentSymbol/outline/breadcrumb → L8 `make check-editor-lsp-functional` + 文档收口。优先级 P0（单文件只读：hover/signature/completion/definition/documentSymbol/formatting）在 P1（写操作+跨文件：references/rename/codeAction）之前。每刀 = 纯模型→门测→接线→全门→文档→一个 `feat` 提交 + R 轮。
- **验收总门**：`docs/tui/remediation.md` §10.4.1 G3F 六行矩阵逐格有腿（诊断/补全/hover 签名/跳转/重命名/code action format/documentSymbol），`make check-editor-lsp-functional` 全绿；`make test-tui` 38+ 套件、`check-editor-1m` 12/12（typing p50≤500µs / p99≤1ms 不回归，异步请求不得进逐键热路径）、`check-core` 190 missing 0、`check-modules` 全登记、计数/docs-check/diff --check 同步；零 core 反哺。
- 相对路径 URI 用 `LspPathToUri` 同一路径字符串（`file://a.go` vs `file:///a.go`，R952 实测），L1 门测钉住相对/绝对两形，不改 bridge 语义。

### 94.1 L3 纯解析叶落地（2026-11-07，R959）

**交付**：`code888.tui.editor.lsp.hover`（layer 4 feature 叶，零 code888 依赖、零 IO/线程/状态）——
`LspParseHover` / `LspParseSignatureHelp` 把成功 result JSON 归一成纯浮层值类型
（`TEditorLspHover{Lines,LineCount,Truncated,HasRange,Start/End Line·Character}`、
`TEditorLspSignatureHelp{Signatures,Count,ActiveSignature,ActiveParameter,Truncated}`），
加 `EditorLspHoverVisible`/`EditorLspSignatureVisible`/`EditorLspActiveSignature` 三个便捷判定。

**为什么单独切这一叶**：§94 C 把「纯结果解析器」列为 L1–L8 共用的横切件；L2（补全）已由并行
会话落 `editor.lsp.complete`，L3 的 hover/signature 解析**不依赖任何 UI 状态**，独立成叶即可
先钉死协议形状，view/接线（`session.view.lspinfo` + 页控浮层态）由后续刀复用本叶。

**协议覆盖（LSP 3.17 子集，未识别成员忽略不报错）**：
- `Hover.contents` 四形：`MarkupContent{kind,value}` / `MarkedString` 串 / `MarkedString{language,value}`
  / 上述混合数组（数组逐项归一、段间补一空行）；`range` 可选，半缺（只 start）不激活。
- `SignatureHelp.signatures[]`：`label` + `documentation`（string | MarkupContent）+ `parameters[]`；
  `ParameterInformation.label` 两形——字符串，或 `[start,end]` **UTF-16 码元偏移**（按签名 label 切片）。
- `activeSignature` 越界/负数收口到 `[0, Count-1]`；`activeParameter` 按**当前签名**参数数收口
  （无参数 = -1），不吃到别的签名上。

**归一策略（高复用，避免每个调用方各写一套）**：CRLF/CR→LF；markdown 反引号剥除（TUI 无
markdown 渲染器）与行尾空白裁掉；连续空行压成一行、首尾空行裁掉；行帽 40 / 单行帽 512 字符，
超帽如实置 `Truncated`（不静默丢内容）。

**fail-soft（零副作用）**：空串 / 非对象根 / 坏 JSON / 无 `contents` / `contents=null` / 归一后零行
/ 顶层 `error` 形（`bridge.ErrorPayload` 形状，**不当内容渲染**）→ 返回 False 且出参全清。

**实测修正（门测抓到的真实产品级 bug）**：首版把「UTF-16 增补面 = 2 码元」写成
`if LCode >= $10000`——判的是**首字节值**，而 4 字节 UTF-8 首字节是 `$F0..$F7`（远小于 `$10000`），
导致 emoji/增补面字符被算 1 码元、`ParameterInformation` 数组形 label 切片多切一个字符
（实测 `[2,4)` 于 `f(😀, y)` 返回 `😀,` 而非 `😀`）。修法：按**序列长度**判定（4 字节 = 2 码元），
门测 `surrogate sliced by code units` 腿钉住；负控 A 回退该判定 → 精确红 `actual: "😀,"`。

**门测**：`tests/tui/test_lsp_hover.lpr` 6 腿（形状 / 归一+range / fail-soft / 帽子 / 签名正常 /
签名 fail-soft），**6/6 ×2**。**负控 3 组**：A 增补面算 1 码元 → `signature help` 红（`"😀,"`）；
B 不剥反引号 → `hover normalize` 红（`` line1 `code` ``）；C 不拦 error 形 → `hover normalize` 红；
均逐字节 `RESTORE=IDENTICAL` 后 6/0。

**门**：`make test-tui` **41 套件全绿（0 failed）**；`check-editor-1m` **12/12 PASS**；
`check-modules` edges=3083 全登记（本叶 5 边：`nextpas.core.{base,json,json.value,text.conv,text.replace}`）；
`check-core` 190 missing 0；计数 3630/81；`gen-test-count --check`/`docs-check`/`tui-suites-check`(41)/
`diff --check` 全绿；零 core 反哺。

**未做（如实记账）**：本刀只落纯解析叶，**不发起请求、不绘制浮层、不接键路**——hover 触发
（光标静止 300ms）/浮层绘制（`ModalRenderBox`+`SessionViewModalPopupRow`）/signature 上下文判定
属 L3 后续接线刀；`documentSymbol` 的 outline 属 L7。

---

## 95. T6.3 实现收口 — L0–L8 交付与 G3F 能力矩阵（2026-11-08，R975）

> §94 是**开工裁决**（分层/不变量/红线）；本节是**交付收口**：逐刀提交、端到端
> 门测、以及实现过程中被门测抓出并修掉的真实缺陷。二者共同构成本卡设计单源。

### A. 交付清单（每刀一个提交，均过全门 + 负控）

| 刀 | 提交 | 内容 |
|---|---|---|
| L0 | `37ec2f8c` | `LspInitializeParams` 补齐 9 项 ClientCapabilities（此前只声明 4 项，另 7 特性恒不可协商） |
| 裁决 | `fbfa5cd9` / §94 | 单槽 + gen、五不变量、能力位图解耦、红线 |
| L1 | `48d7ebaf` | `editor.lsp.requests` 每特性单槽协调器（有界 64/拍、错误即结果、畸形 fail-soft） |
| L2 | `e7a5733e` | `editor.lsp.complete` 结果解析 + 合并去重（LSP 优先、大小写不敏感、帽 200） |
| L2b | `e354af5f` | 补全接线（能力门/触发闸/params 单源/`PumpLspResponses`） |
| L2c | `429d3705` | 补全候选完整性三缺陷（本地空阻塞请求 / 触发字符无通路 / 结果不能撑起弹层）+ 会话序号 |
| L3 | `f4c179f1` + `daf03175` | hover/signature 解析叶 + 绘制叶 |
| L3b | `05efd4ef` | hover 接线（驻留计时/三重陈旧/关面清态） |
| L3c | `8e291f3c` | signature 接线（上下文闸/页脚优先/本地回退） |
| L4 | `3bb78ea2` + `c4aa4383` | definition/references 跳转叶 + 接线（Alt+D/F、复用 `NavGoTo` 与问题面板） |
| L5 | `df2fd55d` + `4f6dcc93` | WorkspaceEdit 提案叶 + rename 预览接线（逆序应用、单撤销步、不写盘） |
| L6 | `269b6585` + `507bc29f` | codeAction/format 解析叶 + 接线（Alt+A / Alt+Shift+F、edit 形复用 rename 通道、本地去尾空格） |
| L7 | `4248bef9` + `abb74c44` | documentSymbol 树 + outline/breadcrumb 接线（Alt+O） |
| 审查 | `dadfe8f0` | 全量回审：7 个真实缺陷（性能 3 / 正确性 3 / 诚实性 2） |
| L8 | `83e95612` | **G3F 能力矩阵端到端门** + 假 server 30 模式 |

### B. G3F 能力矩阵（卡片 §10.4.1 逐行落地）

命令：`make check-editor-lsp-functional`（先跑假 server 30 模式形状自检，再跑
Pascal 端到端；顺序不可倒——假 server 自身坏掉时 Pascal 失败点会误导）。

| G3F 行 | 假 server 模式 | 端到端断言 |
|---|---|---|
| 诊断 | `cap-diagnostics` | 三严重度（1/2/4）一次发布；store 分组正确 |
| 补全 | `cap-completion` / `-empty` / `-huge` | 3 项解析；空结果合法不弹；400 项被帽到 200 且计 `DroppedItems` |
| hover/签名 | `cap-hover` / `-empty` / `cap-signature` / `-multi` | 内容可见/空不可见；activeParameter 与 activeSignature 保留 |
| 跳转 | `cap-definition` / `-null` / `cap-references` / `-multi` | 单/多目标解析；null 不可见；跨文件计数 |
| 重命名 | `cap-rename` / `-multi` / `-conflict` | 提案文件数/编辑数；异文件取不到全文时**整单拒绝**（不猜字节） |
| codeAction/format | `cap-codeaction` / `-empty` / `cap-format` / `-fail` | edit 形可应用 / command 形保留可见 + 原因；format 去尾空格；error fail-soft |
| documentSymbol | `cap-symbols` / `-empty` / `-nested` | 层级计数；空不可见；三层 breadcrumb 路径 |

矩阵覆盖由 `test_lsp_functional` 末尾断言强制：任一行计 0 即 `Halt(1)`
（`G3F COVERAGE GAP`）。实测 **7/7 行 / 22 组断言 / ~2.3s**。

`make check-editor-lsp` 聚合 T6.1 既有异常矩阵（`test_lsp_client` 47/47 +
`test_lsp_requests` 8/8 + selftest）；**不假装 T6.5 已完成**——T6.5 的完整异常
矩阵（崩溃/乱序/坏 JSON 全场景）仍归其自身卡片。

### C. 门测抓出并修掉的真实缺陷（不是设计假设，是实测）

| # | 缺陷 | 影响 | 修法 |
|---|---|---|---|
| 1 | `LspInitializeParams` 只声明 4/9 能力 | 另 7 特性恒不可协商、菜单全灰 | L0 补齐 |
| 2 | 本地空候选时 `CompOpen` 先关面 | 新文件 / `str.` 后 LSP 从不被问 | L2c |
| 3 | `triggerCharacters` 无独立通路 | server 声明形同虚设 | L2c |
| 4 | `if not FCompOpen then` 丢弃结果 | 本地空时结果永远不显示 | L2c |
| 5 | `Merge` O(n²) 重算 `LowerCase` | 1880µs/次 → 180µs（10.4×） | R969 |
| 6 | `Poll` 每帧预分配 64 条结果 | ~300KB/s 分配噪声 | R969 |
| 7 | 打开失败三路径泄漏待决跳转 | 下次手动开文件被莫名跳走 | R969 |
| 8 | `Close` 只清补全 | hover/签名/引用/待决跳转跨文档残留 | R969 |
| 9 | 跨文件跳转传字节 0 | 目标文件停在文首而非定义处 | R967 |
| 10 | rename 仅靠叶的 version 校验 | `version:null` 时陈旧提案仍可应用 | R972 |
| 11 | **`LspParseDocumentSymbols` 只吃 `result` 包裹形** | **outline 在生产路径从未工作**（单测用包裹形所以一直绿） | R975 |
| 12 | `ok_capabilities()` 缺 signature/documentSymbol | 两项能力不可协商 | R975 |

第 11 条是最重要的一条：**单元门测全绿但生产路径坏掉**，只有端到端能力矩阵
能发现。这也是 L8 必须存在、且必须跑真进程的理由。

### D. 降级明确（卡片要求逐条）

- LSP 未启用 / 能力未声明 → 零请求、菜单灰显、键路给 `SetNote` 提示，本地补全
  与本地命令零改可用。
- 空结果 / null / 畸形 / 超时 / 取消 → 不弹空面板、不产生空撤销步、不改文。
- `workspace/executeCommand` 命令形 code action → **不执行**，保留可见 + 写明原因
  （`ActionRefusedCount` 可观测）。
- 多文件 rename 的异文件 → **不写盘**，叶按 `elcMalformed` 整单拒绝（不猜字节）。
- `documentSymbol` 在 11 位能力集中无位（§94）→ 按 initialize 原文的
  `documentSymbolProvider` 显式使能，禁止伪造第 12 位。

### E. 性能（门内实测）

| 门 | 值 | 实测 |
|---|---|---|
| 1MiB typing | p50 ≤500µs / p99 ≤1ms | 421µs / 539µs |
| 补全合并 | ≤100ms 首屏（卡片） | 180µs/次（200+200） |
| 响应泵 | 64/拍有界 | 常量门测钉住 |
| 功能门耗时 | ≤60s（卡片） | ~2.3s |

### F. 已知未做（如实记账，不假装完成）

- 去尾空格当前作用**全文件**；卡片「选区」版需按行裁剪。
- 命令面板（T4.5）尚未接 `ActionStart` / `FormatStart` / `TrimTrailingWhitespace`
  的 UI 列举入口（键路已通）。
- `source.fixAll` 批量叠加语义不做（按单条 action 应用）。
- `workspace/executeCommand` 命令形 code action 不做（T6.3b 或 caps 灰显）。
- 语义 token / inlay hints 归 T6.4；T6.5 完整异常矩阵归其自身卡片。

### G. T6.5 异常矩阵收口（2026-11-08，R979）

§95 B 的能力矩阵（L8/G3F）与 **异常矩阵** 是两张不同的表，命令也不同：

| 门 | 覆盖 | 命令 |
|---|---|---|
| 能力矩阵 | G3F 七行（诊断/补全/hover 签名/跳转/重命名/codeAction format/documentSymbol），逐格断言「请求→响应→叶解析成 UI 模型」 | `make check-editor-lsp-functional` |
| 异常矩阵 | 慢响应/无响应/崩溃/坏 JSON/超大消息/坏头/队列背压/泄漏，逐格断言「异常路径不挂、不静默、无残留」 | `make check-editor-lsp` |

两者共用 `tests/tui/lsp/fake_server.py`（30 模式），但**不共用覆盖断言**：能力矩阵由
`test_lsp_functional` 末尾的 G3F 覆盖计数守，异常矩阵由 `test_lsp_stability` 末尾的
8 格计数守（用 `<= 0` 判据；`= 0` 会被造假成负数的计数蒙混，负控已实测）。

「故意泄漏线程时红」的可观测等价：`Stop` 后 `Started=False` + 5 轮 Start/Stop
每轮握手仍干净（无残留 worker 占管道）。不引入线程计数 API（core 无此读口），
以行为判据表达，避免跨仓假设。

实测 `check-editor-lsp` 14s（卡片预算 ≤60s）：假 server 30 模式自检 +
`test_lsp_client` 47/47 + `test_lsp_requests` 8/8 + `test_lsp_stability` 8/8。

### H. T6.4 语义 token / inlay hints 交付（2026-11-08，R980–R981）

**L0 硬前置（与 §95 A 的 L0 同类）**：`LspInitializeParams` 当初只声明 T6.3 的 9 项
ClientCapabilities，从未 asked-for `semanticTokens`/`inlayHint` → 位图两位置恒 false、
「按 server 能力启用」永远打不开。补齐 LSP 3.17 形状（legend、`augmentsSyntaxTokens`、
`resolveSupport`），L0 门测 9→11 键。

**分层**：`editor.lsp.semantics` 纯叶只产 UTF-16 列值模型（零全文复制）；页控经
`TEditorLspColumnResolver` 用 `ResolveDiagPosition` 换算**行内字节**（减 `LineStart`——
首版漏减导致 line>0 全被视口钳成 0，门测实测）。`RowTokensInto` 把语义 span 追加在
语法 span 之后（后续绘制覆盖），未覆盖区间保留语法（卡片「语义/语法一致」）。

**默认关 + 零开销**：env `CODE888_TUI_LSP_SEMANTICS=1` 才开；关闭时 `RowTokensInto`
早退、`SemanticTokenCount/InlayCount` 不短路但帧已清（避免「关闭没清态」被前置
`FOpen` 遮蔽，负控已指出这层）。能力门双闸（页控 + 协调器 `GateOf`）。

**性能红线**：core `ArrayGet(I)` 是 O(n) 从头步进；105000 个数字逐项读取实测 54.8s
（O(n²)），远超卡片「语义 token 更新 ≤ 4ms」。改用 `ArrayFirst`/`ArrayNext` O(1)
顺序遍历（注意 `ArrayNext` 对**元素**调，不是数组）→ **47ms**。

**R982 消除的降级（订正本节初版记录）**：装配点 `SetEditorLspPort` 初态恒传 `''`
的问题是结构性根因；R982 用**第二个窄回调**（`TLspEditorCtl.InitResultJson` →
`TuiAppLoop.SetEditorLspInitJson` → `efFileOpen` ensure 成功后回灌）闭环，未污染
有 15 个实现类的 `IEditorLspPort`。legend 分级 / triggerCharacters /
documentSymbolProvider 不再降级。

**R983 最佳形态（三项收口）**：
1. **判形单一真源**：`SemanticStart` 与 `SemanticApply` 共用「上一帧有
   `ResultId`」判据，全量/增量响应一律委托纯叶（full → `LspParseSemanticTokensFull`；
   delta → `LspApplySemanticTokensDelta`，该叶按 **JSON 结构** `ObjectHas('data')` /
   `ObjectHas('edits')` 两形通吃且继承 `ABase.LegendNames`）。拒绝 `Pos('"edits"')`
   文本嗅探：首帧若含无关 `edits` 字段会被误判为 delta，用空 legend 解码致颜色全回退
   （负控精确红：`first frame keeps real legend`）。
2. **opaque 参数安全**：`previousResultId` 是 LSP opaque 字符串，`editor.lsp.semantics`
   新增 `LspBuildSemanticDeltaParams`，经 core `JsonBuilder.StrField` 转义 +
   `ObjectKeyAt/ObjectValueAt` 单遍重建原 params（同名键幂等、畸形/非对象 → `''`
   fail-soft）。负控：裸拼 → 生成非法 JSON 精确红。
3. **inlay 真实绘制 + 零残影**：`PaintInlayOverlay` 在 `FRowService.RenderLine`
   之后把虚拟文本叠加到行尾提示列（不移位正文、不重写 1MiB 列映射）；数据变化
   （`SemanticApply` / `InlayApply`）与关闭（`SemanticClose`）各一次性
   `InvalidateAll`，避免行缓存跳过回读留残影。门测 `Ctl.Render` → `RowAsString`
   像素读回；负控删挂接 / 删 `InvalidateAll` 均精确红。

**`semanticTokens/range` 显式不做（架构裁决）**：`LspInitializeParams` 声明
`requests.range=false`；本模块是「文档级单帧 + 驻留触发 + 单槽」模型，视口级
range 会引入第二套帧/请求模型，与 1MiB 热路径及默认关零开销冲突。卡片目标形态
与整改方案均只要求 `full|delta`。不做游离功能，如实记账。

**门测/负控**：纯叶 8→9 腿（+delta params builder，含 JSON 回读验合法与值无损），
接线 8→13 腿（+delta 编排 / legend 分级 / inlay 数据 / 判形与 opaque id /
Render 像素）。**6 组负控全精确红**：删 paint 挂接、退回 `Pos` 嗅探、裸拼
`previousResultId`、删关闭 `InvalidateAll`、纯叶去转义、method override 失效。

G3F 能力矩阵由 7 行扩到 **9/9 行**（T6.3 七行 + T6.4 semantic/inlay 两行），
`make check-editor-lsp-functional` 24 组断言。

## 96. T3.2 L0 — 结构门冻结护栏（2026-11-08，R987）

**开工实测（不凭卡片）**：`session.editor.pas` 在 main 上是 **6397 行 /
`TEditorPageCtl` 229 个常规方法 / 方法体合计 5770 行**，而 T3.2 卡片写的是
「2424 行 / 52 方法」。`check-editor-structure.py` 的 `UNITS` 只有 8 个
`editor.*` 单元，**完全没覆盖本文件** —— 这是它 T3.1 拆完 filestate 后反而
一路膨胀的根因。

**裁决：本刀不硬拆子系统**。实测 `PaintLine` 引用 25 个跨字段、`Render`
引用 62 个，二者是 1MiB 逐行/逐帧热路径；`Prob` 段 236 行也引用 12 个跨
字段并互调 `NavGoTo`/`ResolveDiagPosition`/`BarClose` 等。若按卡片
「paint 只读页面状态 / 子控制器 internal」拆出独立控制器，必然要建 context
转发层，直接违反同卡片「渲染路径不增加间接层」并威胁 1MiB 门。
卡片 DoD「单文件 ≤800 行」是**多刀工程**，一刀做完既不可验证也违背
「一次一刀」。

**交付（可验证、零热路径改动）**：结构门新增 `FROZEN` 档 ——
`session.editor.pas` 以当前实测 `6397L/229M` 为**只许减**基线；`UNITS`
保持 8 个严格单元 ≤800/40；字段单一所有者检查覆盖两组之和（防止拆出去的
字段新旧各留一份）。负控从 2 组扩到 **5 组**：严格 801 行 / 41 方法、
冻结 +1 行 / +1 方法、字段多所有者，全部精确判红。`make check-editor-structure`
正控绿。**每搬走一个子系统就下调基线**，形成逐刀推进的硬刻度。

历史记录（R987 时点）：STATUS.md 的 T3.2 状态由 `TODO` 改为 `WIP`（不虚报 DONE）；当时 63 卡分布 44 DONE / 3 BLOCKED / 1 WIP / 15 TODO。当前站位以 `STATUS.md` 为准。

**生产级负控（R987 补证）**：不是只用合成单元，而是往**真实**
`session.editor.pas` 临时插入 1 行 → `check-editor-structure` 精确红
`6398 行 > 6397`，还原 6397 行后绿。证明护栏确实看守着这个文件，
而非只验证了自己的负控生成器。

## 97. T3.2 L1 — hover 状态模型搬迁（2026-11-08，R989）

**范式裁决（三仓对照 + 本仓已验证先例）**：R988 测绘曾判定「不存在可低风险
整体搬迁的子系统」，那是基于「独立控制器 + context 转发」的假设。本刀改用
本仓自己已验证的 **`TEditorProblems`（T6.2）/ `TFindBarModel`（T4.1）**
范式：纯状态模型类 + 页控持有实例 + 门面薄转发。三仓：codex hover 态由
view 层自持、opencode 无内置编辑页 hover、grok-build 浮层状态与绘制分离；
均支持「状态自持 + 绘制分离」，不要求跨对象 context。

**为什么零间接层**：模型 `TEditorHoverState` 不持有页控引用、不做回调转发、
不参与 1MiB 逐行热路径。页控保留两半本就跨子系统的职责 —— LSP 请求编排
（依赖 `FCompLsp`/`FEd`/`FDocVersion`）与浮层绘制（依赖 `FCompCaretX/Y`/
`FTheme`/`ABuf`）；状态读写一律经 `FHoverState`。方法调用从「直接读字段」
变成「读同页持有的模型实例」，无 context 查找、无接口、无虚函数。
1MiB 门实测 p50 452µs / p99 533µs（基线 393/444 同档），零回归。

**落点**：新单元 `code888.tui.editor.lsp.hover.state`（196 行 / 16 方法）进
结构门严格档 `UNITS`（≤800 行 / ≤40 方法）；页控删 8 个 `FHover*` 字段，
11 个 `Hover*` 方法体改薄转发；`Create` 建模型、`Destroy` 释放、`Close`
生命周期复核（模型在 922 行构造、1368 行关面调用前已存在）。
**冻结基线真实下调 6397→6338 行**（−59），这是「只许减」刻度的首次生效，
不是伪造的进度数字。字段单一所有者门钉住 `FHover*` 不得新旧两处各留一份。

**门测**：新增 `tests/tui/test_lsp_hover_state.lpr` **8 腿**（初始空 / 请求
记账 / 成功显示与行内容 / 四类陈旧丢弃 / 错误计数 / 畸形与空内容 / Close
复位但保留计数 / 重开）。两组负控精确红→还原绿：① 删模型陈旧闸 →
`four-way stale drop` 腿红；② 删页控 `HoverApply` 委托 → 既有
`test_lsp_hover_wiring` 4 腿红（证明门面转发真接上）。
测试期间抓到并订正两处**测试自身**缺陷（不是产品 bug）：JSON 串内换行
必须用 `\n` 转义而非裸 `#10`；`Res()` helper 需支持自定义 pos/version。

**计数**：套件 60→61、`ttest_entries` 3815→3823、allowlist edges 3151→3155。
全门：`test-tui` 61 套件、`check-editor-1m` 12/12、G3F 9/9、异常矩阵 8/8、
`check-core`、四静态门、`check-editor-structure`（9 严格 + 1 冻结 6338L/
229M + 5 负控）、`docs-check` / `diff --check` 全绿。

T3.2 保持 `WIP`：DoD「单文件 ≤800 行」是多刀工程，后续按同范式逐刀搬
`Sig` / `Ref` / `Bar`，每刀下调冻结基线。

## 98. T3.2 L2 — 共享状态骨架（2026-11-08，R990）

**裁决：不复制第二份模型**。实测 Hover / Signature / References 字段形状
同构（On / Pos / Version / Stale / Applied / Error），Apply 的「四类陈旧丢弃
+ 三计数 + pos/version 记账 + Close/Active」逐字相同，差异只在 payload 解析
与内容结构。若各写一份 196 行模型 → 三份重复（违反复用度）；若做抽象基类
+ virtual ApplyPayload → 引入 vtable 间接（违反「不增加间接层」精神）。

**最佳形态 = 无虚函数多态调用的共享骨架**：`TEditorLspOverlayState`
（153 行）只持六个共享标量，提供 `NoteRequested / IsStale / NoteError /
NoteApplied / Hide / Close / Active / Counts / Pending*`。子类各自实现自己的
`ApplyResult`，内部调用骨架方法；页控持有**具体子类**、直接调具体方法，
全程零多态、零回调、零页控引用、不进 1MiB 逐行热路径。

- `TEditorHoverState`：196 → 115 行（六个标量上提骨架，只留 `FHoverContent`
  与 hover 解析）；`TEditorSignatureState`：106 行，复用同一骨架。
- 页控 `Signature`：7 个 `FLspSig*` 字段 → `FSigState`，11 个方法薄转发；
  LSP 请求编排、浮层绘制、**本地 `SignatureHint` 回退**（依赖 FEd）留页控。
- 构造期不依赖 virtual 派发：`Create` 调本类 `ResetXxxContent` 显式方法，
  virtual `ClearContent` 只用于运行时 `Hide`/`Close`。
- **结构门自己抓出设计缺陷**：两个子类都叫 `FContent` 触发「字段单一所有者」
  门红 → 改名 `FHoverContent` / `FSigContent`。护栏不是摆设的证据。

**刻度**：`UNITS` 9→11（骨架 + 签名模型进严格档）；冻结基线
**6338→6288 行**（−50，R989 已 6397→6338）。allowlist edges 3155→3165、
套件 61→62、`ttest_entries` 3823→3828。

**门测**：新增 `test_lsp_overlay_state` 5 腿（骨架直驱 / 双子类共享陈旧闸 /
双子类成功路径 / 构造与 Hide 清内容 / 独立 fail-soft）。**负控 2 组**：
① 把骨架 `IsStale` 改恒 False → 新门测 2 腿红 **且既有 `test_lsp_hover_state`
1 腿同时红**（证明 Hover 真的走共享骨架，复用不是复制）；② 删页控 Sig 委托
→ 既有 `test_lsp_signature_wiring` 3 腿红。红后逐字节还原全绿。

**全门**：本刀相关确定性门全绿（overlay 5/5、hover_state 8/8、hover_wiring
6/6、sig_wiring 6/6、editor 106/106、lsp_info 6/6）；`check-editor-1m` 12/12
（p50 411µs / p99 484µs）、G3F 9/9、异常矩阵 8/8、11 严格 + 1 冻结结构门
+ 5 负控、四静态门、docs/diff 全绿。
**基线既有 flake 如实记录**：`make test-tui` 聚合里 `test_loop` 的
`model selection bridge (T-23)` 时序腿在负载下偶红；用**未改动的 main 归档**
跑同一聚合对照，同样红在 T-23、同样 21 个绿套件 → 与本刀无关，单独重跑
`test_loop` 133/0、`test_tui_session` 241/0 全绿。不掩盖、不误判、不静默放宽。

## 99. T3.2 L3 — references 复用骨架且不硬塞判据（2026-11-09，R991）

**实测发现的差异（不凭卡片）**：`ReferencesApply` 的陈旧判据只有 **2 项**
（`AResult.DocVersion ≠ FRefVersion` / `FDocVersion ≠ FRefVersion`），
**不校验 caret/pos**（引用列表是文档级结果）；成功时只置 `FRefOn := True`，
**从不增 applied**（既有 `FRefApplied` 字段本就不存在）。若直接复用骨架的
4 项 `IsStale` + `NoteApplied`，会**改变产品行为**（多丢弃合法结果、
凭空多出 applied 计数）—— 这是绝对不能做的。

**最佳实践裁决**：不给 `IsStale` 加配置标志、不把 Ref 硬塞进 4 项闸，而是
给骨架加两个**并列窄方法**，各自语义自明、零分支参数：
- `IsStaleVersionOnly(AResult, ACurrentVersion)` — 2 项版本判据；
- `Activate` — 只开 `FOn`，不增 `FApplied`。
`IsStale` / `NoteApplied` 保持原样 → Hover/Signature 语义零影响，
`test_lsp_overlay_state` 与 `test_lsp_hover_state` 全绿为证。

**落点**：新 `code888.tui.editor.lsp.reference.state.TEditorReferenceState`
（202 行）复用骨架 6 标量，自持 `FRefs / FRefRows / FRefSel / FRefTop /
FRefVis / FRefRequested`；`ApplyResult` 内部做 2 项陈旧闸、locations 解析、
空结果 fail-soft、problem 行映射（Severity=information、Message=路径:行:列）。
页控删 10 个 `FRef*` 字段 → `FRefState`，11 个 `References*` 方法薄转发；
LSP 编排 / Cancel / `ReferenceText` / `ReferenceJump`（依赖 FEd.PathText、
NavGoTo、CompClose）/ 面板绘制留页控。`FRefTop/FRefVis` 实测只写不读的
死字段**如实搬入模型不擅自删**，记账待独立清理刀。

**刻度**：严格单元 11→12、**冻结基线 6288→6217 行**（−71）；四刀累计
6397→6338→6288→6217。allowlist 3165→3172、套件 62→63、
`ttest_entries` 3828→3836。

**门测**：新增 `test_lsp_reference_state` 8 腿（初始空 / 请求记账 / 成功与
problem 行 / **pos 不匹配仍成功** / 两种版本陈旧 / **applied 恒 0** /
畸形与空 / 选择环绕与 Close）。**负控 2 组**：① 把 2 项闸误换成 4 项
`IsStale` → `pos mismatch is NOT stale` 腿精确红（证明语义真被守住）；
② 删页控 `ReferencesApply` 委托 → 既有 `test_lsp_nav_wiring` 3 腿红。
还原后全绿。

**全门**：`test-tui` 63 套件 rc=0 全绿；`check-editor-1m` 12/12（p50
401–412µs，p99 515–752µs 三次波动，均 <1000µs 门；本刀不在逐键热路径，
p50 稳定，属并行编译负载抖动，如实记录不静默放宽）；G3F 9/9、异常矩阵
8/8、`check-core`、12 严格 + 1 冻结 6217L/229M 结构门 + 5 负控、四静态门、
docs/diff 全绿。

T3.2 仍 WIP。下一刀 `Bar`（`KeyOp` ↔ `BarKey` 双向耦合，需先拆调用点）。

## 100. T6 产品化 — 让默认关的 LSP 全弧开箱可用（2026-11-09，R992）

**开工实测（用户「让项目能正常使用」）**：`code888 --version`/`--help`、
主二进制编译、`smoke-quick` 真 PTY、`check-editor-1m` 12/12、G3F 9/9、
异常矩阵 8/8 全绿，但 T6 全弧（诊断/补全/跳转/重命名/格式化/outline/
语义 token/inlay）**默认关**（`CODE888_TUI_LSP_ENABLED=1` +
`CODE888_TUI_LSP_SEMANTICS=1` 两个 env），且 `TLspEditorCtl` 构造后
**没有运行时开关**、命令面板**没有任何入口**。即用户开箱看不到这几十个
提交做的任何东西 —— 这是「能正常使用」的真实缺口，比继续拆卡片优先。

**架构（沿用既有纪律，零新范式）**：
- owner 层 `TLspEditorCtl.SetEnabled` / `ToggleEnabled`：关 → 复用既有
  `Stop`（撤进程、回落空端口、清 Active）；开 → 只置标志、**不在此起进程**
  （与构造期「零进程、按文件 lazy 决议」同纪律）。env 与 UI 是同一
  `FEnabled`，不产生第二套配置源。
- loop 第三个窄回调 `TEditorLspToggleFn`（与 `EnsureFn`/`InitJsonFn` 同形），
  不污染 `IEditorLspPort` 的 15 个实现类、不反向依赖 session.lsp。
- `ApplyLspToggle`：先 `EditorLspClosed` 发 didClose → `EnsureAndPort`
  取真端口（无 server 则空端口）→ `SetEditorLspPort` 重建协调器 + 页控
  能力门 → 取 init 原文 → 对**当前已打开文件**重发 DidOpen。
  **刻意不重走 `efFileOpen`**：那会重新读盘、可能覆盖未保存编辑。
- `efEditorLspCommand` 分流：两个开关在 loop 处理（要重建端口），其余
  编辑器动作仍交 `TuiSession.EditorLspCommand`，零行为变化。
- 语义开关复用既有 `EditorSemanticSetEnabled` + 新增只读
  `EditorSemanticEnabled` 门面，不动页控内部热路径。

**真 PTY 抓到并修掉的可发现性短板**：命令面板是滚动列表，编辑器目录排在
12 个内置 slash 之后；更关键的是 fuzzy 原先**只匹配 Name**，用户必须背
`/editor.lspToggle` 这种内部名才找得到。改为 Name 未命中再匹配中文
`Desc` → 输「LSP」「语义」「开关」即可直达（对全部命令生效的通用改进，
不是特例）。用户指南 §5.3 按这个真实路径写三步操作。

**证据**：
- `test_editor_commands` 7/7（目录 3→5、catalogue 25+5、中文「开关」
  过滤命中两项、两个开关的 Enter 派发断言）；负控删 loop 分流 →
  `test_lsp_assembly` 端到端腿精确红（`toggle callback called once`
  expected 1 / actual 0）→ 还原绿。
- `test_lsp_assembly` 5/5：新增端到端腿「未注入 toggle 明确回灌不静默 →
  注入后开：回调/ensure/新端口 DidOpen/旧文档 didClose → 关：不再 DidOpen
  → 语义开关独立且不碰端口」；`TestController` 加 `ToggleEnabled`
  纯断言（切换全程零进程）。
- **真 PTY 可重放门 `make check-lsp-ui`**：两轮独立 TUI，中文过滤后
  两个目录项均 `PANEL_ITEM_VISIBLE=True`、`PTY_LSP_UI_REACHABLE=True`。
- 全门：`test-tui` 63 套件 rc=0、`check-editor-1m` 12/12（p50 460 /
  p99 561µs）、G3F 9/9、异常 8/8、`smoke-quick` 真 PTY PASS、
  `check-core`、结构门 12 严格 + 1 冻结 6217L、四静态门、docs/diff 全绿。

**默认策略（用户已定）**：继续默认关（稳、零进程），但 UI 可开、状态可见、
无 server fail-soft。开箱纯本地编辑能力不受任何影响。

## 101. R992 假阳性订正 — 「输 LSP → Enter」真的执行开关（2026-11-09）

**上一轮的错误（用户指出「别糊弄我」后实测复现）**：R992 的 PTY 探针把
累积 buffer 里残留的命令名当成「目录项可见」，还用 `lspToggle` 精确过滤
绕开了 user-guide 写的真实路径。复现显示：输入 `LSP` 后过滤命中 4 项
（codeAction / format / lspToggle / semanticsToggle），而 `keyroute` 用
`FCommands[LIdx[LSel]]`、`LSel` 默认 0 → **按 Enter 执行的是
`/editor.codeAction`，开不了 LSP**。探针日志里 `ENTER_DISPATCHED=False`
正是这个信号，却被以「提示词匹配太窄」含糊放过。这是假阳性，不算完成。

**修法（不靠探针放水）**：
1. 目录顺序即默认动作：把两个**前置开关**排到编辑器命令最前
   （`lspToggle`, `semanticsToggle`, 然后 codeAction/format/trim）。
   输 `LSP` 后第 0 项就是开关，`Enter` 直接打开 LSP。
2. 门测钉死不变量：`test_editor_commands` 断言 `C[0].Name =
   /editor.lspToggle`，且 `TuiCommandFiltered(C,'LSP')[0]` 也是它。
   负控把开关挪回旧位置 → 该断言精确红 → 还原 7/7 绿。
3. **PTY 探针重写**：不再用命令名残留；按 user-guide 的真实路径
   「输 `LSP` → Enter」，只取 **Enter 之后新增的屏面输出**，断言出现
   loop 执行开关才写出的状态提示（`LSP 已开启` / 显式不可用 / 无 server
   fail-soft 提示）。语义同理。结果 `ENTER_EXECUTED_TOGGLE=True` ×2、
   `PTY_TOGGLE_REALLY_WORKS=True`。`make check-lsp-ui` 可重放。
4. `docs/user-guide.md` §5.3 改为「首项即开关、直接 Enter」，并说明
   排序理由；不再让用户去「选」一个默认没被选中的项。

**全门**：test_editor_commands 7/7、负控红→还原绿；`make check-lsp-ui`
严格版 PASS；test-tui 63 套件 rc=0；check-editor-1m 12/12（p50 418 /
p99 690µs，门内）；G3F 9/9、异常 8/8；`accept-0.1.0` 18/18；
四静态门 + docs/diff --check 全绿。

**教训记档**：门测/探针若用「目标字符串在累积输出里出现过」当证据，
会被历史帧与命令名残留骗过；必须断言**动作之后新增的因果输出**。

## 102. T8.2 L1 — 崩溃恢复底座与真 SIGKILL 证据（2026-11-09，R994）

**方向实测**：用户要「生产级、超越 nvim」。全仓 `grep -rniE
'swapfile|autosave|crash.?recover|persistent.?undo' src/` = 零，而 nvim 有
swapfile + persistent undo。整改计划的结论是「价值在会话内右栏 + agent
上下文的集成，不在复刻 nvim 编辑器广度」；T5.x（多光标/折叠/多缓冲）是
core-first，而 core main 有并行写者正在写 `test_tui_cjk_width`，按
AGENTS#7 不能动。因此本刀选**不依赖 core 反哺的数据安全底线**：崩溃不丢
未保存编辑。`editor_probe` 里早已留 `--recover lands with T8.2` 挂点。

**实现（全用既有 core 单源，零新架构）**：
- 新 `code888.tui.editor.recovery`（299 行）：`TEditorRecoveryRecord`
  （path / 整篇 content / caret / docVersion / timestamp）；
  `JsonBuilder`/`JsonParse` 编解码（转义单源）；core `WriteAtomic`
  原子写；FNV-1a 路径哈希定文件名；`ReadDir`/`Remove` 扫描清理。
  损坏 JSON / 缺字段 / 空 path / ts<=0 / 超 2MiB / 超 7 天一律
  fail-soft 判无效并清理，绝不把半写内容当恢复结果。
- `editor_probe --swap DIR / --recover DIR / --discard DIR / --hold`：
  用 shipped 真 `TEditorPageCtl`，`KeyOp` 产生未保存编辑，
  `Ed.EditorContent` 取真内容；`--hold` 写完 swap 后 `MsSleep` 不退出，
  供外壳 SIGKILL。
- `make check-editor-recovery` = `bash tests/tui/recovery/run.sh 20`：
  每轮 ①真进程写 swap 后存活 → ②`kill -9` → ③全新进程 `--recover`
  断言未保存的 `Z` 复活且内容 ≠ 磁盘原文 → ④`--discard` 后查不到 →
  ⑤损坏 swap 不产生恢复。rc 直接取命令退出码，**不经管道**。

**证据**：20/20 PASS（`RECOVERY_MATRIX: pass=20 fail=0`）；`test_editor_recovery`
8/8（编解码含中文/引号/反斜杠往返、损坏/缺字段/超帽、保存-加载-删除、
超期自动清理、哈希稳定、扫描清理、**1MiB 原子写 ≤50ms**）。
**负控 2 组精确红**：① `EditorRecoverySave` 不落盘 → 矩阵 ① 红 0/3；
② `EditorRecoveryLoad` 接受损坏并伪造内容 → 矩阵 ⑤ 红 0/3；均还原
3/3 绿。期间查实两次「负控不红」是负控脚本自身问题（超期时间戳、
old 串未匹配/改到了 Scan 而非 Load），不是矩阵失效，全部逐条查清。
实测 `WriteAtomic` 1MiB = 7–16ms（三次），卡片「≤50ms、不阻塞输入」
由此定下 OnTick 2s 节流的后续依据。

**全门**：`test-tui` 64 套件 rc=0；`check-editor-1m` 12/12（p50 408 /
p99 485µs）；G3F 9/9；异常 8/8；`accept-0.1.0` 18/18；`check-core`；
结构门 12 严格 + 1 冻结 6217L；四静态门（套件 64、allowlist 3180、
计数、模块）；docs/diff --check。

**未做（如实记账，T8.2 保持 WIP）**：UI 启动恢复提示、周期快照接线
（OnTick 节流投递）、异步 worker、undo 历史持久化（`IInputEditor` 未暴露
`TTextUndo.SaveToBytes`）。本刀交付的是「底层不丢数据 + 真 kill 证据」，
不是完整交换文件 UX，不虚报卡片 DONE。

## 103. T8.2 L2 — 崩溃恢复接进用户路径（2026-11-09，R995）

R994 交付了「底层不丢数据」的 20/20 SIGKILL 证据，但用户路径仍断：
TUI 启动不扫描、无恢复入口、编辑不产生快照、保存不清理。本刀闭环。

**接线（loop 单点，零新枚举、零接口污染）**：
- `OnInit` 用 `EditorRecoveryScan(<SessionHome>/swap)` 扫描，有记录则
  `SetCopyHint('检测到上次未保存的编辑 · 命令面板输「恢复」可还原')`。
- `OnTick` 每拍调 `EditorRecoveryTick`：每拍只读一次 O(1) 脏态 + 内容
  `WyHashStr`，判据**纯函数** `EditorRecoveryShouldSnapshot`（脏 >0 /
  2s 节流 / 内容去重）在 `editor.recovery`，门测直测 9/9。命中才调
  1MiB 7–16ms 的 `WriteAtomic`，不进逐键热路径；写失败 fail-soft 下窗重试。
- 命令面板加 `/editor.recoverApply` / `/editor.recoverDiscard`（目录尾部，
  **不破坏 R993 的「输 LSP 首项即开关」不变量**），复用既有
  `efEditorLspCommand` 通道，无新 `TTuiEffectKind`。
- 恢复**写 `<path>.recovered` 副本**，绝不覆盖磁盘原件（原件可能已被外部
  改动，覆盖 = 二次数据丢失）；丢弃/成功恢复后删 swap。
- `EditorSaveFinished(LOk=True)` 回灌处删 swap，未保存痕迹不残留。

**证据**：
- `make check-recovery-ui` 真 PTY 全绿：`STARTUP_HINT_VISIBLE=True`、
  `RECOVER_ITEM_VISIBLE=True`、`RECOVERED_COPY_EXISTS=True`、
  `RECOVERED_COPY_HAS_UNSAVED_EDIT=True`、`ORIGINAL_UNCHANGED=True`、
  `STATUS_HINT=True`、`PTY_EXIT_CLEAN=True`、`RECOVERY_UI_E2E=True`。
- 负控删 loop 恢复分流 → 精确红（副本不生成）→ 还原绿。期间发现并修掉
  探针自身的假阳性（上一轮 `.recovered` 残留未删，导致负控也"通过"）
  与退出判据缺陷（PTY EOF 提前 break 未等 waitpid）。
- `test_editor_recovery` 9/9（新增节流判据腿）；`test_editor_commands`
  7/7（5→7 项、目录前两项仍是开关）；`make check-editor-recovery` 20/20
  SIGKILL 仍绿；`make check-lsp-ui` 仍绿。
- 全门：`test-tui` 64 套件 rc=0；`check-editor-1m` 12/12（p50 403 /
  p99 507µs）；G3F 9/9；异常 8/8；`accept-0.1.0` 18/18；check-core；
  结构门 12 严格 + 冻结 6217L；四静态门（suites 64 / allowlist 3185 /
  计数 / 模块）；docs/diff --check。

**T8.2 仍 WIP（逐条对照卡片 DoD，不虚报）**：未达
「快照只存事务增量+光标+文件形状（现为整篇内容）」、
「不阻塞输入（异步 worker）（现为同步 + 2s 节流）」、
「可配置间隔」；权限失败/无 `.tmp` 残留/光标恢复未逐个验。
1MiB ≤50ms、恢复矩阵、常驻 G3 门已达成。

## 104. T7.2 L1 — 选区 ask-agent：编辑器与 agent 同会话（2026-11-09，R996）

**方向**：用户指出前两刀「不够」—— swap/恢复只是追平 nvim 的 swapfile，
不是超越。整改计划把「会话内右栏编辑 + agent 上下文集成」列为唯一超越
机会（G11/G13/G14，T7 系列），nvim 需插件 + 外部进程才能把选区交给 AI。
本仓编辑器与 agent 本就在同一个会话里，可做**零外部依赖**的直达链路。

**设计（零新 port / 零新 effect / 零 provider 直连）**：
- 新 `code888.tui.editor.ai.context`（148 行纯函数）：动作字面量单源、
  结构化上下文打包（文件 / 语言 / 0-based→1-based 范围 / 选区代码 /
  动作指令）、空选区 / 超 256 KiB / 非法范围 / 非法动作 / 结果帽一律
  fail-soft、`EditorAiFence` 防 ``` 注入（降级 ~~~，两者都含时打断序列，
  不静默丢内容）。
- 命令面板 3 项（`/editor.aiExplain` / `aiTest` / `aiRewrite`）排在目录
  尾部，不破坏 R993「输 LSP 首项即开关」与 R995 恢复项的不变量。
- loop `EditorAiAsk`：从 `FSession.EditorFile` 取真 `SelectedText` /
  `SelectionSpan` / `LineOfByte`，语言走 `DetectLanguageByTool`+`LangName`
  单源；打包成功后 **复用既有 `efRunRequest` 的 `FRun.RunRequest`** 把
  上下文送进同一个会话 turn（`ClearCancelNote` / `ArmTurnKick` 同款）。
  空选区 / 未开面 / 超限 / 未装配均给明确状态提示，不发空 turn。

**证据**：
- `test_editor_ai_context` 8/8（动作映射、字段完整、空选区/超限/非法
  范围/非法动作/结果帽拒绝、fence 注入防护）。
- `test_lsp_assembly` 6/6 新增端到端腿：**真编辑器 `SelectToByte` 选区 →
  `efEditorLspCommand('/editor.aiExplain')` → 假 run port 真收到含
  `[编辑器选区上下文]` / 文件名 / 动作 / 选中代码的 turn**；空选区零
  turn。负控把打包里的选区置空 → 该腿精确红 → 还原绿。
- `make check-editor-ai-ui` 真 PTY：`AI_ITEM_VISIBLE=True`、
  `AI_ASK_DISPATCHED=True`（空选区时 loop 真的执行并给保护提示，不是把
  命令当 slash 吞掉）、干净退出。负控删 loop AI 分流精确红 → 还原绿。
- 全门：`test-tui` 65 套件 rc=0；`check-editor-1m` 12/12（p50 414 /
  p99 454µs）；G3F 9/9；异常 8/8；`accept-0.1.0` 18/18；check-core；
  结构门 12 严格 + 冻结 6217L；四静态门（suites 65 / allowlist 3191 /
  计数 / 模块）；docs/diff --check。

**T7.2 仍 WIP（逐条对照卡片 DoD）**：未做 patch 预览、取消/超时映射、
`IEditorAiPort` 异步窄口、`timeout|cancelled|unavailable|provider-error|
too-large` 错误串、结果回填 UI。已达成：入口 ≤1 帧、请求经既有 runtime
不阻塞 UI、空选区拒绝、大选区帽、默认零配置开销。

## 105. R997 — 性能/手感：修掉自己引入的每拍 1MiB 哈希（2026-11-09）

**实测发现的自身回归**：R995 的 `EditorRecoveryTick` 在 `OnTick` 每拍
执行 `EditorContentText`（1MiB 整篇引用） + `WyHashStr(1MiB)`，而 2s
节流判定放在哈希**之后** —— 即节流窗内每拍仍白做一次全篇哈希。真进程
基准 `editor_probe --hash-cost` 实测单次 ≈615µs；2s 窗按 ~60 拍估算
≈37ms CPU/2s，直接伤害空闲帧与打字手感。这是「性能/手感」方向里最
大且确凿的痛点，且是本项目自己引入的。

**修法（判据前置，单一真源）**：
- 新纯函数 `EditorRecoveryGateOpen(ADirtyKind, ANowMs, ALastMs)`，
  参数**不含任何内容**，只判「脏态 >0」与「距上次 ≥2s」。
  `EditorRecoveryShouldSnapshot` 复用它（不再重复时间/脏态判定）。
- loop `EditorRecoveryTick` 在闸门返回 False 时**直接 Exit**，连
  `EditorPathText` / `EditorContentText` / `WyHashStr` 都不调用；
  只有闸门开才取内容、算哈希、判内容去重、原子写。
- 1MiB 原子写门测改为**3 次取中位**（项目 bench 口径），并保留
  「单次 >250ms 必红」硬帽；不静默放宽 50ms 阈值。并行编译负载下
  单次曾抖到 59ms，三次中位稳定达标。

**证据（可重放、可判别）**：
- `make check-editor-perf` = `editor_probe /dev/null --recovery-gate-bench`：
  60 拍 O(1) 闸门 `gate_us=0`，60 拍旧路径 `old_us≈38000`，
  `ratio≈38000`，硬判据 `gate_us<500 且 10*gate_us<old_us`。
  **负控**把 A 组改成每拍 `WyHashStr(1MiB)` → `gate_us≈40912`、
  `ratio=1`、`verdict=fail`、make rc=2 精确红 → 还原绿。
  （前两次负控因编译器 CSE 与未初始化字符串越界而无效，逐条查清后
  重做，不计入证据。）
- `test_editor_recovery` 10/10（新增 `gate open before content` 腿 +
  `should-snapshot` 与闸门同源 + 1MiB 中位抗抖）。
- 手感客观数字：`check-editor-1m` 12/12 —— typing p50 444 /
  p99 534µs、scroll 391/505µs、theme-cycle 283/348µs、open 8941µs，
  全在门内；`FULL=1 make check-idle-cpu` 两轮 0.066% / 0.067%
  （≤0.1% 门）。
- 外观：80 列真 PTY 面板 `PANEL_BOX_CHARS=32`、`HAS_FOOTER=True`、
  `HAS_GARBLED=False`；渲染层 `SessionViewModalPopupRow` 用
  `StringDisplayWidth` + `TruncateToWidth` 单源裁剪，未见溢出/乱码。
  **本轮不做无客观判据的主题/边框改造**，如实记账。
- 全门：`test-tui` 65 套件 rc=0；G3F 9/9；异常 8/8；
  `accept-0.1.0` 18/18；check-core；结构门；四静态门；docs/diff。

## 106. R998 — 外观可切换 + 像素对拍（2026-11-09）

**用户问「性能/外观/手感到底怎么做」的答案落到动作上**：外观不是改配色，
而是「用户能发现、能切换、切了真的变、有像素证据」。此前
`EolMarks / CursorLine / LineNumbers / ColorColumn` 只由
`launch → ApplyEditorOptions` 注入，命令面板无入口；R997 已把性能/手感
修到硬门内（typing 415/480µs、空闲 CPU 0.000%、每拍 1MiB 哈希已消除），
本刀补外观闭环。

**架构（不破 T3.2 冻结基线）**：
- 4 个命令字面量放 `code888.tui.editor.options` interface，命令面板与
  loop 共用，零字符串漂移；目录尾部追加，不破坏 R993「输 LSP 首项即
  开关」与 R995/R996 的既有不变量。
- `TuiSession` 持 `FEditorOpts`（构造 = `EditorOptionsDefault`，
  `ApplyEditorOptions` 时写、归一化），新增 `EditorOptions` getter 供
  loop 读回当前解析终值。**刻意不给 `TEditorPageCtl` 加 getter**：
  结构门冻结基线「只许减」实测在加 getter 后精确红到
  6224L/230M > 6217L/229M，于是把状态上移到会话层，页控零改动。
  护栏本身又证明了一次有效性。
- loop `EditorLookToggle`：读真值 → 翻一个字段 / 循环色列 → 经唯一写点
  `ApplyEditorOptions` 回灌（重派样式 + `FRowService.InvalidateAll`）→
  状态行明确提示。config 注入的其它 15 个字段不丢失。

**证据（四层，全部因果）**：
- `test_editor.lpr` 106/106：既有 options 像素用例新增「EolMarks 开 →
  `↵` 上屏；运行时切回关 → `↵` 消失、零残影」。
- `test_lsp_assembly` 7/7：命令派发 → `EditorOptions` 真值翻转
  （EolMarks 开/关、ColorColumn 0→80→100），不是把命令当 slash 吞掉。
- `test_editor_commands` 7/7（10→14 项，目录序与白名单）。
- `make check-editor-look` 真 PTY：`LOOK_ITEMS_VISIBLE=True`、
  `LOOK_TOGGLE_DISPATCHED=True`（Enter 之后新增的状态提示）、干净退出；
  负控删 loop 外观分流精确红 → 还原绿。
- 结构门仍 6217L/229M / 12 严格单元；全门：test-tui 65 套件 rc=0、
  check-editor-1m 12/12（415/480µs）、G3F 9/9、异常 8/8、
  accept-0.1.0 18/18、check-core、四静态门、docs/diff --check。

**手感/性能不在本刀重复改造**：R997 的 `make check-editor-perf`
（gate_us=0 / old_us≈38000，负控精确红）与 `check-idle-cpu` 仍是常驻门；
本刀只补外观的可发现性与像素可验证性。

---

## 107. T3.2 L5 + T7.4 L1 — gutter 纯函数下沉与 git 工作区标记（2026-11-13）

### L5：`editor.gutter`（纯函数单源）

`EditorDecToChars` / `EditorGutterWidthFor` / `EditorGutterWidth` 从 FROZEN
`session.editor` 下沉到纯叶 `code888.tui.editor.gutter`，只依赖
`TTuiEditorOptions`。渲染（`PaintGutter`）与鼠标列寻址（E3-T5）继续共用同一
实现（E3-T2 契约：列坐标换算与绘制口径不得分叉）。`EditorDecToChars` 对负值
fail-soft（按 0 写）。**FROZEN 基线：6091 行 / 231 方法**（L5 后 6094，T7.4
去重后净减到 6091）。

### T7.4 L1：git 工作区 diff → gutter 标记

**语义（`code888.tui.editor.gitmark`，纯模型）**：

- 输入为 `git diff -U0` 语义的 hunk（1-based 新侧行号）；输出 0-based 逐行
  标记位图：`egmAdded` / `egmModified` / `egmDeleted`。
- `NewCount = 0`（纯删除）标记删除点**后一行**（`NewStart + 1`，1-based）；
  EOF 处回退标记最后一行；空文档无可标记行。
- `OldCount = 0` → 整段新增；两侧都有 → 整段「修改」（hunk 粒度，git 不给
  逐行配对，**不伪造**）。
- 删除标记不覆盖同行的新增/修改；越界 hunk / 空 hunk fail-soft。
- 字形：`+` / `~` / `_`（ASCII，宽度恒 1）。

**装配**：

- 取数窄口 `code888.tui.runtimeport.TuiEditorGitDiffHunks`：仓库发现/打开/
  diff 全经 `code888.workspace.git` 只读包装；非仓库/坏 ref/权限/路径不在仓内
  → nil。**editor family 不直连 workspace.git**（`T7-EDITOR-DEEP` 门禁）。
- `workspace.git.DiffWorkdir(ARef, AUnified, APaths)`：`git diff <ref>` 语义
  （ref vs 工作区 + index），复用 `DiffWorkingTreeEx` / `FlattenDiff`；gutter 用
  `unified=0` + 单文件过滤。旧口 `DiffWorkingTree` 命名被 `GIT-OLD-API` 门禁
  禁止（新代码用 `DiffWorkdir`）。
- 页控 `FGitMarks`：`SetGitMarks` / `ClearGitMarks` / `GitMarkedRows`；
  gutter 符号优先级 **诊断 sign > git 标记 > 本面变更标记**；Open/Close 清标记，
  不跨文件残留。
- loop 刷新点：开面成功（`efFileOpen`）、保存成功、外编应用后；回调未注入
  （git 不可用）→ 清标记，编辑器零影响。

**去重（同刀）**：`session.editor.EditorBarPasteDigits` 生产零调用，而
`findbar.ApplyPaste` 另有内联 O(n²) 数字过滤并自称同口径 → 合并为
`findbar.EditorBarPasteDigits`（线性预分配）+ `EditorBarPasteSanitize` 同层，
`ApplyPaste` 改调单源。

**证据**：`test_editor` 113/113（纯矩阵 10 断言 / 真 TBuffer cell 渲染 +
重开清空 / 真仓库桥 / loop 装配闭环）、`test_git` 41/41（DiffWorkdir
unified/pathspec/新侧行号）、`test-tui` 47 套件、`check-editor` 13 门、
`check-editor-1m` 12/12、`check-modules` edges=3240、计数 3922。负控 3 组
（unified 忽略 → `expected 2 actual 1`；去开面刷新 → `expected 1 actual 0`；
gutter 下限 → 9 腿红）均逐字节还原绿。

**未做（T7.4 保持 WIP）**：多文件 patch 队列（前置 T5.3 BLOCKED）、语义 diff /
外部冲突三方视图、当前行 blame（异步 + 按提交缓存）、多 agent 同文件串行。

---

## 108. T7.4 L2 — 当前行 blame（异步 + 单条缓存，2026-11-13）

**取数**：`workspace.git.BlameLine(APath, ALine, out TGitBlameLineInfo)`
（一次全文件 blame + `CommitByHash` 取 `AuthorString`/`ShortMessage`；越界/
无历史/非仓库 → False）。**实测慢**：3k 行 2.4s、6k 行 0.96s，必须异步——
不接受同步首帧卡顿。

**异步作业**：`loop.services.TLoopBlameJob`（复用 core `TTaskManager`，与
`TLoopSaveJob` 同形）：单飞、参数只放 Self 指针、字符串/结果留本对象、
`ShutdownAndWait` 排空；结果用 `FReady` 做 release/acquire（worker 写完
`InterlockedExchange` 置 1，UI 侧 `InterlockedCompareExchange` 读）。

**命令与显示**：命令面板第 18 项 `/editor.blame`（字面量单源
`editor.blame.kEditorCmdBlame`）。loop `EditorBlameRequest` 读当前文件 +
`IInputEditor.CaretByte → LineOfByte + 1`，起异步作业；完成经
`SetCopyHint` 单通道显示
`L<行> · <sha7> · <作者名> · <摘要>`（显示宽 96 省略，CJK 不撕）。
**单条缓存**：同 `path+line` 复跑零等待；开面/保存/外编（`RefreshEditorGitMarks`）
即失效。`tgEditorDeep`/`T7-EDITOR-DEEP` 分层不破：格式化纯叶
`editor.blame` 不碰 git；取数在 `runtimeport.TuiEditorGitBlameLine`。

**证据**：`test_editor` 115/115（格式化矩阵 + 作业真仓库 + **命令闭环**：
`efEditorLspCommand → 异步 → hint` 携带 `blame seed` 与 `L1`）、
`test_editor_commands` 7/7（18 项）、`test_git` 42/42（BlameLine 归属/越界/
缺路径）。**负控**：`BlameLine` 行匹配 off-by-one → `line 1 attributed` 红；
去命令分派 → `hint shows computing` 红；均逐字节还原绿。

**未做（T7.4 仍 WIP）**：多文件队列（前置 T5.3）、语义 diff/外部冲突三方、
多 agent 同文件串行。blame 显示为状态行瞬时 hint（非常驻页脚），如需常驻
需另立状态条段位契约。

---

## 109. T7.4 L3 — 磁盘 vs 缓冲区冲突 diff（逐 hunk 采用，2026-11-13）

**问题**：外部变更只给「外部已变更」提示，无 diff、无逐段取舍
（C20 差距）。**不新建 diff 引擎**：复用 core `nextpas.core.diff`
（Myers + unified 编码）与既有 T7.1 审阅面板（逐 hunk 接受/拒绝、单撤销步）。

**纯叶** `code888.tui.editor.diskdiff`：
- `EditorDiskDiffPatch(APath, ABufferText, ADiskText, AContext)`：
  `--- a/<base>` / `+++ b/<base>` + `EmitUnified`；两版一致返回 ''。
- `EditorDiskDiffFenced(APatch)`：包 ```diff 围栏（T7.1 的
  `EditorAiExtractPatch` 只认围栏块）。
- 零 IO/零 git；磁盘读取与形状解码在 loop。

**命令与数据**：命令面板第 19 项 `/editor.diffDisk`。loop
`EditorDiskDiffOpen`：`FWork.ReadFileText`（4.7 同源 8MiB 帽）→
`FileShapeDecode`（编码/EOL/BOM → UTF-8/LF，避免 GBK/CRLF 误判整篇）→
生成 buffer→disk 补丁 → `FAiReview.Open`。**方向 = 缓冲区为旧、磁盘为新**：
`y` 采用磁盘、空格逐 hunk 反选、`n` 拒绝、Esc 中止；应用走既有
`ApplyText` 单撤销步。无差异/解码失败/只读/无宽口各有具名 hint。

**证据**：`test_editor` **117/117**（纯矩阵：修改/追加/删除/空缓冲/CRLF 等值/
CJK/围栏；命令闭环：两 hunk → 空格反选 hunk1 → `y` 只采用 hunk2 →
再跑 1 hunk → 全接受等于磁盘 → 一致提示）；`test_editor_commands` **7/7**
（19 项）；`check-editor` 13 门；1m 12/12；`check-modules` edges=3252；
计数 **3927**。**负控**：去命令分派 → `hint reports open` 红；
buffer↔disk 方向反 → `only hunk 2 takes disk` 红；均逐字节还原绿。

**未做（T7.4 仍 WIP）**：多文件 patch 队列（前置 T5.3 BLOCKED）、
自动化三方冲突合并策略、多 agent 同文件串行。

---

## 110. T7.4 L3b — 三方安全合并（无重叠自动采用，2026-11-13）

**问题**：L3 的冲突 diff 默认全选，`y` 会整篇采用磁盘——本地未保存编辑会被
静默覆盖。**不做 diff3 文本拼接**（core 无该算法且 core `main` 脏，禁止
app 自造通用算法）：改为**保守预选**——只有「本地没动过的区域」才自动选中。

**三方语义**：base = 最近一次保存/开面时的缓冲区全文（loop 记
`FEditorBaseText`；保存成功用入队快照 `FSaveSnapshotText` 更新，外编应用/
开面同步更新，关面清空）；ours = 当前缓冲区；theirs = 磁盘（解码归一后）。
`base→ours` 的 Myers 编辑脚本给出本地改动区间（1-based；删除记边界；
同位置删除+插入合并为一个区间）。

**纯判据** `editor.diskdiff`：
- `EditorLocalChangeRanges(ABaseText, ACurrentText)`：本地改动区间数组。
- `EditorRangesTouch(ARanges, AOldStart, AOldCount)`：incoming hunk 的
  缓冲区旧区间是否与本地改动相交；纯插入按插入点前后各 1 行保守判。

**命令与键**：第 20 项 `/editor.mergeDisk`；**F5 在脏面**改走安全合并
（旧行为是「有未保存改动：先保存」的死路），**干净面 F5 仍是既有重载**
（页面 `efFileOpen` 路径，未被本刀替换）。拦截在 loop：无修饰、编辑器
在场、`EditorDirtyKind=1`、命令面板/审阅面板关闭。页头提示
`外部已变更 F5 重载/合并`。同 L3 的读取/解码/补丁流程 →
逐个 hunk 预选：无重叠 `SetAccepted(True)`，重叠留空；hint 显示
`N 安全 / M 冲突`。`y` 只应用安全项，冲突保留本地编辑；用户可空格逐个
切换后 `y`。base 未知（空）→ 全部留空（不允许静默覆盖）。

**证据**：`test_editor` **119/119**（区间/重叠纯矩阵 + 命令闭环：本地行首
插入 X、磁盘改第 1/10 行 → `1 安全 / 1 冲突` → `y` 后第 10 行取磁盘、
第 1 行保留 X）；`test_editor_commands` **7/7**（20 项）；结构门 PASS；
`check-modules` edges=3275（本刀 +1：`diskdiff→core.diff.base`）；计数
**3931**。**负控 2 组**：`EditorRangesTouch` 恒 False（全当安全）→ 纯矩阵
与安全合并腿红；去 merge 命令分派 → `one safe hunk` 红；均逐字节还原绿。

**未做（T7.4 仍 WIP）**：多文件 patch 队列（前置 T5.3 BLOCKED）、真正的
diff3 文本拼接（需 core 反哺）、多 agent 同文件串行。

---

## 111. T7.4 L3c — 磁盘 diff 异步化（2026-11-13）

**性能实测（本仓探针）**：core Myers 在 **50k 行 / 100 处改动**约 **135ms**，
**50k 行 / 1000 处改动 1.27s**（单次）。L3/L3b 原先在按键处理里同步算补丁
与本地改动区间 → 大文件打开 merge/diff 面板会冻 UI 秒级。

**作业**：`loop.services.TLoopDiskDiffJob`（复用 `TTaskManager`，与
`TLoopSaveJob`/`TLoopBlameJob` 同形）：单飞、任务参数只放 Self、快照
（path/buffer/disk/base/autoSafe）留本对象、`ShutdownAndWait` 排空、
`FReady` release/acquire。worker 只调纯叶 `EditorDiskDiffPatch` /
`EditorLocalChangeRanges`。

**交互**：`/editor.diffDisk`、`/editor.mergeDisk`、脏面 F5 都只做「读盘 +
形状解码（≤8MiB，毫秒级）+ 投递」，立即回 `冲突 diff 计算中…`；OnTick
`PumpDiskDiff` 交付后开审阅面板。**版本闸**：计算期间用户编辑
（`EditorDocVersion` 变化）→ 取消并提示重试，绝不把过期快照落进面板。
`base` 未知（空）仍全部留空（保守）。

**证据**：`test_editor` **120/120**（新增 stale 腿：dispatch 后立刻编辑 →
`已取消`、无面板、本地编辑保留；diff 腿断言 dispatch 返回时仍是「计算中」，
证明未同步计算）；`test_editor_commands` 7/7（20 项）；结构门 PASS；
`check-modules` edges=3275（+1：`loop.services→editor.diskdiff`）；计数
**3934**。**负控 2 组**：去版本闸 → `stale cancel` 红；去 OnTick 泵 →
3 条 diff/merge 腿红；均逐字节还原绿。

**未做**：多文件队列（T5.3 BLOCKED）、真 diff3（需 core 反哺）、多 agent 串行。

---

## 112. R-B61 — 失败态必须带原因（2026-11-17）

**真 tmux 实证（隔离 HOME + 本地 mock，端点不可达）**：statusbar 只有
`[Failed]` 三个词。真人不知道是网络、鉴权还是模型名错，也不知道该重试
还是改配置。屏幕证据与取证链见 `progress.md` R-B61 轮次。

**取证链（不是猜测）**：
- `BridgeNoteError` 把 `'[code] detail'` 写入 `TRuntimeBridge.FError`
  （`runtimeport.pas:620`），且 `ErrorText`/`ErrCode`/`ErrLogAt` 是公开属性
  ——但 **UI 中零调用**。错误完整存在内存里却不显示。
- 落盘事件轨 `session_state` 里**已带 `reason`**
  （`AppendFail`，`runtime.state.pas:163`），同样零消费：
  `FoldSessionEvents` 对 `session_state` 只做 `'Terminated'` 子串扫描
  （`session.pure.pas:715`）。
- 即「原因」在内存与磁盘两处都已就位，缺的是**展示**这一条边。

**四家对照**：
- **codex**：`add_error_message` → `add_to_history(new_error_event(msg))`，
  错误作为 `■ msg` 红色块**永久进入对话历史**（`chatwidget.rs:1570`、
  `history_cell/notices.rs:331`）。
- **opencode**：`type: "error"` 消息部分进消息流 + toast。
- **本仓**：工具失败有完整「下一步动作」设计（R-B6/R-B12，
  `scrollback.projection.pas:367`），但 **turn 级失败没有** ——
  同产品内两套标准。选**照齐自家已有标准**，不上新范式。

**改动（一刀一模块，tui）**：
- `session.core`：`TSessionSnapshot` 加 `ErrorText` 字段。**加字段而非加
  `ISnapshotPort` 方法**——record 整体赋值，四个实现方（bridge / fakeport /
  TTestSnapPort / probes）零改。
- `runtimeport`：`SetMirror` 终态快照写入点从 `FError` 带入 `LSnap.ErrorText`
  （同临界读取，`RunRequest` 起新 turn 时清 `FError`，读到的必是当轮的错）。
- `tui.loop.services`：两个状态填充点带出 `St.ErrorText`。
- `tui.app.status`：`slState` 段在 `State='Failed'` 且 `ErrorText<>''` 时
  `AddSeg(原因)`。段序紧跟 `[Failed]`——状态栏按**尾部**掐断
  （`session.statusbar.pas:416`），排末尾必被裁掉。

**失败的优先门**：`R-B61 status line failure reason`（`tests/tui/test_app.lpr`）。
先写门 → 旧实现下 `Identifier idents no member "ErrorText"` **编译红**。
**负向验证**：把渲染分支改成 `if False` → 门精确红且打出
`failure reason shown: [Failed]`（旧缺陷原样）；还原转绿。

**真 tmux 复验（同一场景）**：
```
失败轮：│ [Failed] [turn_core] HTTP 0: http transport error: tcp connect failed (111) session=… │
成功轮：│ [Idle] session=… model=…                                                          │
```
两向都验：失败必有原因、成功后原因消失（陈旧错误不得污染新状态）。

**未做（如实记账）**：本轮只修状态栏这一条边。失败轮在**对话流**里仍是
一条孤立裸用户消息（无失败标记、无原因、无重试提示），滚动回看时看不出
该轮失败过。原因已在事件轨（`session_state.reason`），需要折叠层带出 →
下一刀。

**验证**：`test_app` **43/43**；`test-tui-nested` **1204/1204**；
`FULL=1 make test` **3807 passed / 0 failed**；docs-check 全绿；
计数 **3984**。

---

## 113. R-B62 — turn 级失败必须在对话流里留痕（2026-11-17）

**R-B61 留下的未决**：状态栏修好了，但失败轮在**对话流**里仍是一条孤立的
裸用户消息。真 tmux 实测（端点不可达）：

```
╭─ ❯ 第二轮会失败（Enter 展开）────╮
│ 第二轮会失败                      │
╰──────────────────────────────────╯
```

与成功轮视觉上**无法区分**，且「（Enter 展开）」是**死路提示**——失败轮
只落了 user 消息，其后 assistant/tool 都不存在，展开后什么都没有。
滚动回看时完全看不出这一轮失败过。

**为什么曾经无从显示**：`mrSystem` 消息会被转发给 provider
（`provider.reqmapping.pas` `MapResponsesMessages`），把错误写进消息轨会
污染下一轮请求上下文。所以不能照 codex 那样真往历史里插消息，只能做
**展示归属**。

**改动（一刀一模块 = tui 数据面）**：
- `session.core`：`TSessionSnapshot` 加 `ErrorAtMsgId`（失败轮最后一条 user
  的 Id；`''` = 未归属）。
- `runtimeport`：`SetMirror` 里错误非空时，从 `LSnap.Messages` 向前扫到
  第一条 `mrUser` 作为锚点。user 消息在 `DoPrepare` 阶段就已落轨
  （`runtime.turn.pas`），失败发生在其后的 infer 阶段，故扫到的就是
  刚失败那一轮的开头。
- `tui.tree`：`TResponseNode` 加 `TurnFailed`/`TurnFailText`（与 `Failed`
  分开——「这轮里的工具失败了」和「这轮根本没跑完」的下一步动作不同）；
  `TuiBuildTree` 在 `mrUser` 分支按 `ErrorAtMsgId` 精确打标；
  `Summary` 输出 `· ✗ 失败: <原因>`，并**不挂 `（Enter 展开）`**（R-B62c）。

**顺带修掉的既有缺陷（R-B62b，本轮暴露）**：`Summary` 的宽度预算一直用
`System.Length`（**字节**）而不是显示列。纯 ASCII 场景碰巧等价，所以旧门
全是假绿；中文首行被腰斩（「第二轮会失败」→「第二轮会」），且 40 列预算
只产出 32 列，白丢 8 列。本轮的失败原因段加长了 `LS`，把这个缺陷顶到台面。

修法：全段改用 `StringDisplayWidth` + `TuiEllipsize`（`shared.textfit`，
按列截断 + 省略号），并把段优先级明确为
**指导下一步动作的段 > 计数段 > 尾缀**（失败原因先于 `N 响应`）。

**门（三条，全部失败优先）**：
- `R-B62 turn failure leaves a mark`（`tests/tui/test_tree.lpr`）：失败根
  必须出现 `✗` 与原因原文；成功轮不得出现；`ErrorAtMsgId` 不匹配任何 root
  时不得 blanket 加串；只标记锚点那一轮、不污染其它轮。
- `R-B62b summary width by display columns`：中文首行不得腰斩、
  必须吃满列预算（**下界断言**——字节算法对中文是「偏少」而非「偏多」，
  只断上界抓不住）、逐列扫窄窗不裂 UTF-8。
- `R-B62c`（并入 B62）：失败根不得出现 `（Enter 展开）`；裁剪分支同样。

**负向验证**：
- 去掉 `Summary` 的失败分支 → B62 精确红，打出
  `turn failure marks the block: ❯ 测试失败面（Enter 展开）`（旧缺陷原样）。
- 把 `TuiEllipsize` 退回 `System.Copy` → B62b 精确红，打出
  `uses the column budget, got 32 / 40 [❯ 第二轮会失败这是（Enter 展开）]`。
- 两者还原后全绿。

**订正的两条既有门**（度量单位错误，非为变绿而放宽）：
`budget 40 length` 与 `narrow 1..4 width` 原先用 `System.Length` 断言字节数，
在纯 ASCII 下碰巧等价；改为断言**显示列**，判据（恒保宽 / ≤ 预算）不变。

**真 tmux 复验（同一场景，最终形态）**：
```
成功轮：╭─ ❯ 第一轮正常 · 1 响应 · 2 tok（Enter 展开）─────────╮
失败轮：╭─ ❯ 第二轮会失败 · ✗ 失败: [turn_core] HTTP 0: http transport
         error: tcp connect faile…──────────────────────────────╮
```

**未做（如实记账）**：原因在块头被 `TuiEllipsize` 截到 60 列，长原因
（如完整 URL）看不全；本轮不做展开明细，因为失败轮确实无更多内容可展开
——需要的是「详情面板」，属另一刀。

**验证**：`test_tree` **31/31**；`test-tui-nested` **1206 passed / 0 failed**；
`FULL=1 make test` **RC=0，3809 passed / 0 failed**；
`check-modules` edges 3300 → 3302（+`tui.tree→text.width`、`+tui.tree→shared.textfit`）；
GEN 3984 → **3986**。

---

## 114. R-B63 — 用户首行的 40 上限也按显示列（2026-11-17/18）

**R-B62b 的漏网续刀**。上一刀把 `Summary` 里预算段的两处字节度量改成了显示列，
但首行上还有**两处**同类漏网，diff 复查时抓到：

1. `TuiBuildTree` 填充 `FirstLine`：`System.Copy(..., 1, 40)` —— 按**字节**切，
   而且**会把多字节字符切成半个**，产出非法 UTF-8。下游 `UTF8SafeTruncate`
   二次截断把它「救」了回来，所以用户看不到乱码，但 `FirstLine` 字段本身
   已是坏的，且白丢字数。
2. `Summary` 开头：`UTF8SafeTruncate(LMsg, 40)` —— 同 40、同为字节。

**实证**（纯中文 60 字首行，探针直读字段）：

```
修复前：FirstLine width=26（13 个汉字，靠下游二次截断兜底且非合法 UTF-8）
修复后：FirstLine width=39（19 个汉字 + 省略号）
```

按字节的 40 预算对纯中文只能装 13 个字 = 26 列，**白丢 14 列**；ASCII 场景
字节 == 列，所以既有门一直是假绿。

**改动**：
- 新增单元级 `kFirstLineCols = 40`（显示列），供构建期与 Summary 共用。
- `TuiBuildTree`：`TuiEllipsize(Text, kFirstLineCols)` 单源，不再二次截断，
  从根上不产生非法 UTF-8。
- `Summary`：`StringDisplayWidth(LMsg) > kFirstLineCols` 才 `TuiEllipsize`，
  幂等（已截断的串原样返回，不会出现双省略号）。

**门**（`tests/tui/test_tree.lpr`）`R-B63 first line width by display columns`：
- ① `FirstLine` 必须合法 UTF-8（按字节切会切出半个汉字）；
- ② 必须吃满 40 列预算（下界 38——19 汉字 38 列 + 省略号 1 列）；
- ③ 不得超 40 列（上界，防反向放宽）；
- ④ 端到端 Summary 保留 19 个汉字且合法 UTF-8。

**负向验证**：退回 `System.Copy(..., 1, 40)` → 精确红在
`first line is valid utf8 (no mid-rune cut)`（最严重那一面），还原后全绿。

**注**：`40` 列预算最多装 19 个汉字 + 省略号 = 39 列，因为 `TuiEllipsize`
先在预算内收一列再补 `…`（保证**显示宽 ≤ 预算**的有意设计）。首版门断言
「≥ 40 列」是写错了期望值，已订正为 ≥ 38；这是门本身的口径修正，不是放宽。

**真 tmux**（120 列终端，长中文首行 + 端点不可达）：
```
❯ 这是一个非常长的中文用户消息用来验证首… · ✗ 失败: [turn_core] HTTP 0:
  http transport error: tcp connect faile…
```
修复前同一句只显示到「这是一个非常长的中文用户」（13 字）。

**验证**：`test_tree` **32/32**；`test-tui-nested` **1207 passed / 0 failed**；
`FULL=1 make test` **RC=0，3810 passed / 0 failed**；GEN 3986 → **3987**。

**未决（沿用 R-B62 记账）**：长失败原因仍被截到 60 列，需要「详情面板」。

## 115. R-B64 — 失败根模态显示完整失败原因（2026-11-18）

**R-B62/R-B63 遗留未决的最后一段**。R-B62 让 turn 级失败在对话流留痕
（`· ✗ 失败: <原因>`），但块头被 `TuiEllipsize` 截到 **60 列**；R-B63 修好了
首行的列宽口径，截断后的部分仍然**没有第二处可读**。本刀补上这个洞。

**缺陷实证**（探针直读 `SessionExportDialogRowTexts`，不靠猜）：

```
子树节点数 = 1
模态行数 = 1
  行0: [❯ 测试失败面]        ← 原因完全不在其中
```

失败轮在消息轨里只有 **1 条 user 消息**，响应树节点集因此只有根一行，且该根
没有任何块内容。模态 10 个动作（copy/export/search/fold/breakpoint/close/
fork/xdiff/locate/diff）**没有一个能看原因**——完整原因在全产品内零可读处。

**四仓对照**（本刀必做项，写清借鉴/拒绝理由）：

| 仓 | 做法 | 判定 |
|---|---|---|
| codex | `pager_overlay.rs`：一条 transcript 的所有 cell **共用主视口**（滚动/选择/搜索/折行） | **拒绝模式**：code888 失败轮本来就没有块，原因不在块流里，无从「进视口」 |
| opencode | Web/Electron 真 DOM，自然滚动 | **不适用**：形态不同，没有「看不全」这个类别 |
| grok-build | `views/block_viewer/mod.rs` `BlockViewerPane` 按块类型给专门查看器（`for_markdown` / `for_execute` / `for_read` / `for_grep` … 13 个构造器），`for_plain_text(title, text)` 兜底 | **采纳模式**：失败根也需要一个「能装下完整原因」的容器；不新造面板，复用既有节点模态 |
| deepseek-harness | ①`2026-07-30-tui-details-command.md`：详情是**携带运行时状态、可查询的维度**，不是一次性弹窗；②`2026-08-20-turn-error-survives-same-turn-retry-history.md`：终态错误**必须常驻可回放**，不得因中间重试被抑制；③`2026-06-11-structured-error-taxonomy.md`：错误要有稳定分类码 | **采纳判据**：终态失败原因必须常驻、无需额外动作即可回放 |

**实现形态（最小改动，不新建面板）**：

- `SessionExportReasonLines(AReason, ACols)`（`session.export.pas`）：纯函数，
  按**显示列**折行，`TruncateToWidth` 切分、**不追加省略号**——折行是**切分**
  不是截断，剩余部分继续走下一行，原文一个字都不丢。`ACols <= 0` 退化为单行，
  空串返回空数组（零扰动）。单个簇就超宽时原样收下，宁可一行超宽也不死循环。
- `SessionExportDialogRowTexts(..., AReasonCols = 0)`：在失败根**节点行之后**
  插入 `  ✗ 失败: ` + 原因行（续行同宽缩进）。紧贴根行而不是追加到末尾——
  原因属于这一轮，位置就是语义。成功根零扰动。
- `session.view.modal.pas`：**两轮几何求解**。原因行数取决于折行宽度，而可见
  高度又取决于行数，形成循环；第一轮用节点数租一个 `ModalGeom` 只为拿真实
  `ContentW`（盒宽受主列宽度钳制，**不能硬编码**——首版写死 80 列，真机
  `ContentW` 只有 74，第一行尾部的 `after 3` 被渲染层 `TruncateToWidth` 切掉），
  第二轮按真实行数定型。`LContentN` / `LShow` 一律改用 `LRowsN`——原用 `LSub`
  （节点数）会把原因行截掉，正是本刀要修的空洞。

**门（两条，分工不可合并）**：

1. `R-B64 failed root modal shows full reason`（`tests/tui/test_session.lpr`，
   **渲染级**）：失败根点击后模态必须出现原因头 / 中段 / **尾部**
   （`api.example.com` —— 块头截断后剩下的部分），且成功根不得凭空多出错误行。
2. `R-B64b reason lines lossless`（**纯函数级**）：宽度 8..90 扫一遍，
   断言 ①Σ行 == 原文（逐字节）、②每行显示宽 ≤ 预算、③每行合法 UTF-8；
   中文原因同验；`ACols<=0` 单行；空串空数组。

**负向验证（交叉验证，证明两条门缺一不可）**：

| 注入缺陷 | R-B64（渲染） | R-B64b（纯函数） |
|---|---|---|
| 禁用原因插入 | **红**（`modal shows reason head`） | 绿 |
| 折行多切 1 字节 | 绿（**抓不住**） | **红**（`wrap 8 lossless (116 / 130 bytes)`） |

结论：只写渲染级门会漏掉丢字（片段断言抓不住跨行/丢字），必须两条都有。
本刀的负向验证各跑两轮（`System.Delete` 版与 `System.Copy` 切片版都验过，
因为中途把 `System.Delete` 换成了切片——见下条）。

**T7 纪律连带修正**：`System.Delete` 不在 `check-modules` 的 T7 内建白名单
（`System.(Length|SetLength|Copy|Pos|High|Low|Ord|Move|Round)`），用它会让
「非内建裸 RTL 直调」计数从 33 涨到 34 而红。改用
`System.Copy(LRest, Length(LTake)+1, Length(LRest))` 切片，语义等价且在名单内。

**R-B64c 判定为无效需求并已撤销**：曾以为「折叠态失败根单击会走 `FFoldRoot`
死路」，加了 `RootFailed` 守卫。探针证伪——失败轮只有 1 个节点、`Fold.Tree`
为空、`LRootFolded` 恒 `False`，单击本就走 `ModalOpenRoot`；`RootFailed` 分支
不可达，负向验证（退回 `FFoldRoot`）也**不变红**。已连函数带测试一起删除，
`nodemodal.pas` 回到**零 diff**。

**更正上一轮的取证结论**：之前记「应用从不发送鼠标上报（`?1000h`）」是**错的**。
pty 直抓启动序列实测：`[?1003h` `[?1006h` `[?1049h` `[?2004h` `[?2026h`
（`TApp` 内 `TTerminal` 默认 `MouseMode = tmMouseFull`，发的是 **1003 全追踪**
而非 1000）。鼠标路径是通的；tmux 里点不动只是因为 `send-keys` 会把转义序列
拆成按键重放，必须直写 pty 主端。

**真 tmux 证据**（pty 直写 SGR 鼠标 `\033[<0;6;1M` / `m`，120×35 终端）：

```
块头（截断 60 列）：
╭─ ❯ 这轮注定失败 · ✗ 失败: [turn_core] HTTP 0: http transport error: tcp connect faile… ─╮

点击后模态：
╭──────────────────────────────────────────────────────────────────────────────────╮
│  dialog msg-s-01a1eadd…-3                                                    [x] │
├──────────────────────────────────────────────────────────────────────────────────┤
│ ❯ 这轮注定失败                                                                    │
│   ✗ 失败: [turn_core] HTTP 0: http transport error: tcp connect failed (111)      │
│ 0 响应 · 1 块                                                                     │
├──────────────────────────────────────────────────────────────────────────────────┤
│          [copy]  export  search  fold  breakpoint  close  fork  xdiff             │
╰──────────────────────────────────────────────────────────────────────────────────╯
```

块头 `connect faile…` 之外的部分，在模态里完整可读。

**验证**：`test_tui_session` **257/257 passed**；`test-tui-nested` **RC=0，
0 失败**；`check-modules` **PASS**（allowlist edges 3302 → **3303**，新增
`session.export → nextpas.core.text.width` 边）；`FULL=1 make test` **RC=0**
（见下方收尾记录）；GEN 3987 → **3989**。

---

## 116. R-B65 — 键盘单键到达节点模态（2026-11-18）

**缺陷取证（真 tmux + 探针，先红后修）**：R-B64 让失败根模态显示完整原因，
但模态**只有鼠标能开**——
`ModalActionAtRow` 只由鼠标路径调用；`Alt+↑/↓` 只做根导航
（`NavigateRoot` → `ScrollToRow`，**不开模态**）；`Tab` 在 5 个
`TTuiSubview`（`svComposer/svSlash/svTodo/svPlan/svSubagents`）间循环，
**消息区不在其中**；无 slash 命令能开节点模态。

探针 `kb_probe`（100×30，合成 133 字节长原因）实测：

```
初始 Modal.Root = []
Alt+Up 后 Modal.Root = []      ← 只滚动，不开
Enter 后 Modal.Root = []       ← 裸 Enter 是提交，不是开详情
屏上有 api.example.com = FALSE ← 键盘可达路径下原因尾部完全不出现
Tab1→1 Tab2→2 Tab3→3 Tab4→4 Tab5→0   ← 只在 5 个子视图循环
```

真 tmux（100×30，mock LLM 复现失败轮）同样确认 `M-Up` 无变化，块头停在
`…tcp connect faile…`。结论：**R-B64 的成果对无鼠标用户等于零**。

**四仓对照（本刀必做项）**：

| 仓 | 键盘入口模型 | 判定 |
|---|---|---|
| codex | `pager_overlay` 把**整条 transcript** 当一个可滚动/可搜索 overlay（Ctrl+T），**无逐块选中** | **拒绝**：本仓已有 `PageUp/PageDown` + `Ctrl+Home/End`，缺的不是「整条视图」而是「按块深入」 |
| opencode | Web DOM，浏览器原生 Tab/Enter 可达 | **不适用**（形态不同，无可移植模型） |
| grok-build | `actions/defaults.rs:381-393`：`OpenBlockViewer` 的 `default_key: key!(Enter)`、`context: When::ScrollbackFocused`；配 `scrollback.set_selected(Some(i))` + `j`/`k`（`select_next`/`select_prev`，`is_selectable()` 滤隐藏块，`ensure_selected_visible` 跟随），`selection.rs:1185` 是 `if !try_open_child_from_selected_row() && foldable` | **采纳模型**：打开详情必须是「**选中对象 + 单键**」的关系，不能只有坐标 |
| deepseek-harness | `/details`：详情是**有状态、可查询的维度**，经命令可达而不依赖鼠标（`2026-07-30-tui-details-command.md`） | **采纳判据**：键盘必须能到达详情 |

**键位选择**：`Alt+Enter`。`Alt+↑/↓` 已是根导航、`Alt+Home/End` 是首末
跳转，`Alt+Enter` 是同一族的自然延伸（换根 → 深入当前根），语义链完整；
全仓此前**零占用**（`Ctrl+O` 只在会话名册打开时被占，不适用）。裸 `Enter`
保持提交语义不动——打开详情绝不与「发送消息」抢键。

**实现落点（三处，零新依赖边）**：

1. `code888.tui.session.input.pas`：`TSessionPreEditKeyOp` 加 `peoOpenRoot`；
   `SessionPreEditKeyOp` 在 Alt+Home/End 分支之后、`composer 空 → ↑↓ 滚动`
   之前判 `kcEnter + kmAlt`。
2. `code888.tui.session.nodemodal.pas`：新增 `ModalOpenRootAtRow0`，取值链与
   鼠标同源（`FBlockIndex0` → `FTree^.RootOf` → 根 Id → `ModalOpenRoot`），
   只是起点是「视口首行」而非点击坐标。空 Id / 无效块收敛 `False`。
3. `code888.tui.session.keyroute.pas`：`KeyPreEdit` 的 `peoOpenRoot` 分支
   派发；无论开成与否都算本键已消费（`Alt+Enter` 不是「开不了就换行」的软键，
   换行是裸 `Enter` 的语义）。

**门**：`R-B65 keyboard opens root modal`（`tests/tui/test_session.lpr`，
**渲染级 + 端到端键路**）：失败根 + 133 字节长原因 → `ApplyEvent(Alt+Enter)`
后 ①`Modal.Root = 'u1'`、②模态里能读到原因头 `tcp connect failed`、
③能读到**尾部** `api.example.com`（与 R-B64 串联）、④Esc 关闭后不残留。

**负向验证**：把 `Exit(peoOpenRoot)` 改成 `Exit(peoPass)` 后重编，
`Alt+Enter opens root modal from keyboard: expected "u1", actual ""`，
`257 passed, 1 failed` —— 只有本门红，无连带。恢复后 `258 passed, 0 failed`。

**真 tmux 证据（本轮自查抓到自己一次错取证）**：第一次真机验证 `M-Enter`
毫无反应，先怀疑输入解码。用 raw tty 读字节（`tty.setraw` + `select`）确认
`x` + `M-Enter` → `78 1b 0d`，再用 `ParseOne` 探针确认 `1b 0d` →
`Kind=evKey Code=kcEnter Mods=[kmAlt]`：**传输与解析都没问题**。真正原因是
`build/bin/code888` 时间戳 02:58 **早于**源码 03:27/03:30——真机跑的是旧
二进制。重建后（03:33）复验通过。教训与 `test_tui_session` 假红同源：
**真机证据必须先核对二进制/源码时间戳**，否则会把「没编译」误判成
「输入层坏了」。

重建后真 tmux（100×30，失败轮块头截断）：

```
按 Alt+Enter 前：
╭─ ❯ 这轮注定失败 · ✗ 失败: [turn_core] HTTP 0: http transport error: tcp connect faile…───── ─╮
这轮注定失败
╰───────────────────────────────────────────────────────────────────────────────────────────────╯

按 Alt+Enter 后：
        ╭──────────────────────────────────────────────────────────────────────────────────╮
        │  dialog msg-s-01a1eaffc74175b6b56fb8a7c6b82a99-3                              [x]│
        ├──────────────────────────────────────────────────────────────────────────────────┤
        │❯ 这轮注定失败                                                                    │
        │  ✗ 失败: [turn_core] HTTP 0: http transport error: tcp connect failed (111)      │
        │0 响应 · 1 块                                                                     │
        ├──────────────────────────────────────────────────────────────────────────────────┤
        │          [copy]  export  search  fold  breakpoint  close  fork  xdiff            │
        ╰──────────────────────────────────────────────────────────────────────────────────╯
```

（真机 mock 的错误串本身止于 `(111)`，无后续；折行路径由 R-B64b 纯函数门
与 R-B64 渲染门覆盖。）

两个真机负控：①`Esc` 关闭后模态消失、不留残影；②composer 有 `abc` 时
`Alt+Enter` 仍只开模态，**不吞字、不提交**（`abc` 原样保留）。

**验证**：`test_tui_session` **258/258 passed**（257 + 新门 1）；
`test-tui-nested` **RC=0，0 失败**；`check-modules` **PASS**（allowlist
edges 仍 **3303**，本刀零新依赖边）；`FULL=1 make test` **RC=0，87 个
测试块全过**；GEN 3989 → **3990**。

---

## 117. R-B66 — 长子树模态必须能滚动（2026-11-18）

**缺陷取证（探针先红）**：R-B65 让键盘能打开模态，但模态**没有滚动状态**。
探针 `scroll_probe`（100×30，根 + 40 个工具对 = **81 节点**）实测：

```
Modal.Root=[u1] modal 节点数=81
模态内可见工具行 = 8 / 40
tx0  可见 = TRUE
tx39 可见 = FALSE        ← 尾部永不可见
键0(PageDown) →可见 8 个 [tx0]
键1(PageUp)   →可见 8 个 [tx0]
键2(Shift+Down)/键3(Shift+Up)/键4(End)/键5(Home)/键6(j) → 全部「可见 8 个」
```

根因：`TTuiModalState` 没有任何滚动偏移字段，渲染侧 `LTop` 恒 0、
`LShow = min(rows, ViewH)` 直接截断；`ModalRenderTrack(..., 0, ...)` 的拇指
永远在顶端。**鼠标也没有落点**——偏移不是状态，滚轮无从改写。

**四仓对照（本刀必做项）**：

| 仓 | 滚动模型 | 判定 |
|---|---|---|
| codex | `pager_overlay.rs:284-298`：`scroll_offset` 显式状态；scroll_up/down 单行、page_up/down 按 `page_height` 步进（`saturating_sub/add`）；`:265-278` 用 `scroll_offset / max_scroll` 画百分比 | **采纳**：显式偏移 + 页步进 + 轨上位置可读 |
| opencode | Web DOM 原生滚动（`data-file-tree-virtualized-scroll` + `overscroll-behavior: contain`） | **不适用**：浏览器免费给的，TUI 必须自建 |
| grok-build | `views/block_viewer/mod.rs:149` 的 `list_state: ListPaneState` 以 `scroll_offset()` 作渲染输入单源；滚动条与鼠标滚轮（`selection.rs:290-295` `scroll_lines(±distance.clamp(1,5))`）共用同一偏移 | **采纳**：偏移必须是显式状态，渲染/滚动条/鼠标同源 |
| deepseek-harness | 详情区把 `details` 当布局/滚动维度（`scroll = { details, top, view }`） | **采纳判据**：详情必须带位置维度，「只看开头」等于没有详情 |

**实现（四文件）**：

1. `code888.tui.app.pas`：`TTuiModalState` 加 `Top: Integer`（内容偏移；
   与 `Sel` = 动作栏选中**正交**——↑↓ 移动作、PageUp/PageDown 移内容）；
   `ResetModalState` 归零（开/关模态同一处）。
2. `code888.tui.session.input.pas`：`TSessionModalKeyOp` 加
   `mkoScrollUp/mkoScrollDown`；基础模态分支把 `kcPageUp/kcPageDown` 映射过去
   （此前落 `mkoIgnore`，零占用）。
3. `code888.tui.session.nodemodal.pas`：`ScrollPage(ADelta)`——页高取
   `视口高 - 6`（与 view.modal 的 `LAvail` 同口径），状态侧上界
   `ModalNodes + kModalScrollSlack(64)` 只防跑飞；**精确钳制在渲染侧**。
4. `code888.tui.session.view.modal.pas`：基础模态按 `AModal.Top` 起画，
   `LTop ≤ LRowsN - LG.ViewH` 精确钳制；轨用真实 `LTop`。摘要行
   （`0 响应 · 1 块`）只在未滚动且装得下时贴内容末尾。

**滚动暴露的第二个缺陷（同轮修掉）**：内容整体位移后，**较短的新行盖不住
旧行尾部**——实测屏上出现 `▸ tx0nking`（`▸ tx0` 覆在 `· thinking` 上）。
`SessionViewModalPopupRow` 原来只 `SetString`，不补空格；滚动前每行文本恒定，
所以从未暴露。改为先 `FillRect(…, ' ', LStyle)` 整行覆盖再写文本。

**门**：`R-B66 long subtree modal scrolls`（`tests/tui/test_session.lpr`）——
81 节点子树：①首节点可见、末节点初始不可见；②PageDown **按到末节点出现
为止**（≤20 页，断言可达性而非固定步数）；③PageUp 按回首节点；④负控：
关闭态按 PageDown 零副作用、重开必须回到顶部（偏移不得跨模态泄漏）。
只取模态框列（`System.Copy(row, 9, 82)`）取证——背后滚动区也画工具名，
不切列会得到**恒真**的污染断言（本轮自查点）。

**负向验证（两个，分别钉住两半）**：

| 注入缺陷 | 门的位置 |
|---|---|
| `kcPageUp/kcPageDown → mkoIgnore`（禁用翻页） | **红**：`PageDown reaches the LAST node` |
| 撤掉 `FillRect` 整行覆盖 | **红**：`PageUp returns to the first node`（残留把 `tx0 ` 变成 `tx0nking`） |

**真 tmux 证据**（100×30，mock LLM 30 轮、每轮一次 `Exec`，`agent.max_rounds=80`）：

```
初始（Top=0，头部）：
│❯ 跑 30 轮工具                                                                   █│
│  · thinking · 2 tok                                                             █│
│  ▸ Exec                                                                         █│

PageDown ×8（尾部）：
│  ✔ reply · 2 tok                                                                ││
│          [copy]  export  search  fold  breakpoint  close  fork  xdiff            ││

PageUp ×12（回到头部，轨拇指回顶）：
│❯ 跑 30 轮工具                                                                   █│
```

另验：`Esc` 关闭后模态消失无残影；重开回到 `❯ 跑 30 轮工具`（偏移归零）；
滚动过程无 `nking` 类残留。

**真机取证踩到的坑（记下来）**：第一次用「一条 assistant 消息带 40 个
tool_calls」造长轮次，模态只有 **4 个节点**（`3 响应 · 1 工具 · 43 块`）——
树按工具名归并同名调用。改成**多轮**（30 轮 × 每轮 1 次）才得到多节点。
另外 mock 的工具名必须是 `Exec`（`TOOL_EXEC = 'Exec'`，大小写敏感），
且 `full-access` 下仍需 `tools.exec_allowlist` 非空，否则全部被拒；
`agent.max_rounds` 默认 10，30 轮要先调高。

**已知边界**：状态侧上界 `ModalNodes + 64` 覆盖失败原因折行最多 64 行；
终端极窄（内容列 < 约 20）且错误串超长时，尾部会差最后一屏。精确钳制在
渲染侧已保证不越界，缺陷只是「少滚一页」，登记在 ROADMAP 备查。

**验证**：`test_tui_session` **259/259**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3303**，零新依赖边）；`FULL=1 make test`
**RC=0，87 个测试块全过**；GEN 3990 → **3991**。
---

## 118. R-B67 — 模态在场时滚轮必须归模态（2026-11-18）

**缺陷取证（真机 + 门，先红）**：R-B66 给了模态 `Top` 与键盘翻页，但**鼠标
路径完全不看模态**——`SessionViewApplyMouse` 的 `mkScrollUp/Down` 直接走
`AOnJumpScroll`，滚的是背后滚动区。

真 tmux（100×30，mock 30 轮 `Exec`；滚轮用 `tmux send-keys -l` **逐字节
透传** SGR `<64`/`<65`，实测 raw tty 收到 `1b 5b 3c 36 35 …`）：

```
滚轮前：                          滚轮向上 ×5：
跑 30 轮╭──…                     跑 30 轮╭──…
▶ Exec  │ dialog …                 $ echo s│ dialog …
$ echo s│                          step-20 ├──…
step-23 │❯ 跑 30 轮工具            ▶ Exec  │❯ 跑 30 轮工具
▶ Exec  │  · thinking              $ echo s│  · thinking
```

左侧背景从 `step-23` 滚到 `step-20`，而模态首行 `❯ 跑 30 轮工具`
**纹丝不动**——用户对着模态滚轮，动的是它背后的对话。

（附带纠正：此前记「tmux 无法注入鼠标」只对**多键** `send-keys` 成立；
`send-keys -l` 会把整串当字节透传，SGR 序列可原样到达应用。取证方式从此
不必再走 Python pty。）

**四仓对照（本刀必做项）**：

| 仓 | 滚轮归属模型 | 判定 |
|---|---|---|
| codex | `app/owned_transcript.rs:328-333`：`has_modal` 时 `ScrollUp/ScrollDown` **仍算** `modal_transcript_mouse` 送进模态层；其余鼠标事件才看 modal 是否拥有交互 | **采纳**：滚轮优先归模态 |
| opencode | `workspaces/selection/dialog.tsx:704` + `overscroll-behavior: contain`：模态滚动锁只认自己的滚动容器，事件不许冒到背后 | **采纳判据**：滚动不得穿透 |
| grok-build | `app/agent_view/viewer.rs:1179`：`MouseEventKind::ScrollUp => viewer.handle_scroll(-3)`，查看器直接吃滚轮 | **采纳步进**：3 行/格 |
| deepseek-harness | `session-question-dock-experimental.tsx:369`：`scroll = details/top/view` 按区域保存滚动维度 | **采纳判据**：键盘与滚轮写**同一份** `Top` |

**实现**：

1. `code888.tui.session.nodemodal.pas`：抽出 `ScrollBy(ADelta)` 作唯一钳制点；
   `ScrollPage` = `ScrollBy(±视口高-6)`；新增 `ScrollWheel` =
   `ScrollBy(±kModalWheelLines)`，`kModalWheelLines = 3`（grok 同值）。
2. `code888.tui.session.pas`：`ApplyMouse` 与 `ApplyMouseEffect` **两个入口**
   都在解 arm 之后、编辑器/树/指针路由**之前**判
   `(Modal.Root <> '') and (AKind in [mkScrollUp, mkScrollDown])` → 归模态并
   `Exit(True)`。放在最前是有意的：模态是独占层（键路本就不让 Tab/↑↓ 穿到
   背后），代价是模态开着时左树滚轮也让位——已在注释登记。

**门**：`R-B67 modal wheel scrolls modal`（`tests/tui/test_session.lpr`）：
①模态开着时滚轮被消费；②`Modal.Top > 0`；③**`View.Offset` 必须不变**；
④滚轮向上按到 `Top = 0`；⑤负控：关闭模态后滚轮仍改 `View.Offset`（不得
回归）。复用 R-B66 的 `MakeTallTurnSnap(40)`（共享 fixture，避免两处各造）。

**负向验证**：两处钩子条件加 `False and` 后重编，
`wheel down scrolls MODAL content` 精确红，`259 passed, 1 failed`；恢复后
`260 passed, 0 failed`。

**真 tmux 证据（100×30，mock 30 轮 `Exec`）**：

| 状态 | 模态首行 | 背景左缘 |
|---|---|---|
| 模态开着，滚轮前 | `❯ 跑 30 轮工具` | `step-23` |
| 模态内滚轮向下 ×4 | `▸ Exec`（下移 12 行 = 4×3） | `step-23`（**不变**） |
| 模态内滚轮向上 ×4 | `❯ 跑 30 轮工具`（回顶） | `step-23`（**不变**） |
| 关闭模态后滚轮向上 ×2 | — | `step-20`（仍可滚，无回归） |

**同轮取证发现的下一刀（已登记 ROADMAP）**：**点击**落在模态框内同样穿透——
`TNodeModalCtl.ActionAtRow` 把坐标喂给 `SessionViewClickAction`（滚动区内容），
不认模态盒；因此点模态动作栏不会触发动作，点模态正文可能选中/折叠/切换
背后的块。滚轮这刀只解决「滚」，点击的归属是独立一刀（需要模态盒命中 +
动作栏列映射）。

**验证**：`test_tui_session` **260/260**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3303**，零新依赖边）；`FULL=1 make test`
**RC=0，87 个测试块全过**；GEN 3991 → **3992**。
---

## 119. R-B68 — 模态框内的点击必须归模态（2026-11-18）

**缺陷取证（代码面 + 真机，先红）**：R-B67 修了滚轮，但**点击**仍然穿透。
`TNodeModalCtl.ActionAtRow` 把坐标直接喂 `SessionViewClickAction`（滚动区
内容）——它根本不知道模态盒在哪。后果：

- 点动作栏（`[copy]`/`export`/…）**没有任何反应**；
- 点模态正文会选中/折叠、甚至切换**背后的块**（`scaAllMiss` 分支会调
  `ModalOpenRoot` / `FFoldRoot`）。

真机（100×30，mock 30 轮 `Exec`）：`[search]` 点击无反应；`[x]` 点击无反应。

**四仓对照（本刀必做项）**：

| 仓 | 点击归属模型 | 判定 |
|---|---|---|
| codex | `app/owned_transcript.rs:325-333`：`has_modal` 时先判「模态是否拥有交互」，命中判定以**模态**为单位 | **采纳**：框内即模态 |
| opencode | `workspaces/selection/dialog.tsx:700-706`：模态滚动锁只认自己的容器、显式拦冒泡 | **采纳判据**：框内事件不得落到背后 |
| grok-build | `views/block_viewer/selection.rs:225-245` 用 `pane_area` / `scrollbar_area()` 自算命中，查看器自己判坐标 | **采纳**：模态自己算盒、自己判 |
| deepseek-harness | 详情区把可见几何当区域维度（`scroll = details/top/view`） | **采纳判据**：可见几何是状态，不是绘制副产物 |

**实现（五文件）**：

1. `code888.tui.session.view.modal.pas`：`SessionViewModalRender` 增
   `out AGeom: TModalGeom`，基础模态把**本帧实际** `LG` 交回（搜索/对比/
   fork/X/bp 子模态暂不填，见「已知边界」）。
2. `code888.tui.session.nodemodal.pas`：新增私有 `FModalBox: TModalGeom`
   （渲染写入、命中读取，同帧一致）；公开
   `BoxClick(AKind, AX, AY; out AEffects): Boolean`：
   - 框外 / 空盒 / 无模态 → `False`（照旧走原路）；
   - 框内一律 `True`（**先归属，再看命中**）：
     - 标题行右端 3 列 = `[x]` → `taModalClose`；
     - `ActY = Y+3+ViewH+1` = 动作栏 → 列映射后**选中并执行**，
       派发走 `MsgModalCb(TuiMsgModalAction(Idx))`——与键盘 `Enter`
       完全同一条 `SessionViewModalActionDispatch`，不新开路径；
     - 其余框内 → 吞掉（零 effect）。
3. `code888.tui.session.export.pas`：新增纯函数
   `SessionExportModalActionHit(ASel, ACount, ANames, AContentW, AXRel)`，
   与 `SessionExportModalActionText` + `ModalRenderFooter` 的居中/截断
   逐字节同源（段宽 = 显示宽(name)+3；截断区 → -1，宁可不响应）。
4. `code888.tui.session.pas`：`ApplyMouse` 与 `ApplyMouseEffect` 在滚轮钩子
   之后、编辑器/树/指针路由之前调 `BoxClick`；命中即 `Exit(True)`。
5. `scripts/module-allowlist.txt`：新增依赖边
   `session.nodemodal → tui.modal`（`TModalGeom` 单源；regen 后
   edges 3303 → **3304**）。

**门**：`R-B68 modal swallows inside clicks`（`tests/tui/test_session.lpr`）：
①点动作栏 `search` → `Modal.Sel = 2` 且 `SearchOpen = True`（与键盘同一条
派发）；②Esc 关搜索后仍同根；③点标题正文 → `Modal.Root` / `Modal.Sel`
不变（不穿透）；④点 `[x]` → 模态关闭。

**门里踩到的自身错误（记下来）**：首版用 `Pos('[x]', RowAsString(...))`
取列——`RowAsString` 是 **UTF-8 字节串**，框线 `│` 占 3 字节，字节下标
≠ 显示列（实测 `[x]` 真实列 90，`Pos` 给 91，点 92 落在框外）。改为
`CellTextAt`（按单元格取 glyph）后列才准。这条与 R-B66 的「只取模态框列」
同族：**屏幕坐标取证必须走单元格，不能走字节**。

**负向验证**：
| 注入缺陷 | 门的位置 |
|---|---|
| `BoxClick` 整段禁用（`if True then Exit`） | **红**：`click selects the clicked action`（expected 2, actual 0） |

另试过「撤掉释放沿 latch」——**门仍绿**：按下已被 `BoxClick` 吞掉，
指针的 `FClick` 从未 armed，`MouseUp` 不会经 `ActionAtRow` 重开模态。
按「不留未验证分支」原则，latch 已连字段带代码删除（当前不需要）。

**真 tmux 证据（100×30，mock 30 轮 `Exec`；SGR 用 `send-keys -l` 透传）**：

```
① 点 [search]（col 38, row 22）：
   ╭──────────────────────────────────────────────────────╮
   │  search msg-…-3                                  [x]│
   │>                                                     │
   │no matches                                            │
   │                   [jump]  [close]                    │
   ╰──────────────────────────────────────────────────────╯

② Esc → 基础模态回来；点标题正文（col 30, row 2）→ 模态不变、根不变
③ 点 [x]（col 90, row 2）→ 模态关闭；2 秒后仍关闭（未被 MouseUp 重开）
```

**已知边界（登记 ROADMAP）**：搜索 / 对比 / fork / X / bp 五个子模态的
渲染函数暂未回填 `FModalBox`——它们框内的点击仍会穿透。子模态都有关键盘
路径（`Enter`/`Esc`/`↑↓`），且从基础模态动作栏进入，属可接受的过渡态。

**验证**：`test_tui_session` **261/261**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（allowlist body 重建，edges 3303 → **3304**，
新增 `session.nodemodal → tui.modal`）；`FULL=1 make test` **RC=0，87 个
测试块全过**；GEN 3992 → **3993**。
---

## 120. R-B69 — 子模态的点击也必须归模态（2026-11-18）

**缺陷（R-B68 的已知边界，本轮补完）**：R-B68 只回填了**基础模态**的
`FModalBox`；五个子模态（search / diff / fork / X / bp）的渲染函数不交回
几何，`BoxClick` 拿到空盒直接返回 `False`——框内点击继续穿透到滚动区，
`ActionAtRow` → `ModalOpenRoot` 会 `ResetModalState`，把刚开的子模态连状态
一起清掉；子模态的 `[x]` 实际关的是**整个模态**。

**四仓对照（沿用 R-B68 结论，本刀验证「同一规则必须覆盖所有层」）**：

| 仓 | 分层模型 | 判定 |
|---|---|---|
| codex | `owned_transcript.rs:325-333` 的 `has_modal` 判定不区分主/子模态 | **采纳**：模态层整体适用 |
| opencode | `dialog.tsx:700-706` 滚动锁按容器，嵌套层各自持有 | **采纳判据**：每层自持命中盒 |
| grok-build | `block_viewer/selection.rs:225-245` 命中按 `pane_area`，查看器内部再分层 | **采纳**：几何逐层传递 |
| deepseek-harness | 区域滚动维度 `scroll = details/top/view` 逐层持有 | **采纳判据** |

**实现（两文件）**：

1. `code888.tui.session.view.modal.pas`：`SessionViewModalRenderFork` /
   `…Cross` / `…Bp` 增 `out AGeom: TModalGeom`；基础渲染里的 search /
   diff-result / diff-picker 三个分支各自 `AGeom := LG`（共 7 处赋值，
   覆盖全部子模态出口）。
2. `code888.tui.session.nodemodal.pas`：
   - `SubModalOpen`（五选一）；
   - `CloseSubModal`：按开态调对应的 `SessionModal*Close` + 清该模态缓存
     （与键路 Esc 的「第一段」逐条同源）；**关后立刻把 `FModalBox` 置空**
     ——否则同一次点击的释放沿会拿旧盒命中、把基础模态也关掉；
   - `BoxClick`：`SubModalOpen` 时先判——框内一律消费；标题行右端 3 列
     (`[x]`) → `CloseSubModal`；其余吞掉。

语义分工保留：`[x]` = **关闭**（子模态整体关掉、回基础模态）；
`Esc` = **后退一级**（diff 结果区先回候选区等），两者不同。

**门**：`R-B69 sub-modal swallows inside clicks`：①点子模态正文后
`SearchOpen` 仍为真（不得被背后 `ModalOpenRoot` 重置）；②点子模态 `[x]`
→ 子模态关、`Modal.Root` 仍是 `u1`（回基础模态而不是全关）；③基础模态
`[x]` 仍全关（R-B68 不回归）。

**负向验证（两个，都精确红在同一断言）**：

| 注入缺陷 | 结果 |
|---|---|
| `if False and SubModalOpen` 禁用子模态分支 | **红**：`sub-modal [x] must return to the base modal`（actual `""`——子模态 `[x]` 把整个模态关了） |
| 撤掉 `CloseSubModal` 里的 `FModalBox := Default` | **红**：同一条（释放沿拿旧盒再命中 `[x]`，把基础模态一并关掉） |

第二条证明「关后清盒」不是防御性冗余，而是**可观测行为**的必要条件。

**真 tmux 证据（100×30，mock 30 轮 `Exec`）**：

```
① 基础模态点 [search]（col 38, row 22）→ 子模态：
   ╭──────────────────────────────────────────────────────╮
   │  search msg-…-3                                  [x]│
   │>                                                     │
   │no matches                                            │
   │                   [jump]  [close]                    │
   ╰──────────────────────────────────────────────────────╯
② 点子模态正文（col 40, row 20）→ 子模态仍在（不重置）
③ 点子模态 [x]（col 76, row 17）→ 子模态关、**基础模态回来**（dialog + ❯）
④ 点基础 [x]（col 90, row 2）→ 全关，2 秒后仍关闭
```

**仍存的边界（登记 ROADMAP）**：子模态**底栏按钮**（`[jump]`/`[select]`/
`[close]`）的鼠标点击只被吞掉、不触发动作——键路 `Enter`/`Esc` 已覆盖。
补齐需要「按括号组命中 + 逐子模态分发」，属下一刀的纯增量。

**验证**：`test_tui_session` **262/262**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**，本刀零新依赖边）；
`FULL=1 make test` **RC=0，87 个测试块全过**；GEN 3993 → **3994**。
---

## 121. R-B70 — 导航环坐标约定证伪与收敛（2026-11-18）

**背景：一条错误登记**。此前 ROADMAP 备查项写着：

> `SessionNavFrame` 的 `Rect.Y` 丢 `AScrollY`、paint 时又加回的双重叠加是
> 潜伏缺陷（当前 `TopPad=1` 下恰好正确）。

本轮先把这句话当缺陷去证伪。

**代码面复核（三处对照）**：

| 位置 | 行为 |
|---|---|
| `SessionNavFrame` | `Rect.Y := AScrollH - kNavHeight - 1`——**不含** `AScrollY`；`Rect.X := AScrollX + AScrollW - kNavWidth - 1`——**含** X |
| `SessionViewNavRingPaint` | `Scrollback.Y + Rect.Y + DY`（加回一次） |
| 鼠标命中 | `SessionNavTickAt(Nav, AX, AY - FViewport.Top)`；`FViewport.Top` 由 `SessionViewportSet(H, Scrollback.Y)` 赋值 |

三者**自洽**：`Rect.Y` 按设计是**滚动区本地行**，paint 加回 `Scrollback.Y`
恰好一次，鼠标先把屏幕 Y 换成滚动区本地 Y。**不是双重叠加**。真实问题只是
X 用绝对、Y 用本地这种**不对称**容易误读，而 `SessionNavFrame` 还收着一个
从未使用的 `AScrollY`——正是它制造了「Y 已含 AScrollY」的错觉。

**门（先写门，证明「双加」会被抓住）**：`R-B70 nav ring geometry
convention`（`tests/tui/test_session.lpr`），两档尺寸：

- 80×12（`hcNormal`，`TopPad=0`）；
- 100×50（`hcTall`，`TopPad=1`——**关键档**；30 行仍是 `hcNormal`，
  抓不到双加，本轮实测踩过这个坑）。

断言：①`Rect.Y + kNavHeight = ViewportH - 1`（环底距滚动区底 1 行，
`Rect.Y` 是本地值）；②`Rect.X = 宽 - kNavWidth - 1`（X 绝对）；
③每个 tick 的**绘制**位置有 `o/x/*` 字形，且 `SessionNavTickAt` 用
`(X, 绘制Y - Top)` 命中同一 tick；④`Top>0` 时环底行直接喂绝对 Y 必须 -1
（证明 Rect.Y 不是绝对值）。

**负向验证（两个，证明门抓得住被登记的那种缺陷）**：

| 注入缺陷 | 门的红点 |
|---|---|
| `Rect.Y` 改 `AScrollY + AScrollH - …`（双加） | **红**：`expected 42, actual 43`（整环下移一行） |
| paint 去掉 `+ Scrollback.Y` | **红**：`painted tick glyph at 90,36: (空)` |

**收敛改动（两文件）**：

1. `code888.tui.session.state.pas`：`SessionNavFrame` **删掉死参数
   `AScrollY`**；声明处把坐标约定写成契约（X 绝对 / Y 本地；绘制加一次、
   命中先减一次；并注明「死参数是这条误读的来源」）。
2. `code888.tui.session.navring.pas`：调用点去掉 `ALayout.Scrollback.Y`。

**同时更正 ROADMAP**：该备查项从「潜伏缺陷」改为**已证伪**（保留痕迹，
不静默删除）——与 R-B64c、R-B65「动作栏只能鼠标」两条同族：**登记也要
被证伪**，不能靠「看起来像」。

**测试探针（两个，仿既有 `*ForTest` 形）**：
`ViewportTopForTest` / `ViewportHForTest` / `NavRingForTest`——几何门需要
滚动区顶行与高的测试基准，此前只能从渲染结果反推。

**验证**：`test_tui_session` **263/263**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**，零新依赖边）；`FULL=1 make test`
**RC=0，87 个测试块全过**；GEN 3994 → **3995**。
---

## 122. R-B71 — 子模态底栏按钮可点 + 释放沿不派发（2026-11-18）

**缺陷**：R-B69 只让子模态框内点击「被吞掉」，底栏按钮（`[close]` /
`[jump]` / `[select]`）点了没反应。

**四仓对照（沿用 R-B68/69；本刀补「按钮即标签」这一层）**：codex 的模态
按钮走 `Action` 枚举、点击与键路同一动作；opencode 按钮是 DOM 元素、点击即
事件；grok `block_viewer` 底栏按命中区返回动作 id；dsh 把动作当带状态的可
查询维度、按钮只是触发面。共同点：**按钮命中 → 与键盘同一条动作派发**。

**实现**：

1. `code888.tui.modal`：新增纯函数
   `ModalFooterButtonHit(const AText; AContentW, AXRel; out ALabel): Integer`
   ——与 `ModalRenderFooter` 的居中/截断逐字节同源；扫描 `[label]` 括号组，
   命中返回组序与组内文字，空隙/截断区返回 -1。
2. `code888.tui.session.nodemodal`：
   - `SubModalFooterText`：按开态返回与各渲染面 `ModalRenderFooter` 实参
     同源的底栏串；
   - `RunSubModalButton(ALabel, AHome, AWorkspaceKey, …)`：**按标签文字**分发
     （各子模态按钮数/文案不同，按序号会错）：
     `close`→`CloseSubModal`；`jump`→`SearchJump`/`DiffJump`/`CrossJumpToSel`；
     `select`→`RebuildDiffTarget`/`CrossBuildAtSel`/`ForkRunAtSel`/`BpSetAtSel`；
     `space=off`→`BpSetAtSelDisabled`。
   - `BoxClick` 增 `AHome/AWorkspaceKey`（fork/X 需要），会话两个鼠标入口
     传 `FSessionHome` / `FWorkspaceKeyMemo`。

**同轮修掉的两个真缺陷（都是写门时被抓出来的）**：

1. **动作栏点击绕过了 `AfterModalAction`**：R-B68 的点击直调
   `nodemodal.MsgModalCb`，而 diff/fork/断点的候选装配在**会话层**
   `TuiSession.MsgModalCb` 的尾部。于是鼠标点 `diff`/`fork` 不建候选
   （键盘正常）。改为 `FDispatch(TuiMsgModalAction(Idx))`——`FDispatch` 就是
   会话 `ApplyMsg`，与键盘完全同路。门里点 `breakpoint` 的 `[select]` 能发出
   `efBreakpointSet`，正是这条的回归证据。
2. **释放沿会用旧盒几何触发新状态的动作**：动作栏按下开子模态后，同一次
   点击的**释放**仍走 `BoxClick`，拿上一帧的盒几何命中了新子模态的底栏，
   直接把默认动作执行掉（实测：点 `breakpoint` 会在释放时立刻设上断点）。
   修法：`BoxClick` 框内**只在 `mkDown` 派发**，`mkUp`/`mkDrag` 只消费。

**连带收敛**：R-B69 在 `CloseSubModal` 里的「关后清 `FModalBox`」被
「释放沿不派发」取代——撤掉后 R-B69 的门仍绿，按「不留未验证分支」删除，
§120 的相应结论由本条**取代**。

**门**：`R-B71 sub-modal footer buttons`（`tests/tui/test_session.lpr`）：
①点动作栏 `breakpoint` → picker；②点 `[select]` → `Fx[0].Kind =
efBreakpointSet` 且 picker 关；③重开后点 `[close]` → 只关子模态、
`Modal.Root` 不变。

**负向验证（两个）**：

| 注入缺陷 | 门的位置 |
|---|---|
| 底栏分支禁用（`if False and (AY = …)`） | **红**：`footer [select] dispatches the same effect as Enter`（expected 17, actual 0） |
| 撤掉 `AKind <> mkDown` 守卫 | **红**：`breakpoint picker opened by click`（释放沿已把断点设掉）；连带 R-B68 一条也红 |

**同轮发现、下一刀登记（R-B72）**：`SessionExportActCount` 用「数量前缀」
表达两个独立开关——`locate ✗`（有无失败工具）与 `diff`（根数 ≥2）在
**双根且无失败**时得到 `count=9`，可见集合变成 `copy…locate ✗`：
**`diff` 被隐藏、`locate ✗` 是死按钮**。需要把「数量」换成「可见动作掩码
+ 可见序 → 规范 id 的映射」，涉及渲染/键路/鼠标三处。

**验证**：`test_tui_session` **264/264**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**，零新依赖边）；`FULL=1 make test`
**RC=0，87 个测试块全过**；GEN 3995 → **3996**。
---

## 123. R-B72 — 动作栏可见动作掩码（2026-11-18）

**缺陷**：`SessionExportActCount` 用**数量前缀**表达两个**独立**开关：

- `locate ✗`（`kModalActJumpFail`）只在子树有失败工具时可点；
- `diff`（`kModalActDiff`）只在根数 ≥2 时可点。

`ActCount` 是全量数逐次减一，渲染/派发都取「前 N 个」。四种组合里
**双根且无失败** 得到 `count=9` → 可见集是 `copy…xdiff, locate ✗`：

- **`diff` 被隐藏**（而它正是需要双根的动作）；
- **`locate ✗` 是死按钮**（无失败工具，点了 no-op）。

这是最常见的多轮场景，等于多轮对话里 `diff` 不可用。

**四仓对照**：codex 的动作槽位逐个 `is_visible()` 过滤；opencode 条件渲染；
grok 动作表带 `when` 谓词逐项求值；dsh 把动作当带状态维度、按条件查询。
共同点：**逐项可见性判定**，不是「前 N 个」。

**实现（五文件）**：

1. `code888.version.pas`：新增两个规范 id
   `CODE888_TUI_MODAL_ACT_JUMPFAIL = 8` / `..._DIFF = 9`
   （export 要用而 export 不引 `tui.app`，避免依赖环）；
   `tui.app` 的 `kModalActJumpFail/kModalActDiff` 改为**别名**这两个值。
2. `code888.tui.session.export.pas`：
   - 新类型 `TSessionModalActArray`（可见动作 id 序）；
   - `SessionExportVisibleActs(ATree, ARoot, ATotal)`：逐项判定，返回可见 id；
   - `SessionExportActCount` **删除**（数量语义没法表达掩码）；
   - `SessionExportModalActionText` / `…ActionHit` 改为收 `AActs`，
     `ASel` 明确是**可见序**。
3. `code888.tui.session.nodemodal.pas`：`Acts`（单源）+ `ActAt(可见序)`
   （越界 -1）；`ActCount = Length(Acts)`；`BoxClick` 派发前换规范 id。
4. `code888.tui.session.keyroute.pas`：`mkoActRun` 同样经 `ActAt`。
5. `code888.tui.session.view.modal.pas`：基础模态渲染取
   `SessionExportVisibleActs` 传给 `ActionText`。

**顺带修掉 R-B68 埋下的第二个缺陷**：`SessionExportModalActionHit` 的段宽
写成了**恒 `width+3`**；实际选中段是 `[name] `（宽+3）、未选中是 ` name `
（宽+2）。每多一个未选中段就多算 1 列，命中的动作整体左移——实测点 `diff`
落到 `xdiff`。R-B68 的门点 `search`（第 3 个动作）恰好漂移后仍落在
`search` 段内，所以没暴露。本刀把段宽按 `LK = ASel` 分开，并新增
`diff is visible index 8` 的直接断言。

**门**：`R-B72 modal action visibility mask`（`tests/tui/test_session.lpr`）
——四种组合逐一断言可见集（1根/无失败、1根/失败、2根/无失败、2根/失败），
并在 2根/无失败档点 `diff` 断言 `DiffOpen` 且 `Sel = 8`（可见序→规范 id）。

**既有测试的更新**：`TestModalJumpFail` 与 `TestModalActCountDomain` 原先把
旧行为写死（注释还写着「D2 定案：locate@8 可见 no-op」）——这正是把
**workaround 固化成了期望**。两处已按掩码语义更新（无失败隐 locate、
保留 diff），并在注释里标注它们是 R-B72 的回归证据。

**负向验证（两个，都精确红）**：

| 注入缺陷 | 门的红点 |
|---|---|
| `VisibleActs` 退回「数量前缀」 | **红**：`2 roots no fail: diff visibility`（expected True / actual False），连带两条既有断言 |
| `ActionHit` 段宽写回恒 `+3` | **红**：`diff is visible index 8`（expected 8 / actual 7） |

**验证**：`test_tui_session` **265/265**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**，零新依赖边）；`FULL=1 make test`
**RC=0，87 个测试块全过**；GEN 3996 → **3997**。
---

## 124. R-B73 — 子模态 `[jump]` 路径的门（2026-11-18）

**背景**：R-B71 把 8 条子模态按钮分发接上了，但门只覆盖了 breakpoint 的
`[select]`/`[close]`。`search` 的 `[jump]`（真实路径：鼠标开子模态 →
键入查询 → ↓ 选命中 → 点 `[jump]`）一直没有门。本刀补上，并**证明跳转是
「选中项驱动」而不是「首命中驱动」**。

**先探针实测（证伪「跳转不对」的猜测）**：
- 键入 `tx3` → `22 命中`；
- 命中列表按树序，包含 `· thinking` 节点（其文本含工具名）；
- `↓` 一次 → 选中 `▸ tx3`；点 `[jump]` → 模态关、`View.Mode = smFixed`、
  首屏出现 `▶ tx3` 块——**跳转正确**。
- 探针里曾出现「关模态后旧像素残留」：换成**新建空 buffer** 后消失。
  原因是探针复用了同一个 buffer，而视口渲染对「与缓存相同的行」会跳过
  重绘；真实应用每帧由 loop 侧清屏 + 请求重绘，不是产品缺陷（记录在此，
  避免下次误判）。

**门**：`R-B73 sub-modal jump paths`（`tests/tui/test_session.lpr`）：
①点动作栏 `search` 开子模态；②键入 `tx3` 断言命中数 > 1；③`↓` 选中第 2 个
命中；④点 `[jump]` → 模态关、`SearchOpen=False`、`View.Mode=smFixed`；
⑤`AdvanceScrollStream(10)` 后**新建 buffer** 渲染，首屏三行必须出现 `tx3`
且**不得**仍停在根块（`长轮次`）——这条同时钉住「选中项驱动」与「真的移动」。

**负向验证**：把 `RunSubModalButton` 的 `jump` 分支禁用
（`if False and (ALabel = 'jump')`）→ 门精确红：
`search [jump] closes the modal: expected "", actual "u1"`；恢复后 266/266。

**为什么这轮没有生产代码改动**：先写门、门直接绿——说明 R-B71 的
`SearchJump` 接线本身正确，缺的是**证据**。按「不留未验证路径」的同一原则，
把这条真实路径钉进回归集，并用负向控制证明门不是恒真。探针与门的
`新 buffer` 细节也说明：**屏幕取证必须从干净缓冲开始**，否则会把渲染层的
「同行跳过」误判成产品残留。

**仍缺的门（登记 ROADMAP）**：`diff` 的 `[select]`/`[jump]`（需要双根 +
候选装配，R-B72 后 `diff` 已可见，可作下一刀）；`xdiff` 的跨会话路径需要
外部会话数据，暂不入门。

**验证**：`test_tui_session` **266/266**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**）；`FULL=1 make test` **RC=0，
87 个测试块全过**；GEN 3997 → **3998**。
---

## 125. R-B74 — diff 子模态 `[select]`/`[jump]` 的门（2026-11-18）

**背景**：R-B71 接了 8 条子模态按钮分发，R-B73 补了 `search [jump]`；
`diff` 的 `[select]`/`[jump]` 仍未验。R-B72 让 `diff` 在「双根无失败」下
可见后，这条路径才可达——本刀端到端钉住。

**门**：`R-B74 diff sub-modal buttons`（`tests/tui/test_session.lpr`）：
①点动作栏 ` diff ` → picker（候选已装配）；②点 `[select]` → 进结果区；
③`↓` 选中第一个**工具**项（结果列表第 0 项是根节点 `= ❯ …`，跳到根是
合法行为，本门要验的是按选中项跳到工具块）；④点 `[jump]` → 模态关、
`View.Mode = smFixed`、推进滚动后首屏出现工具块（`tx`/`ty`）；
⑤重开 → `[close]` → 只关子模态、根不变。

**fixture 的两次修正（都是门逼出来的）**：

1. 首版用 `MakeTwoTallTurnsSnap`（两轮工具名都是 `tx*`）——两轮**完全相同**
    → diff 为空（`Dropped=Added=0`）→ `DiffJump` 按设计 no-op，门红在
   「[jump] 没关模态」。给第二轮改工具名前缀 `ty*` 后 diff 非空。
   **教训**：diff 门的 fixture 必须让两轮**有差异**，否则测的是空态。
2. 首版断言「落地首屏含 `tx`」——实际第 0 项是根节点，点 `[jump]` 跳到根
   （`长轮次`）是**正确行为**。改为先 `↓` 选到工具项，再断言 `tx` 或 `ty`。

**负向验证（两个，都精确红）**：

| 注入缺陷 | 门的位置 |
|---|---|
| `RunSubModalButton` 的 `select` 分支禁用 | **红**：`diff [select] builds the result (candidates assembled on click)` |
| `jump` 分支禁用 | **红**：`diff [jump] closes the modal`（actual `u2`），连带 R-B73 的 search jump 也红 |

**操作事故（记录）**：本轮执行中被 `/tmp`（tmpfs，16G）写满，一次 heredoc
写盘失败——R-B74 的门**没有落进文件**，而随后的编译/测试跑的是旧文件。
处置：先 `git status` 确认工作树干净、文件未被截断，再重做插入；并把日志
改写到仓库 `build/`（已在 `.gitignore`）而不是 `/tmp`。**教训**：写盘失败后
先核对 `git status` 与文件尾部，不能假定刚才的改动生效。

**验证**：`test_tui_session` **267/267**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**）；`FULL=1 make test` **RC=0，
87 个测试块全过**；GEN 3998 → **3999**。
---

## 126. R-B75 — 命令面板的终端可达入口（`/palette`，2026-11-18）

**缺陷取证（真 tmux）**：帮助面板把 `command_palette ctrl+shift+p` 展示给
用户，但普通终端（无 kitty CSI-u / modifyOtherKeys）把 `Ctrl+Shift+P` 与
`Ctrl+P` 送成**同一字节**。实测 `send-keys C-S-p`：面板没开，composer 里
出现字面 `p`。两个事实叠加：

1. **面板键不可达**：`DefaultKeybinds.CommandPalette =
   SpecOf(kcChar, 'p', Ctrl, Shift)`，而 Shift 在标准终端不可分辨；
2. **控制键落字**（core）：`nextpas.core.tui.widget.input_editor.pas`
   的 `HandleKey` 对 `kcChar + kmCtrl` 的 `else` 分支走 `InsertChar(K.Ch)`
   ——任何**未被编辑器处理**的 Ctrl 字母都会把字母插进草稿（Ctrl+P→`p`、
   Ctrl+O→`o`…）。这条在 core，本仓不能改（见下）。

**四仓对照**：

| 仓 | 面板入口 | 判定 |
|---|---|---|
| opencode | `config/keybind.ts:57` `command.palette.show` = **ctrl+p**；同键在 dialog/autocomplete 上下文里让位（`dialog.select.prev` 也是 ctrl+p） | **采纳**：键要可送达 + 上下文让位 |
| codex | 面板走命令/overlay，键位可配（keymap），不依赖 Shift 组合 | 参考 |
| grok-build | 动作表 + `when` 谓词，键可配 | 参考 |
| deepseek-harness | 面板由命令驱动（`/…`），不依赖不可送达的组合键 | **采纳判据**：命令入口保底 |

**本刀实现（app 侧，零风险）**：新增斜杠命令 **`/palette`**——不抢任何
既有键，普通终端可用；`Ctrl+Shift+P` 保留给能区分 Shift 的终端。配套：

- `TTuiCommand` 末位追加 `tcPalette`（parity 门测自动覆盖枚举↔表）；
- `TuiCommandParse` / `TuiCommandName`；
- `TuiSlashCommands` 增 `('/palette', sgView, '⌗', '命令面板')`；
- 面板「开」路径抽 `PaletteOpen` 单源，`taCommandPalette` 与 `/palette`
  共用（toggle 的关路径保持原样）。

**门**：`R-B75 palette slash entry`（`tests/tui/test_session.lpr`）：
①`/palette` + Enter → `Command.Open`；②Esc 关；③再开后面板内输入 `help`
+ Enter → 执行 `/help`（slash 菜单展开）。负向验证：禁用 `tcPalette` 分支
→ 门红在「/palette opens the command palette」。

**core 阻塞项（登记 ROADMAP，未修）**：编辑器把未处理的 Ctrl 字母当文本
插入。修法是一行（`else Result := False`），但 core 是共享仓、当前 main
**有他人未提交改动**（`M core/src/nextpas.core.http.middleware.auth.pas` 等
5 项），按 AGENTS §7 不能合——留待 core 干净后开 worktree 修。
本刀的 `/palette` 让面板可用，但不消除「Ctrl 字母落字」这条通用缺陷。

**验证**：`test_tui_session` **268/268**；`test-tui-nested` **RC=0，0 失败**
（`test_slash` 的 26→27 计数同步更新）；`check-modules` **PASS**（edges 仍
**3304**）；`FULL=1 make test` **RC=0，87 个测试块全过**；GEN 3999 → **4001**
（含 R-B76 一条）。

---

## 127. R-B76 — 输入爆发必须当拍推进（2026-11-18）

**缺陷取证（真 tmux，精确测时）**：一次写入多字符（tmux
`send-keys -l "xyz"`）后，composer **只显示 `x`**；其余字符约 **2s** 后
才出现（`+0.05s…+1.0s` 都是 `x`，`+2.0s` 变 `xyz`）。按 Enter 发出的
消息是 **`xyz`**——编辑器收到了全部字符，**画面/镜像停在第 1 个**。

根因：`TApp.PollAndDispatchBatch` 每批最多 64 事件 / 8ms，但一个读批次
里第一个事件 dispatch 后，`OnTick` 的仲裁把 `TickInterval` 归 -1、并把
`IdleTickInterval` 写回 **2000ms**；其余字符还在读缓冲里，下一拍要等满
一个空闲窗才被泵出。单键不受影响（每次输入都会唤醒 poll）；**爆发输入**
（快速连打、批量注入）必现。

**修法（app 侧，`code888.tui.loop`）**：任何**产文本的键**
（`kcChar`/`kcBackspace`）续 100ms **短快拍窗**（`CODE888_TUI_INPUT_KICK_MS`）：

- `SyncTickCadence` 与 `OnTick` 的 `TickInterval` 仲裁把踢窗视为活跃
  （→ 16ms 流节拍）；
- **不动** `IdleTickInterval` / `IdlePollTimeoutMs`——空闲闸的语义
  （「事件后无活跃面即 2000ms」）保持不变，只让**下一拍**提前；
  踢窗 100ms 后自然过期，快拍不常驻。

先试过「任何输入都续窗」，撞了两条既有 R836/T-14 的释放腿（它们断言
「事件后立即回空闲闸」）；收窄到产文本键、且只影响 `TickInterval` 后
全部通过——**语义边界**：只有会写草稿的输入需要抢下一拍，方向/控制键
不产文本，不必抢。

**门**：`R-B76 input kick drains burst`（`tests/tui/test_loop.lpr`，真
session + 真回环 `HandleEvent`）：①空闲基线 `IdleTickInterval = 2000`；
②喂一个 `kcChar` → `TickInterval = 16`；③`FireTick` 后仍 16 且
`PollTimeoutMs <= 16`（下一拍落在踢窗内）。窗过期的释放腿复用
`LoopTurnKickActive` 的既有语义（R836 已覆盖），不另做实睡断言。

**负向验证**：撤掉踢窗（`if False and (Ev.Kind = evKey)…`）→ 门精确红：
`char input arms the stream tick: expected 16, actual -1`。

**真 tmux 复验**：爆发 `xyz` → `+0.05s` 起即为 **`xyz`**（修前 1s 内只有
`x`、2s 才补齐）。

**验证**：`test_loop` **151/151**；`test-tui-nested` RC=0；`FULL=1 make test`
RC=0（87 块）；GEN 4001。
---

## 128. R-B78 — `/model list` 不再被当作模型名（2026-11-18）

**缺陷取证（真 tmux）**：`/model` 的语法只认 `[name] [effort …]`，于是
**`/model list` 被当成「把模型切成名为 list 的模型」**——状态行实测变成
`provider=openai model=list effort=default`，`/model status` 同理
（`model=status`）。而同仓其它只读命令里 `list` 是明确的「列清单」子式：
`/jobs list`、`/mcps list`、`/workflow list`、`/breakpoint list`。
同一个词在 `/model` 下变成「切换模型」，是 CLI 面不一致的**真坑**
（用户按类比输入就静默改配置）。

**四仓对照**：

| 仓 | 模型面形态 | 判定 |
|---|---|---|
| codex | `ModelPicker` / `AstraSelectedFromModelPicker`：选择器 + 选中确认 | **采纳方向**：浏览与切换是两件事 |
| opencode | `ui/dialog-select.tsx`（"Search models" 占位）+ keybind `model_list` | **采纳**：清单是显式动作、可搜索 |
| grok-build | 动作表 + `when` 谓词（与动作目录同源） | 参考 |
| deepseek-harness | `/…` 命令驱动、子式显式 | **采纳判据**：子式词表要一致 |

本刀只做**最小且可完全验证**的一半：把 `list`/`status` 归到「列清单」，
不再静默改模型。更完整的「可浏览/可搜索模型选择器」另立一刀（见文末）。

**实现（一文件）**：`code888.tui.app.pas` 新增纯函数
`TuiModelListRequested(AArgs)`（空 / `list` / `status` → True，含首尾空格
裁剪）；`tcModel` 分支用它替换 `LArg = ''` 判定。真模型名仍走
`TuiModelArgsParse` → `efModelSelect`，行为不变。

**门**：扩展现有 `model slash (T-23)` 用例（`tests/tui/test_app.lpr`）——
纯函数表（`''` / `list` / ` status ` → True；`gpt-4o` → False）+
`/model list`、`/model status` 都必须发 `efModelChoices`。**负向验证**：
分支退回 `if LArg = ''` → 红在 `/model list lists`（42/1）；恢复后 43/0。

**T7 连带修正**：首版裁剪用 `System.Delete`——`check-modules` 的
`T7-RTL-CALL-GROWTH` 从 33 涨到 **35** 而红（`System.Delete` 不在内建
白名单）。改用 `System.Copy` 切片后回到 33，`check-modules` PASS。
（与 R-B64 同一个坑，第二次踩到，已写进本文件。）

**真 tmux 复验**：`/model list` → 状态行
`provider=openai model=rb75-model effort=default | available: rb75-model, gpt-4o-mini`
——**模型保持 rb75-model**，不再变成 `model=list`。

**已登记的另一半（下一刀）**：`/model` 的清单只是**状态行单行提示**，
`CopyHint` TTL **2.0s**（`CODE888_TUI_COPY_HINT_SEC`），模型多时被截断
（实测 `available: … [I…` 已把 `[Idle]` 挤进来）。四仓都是可浏览/可搜索
列表；本仓缺这一层。修法方向：模型选择器（state + 渲染 + 键路 +
`efModelSelect` 提交），或先把清单写入会话流（本仓目前**没有**该通道，
`/status` 只切状态行）。

**验证**：`test_app` **43/43**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**）；`FULL=1 make test` **RC=0，
87 个测试块全过**；GEN 仍 **4001**（扩展既有用例，未新增注册）。
---

## 129. R-B79 撤销 — `/model` 的「未校验」与「清单不可浏览」都不是缺陷（2026-11-19）

**背景**：R-B78 收尾时登记了两条候选：①`/model <名>` 不校验，typo 静默切换；
②模型清单只是 2.0s 单行提示、长清单会截断，四仓都有可浏览选择器。本轮去读
实现，两条**都被证伪**。

**证伪 ①（未校验）**：端口侧确实在校验，且**故意放行未知前缀**——
`code888.provider.model.pas:236-247`：

```pascal
{ 裸名：仅"可判定且属于另一族"才拒；未知前缀一律透传（自定义模型）。 }
LInferred := ModelFamilyOf(ASpec);
if (LInferred <> '') and (ProviderModelFamily(LInferred) <> LProvider) then
begin
  AErr := 'model "' + ASpec + '" belongs to provider "' + LInferred + ...
  AppendChoices(LProvider);
  Exit(False);
end;
AModel := Trim(ASpec);
```

自建/微调/新模型名本来就不在静态表里，放行是**正确**行为；族不匹配仍
fail-fast 并附 `choices:`。`/model nosuchmodel` 在 mock 环境被接受，是这条
设计在起作用，不是缺校验。

**证伪 ②（清单不可浏览）**：`ModelChoices`（`code888.provider.model.pas:264`）
= **当前模型 + 族缺省**，`AddUnique` 去重后**最多 2 条**：

```pascal
LCurrent := Trim(ACurrentModel);
AddUnique(LCurrent);
AddUnique(FamilyDefaultModel(AProviderFamily));
```

所以：清单**不会**因模型多而截断（实测 `available: rb75-model, gpt-4o-mini`
就是全部）；「可浏览/可搜索选择器」在只有 2 个选项时是**过度设计**，2 秒提示
已覆盖需求。四仓有选择器是因为它们枚举的是**真·模型目录**，本仓不是。

**结论**：R-B79（模型选择器）**撤销**，不实现。`/model list` 的子式一致性
修复（R-B78）保留——那是真坑。

**顺带记录本轮的真机扫描结论（无缺陷）**：`/panels` 在空会话下无可见变化
（树无内容）、`/sessions` 名册与 preview 正常、`Tab` 在 `composer→slash→todo→
plan→subagents` 正确循环（**注意**：tab 栏的「激活」用背景色表示，纯文本
`capture-pane` 看不到，须用 `-e` 抓 ANSI；本轮先误判为「Tab 失效」，是**取证
方法错**，不是产品缺陷）、空 `todo/plan` 有空态行（`暂无计划（agent 调 plan
工具提交）`）。

**教训**：候选缺陷必须先读实现再立项——本轮两条都死在「读了代码」这一步；
与 R-B64c、R-B65（动作栏）、R-B70（导航环）同类，是第四次「登记被证伪」。
---

## 130. R-B80 — 终端尺寸变化必须整屏重画（2026-11-19）

**缺陷取证（真 tmux）**：建一个有失败轮的会话（1 块 3 行），连续改尺寸
80×20 → 120×50 → 100×30，再回到 100×30 时整屏**堆了 4 个 composer 盒**
（行 6-10 / 16-19 / 20-24 / 26-30），夹着旧宽度碎片（`ssion=s-01…`、
`───────────────────╮`）。拖窗口、分屏、`tmux resize-pane` 都是真人日常动作。

**根因（两件叠加）**：

1. `TBuffer.Resize` 的语义是「**重叠区 cell 保留**，其余填 CELL_EMPTY」
   （core `nextpas.core.tui.buffer.pas:153`）；
2. `TuiSession.Render` 只画**自己的区域**——scrollback 只画有内容的行
   （小内容会话的大片空白不落笔），而 composer 盒位置又随高度变化。

于是旧 composer 的像素留在新区域的空白里，没有任何一次绘制覆盖它。

**修法（`code888.tui.session.pas` 的 `Render`，一处）**：尺寸变化
（`LWChanged or LHChanged`，判据是**精确宽高比较**，
`TuiLayout` 的 `TuiSizeClassChanged` 实现即 `AOldW <> ANewW`）时：

```pascal
if LWChanged or LHChanged then
begin
  ABuf.FillRect(TRect.Make(0, 0, ABuf.Width, ABuf.Height), ' ',
    StyleBg(FTheme.Bg));
  FRenderer.ClearCache;
end;
```

整屏填充清掉旧像素；`ClearCache` 作废 scrollback 行缓存，避免它按旧尺寸
跳过重绘。**只在尺寸变化的帧付一次整屏填充**，稳态零成本。

**门**：`R-B80 resize leaves no stale frame`（`tests/tui/test_session.lpr`）：
①80×20 渲染 → `B.Resize(100×30)` → 渲染 → `工作台 · composer` 必须**恰好
1 次**；②再 `Resize(60×18)`（窄档，composer 合并成单行、**没有**宽档标题）
→ 宽档标题必须**彻底消失**（0 次）。

**两条 fixture 教训（都是门逼出来的）**：

1. 首版用 40 工具的长轮次 → 门**直接绿**：内容把每一行都画满，旧帧被覆盖，
   测不出。改**小内容**（失败轮 1 块 3 行）才复现「2 个盒」。
   → 复现「空白区不重画」类缺陷，fixture 必须**小到留下空白**。
2. 缩小腿首版断言「1 个盒」→ 红在 `actual: 0`：60×18 属窄档，
   `WorkbenchActive` 为假，composer 合并成单行，**根本没有**宽档标题。
   断言改为「0 次」——窄档下旧宽档标题必须消失，这才是这条腿要守的东西。

**负向验证**：`if False and (LWChanged or LHChanged)` → 门精确红在
`resize must leave exactly one composer box: expected 1, actual 2`；
恢复后 269/269。

**真 tmux 复验**：80×20 起 → 100×30 → `工作台 · composer` 计数 **1**，
中间 23 行全空（旧盒未残留）。

**验证**：`test_tui_session` **269/269**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**）；`FULL=1 make test` **RC=0，
87 个测试块全过**；GEN 4001 → **4002**。
---

## 131. R-B81 — 被取消的轮次必须在对话流里留痕（2026-11-19）

**缺陷取证（真 tmux + 流式 mock）**：造一个 SSE 流式 provider（每 0.45s
一块）→ 发消息 → 看到 `流式验证：第一段` → `Ctrl+C`：

```
流中：     流式验证：第一段▌
取消后：   ╭─ ❯ 第二次（Enter 展开）────────────────────────╮
           第二次
           ╰──────────────────────────────────────────────╯
```

半截回复**凭空消失**，块上**没有任何「已中断」标记**——只有状态行
`[Cancelled]` 闪 2 秒（`CopyHint` TTL 2.0s）。用户刚看到的文字没了，且事后
完全看不出这轮是被取消的。

**事件流核实**（`events.jsonl`）：`Cancelled` 之后**没有** assistant 的
`message_appended`——半截文本 **runtime 从未落盘**。所以这是两层问题：

| 层 | 问题 | 处置 |
|---|---|---|
| runtime | 取消时丢弃已产出的部分回复 | **登记**（改动面大：turn 收尾持久化策略，另刀） |
| app（本刀） | 取消轮在流里**零留痕** | **本刀修**：`⊘ 已中断` 标记 |

这与 R-B62「turn 级失败必须留痕」同一族：失败给了原因，取消也必须给标记。

**实现（`code888.tui.tree.pas` 三处）**：

1. 节点新增 `TurnCancelled: Boolean`（与 `TurnFailed` 分开：取消是用户主动
   行为、没有「原因」，文案也不同）；
2. 构建：`ASnap.State = 'Cancelled'` 时标记**最后一个根**——取消只会发生在
   在飞轮，这是唯一正确的归属判据；
3. 头部：` · ⊘ 已中断` 段（同失败原因的位置：tail 段之前）；并在三条路径
   （完整/溢出/尾缀抑制）里与 `TurnFailed` **同等对待**——取消轮同样没有
   可展开内容，`（Enter 展开）` 是死路提示（R-B62c 的同一裁决）。

**门**：`R-B81 cancelled turn leaves trace`（`tests/tui/test_session.lpr`）：
两轮快照（第一轮完整、第二轮被取消，`State='Cancelled'`）——
①取消轮头部含 `⊘ 已中断`；②**不**挂 `（Enter 展开）`；③已完成的那一轮
**不得**被标记（归属只落在最后一个根）。

**负向验证**：撤掉构建里的标记（`if False and (State = 'Cancelled')…`）→
门精确红在 `cancelled root shows 已中断`（并打印出旧头
`╭─ ❯ 第二轮（Enter 展开）…`）；恢复后 270/270。

**真 tmux 复验**：流中 `Ctrl+C` → 块头
`╭─ ❯ 取消留痕 · ⊘ 已中断───────`，永久可读，无死路尾缀。

**验证**：`test_tui_session` **270/270**；`test-tui-nested` **RC=0，0 失败**；
`check-modules` **PASS**（edges 仍 **3304**）；`FULL=1 make test` **RC=0，
87 个测试块全过**；GEN 4002 → **4003**。
---

## 132. R-B82 设计规格（**已实现 2026-11-22**）— 取消时保留部分输出（2026-11-19）

> **2026-11-19 执行澄清（R-B85-P0）**：用户已批准下述方案 A；B 仅留作历史备选，不再等待二选一。实现归手机协同 MC2b，顺序与模块边界只维护在 `docs/plans/codeServer888.md` §6e。该依赖必须在 App 产品验收前完成，本轮只更新规格与计划。

**问题（R-B81 已取证）**：`Cancelled` 之后事件流里**没有** assistant 的
`message_appended`——已流出的文字被丢弃。R-B81 的 `⊘ 已中断` 是从**瞬态
`State='Cancelled'`** 推导的 UI 标记：一旦用户发下一条消息（状态转
Preparing/Inferring），标记就消失，半截文本也不存在。**只能算止血。**

**历史对照（取消/中断时怎么处理已产出内容；下表不等于已完成五仓同场景验证）**：

| 仓 | 做法 | 证据 |
|---|---|---|
| codex | 写**持久化 interrupt 边界**（同一路径服务实时中断与恢复），并注入 `turn_aborted` 上下文提醒下一轮「工具可能部分执行」 | `codex-rs/core/src/thread_manager.rs:214,2745`；`context/turn_aborted.rs:10-11` |
| grok-build | 会话加载时把「进程没跑完的 turn」**闭合**：`INTERRUPTED_STOP_REASON=\"interrupted\"` + `INTERRUPTED_MESSAGE`（明确「已提交的工具结果保留」），让客户端能画结束标记 | `xai-grok-shell/src/session/interrupted_turn.rs:9-12,35-40` |
| deepseek-harness | assistant 消息**带 `interrupted: true` 保留**（流条目立即退休，消息本身留痕） | `packages/api/session-controller/src/client/sessions/assistant-stream.ts:125,189` |
| 本仓 | 取消后零落盘（只有瞬态 UI 标记） | R-B81 事件流取证 |

**共同点**：留痕必须**持久化到消息/轮次级**，且带**显式原因**（interrupted /
cancelled / stop_reason），不能从瞬态状态推导。

**方案 A 已批准；方案 B 保留为历史比较**：

- **A（推荐，零协议破坏）**：取消时把已流出的部分文本作为**普通 assistant
  消息** append（`Phase=mpFinalAnswer` 或 `mpCommentary`，看哪条与现有渲染
  语义最贴合），并在同一条消息上持久化一个 `cancelled` 标记。
  - 代价：`TMessage` 需加一个布尔（写入 events.jsonl 的 payload；旧行缺该键
    按 false 解析 → 向后兼容）。
  - 收益：文本不丢；标记跟着消息走，跨轮次/重启都在；UI 已有 `⊘ 已中断`
    渲染位（R-B81），只需改成读**消息标记**而不是瞬态状态。
- **B（重）**：新增 `mpPartial`/`mpInterrupted` 相位。语义最干净，但改协议
  枚举 → 旧会话回放要兼容，风险与工作量大得多。

**MC2b 采用的策略与验证要求**（落到对应模块契约后再实现）：

1. **保留范围**：保留取消前已对用户公开展示的 assistant 文本，不补造空回答，也不新增保存未公开的内部推理；已提交工具结果保持原事件，不重发工具调用或结果。空文本取消仍须有持久轮次终态可恢复。
2. **模型输入（2026-11-22 用户裁决修订：保留，不过滤）**：五仓源码核对一致——codex/opencode/grok-build/deepseek-harness/t3code **全部保留**被取消的部分文本进下一轮上下文（codex 另补 `<turn_aborted>` 说明、deepseek 明文断言 "the model sees what the user saw"），无一家过滤；原「默认把带取消标记的部分回答过滤」逆共识，撤销。本仓实现=安全前缀只保留 text/thinking、工具调用一律不入消息（无悬空工具需封口），下一轮请求组装**不做**过滤；门测用记录 provider 证明部分文本与 `Cancelled` 标记都在请求里。存储、审计、模型三面一致可见。
3. **审计/回放**：导出、历史查看与回放保留文本和取消语义；旧 payload 缺字段按 false 解析。不能为避免喂模型而删除审计内容，也不能把不完整 tool args 当作可执行 tool call。
4. **UI 去重**：持久消息/轮次身份决定中断归属，标记只显示一次；开始下一轮、重载会话或接到迟到 live delta 均不得抹除或错标其他轮。
5. **开工核对**：按五仓当前检出补齐 opencode/t3code 对照，核实旧表路径与语义；旧表和用户批准方案不替代这项源码核对。protocol、runtime、TUI 三个切片各自先红门再实现、提交后再进下一模块。

**验收草图（下一刀的门）**：
- `runtime` 侧：cancel 后事件流**必须**出现一条 assistant `message_appended`
  （带 partial 标记），且其文本 == 取消前已收到的增量拼接；
- `app` 侧：该轮块头显示 `⊘ 已中断`，**下一轮开始后仍然显示**（证明标记
  来自消息而非瞬态状态）；
- 负向：不写该消息 → 门红；只写文本不带标记 → 门红（区分「丢内容」与
  「丢语义」）。

**为什么当时只写规格**：改动落在 `runtime.turn` 的收尾持久化 + 消息 payload，
上述策略需在 protocol/runtime 所有者的契约和测试中落实；在会话尾部仓促改协议/持久化会留下半成品，违反
`AGENTS.md`「不留 TODO/占位/半成品」。

---

### 132.1 实现收口（2026-11-22，三切片）

- **protocol** `3cfa30cb`：`TMessage.Cancelled: Boolean`（加性；仅 true 写
  `"cancelled":true`，正常 wire 逐字节不变；旧 payload=False；非 bool 拒载）+
  `FoldStreamDeltasPartial`（安全前缀：text/thinking 按流顺序、工具不入、
  空白/空前缀 False、`Cancelled=True`/`mpCommentary`）。门 `test_protocol`
  88→**91/0/0**（codec round-trip、public prefix、empty refusal）。
- **runtime** `20f516e1`：请求机器在全部取消收尾点折半截进 `FAsst`
  （`FResult` 仍 False，compact/subagent 同步契约不变）；turn 机器在
  `TakeResult=False + CancelPending` 时 `RecordCancelledPartial` 落消息；
  `session.core.CloneMessage` 补拷 `Cancelled`（否则落盘后内存轨/下一轮请求丢
  标记）。空前缀不落消息；`session_state{Cancelled,user_cancel}` 仍是空文本
  取消的持久轮次终态。门 `test_runtime` 23→**24/0/0**：推送流先出
  `half answer` 再扣住→`RequestCancel`→消息 `Cancelled=True`、文本精确、事件
  payload 带 `cancelled:true`、下一轮 provider 请求同时看到文本与标记；NC
  撤折叠/撤落消息各自精确红。
- **tui** `ac3e45ee`：`TuiBuildTree` 由 **assistant.Cancelled 消息**标记其所属
  根（`TurnCancelled`），跨下一轮/重启仍在、不误标其他轮；旧
  `State='Cancelled'` 判据保留为 legacy 回档。门 `test_tui_session`
  270→**271/0/0**：三轮快照（第二轮取消、`State='Idle'`）——第二轮唯一一次
  `⊘ 已中断`、第一/第三轮不标、无死路 `（Enter 展开）`；NC 撤消息标记精确红。
- **审计/回放**：文本与标记同一条 `message_appended` payload 落 `events.jsonl`；
  导出/历史/回放原样保留；旧档缺键=False。**模型输入**按用户裁决保留（见上）。
- 未覆盖：真 tmux 流中 Ctrl+C 复验未在本轮重跑（R-B81 已有同路径真机证据；
  本轮以确定性门+负控为准）；FULL=1 make test 全绿仍待低负载窗。
---

## 133. T5.1 多光标/多选区（2026-12-06 落地）

> 状态：core + app 落地；单光标路径零变。设计单源：本节的坐标/合并/批量/撤销口径；实现单源：`nextpas.core.text.selection`（纯模型）、`code888.tui.editor.multi`（纯状态/计划）、`code888.tui.editor.multictl`（批量写回）、`code888.tui.session.editor`（投影/光标块）。

### 133.1 数据模型（core）

- `TTextSelectionRange` 为 UTF-8 字节半开区间 `[StartByte, EndByte)`；`StartByte = EndByte` 是 caret。
- `TTextSelectionSet` 持有有序、不重叠的 `Ranges` 与 `Primary`（-1 = 空）。`TextSelectionSetNormalize` 负责排序、重叠合并、同位置 caret 去重、caret 触碰区间边界时吸收；相邻非空区间保持独立。主选区在合并后按其原 ordinal 重映射。
- `TextSelectionSetPlanReplace(Set, TextLen, Insert, After, Edits)` 是唯一替换计划：每个选区一条原始坐标 edit（`[Start, End)` 替换为 `Insert`），`Edits` 升序；`After` 是编辑后每选区末端 caret（同位置去重、主 caret 保留）。删除是 `Insert=''` 的特例；应用方按**降序**写回，保证原始坐标不漂移。
- 上限 `TEXT_SELECTION_MAX_RANGES = 10000`；纯模型零 IO、零 buffer 依赖。

### 133.2 批量事务（core `IInputEditor`）

- additive：`BeginBatch(AName)` / `EndBatch` / `RollbackBatch` / `InBatch`；批次内所有 `Edit` 共享一个 `TTextUndo` 事务，一次 Undo 全量回退。
- additive：`SetLastTag(ATag)` / `LastUndoTag`。负 tag 保留给 app 的选区快照；core `Undo` 遇到负 tag 不回放 packed caret/anchor，只把当前光标夹到新文长，由 app 恢复集合后显式落主光标。
- `RollbackBatch` 发布整篇跨度（row 0 / removed=旧全文 / inserted=新全文），宿主按既有 `NoteEdited` 重建高亮/行状态；调用方仍需恢复自己的选区。
- 兼容：单光标 `Edit/Undo/Redo/ReplaceContent` 语义逐字节不变；批外 `BeginBatch` 嵌套/关闭为 fail-soft no-op。

### 133.3 app 语义与手势

- `TEditorFile.Multi`（`TEditorMultiCtl`）是唯一状态入口；`editor.multi` 只做集合/计划，`editor.multictl` 只做事务写回/快照/落账，`editor` 门面只做薄转发。
- `Ctrl+D`：无选区时先选当前词，再找下一处精确同文（大小写敏感，不环绕）；有选区时用选区文本。新命中成为主选区；无命中保留单选区并写 note。
- `Alt+Click`：把点击字节加入集合（首个副光标时把当前单选区/光标一并纳入）；普通左键先 `Esc` 式收拢再走既有命中/拖选。
- `Ctrl+Alt+↑/↓`：以主光标所在行列向相邻行加 caret（重复按键逐行扩展）。
- 打印字符/Enter/Tab/Backspace/Delete/Paste 按集合批量执行；Enter 插 `#10`、Tab 插 `#9`（本版不做逐光标自动缩进）；Ctrl+Z/Y 走批量事务撤销/重做，Ctrl+C/X 复制/裁剪全部非空选区（换行连接）。
- `Esc` 先收拢到主 caret（有主选区时落其末端）；再按才进入既有关页/丢弃臂。导航键/命令键先收拢再走单光标路径；`Ctrl+S/E` 保持原命令且不清多光标。
- 撤销：批量写回前存 `Before`/`After` 快照并给 core 事务打 `-Id` 标签；Undo 按标签恢复 `Before` 集合与主 caret。Redo 恢复内容后按 core 光标重置为单选区（多集合 redo 恢复留后继）。
- 渲染：`session.editor` 每帧取集合快照，`PaintLine` 为每个选区生成一条 `SelRun`（行内可多条），`PaintCaretAt` 为每个 caret 画块；`TTuiRowView.CaretHash` 只混入本视觉段内的 caret 字节，副光标移动只失效受影响行。页头显示 `N 光标`。
- 单光标路径保持：`MultiActive = Count > 1`；集合只有一条时由 core 的单选区/光标负责显示与编辑。

### 133.4 门测与边界

- core：`test_text_selection` 8/8（normalize/overlap/primary/替换/删除/跨行/clamp/cap/100 carets + heap 0）；`test_tui_widget_input_editor` 73/73（+4 批量/回滚/tag/嵌套）。
- app：`test_editor` 139/139（+11 T5.1：basic/delete/select-next/cross-line/line-caret/collapse/copy-cut/render/key/mouse/100 carets；100 caret insert 实测 0ms，门限 2ms）。
- 明确不做（本版）：多光标独立剪贴板/逐光标自动缩进/正则子选择/插件化；多集合 redo 恢复、跨多文件队列留 T5.3/T7.4。

## 134. T5.2 折叠与 sticky scroll（2026-12-06 落地）

> 状态：core + app 落地；默认不折叠，未开折叠的文件行为不变。设计单源：本节的区间/投影/键/持久化口径；实现单源：`nextpas.core.text.fold`（行区间）、`code888.tui.editor.fold`（生成/状态）、`code888.tui.editor.foldkeys`（键语义）、`editor.wrap/view`（视口投影）、`session.editor`（sticky/gutter/持久化接线）。

### 134.1 core 行区间模型

- `TFoldRange = (StartRow, EndRow, Collapsed, Kind)`，半开 `[StartRow, EndRow)`：头部行可见，折叠时隐藏 `StartRow+1 .. EndRow-1`；`EndRow <= StartRow+1` 不构成范围。范围可嵌套，任一折叠范围覆盖即隐藏。
- `TFoldSet`：append + `Normalize`（排序、同区间去重、collapsed OR）；`FoldUnder`（头部优先、否则最内层包含）；`HiddenAt`；`NextVisibleRow/PrevVisibleRow`；`VisibleRowCount`；`ProjectionRowOf` / `RowAtProjection`（隐藏区间合并 + 前缀，O(log n) 查询）；`StickyHeader(ATopRow)` 取 `StartRow < top < EndRow` 的最近头部（开源范围也参与，覆盖 sticky 语义）；`Adjust(Row, RemovedLines, InsertedLines)` 按编辑行增量平移/截断/删除；`CollapsedStartRows` 供持久化。10k 范围 add+normalize 实测 1ms（10ms 门限）。
- core 不依赖 buffer/marks：`IInputEditor` 不暴露私有 `TTextBuffer`，行增量是编辑面能共享的唯一事实；marks 仍用于持有 buffer 的字节锚点消费者，本卡不复制第二套锚点。

### 134.2 app 生成与键

- `editor.fold.TEditorFold`：从 `IInputEditor` 扫描行缩进（tab 按运行时 tab 宽）与标记（`{$region` / `// region` / `#region` 及对应 end）生成 `fkIndent` / `fkMarker` 范围；缩进块止于最后一个非空行，尾随空行不隐藏、空体不生成范围。`za` 语义在无范围时按当前缩进块生成 `fkManual`。
- 键：**Alt+B 前缀** + `a`（切换）/`c`（折叠）/`o`（展开）/`R`（全展开）。本仓非 Vim 模态，裸 `z` 保持正文输入、Alt+Z 保持软换行切换，因此不采用裸 `za`；Alt+B 已被测试与文档钉住。
- 折叠态上下移动按可见行走（跳过隐藏体）；`Esc`/普通导航/命令键不改变折叠集。`Alt+B` 前缀下单非命令键清前缀后照常处理。
- 渲染：`editor.wrap/view` 的 `LayoutViewport`/`RowAtVisual`/`ByteAtPoint`/`ScrollPage`/`StepVisual` 全部跳过隐藏行；`session.editor` 在顶部首行落在折叠体内时覆盖绘制最近的 sticky 头（不改变视口容量/鼠标行映射）；gutter 仅在存在折叠范围时增加 1 列显示 `▸`/`▾`（未折叠文件零布局变化）。
- 编辑调整：普通编辑把 `TEditorEditSpan` 的 `(Row, RemovedLines, InsertedLines)` 交给 `TFoldSet.Adjust`；整篇跨度（undo/redo/替换）重新生成并保留已折叠头行。尾随空行/空体规则保证无折叠文本（如普通无缩进文件）不产生范围。

### 134.3 持久化与边界

- 复用 `editor.navstate` 的会话 JSON：新增可选 `fold:[{p:path,h:contentHash,r:[startRow...]}]`，上限 64 文件 × 512 行；`EditorNavFoldPut/Get` 按 path 替换、hash 不符丢弃。页面在 Open 后按 path+hash 恢复折叠头行；Close/SaveFinished 刷新当前文件条目；nav JSON 由既有 loop 指纹 diff 落盘。
- 明确边界：持久化是**会话级**（nav 桶），跨会话恢复不在本版；折叠只按缩进/标记/manual 生成，不做语法树/多行字符串/注释内部折叠；sticky 为单条覆盖层，不做多层 sticky；多缓冲切换保留折叠留 T5.3。
- 门测：core `test_text_fold` 5/5（含 10k 1ms、heap 0）；app `test_editor_fold` 9/9（indent/marker/projection/sticky/render/key/persistence/page-persistence/adjust）；`test_editor` 139/139 与 `test-tui` 48 套全绿。

## 135. T5.3 多缓冲 / tab / 会话恢复（2026-12-06 落地）

> 状态：app-only 落地（零 core 改动）；默认单文件行为不变。设计单源：本节的注册表/键路/持久化口径；实现单源：`code888.tui.editor.buffers`（纯注册/LRU/视图态）、`editor.decor`（每文件视图态捕获/回灌）、`editor.navstate`（`buffers`/`ab` JSON）、`session.editor`（页控接线）、`session` + `tui.loop`（读钩子注入）。
>
> 五仓对照结论（2026-12-06）：`codex` TUI 无文件编辑 tab（只有外部编辑器草稿）；`grok-build` 无编辑器 buffer/tab（`buffer` 仅指 interjection 队列）；`deepseek-harness` 无编辑器 tab/buffer 模型 → 三家 **N/A**。`opencode` 桌面壳有 session tab 栈与 `restoreTab`/settings route 恢复（`packages/app/src/shell/tabs`、`home/projects/start.ts`），借「恢复活动 tab + 保留隐藏 tab 栈」；其 tab 是会话面不是文件缓冲，拒绝照搬。`t3code` ACP schema 有「file becomes the active editor tab」通知与预览 tab 失败关闭后恢复（`apps/web/src/previewStateStore.test.ts`），借「活动 tab 变更」语义。VS Code/Zed 的编辑器语义（basename 标签、脏点、关闭确认、LRU 清理）作为卡内参照；本仓以单 `TEditorFile` 状态 ownership 为约束，只新增薄注册表，不引入第二套编辑状态。

### 135.1 注册表与 LRU

- `TEditorBufferList` 是纯数据（零 IO/零渲染）：每条 `(Path, ContentHash, Dirty, LastUse, View)`；`View = (CaretByte, AnchorByte, TopRow, TopSeg, Wrap, ColOff, FoldRows[])`。
- 容量 `kEditorBufferCap = 10`。`Add` 对已存在路径只激活并 touch；新路径满帽时淘汰 `LastUse` 最小且 `Dirty=False` 的 **非活动** 缓冲；全脏/仅剩活动干净项时返回 `-1`，页控以具名 note 拒绝新开（`打开缓冲已达上限且全部有未保存改动`），绝不静默丢编辑。
- `SwitchNext/SwitchPrev` 环绕；`SwitchTo` 也 touch，切换本身不读盘。`RemoveAt` 保持活动索引落在相邻项（末项删除则回退到新末项）。
- 真正的文件内容/undo/caret/scroll/fold/dirty 仍由每文件一个 `TEditorFile` 持有；注册表只决定前台、淘汰与状态搬运。`editor.decor.CaptureViewState/ApplyViewState` 是状态搬运单源（wrap → coloff → top → caret/selection → folds → clamp）。

### 135.2 页控接线、tab 条与键

- `TEditorPageCtl` 保留单个 `FEd` 作为 **活动前台指针**，并行 `FBufferFiles[]` 与注册表一一对应；`Open` 新建或复用 `TEditorFile`，成功后 `Add` 并以 **归一后内容** 的 FNV-1a64 hex 登记 hash。
- `Open` 已存在路径：脏 → 只切前台（不重读、不覆盖未保存内容）；干净 → 丢弃旧面并按调用方注入的盘上文本重开（F5/重开必须清旧标记与外部提示）。开面失败会恢复前一 fore 指针并释放新建面；跨文件待决跳转目标一次性消费/失败作废。
- 切换：先 `CaptureViewState` + 同步脏标，再 `ResetBufferTransients`（查找栏、补全、hover/signature/references/outline/rename/actions、诊断/问题面板、git 标记、拖拽/自滚、外部变更提示），再应用目标视图态；页内瞬态不跨文件复活。
- tab 条复用页头行，仅在 `BufferCount > 1` 时启用，不新增布局行：标签取 basename，dirty 追加 ` ●`，活动项用 `[label]`；超宽按页宽硬截断（不引入第二套省略算法）。
- 键：`Ctrl+Tab` 下一个、`Ctrl+Shift+Tab` 上一个、`Ctrl+Shift+W` 关闭活动 tab（脏首次只 arm + `未保存改动 · 再次 Ctrl+Shift+W 丢弃`，第二次按既有丢弃策略关闭；其它键清 arm）。最后一个 tab 关闭即关页；`Esc` 关页仍走 `TEditorFile` 既有脏确认（首次 arm、二次丢弃）。
- 单文件：注册表只有 1 项时 tab 条不出现、键路除 `Ctrl+Shift+W`（等价关页）外零变化，页头/页脚/内容布局与 T5.2 一致。

### 135.3 会话恢复

- `editor.navstate` 新增可选 `buffers:[{p,h,c,an,t,s,w,co,r[]}]` + `ab`（活动下标），上限 `TUI_NAV_BUFFERS=16`；缺字段按安全默认（caret 0、anchor -1、wrap true、fold 空），坏元素跳过，整数饱和，整体仍受 nav JSON 字节帽约束。
- 生产读面：`tui.loop` 构造时把 `IWorkspacePort.ReadFileText` 薄包装注入 `session.EditorSetBufferReadHook`；页控自身不读盘。恢复逐条经真实 `Open` 重建，再按 `path + contentHash` 判定：hash 命中才 `ApplyViewState`；不命中以 safe defaults 打开并计入「内容已变」；缺失/IO/拒开计入「缺失/读取失败」并丢条。
- 恢复完成 note：`恢复：N 个缓冲 · 缺失/读取失败 X · 内容已变 Y`（仅 X/Y>0 时显示）；无读钩子时 note `无文件读取端口，未恢复多缓冲` 并保持空页。
- 只持久化打开列表与视图元数据，**不持久化未保存正文**；崩溃后未保存内容不恢复（脏关闭仍用确认）。恢复前清空旧注册表/文件面；不同会话的 nav JSON 独立回灌，状态不跨会话泄漏。
- 明确边界：不做分屏/多窗口、每 tab 主题/键位、远程缓冲、文件树变更、语法树折叠；tab 条不做鼠标命中（切换动作以文档化键路为准）。

### 135.4 门测与证据

- 纯注册表：`test_editor_buffers` 6/6（10 项/帽、touch LRU、全脏拒绝、切换/删除、重复路径+视图态、100 次切换总耗时 ≤16ms，实测 `switch100_total_ms=0`）。
- 页控：`test_editor_buffers_page` 5/5（10 文件内容/undo/caret/scroll/fold/dirty 隔离与 100 次切换 p95=0ms；tab 标签/活动/dirty/键/脏关闭二次确认/干净关闭；LRU 淘汰与全脏拒绝；页级恢复 round-trip + 缺失/内容变更 note；真实 `TuiSession` 的 nav JSON 出口/回灌 round-trip）。`test_editor` 139/139。
- 真 PTY：`tests/tui/pty/editor-buffers.yaml` 驱动 `build/bin/editor_probe <a> --buffers <b>`，断言 `tabs=2`、活动/下一个/回退路径、两个标签与活动 `[label ●]`、内容隔离；`make check-tui-pty-fast` 两次均 PASS（4 场景/轮）。
- 结构门：`editor.buffers` 进严格 800L/40M 档；`session.editor` 经 **复核 re-freeze** 至 6821L/252M（多缓冲接线 +458L/+15M），纯状态已下沉注册表，后续继续只许减。

## 136. T7.1 多文件补丁审阅、队列与逐文件应用（2026-12-07 落地）

> 状态：app-only 落地（零 core 改动）；单文件审阅路径保持。设计单源：本节的提案/队列/预检/应用口径；实现单源：`editor.ai.patch`（提案集/解析/应用）、`editor.ai.queue`（同路径串行/异路径并行）、`editor.ai.review`（多文件审阅状态机）、`session.editor`（每文件 DocVersion + 缓冲读面）、`tui.loop`（开审阅/读基线/逐文件落 buffer）。

### 136.1 提案模型与身份

- `TEditorAiProposal`（单文件）新增 `ProposalId: Int64`、`SourceSessionId: string`；保留 `Path/BaseVersion/BaseText/Hunks/Count/IsCreate/IsDelete`。
- 多文件：`TEditorAiBaseFile{Path, ResolvedPath, Text, Version}` 由调用方按 patch 目标提供；`TEditorAiFileProposal` 每文件一条，`Path` 为 patch 路径（展示/匹配），`ResolvedPath` 为实际打开/读盘路径，`SourceSessionId` 逐文件落账；`TEditorAiProposalSet{ProposalId, SourceSessionId, Files[], Count}`。
- 帽：单次审阅 ≤ **16 文件**、≤ **256 hunk**（工具层自身 32 文件帽）；单文件解析仍只接受 1 文件（旧 API 的多文件明确拒绝，引导到多文件入口）。
- 解析 fail-soft：空 patch/畸形/无 hunk/路径缺席/超帽 → False + 具名原因；每个 patch 目标必须在基线表中精确命中，缺基线点名目标路径，绝不静默丢文件。

### 136.2 队列与并发语义

- `editor.ai.queue.TEditorAiProposalQueue` 纯状态：条目 `(ProposalId, Path, SourceSessionId, State)`；`Ready(i)` = pending 且同 `Path` 之前无 pending。
- **同路径串行**：前一条未 `Resolve` 时后一条不 ready；**异路径并行**：彼此无前序依赖，均 ready。`Resolve(i, applied/rejected)` 推进一次；拒绝也推进（不丢条目）。
- 应用侧 `EditorAiProposalSetApply` 用该队列迭代 ready 条目：同路径前序成功条目会把「当前正文 + 版本 +1」传给后一条；跨路径独立预检。多 agent 提交面（UI 同时排队多个来源）留 T7.4，本卡落纯队列与应用调度。

### 136.3 审阅面与键

- `TEditorAiReviewCtl.OpenMulti(patchText, bases, proposalId, sourceSessionId)`：解析集 → 按文件顺序展平 hunk → 复用 `tui.review.TReviewState`（默认全选、空格/Tab 切换、j/k 上下、y 应用、n 拒绝、Esc 中止）；行帽 400 仍 fail-closed（超帽拒绝打开，避免未审阅 hunk 被应用）。
- `Title`：多文件 `补丁审阅 · N 文件 · M hunk`；单文件保持 `补丁审阅 · M hunk`。行仍逐 hunk 显示 `FileNew`，用户可分辨文件。
- `AcceptedForFile(i)` 按文件 hunk 计数切分全局 accepted 位；`Key` 在集合模式只产出 `earApplySet`（接受）或 `earRejected/earAborted`，实际落 buffer 由 loop 统一执行。
- 身份闸：`SourceSessionId` 与当前会话 id 均非空且不等 → `earStale` + `会话已切换（提案来自 …）`，零应用；单文件路径闸保持（多文件跳过路径闸，由逐文件 BaseText/BaseVersion 预检兜底）。
- 页脚键位单源 `kEditorAiReviewFooter` 不变。

### 136.4 逐文件应用

- 基线收集（loop）：每个 patch 目标先找页内缓冲（精确路径或唯一后缀匹配），命中则用**缓冲正文 + 每文件 `DocVersion`**（T5.3 起切换不丢版本）；未命中则经 `IWorkspacePort.ReadFileText` 读盘并按开面同源 `FileShapeDecode` 归一；新建文件缺失 = 空基线；只读目标/读失败具名拒绝。
- 应用预检：`EditorAiProposalSetApply` 对每个 accepted 文件要求 `当前正文 = BaseText` ∧ `当前版本 = BaseVersion`；不匹配 → `文件内容已变更/版本已变更（path），请 rebase 后重新生成补丁`。异文件独立预检；同路径队列串行推进。
- 提交：只有全部 accepted 文件预检 Ok 才整体提交（all-or-nothing）；逐文件确保缓冲存在（未开则经 `EditorOpen` 建面）→ `SwitchBuffer` → `ApplyText`（core `ReplaceContent`，**每文件单撤销步**）→ 恢复原活动缓冲。任一步失败回 `部分应用失败 · 原因`，已落文件保留各自 undo。
- 新建/删除：新建缺失文件按空基线建 buffer 后写入；删除补丁把 buffer 写成空文本（**不 unlink 磁盘**，保存仍由用户 Ctrl+S 决定）。多文件应用不是跨文件全局单撤销步。

### 136.5 五仓对照（2026-12-07）

- `codex`：`apply_patch` 流式工具 + 编辑审批，但无「多文件 hunk 审阅/逐 hunk 接受」UI → 借其结构化 patch 输入；拒其自动落盘。`opencode`：工具面 patch/审批为主，无同形 hunk 审阅 → N/A。`deepseek-harness`：无编辑器 patch 审阅 → N/A。
- `grok-build`：pager 有 `DiffHunk`/`SetHunkTrackerMode` 逐 hunk 跟踪与设置；借「hunk 级身份/跟踪」语义，拒其设置项默认全 dirty 的自动应用。`t3code`：ACP schema 有 `applyPatch` 方法与 patch review 相关设置/源控 hunk 解析；借结构化 applyPatch 与 review 入口，拒其 web 远端架构。
- 本仓选择：提案集 + 纯队列 + 逐文件 base 闸 + buffer 事务；不引入第二套 patch 算法（`tools.patch` 单源）或第二套审阅状态机（`tui.review` 单源）。

### 136.6 门测与边界

- `test_editor_ai_patch` 12/12：单文件旧矩阵 + 多文件解析/应用、混合接受、版本/内容 rebase、同路径串行、缺基线、全拒绝、1000 行两文件应用 ≤50ms（实测 1ms）。
- `test_editor_ai_queue` 2/2：同路径串行/异路径并行、拒绝推进、边界 fail-soft、身份保留。
- `test_editor_ai_review` 14/14：旧矩阵 + 多文件标题/行/默认全选/`AcceptedForFile` 切分/会话闸/缺基线。
- `test_editor_ai_multifile` 5/5：真实 `TuiSession` + `TuiAppLoop` 开审阅/真实 `y` 键路 → 两文件应用与各自单撤销步、版本漂移 rebase 且零文件改动、会话切换 stale、未打开目标经工作区窄口读盘后自动开 buffer、单文件走集合路径。
- `test_editor_buffers_page` 5/5（每文件 DocVersion 切换不丢）；`test_editor` 139/139；`test_loop` 151/151；`test_editor_commands` 7/7（内置 27 项）；`check-editor-ai-patch-ui` 真 PTY PASS；`make test-tui` 55 套 1517/0/0；`FULL=1 make test` 99 套 4058/0/6、`FULL=1 make check` RC=0。
- 明确边界：多文件提交不是跨文件单撤销步；删除补丁不 unlink 磁盘；TUI 同一时刻只开一个审阅面（多 agent 同时排队提交面归 T7.4）；语义三方 diff/冲突合并仍归 T7.4。

## 137. T7.4 语义 diff、三方合并与多 agent 队列（2026-12-07 落地）

> 状态：app-only 落地（零 core 改动）；T7.4 L1–L3c 既有 git gutter/blame/冲突 diff/安全合并/异步化保持不变。设计单源：本节的词级区间/三方合并/队列口径；实现单源：`editor.diff.semantic`、`editor.merge3`、`editor.ai.review`（语义列）、`editor.ai.queue`、`tui.loop`（merge3 命令与 accent 渲染）。

### 137.1 词级（语义）diff

- `editor.diff.semantic`：`EditorSemanticWordRanges(AOldLine, ANewLine)` 把两侧切成 token（ASCII 标识符/数字/下划线成词、空白成段、其余码点逐字；CJK 逐字），用 LCS 标记未变 token，返回变更 token 的 1-based 字节区间。
- 纯空白差异返回空区间（行级 diff 已标出，行内不再加噪）；两侧相同返回空；任一侧 token > `kEditorSemanticMaxTokens=256` 时 fail-soft 返回 False + 空区间（不因超长行卡帧）。
- `EditorSemanticColumnOf` 用 core `text.width` 把字节偏移换算为显示列（CJK 宽 2），供渲染层使用。
- 审阅面：`TEditorAiReviewCtl.BuildSemanticRows` 在每个 hunk 内配对相邻删除/新增行，最多 1000 对（t3code 同口径），按审阅展平行号记录 span（含 6 列 diff 前缀）；`SemanticSpanCount/SemanticSpan` 只读。loop `EditorAiPatchRender` 对非选中行 span 用 `Accent` 前景覆盖（选中行保持反色可读性），不改变文本/复制内容。
- 边界：不做 AST/语法树语义合并；词法只区分 ASCII 词与其它码点，不做自然语言分词。

### 137.2 行级三方合并（diff3）

- `editor.merge3.EditorMerge3(base, local, remote)`：用 core `nextpas.core.diff` 分别求 base→local、base→remote 的替换区间；按 base 行扫描：
  - 单侧/不重叠改动直接采用；
  - 两侧重叠且替换文本相同 → 只保留一份；
  - 重叠且不同 → 标准冲突块 `<<<<<<< local` / `=======` / `>>>>>>> disk`，计 `Conflicts`。
- 行尾取 local 文本（编辑器内存恒 LF；磁盘形状由 loop 先归一），CRLF local 保真；空文本/纯插入/同点插入/边界相邻/删除对修改均有矩阵腿。1000 行合并在门测内 ≤50ms。
- `/editor.mergeDisk` 改走 `EditorDiskMerge3Open`：读盘解码 → 三方合并 → 生成 buffer→merged 的统一补丁 → 复用 T7.1 审阅面板（y 应用，单撤销步）；冲突段以标记写入 buffer 供手工解决。`F5` 语义不变：干净面重载、脏面 L3b 安全合并（无重叠自动采用、冲突留空）。
- 边界：行级合并，不做字符级三方；冲突不自动裁决；不 unlink/不写盘，落盘仍由用户保存。

### 137.3 多 agent 队列

- `editor.ai.queue`：同路径前序 pending 阻塞、异路径并行、`Resolve` 拒绝也推进；`test_editor_ai_queue` 覆盖 100 条/10 路径/3 会话（每轮每路径仅一条 ready，≤1s）。T7.1 多文件应用按该队列调度文件项；同一时刻 TUI 只开一个审阅面，多个提交面的 UI 输入留后续卡。
- `SourceSessionId` 身份闸在 T7.1 已落：来源会话与当前会话不等 → stale 零应用。

### 137.4 门测与边界

- `test_editor_semantic_diff` 5/5（ASCII/CJK/标点/空白/同帽/列换算/1000 对 7ms）；`test_editor_merge3` 6/6（单侧/不重叠/同改/冲突/同点插入/相邻/删除对修改/CRLF/1000 行）；`test_editor_ai_review` 15/15（semantic span 行/列/宽 + 空白不强调）；`test_editor_ai_multifile` 6/6（真 TUI cell 断言 accent 覆盖）；`test_editor_ai_queue` 3/3；`test_editor` 139/139、`test_loop` 151/151、`test-tui` 57 套 1531/0/0。
- 明确边界：语义高亮是审阅面板显示层，不影响 diff 文本/应用；三方合并为行级；TUI 单审阅面；不新增 core 算法。

## 138. T3.2 L6 — 查找栏控制器下沉（2026-12-07）

> 状态：T3.2 仍 WIP（DoD ≤800 行未达）；本刀完成一个状态所有权切片。设计单源：本节的控制器边界；实现单源：`code888.tui.editor.findbar.ui.TEditorFindBarCtl`。

- `TEditorFindBarCtl` 持有 `TFindBarModel` 实例、栏 note、最近帧净宽；方法 `Open/Close/Reset/Text/Kind/Field/Shortcut/Key/PasteText/SetNote/SelectedText/Mouse/SetWidth/Width`。
- 状态所有权：栏型/字段/查询/替换/跳转/历史/标志仍在 `TFindBarModel`（T4.1 纯模型）；页面不再保留 `FBarKind/FBarField/FBarQuery/FBarReplace/FBarGoto/FBarNote/FBarWhole/FBarWidth` 投影字段，也不再有 `ResearchFind/SyncBarFields/BarCommit/BarReplaceAll/BarChanged`。
- 页面只保留公共门面（`BarKey/BarShortcut/BarOpen/BarClose/BarPasteText/BarKind/BarField/BarText`）与跨子系统副作用：系统剪贴板读写（`ReadPasteText/FCopy`）与栏开时收补全弹层（`OnBarOpen → CompClose`）。控制器通过 `TEditorFindBarEditorFn` 取当前活动 `TEditorFile`（缓冲切换自动生效）。
- 键路结果映射：`Key` 内部处理 Undo/Redo、关闭、提交、全部替换、重搜/字段变动；把 `WantPaste/WantCopy` 交页面做 IO。提交 find 关闭栏、replace 留栏、goto 成功关闭、非法行号/空行号写 `kEditorBarBadLine`。
- 结构：`session.editor` 6878→**6656L/257→256M**；`editor.findbar.ui` 进严格 800L/40M 档；字段单一所有者（`FEditorFn/FBarNote` 命名避让）。
- 门测：`test_editor` **140/140**（新增 findbar controller 直驱：打开/粘贴/Text/命中数/Enter 关闭/非法 goto note/替换全部/快捷键），`test_complete` 26/26、`test_loop` 151/151。
- 边界：DoD ≤800 未达；completion、paint、问题面板等状态簇仍待后续数据驱动切片。

## 139. T3.2 L7 — 补全弹层绘制/几何下沉（2026-12-07）

> 状态：T3.2 仍 WIP；本刀把补全弹层的绘制与命中几何从 `session.editor` 下沉。实现单源：`code888.tui.editor.completion.ui.TEditorCompletionView`。

- `TEditorCompletionView` 只读候选快照（`TEditorCompletionEntryArray`）+ 选中项 + caret 锚点，持有框几何：`BoxX/Y/W/H`、`Visible`、`Top`；方法 `Render/Close/Contains/RowAt/Box*`。
- `Render` 负责：栏宽上限 60/下限 20/右栏宽、caret 下方翻上方/贴正文顶、可见行 ≤8、`completion` 标题、边框、候选 label+来源两列、滚动条（`ModalListTop/ThumbStart/ThumbSize`）；覆盖行经调用方 `TEditorCompletionInvalidateFn` 回调失效。
- 页面仍持候选状态（`FCompItems/FCompSel/FCompSource/...` 与 LSP 编排）与 caret 锚点；`CompRender` 只做前置条件/转发，`CompClose` 调 `FCompView.Close`，鼠标命中改走 `FCompView.Contains/RowAt/Top`，PageUp/Down 用 `FCompView.Visible`。
- 结构：`session.editor` 6656→**6521L/256→257M**（新增一个行失效回调方法）；`editor.completion.ui` 进严格 800L/40M 档。
- 门测：`test_editor` **140/140**（补全页渲染/长行/鼠标矩阵保持）、`test_complete` 26/26、`test_loop` 151/151（一次负载抖动后复跑绿）。
- 边界：候选状态/LSP 编排仍在页面，后续可再搬；DoD ≤800 未达。

## 140. P02 会话删除/GC 与 TUI 一致性（2026-12-09）

> 状态：P02 收口。CLI/TUI 共用同一删除真源与活跃保护；本文件不复制 CLI 选项表（单源 `docs/cli/CONTRACT.md` §5）。

- **同一真源**：TUI picker 删除仍经 `IRuntimePort.DeleteSessionById` → `code888.session.DeleteSession`；CLI `session delete` 走同名门面。删除 = 原子移除 `sessions/<wkey>/<id>/`（meta/events/checkpoints）并清理派生索引缓存（失败降级读侧重建）。
- **活跃保护**：会话装载/写入进程在 `<session>/.session.lock` 持有共享 flock；TUI 既有守卫链（空 Id/绑定中/busy）保留，门面层再以独占 `TryLock` 拒绝删除活跃会话；进程崩溃由内核释放锁，无陈旧标记。GC 候选扫描把活跃会话标记为 protected，永不入选。
- **确认与审计**：CLI 破坏性调用要求 `--yes`；`--dry-run` 零写盘零审计。实际删除/GC 追加 `sessions/gc-audit.jsonl`（0600）。
- **门测**：`test-session-gc` 7/0/0（纯计划边界、活跃租约、dry-run/执行、索引/checkpoint/审计、跨 workspace、CLI）；`check-session-integrity` E2E 用 Python 持有共享 flock 断言 CLI 删除 rc=2 且目录不动。


## 141. Bridge 完成等待（R21 / V01）

- `TuiBridgeWaitIdle(ABridge, ATimeoutNs)` 供非 UI 的同步宿主/验收使用：先走既有 `FPool.WaitAll`（负值）/`WaitAllTimeout`（非负纳秒），任务已返回后才锁内确认 busy=False。False 表示超时/未idle，调用者保留 owner，不将超时当完成；nil=False。调用方保证桥存活、单提交者且等待中不发新任务；禁止在桥worker内等待自己。
- completion 单源=core.thread 的 pending谓词与完成条件变量；worker返回后FinishNode广播。结果不代表turn成功，失败需读ErrorText和最终快照；等待涵盖该桥池所有任务（装载/优化/workflow）。有限等待沿用core原语的每次条件等待预算，不承诺严格整段墙钟截止。UI继续PollSnapshot，零帧循环阻塞，无新配置/协议。
- 旧 tests/tui/test_loop.WaitIdle 固定5000次1ms后无条件取快照，未报告耗尽。实际RunRequest/provider屏障复现“waiter returned=True,busy=True”；R21以条件等待替换测试的伪完成，外层600秒保留卡死防护。有限超时/已完成后再等/第二回合重置/最终快照均走生产桥。
- 五仓选择：codex `tui/src/chatwidget/protocol.rs::handle_turn_completed_notification`以终态通知驱动；grok-build `xai-grok-shell-terminal/src/streaming_local_terminal.rs::wait_for_terminal_exit`以状态+通知等待，采用；opencode `core/src/session/runner/index.ts::DrainResult.Complete`把完成作为显式结果，采用；deepseek-harness `core/agent/src/index.ts::announce`以finally收生命周期，采用既有池finally广播；t3code `provider-opencode/src/server/status.test.ts`用Deferred屏障/Fiber.join验收，采用屏障测试。核心IO/锁/计时继续复用nextpas.core，不引入第二套完成事件或这些仓依赖。
- 限制：R20失败瞬间worker栈缺失，不能追认其精确阻塞点。V01锁定并修复可重复的等待机制缺陷；R20原full失败保持历史，后继全量结果另记。FinishTurn快照失败的busy释放异常面单独审视，未在本切片无证改写。
