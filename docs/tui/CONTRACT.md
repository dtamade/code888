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
| **完整 slash** | help/new/resume/continue/quit/cancel/compact/status/panels/animations/…（表可实现期扩展；**命令表与 `TTuiCommand` 枚举集合相等**——每个成员恰好一条表项，由 `tests/tui/test_slash.lpr` `table/enum parity` 钉住） | → `TTuiEffect` → runtime 窄口/session 门面 |
| **会话 picker** | `ListSessions` + meta；`/resume` 打开 | session API（经 `ISnapshotPort.ListRecent`） |
| **左栏会话树** | 宽屏出列（`TuiLayoutTree` 出 rect，窄屏空矩形）；模型/显示模型/渲染三单元纯函数 + 帧回调 + 窄口键路 + 鼠标带路由（见 §4 左树段） | `code888.tui.sessiontree` + `.sessiontree.view` + `session`（`SetTreeSessions`/`RenderTree`/`ApplyEvent` 树段/`ApplyMouseEffect`→`ApplyTreeMouse`） |
| Dispatch 模型 | `TTuiMsg` 强类型 variant → 同步 UI 状态 + Effects；Effect 才调 runtime（旧 `TuiDispatch` 仅 COMPAT） | `app.TuiDispatchMsg` 可单测、无 IO |
| **Esc 路由（D36）** | 写死顺序 modal > 运行中任务 > composer > 无操作；`ResolveEscapeTarget` 纯决策，confirm 门 Esc=拒绝在其分支先行消费不到路由；slash 菜单属可消解模态（Esc 关菜单保输入）。**键路另有更靠前的一层（t13n→t13v）**：模态/浮层之下、编辑器之上先过**选区段**——有活动选区时 Esc 被选区吞掉、不再往下走；t13n 只认 scrollback，**t13v 扩成两格阶梯**（纯决策 `SessionSelEscOp`：composer 选区优先于 scrollback 残留——前者是看得见的高亮，后者多半是鼠标早先拖出来的；两者都无才落回 taEscape）。再往上一层是**补全面板**（面板开着时 Esc 只关面板、输入框一字不少）。`composer` 档的 reducer 只清得到镜像，真编辑器（core `IInputEditor`、session 持有）经 **`efComposerClear` → loop `EffectToPort` → `TuiSession.ClearComposer`** 落地，**镜像的每次写入都必须配一次编辑器写入**（t13o）；选区段清选区走 core 反哺回来的 `IInputEditor.ClearSelection`（文本/光标/撤销栈三者不动），零 effect；**t13w 双击确认**：第一按 arm（不删字、零 effect），800ms 内第二按才清 + 进槽（`code888.tui.session.escarm` 纯判据，会话 `FEscArm` 自持瞬态；发射走编辑器直写 + 单步 undo，reducer `etComposer` 为 no-op 兜底）；Ctrl+S stash 开关（有字进槽清空 / 无字有槽召回 / 其余吞键）；他键/鼠标/过期解标记；提示面在状态行后缀（arm 确认 / 空文有槽召回），narrow/short 合并行面见 LAYOUT §2.4（`TFrameCtl.Composer` 右侧后缀，t13x） | `code888.tui.escape`（纯路由）+ `code888.tui.session.keyroute`（选区段 + t13w arm 段）+ `code888.tui.session.input`（`SessionSelEscOp` 判据）+ `code888.tui.session.escarm`（arm/stash 纯判据）+ `code888.tui.session.statusbar`（`TEscHintFn` 后缀面）+ `code888.tui.app` dispatch + `code888.tui.session.paste`（清+回同步）。三仓对照：codex/opencode 都把「清输入框」放 **Ctrl+C**（Esc 独占中断），grok-build 放 **Esc 双击**（800ms TTL arm）；本仓 Esc 是**逐层后退**键且 `etTask` 在 composer 之上，故保留 Esc 清 composer 这一档，但取 grok 的双击确认 + 单槽 stash（拒 codex「Esc 永不清」、拒 opencode 落盘 50 条）；**选区段的唯一直接对标是 grok-build**（`prompt_widget/mod.rs:1755-1762` 裸 Esc → `textarea.clear_selection()`，且注释明写「drop the highlight but decline the press」） |
| **composer 剪贴板（t13q）** | **写出**：编辑器有选区时 Ctrl+C → 复制、Ctrl+X → 剪切（复制 + `DeleteSelected`，单步 Undo 恢复），走与 scrollback 选区复制**同一条** `TClipboard` 出口；core `IInputEditor` 的 `HasSelection`/`SelectedText`/`DeleteSelected` 三个「宿主剪贴板集成用」钩子至此才接上（此前 `src/` 零调用点）。**Ctrl+C 是三级阶梯**：①有选区→复制 ②无选区+turn 在飞→`efCancelRun` 中断 ③其余→无操作。**读入**：Ctrl+V → 先读系统剪贴板**文本**（`wl-paste -t text/plain` → `xclip -selection clipboard -t text/plain -o` → `pbpaste -Prefer txt`，**只读 CLIPBOARD 不回退 PRIMARY**），文本为空或本身就是图片路径才落图片链；超 `CODE888_TUI_CLIP_PASTE_MAX_BYTES = 65536` **拒绝并落提示**（不截断）。每条链带 `CODE888_TUI_CLIP_READ_MS = 1500` deadline | `code888.tui.cliptext`（读链）+ `code888.tui.session.paste`（`PasteSystemClipboard`/`CopySelectionToClipboard`/`CutSelectionToClipboard`）+ `code888.tui.session.input`（纯决策 `peoPasteSystem`/`peoCopySelection`/`peoCutSelection`/`peoInterrupt`）。三仓对照：**没有一家把 Ctrl+C 单纯绑成复制**（codex=中断/退出、grok=草稿非空则清草稿否则交还上层、opencode 在分发层「有选区才复制」）；OSC 52 的**读**三家零命中，读文本只有外部命令/框架 API 一条路 |
| **/review 变更复核** | `efReviewOpen` → `OpenReviewDiff`（core `DiffWorkingTree('HEAD')` 文件分组）；unified overlay + y 接受 / s 会话接受（本会话免问）/ n 拒绝 / Esc 中止；关闭性决策对未接受 hunks 经 core `ApplyPatch(reverse)` 恢复（默认全接受=零恢复）；transcript 预览经 `LoadSessionById` 尾部行 | `code888.tui.review`（纯状态机）+ session 装配（对照 codex diff_render：借四键+hunk toggle+unified 义；拒其与执行审批同模态） |
| **模态可复用外壳（M13 收口）** | 标题/[x]/分隔/动作/滚动单源：圆角 + 标题行 + 内容侧框 + 下分隔 + 居中动作 + 底框；滚动轨 `│` + 拇指 `█` 前景式（`Popup.Scrollbar/Thumb` on `Popup.Background`）；几何居中 + 底锚 + 钳制（`BoxW ≤ 56`，`BoxH = 内容 + 6`，无滚动时槽位还给内容）；对话/搜索/对比候选/对比结果四分支全量迁移；Esc 恒关（D36 modal 优先） | `code888.tui.modal`（view 叶：几何纯函数 + 轨/拇指/命中委托 core IScrollbar；零自研滚动几何）+ `session.view` 装配（spec 见 `MODAL.md`，门测 `test_modal 9/0`） |
| **全局键位 v1（Wave 4 刀 16 + t13t 接线）** | 四动作 cancel/subview_next/scroll_top/scroll_bottom；config `keybinds.<动作>`（未知动作/非法键值拒绝沿默认，**显式空=解绑而非未设**——t13t 订正：CONTRACT 原来写「空值=未设」，用户永远去不掉默认键；三仓一致：codex `[]`、opencode `false`/`"none"`）；`TuiMapKeyBinds` 自定义优先、回落 `TuiMapKey`（默认表零漂移：ctrl+c/tab/ctrl+home/ctrl+end）；装配 launch→session（`SetKeybinds`，默认 `DefaultKeybinds` 经 `ResolvePresentation.Keybinds` 一次灌齐）→view 转接（`SessionViewMapKey`）+ `KeyOp` 尾（`KeyEditorGlobal` 经 `TuiMapKeyBinds` 查询）。schema 只登记四键存在性（cvStr，值不校验——词表在 keybinds 单元，复刻必漂移；空串合法=解绑，故不设 Enum）；缺键=不调 TrySet=沿默认（GetOrigin 判存在，GetStr 缺省 `''` 与解绑值撞车）；坏值拒收沿默认 + Problem 逐条记（装配点写 stderr）。门测三面：test_input 纯面（重绑/解绑/回落）+ test_phase1 真实 TOML（四键齐配/缺键/坏值/显式空）+ test_runner 源文本（装配点非写死缺省——纯函数面钉不住） | `code888.tui.keybinds`（对照 opencode keybinds：借动作→键表义；拒 leader 序列——v1 只做单键 + ctrl/alt 组合） + `code888.tui.launch`（`ResolvePresentation`/`ResolveKeybind`） |
| **发布层呈现配置（t13r）** | 六个呈现键（`clipboard` + `status_line{,_items,_padding,_command,_refresh}`）经 `code888.tui.launch.ResolvePresentation(ACfgObj)` 一次算成 record `TTuiPresentationCfg`，装配点唯一分发到三条会话缝（`ApplyClipboard` / `ApplyStatusLine` / `ConfigureStatusCommand`）——**此前这六键在 cli schema 里合法、会话侧有缝且已门测，却全仓零生产读取点，写进 config.toml 没有任何反应**（`statusbar.pas:144` 的注释「launch 于 config 读键后调用」一直是空头支票）。缺键/坏值落 fail-safe 缺省并逐字段复刻无配置现状（段集落**显式**缺省五段，让 record 成全函数）；padding/刷新秒在 Int64 空间先钳后转（0..16 / 1..86400）；`status_line_items` 的坏段名丢弃数进 `Problem`，装配点写 stderr（不阻断启动）——三仓零容忍静默降级（grok 状态行 problem 行 / opencode logWarning / codex 已知键坏值拒启动），而本键 schema 不校验元素、cli 那道闸是空的。门测两面：test_phase1 纯函数（真实 TOML 五组）+ test_runner 源文本（注入点存在且不带写死缺省——纯函数面钉不住调用点写死，负例 ① 实测 phase1 绿而 runner 红） | `code888.tui.launch`（`ResolvePresentation` + `TTuiPresentationCfg`）；三仓对照：grok `load_initial_ui_config` OnceLock 单次快照 / codex `ChatWidgetInit.config` 启动点克隆一次 / opencode `TuiConfig.get()` promise 复用——三家都是**启动点一次灌齐 + 之后只读**，无逐键 setter |
| **Ctrl+C 路由闸（t13s）** | `TuiAppLoop.IsQuitEvent` 覆写：会话阶梯会接住（有 composer 选区 / turn 在飞）⇒ **不判退出**，事件下沉到 `SessionPreEditKeyOp`；两者皆假 ⇒ 沿 core 原义**退出**（逃生阀；另有 Ctrl+Q 与 `/quit` 两条无条件路径）。**t13q 之前本仓在真终端里 Ctrl+C 是「直接退出应用」**——core `nextpas.core.tui.event.pas:213-225` 的 `IsQuit` 把 Ctrl+C/Ctrl+Q 一律判退出，`TApp.DispatchInputStep`（`app.pas:474`）先问它，而 code888 唯独没覆写 `IsQuitEvent` ⇒ 阶梯收不到这个键；t13q 的门测注入在 session 层，结构上就在这一层之下。判据纯函数 `SessionCtrlCNotQuit`（session.input，与阶梯同形：bare Ctrl+C、修饰键恰好 `[kmCtrl]`）+ 会话窄口 `TuiSession.GrabsCtrlCFromQuit`（事实取数）+ loop 公开探针 `QuitEventForTest`（门测直驱真对象，仿 `IdleTimeoutForTest`） | `code888.tui.loop`（覆写）+ `code888.tui.session.input`（判据）+ `code888.tui.session`（窄口）。三仓对照：**三家都没有分发前的退出硬判断**（codex 保留键 `fixed.interrupt_or_quit`/`fixed.quit`、grok 同一张 `ActionDef` 表 + `ctrl+q`、opencode 同一张 `Definitions` 表）——本仓病根是 core 把退出放在了三仓都没有的层次；焦点感知三家都有显式判据（codex 三态枚举 / grok `When` + 逐层冒泡 / opencode 绑定级 `enabled`），本仓「有选区 or turn 在飞」与之同形；「让开之后必须真有人接」抄 opencode 的 interceptor 形状 |
| 状态行 command 段 | `status_line_command` 外进程 `/bin/sh -c`（stdin JSON `schema_version=1+cwd+trigger poll/state` 管道写，`BASH_ENV/ENV` 过滤后 `Env` 替换 + `GIT_OPTIONAL_LOCKS=0`/`GIT_TERMINAL_PROMPT=0`/`COLUMNS/LINES`，`NewProcessGroup` 超时 10s `MaxOutput` 64KiB，首行裁剪 `StatusStripEscapes/FirstLine` + 入库前 `RedactSecrets` 到货消毒（secret 键/Bearer/PEM 整块 → `[redacted]` 系；干净零拷贝；K107），`slCommand` 活性门 + 端锚间隔 + 失败 3 门，D1/D2/D3/D4 已兑现（刀 104/106），D5/D6 + wire/capability NO-GO（见 status-command-draft §2）） | `code888.tui.statusproc` + `core.process` |

实现可分 **P6a→P6b→P6c**；**目标面以本表 + 本 CONTRACT 为准**。

### 4.2 明确后移（非 Phase 6 阻塞）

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
3. Agent 写路径只经 runtime 窄口（D21；`IRunPort/ISnapshotPort/IFoldPort/IWorkspacePort`，旧 `IRuntimePort` 仅组合别名 deprecated）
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
- 类型边界：`Model: Pointer` 仅 COMPAT 段（规范 `Snap: TTuiSnapHandle`）；`AArg: Int64+AArgStr` 仅 `TuiDispatch` COMPAT 转发一段；`IRuntimePort =` 仅组合别名一行 deprecated；`session.pas` 内 `InvalidateLastView` 零检出。
- 会话渲染面分片的**终态**（M13 刀 8 / S45j + 刀 9 / S45k，2026-09-28）：`code888.tui.session.view` 3164 行 / 146 个纯函数切成 **16 个函数单元 + 1 个 seam 注入契约单元**（`code888.tui.session.view.{geom,coord,sel,fold,hover,frame,modal,panel,slash,review,picker,subview,status,confirm,anim,image,seam}`；行数以 `wc -l src/code888.tui.session.view.*.pas` 实测为准，2026-09-28 为 3674），**类型门面单元已整个删除**。三条边界：**叶单元只说叶类型名**（29 条门面别名在搬走的函数里换回 `TTuiTheme` 等叶类型并 `uses` 叶单元，Pascal 别名透明 ⇒ 14 个消费者零调用点改动）；**注入契约单独成 `seam`**（27 个 `of object` 契约 + 共享词汇 `THoverTarget`，TUI 与 session 之间唯一的接缝，换 session 实现只动它）；**真类型跟着用它的单元走**（`TSessionClickAction`→hover、`TNavTickCellRec/Jump`→coord、`TSessionTreeSpanArray`→fold）。`THoverTarget` 归 `seam` 而非 `hover`，是因为 `session.state` 要写它而 `hover` 要读 `state` 的 `TSessionHover`，归任一侧都成环。刀 9 拆掉最后一道桥：14 个消费者各自声明本地类型别名（34 条改写 + 5 个单元补 14 条此前白拿门面的别名 + `session.tree` 补常量 `kMouseWheelLines`）——**类型跟着消费者走**。族名保留 `code888.tui.session.view.*`（父单元已不在，族内自洽、只被会话族与 2 个测试使用）。门测 916 用例 0 失败、check-modules rc=0、真 TTY 两尺寸各 40 帧逐字节相同、bench 门 rc=0、`TuiSession` public 段 `PUBLIC_FROZEN=PASS`。
- 会话核组合边界（M13 会话层拆分七刀收口，2026-09-28）：`TuiSession` 只做**装配 + 转发**，实现体按关注点分落 **12 个**本方案新建的 `code888.tui.session.*` 编排单元（`.tree` / `.pickerctl` / `.pointerctl` / `.nodemodal` / `.review` / `.statusbar` / `.completion` / `.fold` / `.clipop` / `.paste` / `.subviews` / `.keyroute` / `.escarm`（t13w 纯判据，168 行）；另有 9 个同族既有单元 `.view` / `.state` / `.input` / `.clipboard` / `.composer` / `.derive` / `.export` / `.picker` / `.mermaid` 不在本方案内；后刀 8/9/10 又增 `frame` / `stream` / `navring` / `view.*` 17 文件，同族至今 41 文件，2026-09-29 实测，以 `ls src/code888.tui.session.*.pas | wc -l` 为准）；`session.pas` 4309 → **2598 行**（S45i 收口时；t13 系列回写至今 2499 行，2026-09-28 实测，行数是过程快照、以 `wc -l` 为准；其中 181 行是 public 转发），public 段逐字节零 hunk（收口期七次，字节数见各刀提交说明）。子单元**只组合不决策**：全部判据单源在 `session.view` / `session.state` / `session.input` / `tui.layout` / `tui.complete` / `tui.tree` 等纯面。注入面一律**按字段地址借**（每帧被 reducer 回写的 record：状态 / 响应树 / 跟随锚点 / 视口 / 拒因框 / todo 选区 / 倒计时 / note / 键位表）与**按实例引控制器**，public 面直读直写的字段（`FStatusRunner` / `FCopySink`）留在主类、子单元只借字段地址。依赖边由 `scripts/check-modules.sh` 兜底：`code888.tui.session` 与 `code888.tui.session.*` 不得回指 `tui.loop/launch/facade/runtimeport`，叶单元不得回指 `tui.session.*`。
- 单源边界：`scrollback.pas` 兼容壳已删除（K4.2；调用方直引 `scrollback.model`，`deprecated/ProjectMessage/MessageBlockCount/StatusGlyph` 仅 `scrollback.compat` 一版转发＋迁移指引）；`tree` 仅依赖 `protocol/scrollback.types/projection` 纯面；`blockrender` 内 `'file_write'/'file_edit'/'file_read'` 非 COMPAT 零检出，`GRegistry` 全局直写零检出（`GDefault` 单例仅默认委托，新代码用显式 `TBlockRegistry`）；`Render` 单入口（`RenderSel/InvalidateLastView` 仅 COMPAT，`LastFrameHashEvals ≤ LastFrameRows`）。
- sunset 时限：上述旧路径各保留一版并标 `deprecated`＋TODO，**下一 Phase 移除**；新代码零用旧路径（t18a allowlist grep 门禁）。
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

---

本文件作为 tui 层稳定契约。
