unit code888.tui.app;

{**
 * M13 S7 — TUI app 层核心：Dispatch 模型（纯函数、无 IO）+ 三区布局 + slash 命令。
 *
 * CONTRACT §4.1：Action → 同步 UI 状态 + Effects；Effect 才调 runtime。
 * 本单元无任何 IO：输入文本、滚动、状态全部是纯状态转换，
 * 门测直接驱动（无终端、无 runtime）。
 *
 * Composer 单行（core TInputState 粘合）；多行编辑器 → P6b 切片（core TInputEditor）。
 * 渲染 → core.tui buffer（S4/S5 管线）；本单元只产状态。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.utils,
  nextpas.core.text.strings,
  nextpas.core.tui.widget.input,
  code888.version,
  code888.tui.scrollback.types,
  code888.tui.app.status,
  code888.tui.app.view,
  code888.tui.escape,
  code888.tui.foldpersist,
  code888.tui.port,
  code888.tui.theme;

type
  { S20 todo 条目（WORKBENCH §4：runtime 待办投影；只读展示）。
    刀 22 起状态四态：pending / in_progress / completed / cancelled
    （显式 todo 工具清单；未配对 tool_use 派生回退映射 running/done）。
    B2 起优先级三档：high / medium / low（缺省 medium；锚 grok TodoPriority）。 }
  TTodoItem = record
    Status: string;      { pending / in_progress / completed / cancelled }
    Content: string;
    Priority: string;    { high / medium / low }
  end;
  TTodoItemArray = array of TTodoItem;

  { 状态条/视图类型经 uses 直用子单元，无重导出 }
  { Composer 编辑状态（core TInputState 粘合，含 placeholder 语义） }
  TTuiComposer = record
    Input: TInputState;
    Active: Boolean;
    SlashMode: Boolean;  { 输入 / 时进入 slash 菜单态 }
    Optimizing: Boolean; { S33b：/optimize 运行中（渲染标题态） }
    OptimizeHint: string;{ S33b：优化提示（空参数 / 失败） }
  end;

  TTuiMode = (tmNormal, tmSlashMenu, tmSessionPicker);

  { S20：工作台子视图（WORKBENCH §1/§4）——composer 默认；slash 输入 / 进入；
    todo/plan/subagents 由 Tab 切换（切换条 [composer][slash][todo][plan][subagents]） }
  TTuiSubview = (svComposer, svSlash, svTodo, svPlan, svSubagents);

  { 子代理状态（VIEWS.md §3.1） }
  TSubagentStatus = (ssRunning, ssDone, ssFailed);

  { 子代理条目（右栏第 4 面板数据源；T1 后由 runtime 事件流填充） }
  TSubagentInfo = record
    Id: string;         { subagent-<n> }
    Name: string;       { 任务摘要（首行截断） }
    Status: TSubagentStatus;
    TokensUsed: Int64;
    StartedAt: Double;  { 秒；相对时钟 }
    DoneAt: Double;     { 完成/失败时刻（秒；0 = 未知→回退 StartedAt） }
  end;
  TSubagentInfoArray = array of TSubagentInfo;

  { 刀 40：状态行段枚举（可配置 items——锚 grok-build `xai-grok-status-line`
  config.rs StatusLineItem：cwd/model/context/cost/turn-timer/session-name）。
  code888 段集（canonical kebab-case，ParseStatusLineItems 精确匹配）：
  state / session / cwd / ws / budget / timer。
  映射：cwd≈grok cwd（root）、session≈session-name、budget≈context（token
  用量）、timer≈turn-timer（新增；codex StatusIndicatorWidget elapsed 同源）。
  默认 = 刀 40 前既有全套（零回归）。 }

  { 断点面板行（P3-panel row5：会话作用域只读展示；Id + 启停位；
    空表 'no breakpoints'，否则 'id on|off' 逗点拼接；
    行文单源 runtime.breakpoint.BreakpointListNote，cap=False 灰显走
    Dim 样式门（渲染侧判据，见 view.panel）；键明细不出面板行（v1 最小）。 }
  TBreakpointPanelRow = record
    Id: string;
    Enabled: Boolean;
  end;
  TBreakpointPanelRowArray = array of TBreakpointPanelRow;

  { 右栏面板数据（LAYOUT §4.3：Model/RecentTools/Subagents 派生；只读元信息） }
  TTuiSideExt = record
    Model: string;
    RecentTools: array of string;
    Subagents: TSubagentInfoArray;
    { P3-panel row5：断点面板只读镜像（桥 BreakpointList 行文解析回填；
      空=nil；cap=False 灰显开关随行，见 ABreakpointCapped）。 }
    Breakpoints: TBreakpointPanelRowArray;
    BreakpointCapped: Boolean;
  end;

  { 分组子状态：按职责聚合，降低 TTuiState 顶层字段簇数量 }
  TTuiSlashState = record
    Filter: string;
    Sel: Integer;
    Items: array of string;
    { R-B26：/help 打开的「帮助中心」用 12 行 overlay（普通 `/` 输入仍走
      S20 的 4 行 subview，保持既有布局契约）。关闭菜单即复位。 }
    Expanded: Boolean;
  end;
  { T4.5：命令面板 / 帮助 overlay 子态（默认全关；打开时面板先于编辑器
    吃键）。Filter 只存面板查询串，Selected 是过滤后下标（渲染/键路每次
    用 TuiCommandFiltered 重算，不缓存陈旧映射）。HelpTop 是帮助内容首行。 }
  TTuiCommandState = record
    Open: Boolean;
    Filter: string;
    Sel: Integer;
    HelpOpen: Boolean;
    HelpTop: Integer;
  end;
  TTuiFoldState = record
    Expanded: array of Int64;
    Tree: array of string;
  end;
  TTuiModalState = record
    Root: string;
    Sel: Integer;
    { R-B66：内容滚动偏移（行）。`Sel` 是**动作栏**选中，`Top` 是**内容**
      位置——两者正交：↑↓ 移动作，PageUp/PageDown 移内容。取
      codex `pager_overlay.rs` 显式 `scroll_offset` + 页步进，
      与 grok `block_viewer` 的 `list_state.scroll_offset()` 同构。
      开/关模态一律归零（`ResetModalState` 单源）。 }
    Top: Integer;
    Search: string;
    SearchSel: Integer;
    SearchOpen: Boolean;
    DiffOpen: Boolean;
    DiffResult: Boolean;
    DiffSel: Integer;
    DiffResSel: Integer;
    { FH-D2-①：fork picker 态（候选存 nodemodal FCache.ForkCands） }
    ForkOpen: Boolean;
    ForkSel: Integer;
    { P3-bptui：断点调用选择器态（候选存 nodemodal FCache.BpCands，
      与 fork/X/Diff/Search 互斥，同一时刻只一 open 位）。 }
    BpOpen: Boolean;
    BpSel: Integer;
    { FH-D2-①：跨会话 diff picker→result 态（候选/结果行存 FCache.Cross*） }
    XOpen: Boolean;
    XSel: Integer;
    XResult: Boolean;
    XResSel: Integer;
  end;
  { P2-163 终端 doctor 面板态：Open=模态独占；Rows=诊断+命令+目标行
    （由 loop 效果面在探测后写入；reducer 不读环境、不碰文件）。 }
  TTuiDoctorState = record
    Open: Boolean;
    Rows: TStringArray;
  end;
  { R-B53：项目层放宽规则的**授权前审阅**面板态（模态独占）。
    为什么必需：`/permissions accept <n>` 原本直接落盘生效，而状态栏是
    单行按显示列截断的——用户只看到被 `…` 切掉的半条规则，就给出了一条
    跨会话的持久放行。这比「危险命令隐藏始终允许」更严重：后者每轮都会
    再问一次，而这个授权是写进磁盘、重启仍生效的。
    语义：Open=True 时键位被本面板独占，Enter/y 才真正接受（发
    efPermissionsAccept 带 Pending 载荷），Esc 丢弃（不写盘、不重装）。
    Pending = 待接受的规则原文（与列表 `[n]` 同源快照）；Index = 目标
    索引（0 表示列表展示，>=1 表示第 n 条，-1 表示全部）。 }
  TTuiPermReviewState = record
    Open: Boolean;
    Rows: TStringArray;
    Title: string;
    { R-B55：efPermissionsAccept 载荷 = 用户**实际审阅过**的规则原文
      （tag + #10 连接，见 tui.port.TuiPermReviewPayloadBuild）。
      接受时按它提交，**不按索引**——面板开着时项目配置可能又变（R-B54 让
      accept 之前会同步磁盘），只凭索引会让「看到的」和「授权的」不是同一个
      集合。实测：面板显示 2 条、期间新增 `rm -rf /`，按 Enter 落盘 3 条。
      单一字段：不再另存一份索引载荷（两个字段曾重复，且让门测失去牙齿）。 }
    Payload: string;
    { R-B58：正文滚动偏移与只读标记。列表可能远超可见高度（实测 12 条只
      露出 7 条），原先 LTop 恒 0 但右侧画了滚动条——能看不能滚，列了一半
      等于没列。ReadOnly=True 时按钮栏改为「只查看」，Enter 不写盘。 }
    Top: Int64;
    ReadOnly: Boolean;
  end;
  { P2-166：/resume 抽屉与 /sessions 名册共用同一只读快照 picker 面。
    Mode 决定过滤口径（名册按 Id，无标题列）、渲染（平坦列表）与键位
    （名册只读）；Hint 承载 fail-soft/空态提示（仅名册）。 }
  TTuiRecentMode = (rmRecent, rmRoster);
  TTuiRecentState = record
    Open: Boolean;
    Sel: Integer;
    Filter: string;
    Mode: TTuiRecentMode;
    Hint: string;
  end;
  { P2-165 主题选择器态。Current=当前生效主题的**规范名**（launch 与每次
    预览/提交同步）；Original=打开 picker 时的生效名（Esc 还原）；PickerSel
    = 枚举序下标（TuiThemeAt 单源）。 }
  TTuiThemeState = record
    Current: string;
    Original: string;
    PickerOpen: Boolean;
    PickerSel: Integer;
  end;
  { 左树导航态（SESSION-TREE.md §6）：Sel = 光标会话下标（0..Count-1，
    空表为 0，渲染以 Count=0 守卫）；Filter = 搜索框过滤串（会话侧按
    TreeFilter 重建后经 TreeCarrySel 保持，失配归零）；视口 Top 会话侧
    持有（TreeFollowTop/TreeClampTop），与 picker ScrollTop 同分工。 }
  TTuiTreeState = record
    Sel: Integer;
    Filter: string;
    Collapsed: TStringArray;   { 折叠项目键集（←/→ 切换） }
  end;
  TTuiMermaidState = record
    Render: TRenderMermaid;
    FoldKeys: array of string;
  end;
  TTuiStatusLineState = record
    Mode: TStatusLineMode;
    Items: TStatusLineItemArray;
    Padding: Integer;
  end;

  { t10 不透明快照句柄（值语义；Id 为快照令牌，0 表空；Gen 为世代守卫）。
    app 层只透传比较/判空；投影/渲染经端口与 session 门面。
    Gen 为世代守卫预留（t16 stable-prefix 消费；t10 只透传不清零语义）。
    托管字段无，异常路径无泄漏。 }
  TTuiSnapHandle = record
    Id: UInt64;
    Gen: Int64;
  end;

function TuiSnapHandleInit: TTuiSnapHandle; inline;
function TuiSnapHandleIsEmpty(const AHandle: TTuiSnapHandle): Boolean; inline;
{ 令牌桥：外部快照令牌 ↔ 不透明句柄（值复制；t15-t17 迁移收口，旧裸地址桥已移除） }
function TuiSnapHandleFromId(AId: UInt64; AGen: Int64 = 0): TTuiSnapHandle; inline;
function TuiSnapHandleToId(const AHandle: TTuiSnapHandle): UInt64; inline;

type
  { t10 分域值切面（值复制快照；托管串/数组为引用计数浅拷无深拷；t17a facet 落定）。
    Nav=视口/折叠/水印渲染几何；Edit=输入/子视图；Dialog=模态/最近；Status=状态行。
    读经 Tui*Domain 拷贝，写经 Tui*DomainApply 回写；异常路径由编译器终结托管字段。 }
  TTuiNavDomain = record
    View: TTuiViewState;
    Fold: TTuiFoldState;
    Mermaid: TTuiMermaidState;
    PanelsVisible: Boolean;
    Tree: TTuiTreeState;
  end;
  TTuiEditDomain = record
    Composer: TTuiComposer;
    Slash: TTuiSlashState;
    Mode: TTuiMode;
    Subview: TTuiSubview;
  end;
  TTuiDialogDomain = record
    Modal: TTuiModalState;
    Recent: TTuiRecentState;
    Side: TTuiSideExt;
  end;
  TTuiStatusDomain = record
    Status: TTuiStatusInfo;
    StatusLine: TTuiStatusLineState;
  end;

  { 全部 UI 状态（dispatch 的唯一可变面；分组后顶层字段簇精简；快照只经 Snap 令牌） }
  TTuiState = record
    Snap: TTuiSnapHandle;
    View: TTuiViewState;
    Composer: TTuiComposer;
    Status: TTuiStatusInfo;
    Mode: TTuiMode;
    Subview: TTuiSubview;
    Slash: TTuiSlashState;
    Command: TTuiCommandState;
    Todo: TTodoItemArray;
    Plan: string;
    Side: TTuiSideExt;
    PanelsVisible: Boolean;
    { t13j：动画开关。**单源在 reducer**——渲染侧（TuiSession.AnimationsEnabled
      → 状态行 / loop 布帧）直读本字段，不另存镜像，故 /animations 改完即时
      生效、无需 effect 回灌。原先寄居 TSessionClock.AnimEnabled（一个「钟」
      记录里放开关本身就是错位），t13j 一并迁出。 }
    AnimationsEnabled: Boolean;
    { T-34：鼠标接管开关（config `tui.mouse`；关 = 终端不请求鼠标跟踪且
      会话忽略全部鼠标事件）。与 AnimationsEnabled 同属「启动写入、渲染/
      交互直读」的单源，不另存镜像。 }
    MouseEnabled: Boolean;
    { T-34：滚轮单步行数（config `tui.scroll.step`；1..100）。主列与左树
      共用同一值，消掉此前只有 `CODE888_TUI_SCROLL_WHEEL_LINES` 常量的
      「配置键存在但无人读」。 }
    ScrollWheelLines: Integer;
    Tree: TTuiTreeState;
    StatusLine: TTuiStatusLineState;
    { R-B7：未解决失败的状态栏常驻 banner（SetSnapshot 从响应树失败根
      生成，statusbar 直读）。空 = 无失败。与视口/CopyHint TTL 正交。 }
    FailureNote: string;
    { R-B52：项目层待接受放宽规则的常驻提示（SetProjectPendingNote 写、
      statusbar 直读）。空 = 无待接受。与 FailureNote 同层、同无 TTL——
      2 秒 toast 那种只够「看一眼」，用户会在真提示出现前就错过。 }
    ProjectNote: string;
    Fold: TTuiFoldState;
    Modal: TTuiModalState;
    Recent: TTuiRecentState;
    Theme: TTuiThemeState;
    Doctor: TTuiDoctorState;
    { R-B53：项目层放宽规则授权前的审阅面板（模态；Esc 即不授权）。 }
    PermReview: TTuiPermReviewState;
    Mermaid: TTuiMermaidState;
  end;

  { 动作单源为 port（经 uses 可见，无重导出） }
  { Effect：IO 边界（唯一可调 runtime 的出口） }
  TTuiEffectKind = (efNone, efRunRequest, efCancelRun, efListSessions,
    efResumeSession, efNewSession, efContinueRun, efQuit,
    efNeedDirList, efOptimizePrompt, efMermaidSetting, efStatusNote,
    { B3a：confirm 应答（Payload 'approve' = 批准，其余 = 拒绝；末位追加，
      既有序号不动） }
    efAnswerConfirm,
    { Wave 4 刀 13：/review 开变更复核 overlay（loop 侧直调 OpenReviewDiff；
      枚举为内存序、非持久化 ABI；新增插既有尾二值前，既有语义不动） }
    efReviewOpen,
    { M-memo：/memo 开备忘录 overlay（loop 侧直调 MemoOpen；
      枚举为内存序、非持久化 ABI；新增插既有尾二值前，既有语义不动） }
    efMemoOpen,
    { S45b：左栏折叠态落盘（Payload = 归一后的折叠集 JSON，reducer 出、
      loop 转 ITreeFoldPort；工作区桶、跨会话恒定，故只在折叠这一用户
      动作上落盘，不进 tick 泵） }
    efTreeFoldSave,
    { t13o：清 composer **编辑器**。reducer 是纯函数、拿不到 core 的
      IInputEditor（编辑器由 session 持有），所以 etComposer 分支自己只能
      清镜像；镜像一清、真编辑器没清 ⇒ 屏幕上字还在，而判据
      `ComposerDirty` 已经变假，第二次 Esc 连镜像路径都走不到（实测：
      Esc 后 EditorContent='abc' 仍在、Mirror=''）。真源在 session 侧，
      由本效果出 reducer 走 EffectToPort 落地。末位追加，既有序号不动。 }
    efComposerClear,
    { P3-bptui：断点面三效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。
      efBreakpointSet：Payload = TuiBreakpointSetPayloadBuildEx('tool'#10'input'#10'on|off')
      （Enter 显式 on，Space 显式 off，见 P2-52；loop 经 ParseEx 消费显式位）
      → loop 调 IRunPort.BreakpointSetEnabled（管理表 + 推送 runtime）；
      efBreakpointClear：Payload = 断点 Id → IRunPort.BreakpointClear（幂等）；
      efBreakpointList：Payload 空 → ISnapshotPort.BreakpointList，
      行文经 efStatusNote 回显（与 /status 同一条反馈通路，零新通道）。 }
    efBreakpointSet, efBreakpointClear, efBreakpointList,
    { P2-10 jobs slash 只读面（末位追加，既有序号不动；
      efJobsList：Payload 空 → ISnapshotPort.JobsList，
      行文经 SetCopyHint 回显（与断点 list 同一条反馈通路）。 }
    efJobsList,
    { R-B37：/permissions 两效果（末位追加，既有序号不动）。
      efPermissionsList：Payload 空 → ISnapshotPort.PermissionsList，行文经
      SetCopyHint 回显；efPermissionsClear：Payload = 索引（'0'=全清）→
      PermissionsClear，回执行文同通道。 }
    efPermissionsList, efPermissionsClear,
    { R-B51：接受项目层放宽规则（''=列出，'all'=全接受，n=第 n 条）。 }
    { R-B51：接受项目层放宽规则（''=列出，'all'=全接受，n=第 n 条）。 }
    efPermissionsAccept,
    { R-B53：接受**前**的审阅面板（载荷同 efPermissionsAccept：'all' | '<n>'）。
      分两段是因为写盘只该发生在用户点过 Enter 之后——把「打开审阅」和
      「执行接受」合成一个 effect，就又会退回到看着截断文字直接授权。 }
    efPermissionsReview,
    { R-B58：列出**已接受**规则的可滚动面板（载荷空）。理由同 efPermissionsReview：
      状态栏单行会把列表截断（实测 12 条只显示 5 条），用户无法定位索引，
      也就无法用 `/permissions revoke <n>` 撤销。 }
    efPermissionsRevokeList,
    { R-B52：撤销项目层已接受规则（''=列出，'all'=全撤，n=第 n 条）。 }
    efPermissionsRevoke,
    { E2-T1 文件编辑装配三效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI；装配表见 docs/tui/CONTRACT.md §E1.5）。
      efFileOpen：Payload = 相对路径（Files 页非目录行 Enter 出）→ loop 经
      IWorkspacePort.ReadFileText 读回后交会话开编辑页（verdict 门在会话侧）；
      efFileSave：Payload 空 → 会话 SaveBegin 取路径/文本，IRunPort.FileSave
      原子写，回灌 SaveFinished；
      efFileExternalEdit：Payload 空 → 会话 ExternalSeed 取路径/种子，
      IRunPort.ExternalEditRun 只回机械探测位，ExternalEditDecide 裁决。 }
    efFileOpen, efFileSave, efFileExternalEdit,
    { T-23 模型面两效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。
      efModelChoices：Payload 空 → IRunPort.ModelChoices，当前
      provider/model/effort + 族内可用清单经 SetCopyHint 回显；
      efModelSelect：Payload = TuiModelSelectPayloadBuild（model#10effort）
      → IRunPort.SelectModel（校验/落 meta/下发 provider 单源在端口侧），
      成功或失败的回执同一通路回显。 }
    efModelChoices, efModelSelect,
    { T-24 MCP 只读面（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。
      efMcpsList：Payload 空/`status` → IMcpStatusPort.McpStatusNote；
      Payload `list` → McpToolsNote；行文经 SetCopyHint 回显
      （与 /jobs 同一条反馈通路）。 }
    efMcpsList,
    { T-31 workflow 三效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。
      efWorkflowList：Payload 空 → IWorkflowPort.WorkflowListNote；
      efWorkflowStatus：Payload = name（可空）→ WorkflowStatusNote；
      efWorkflowRun：Payload = name → StartWorkflowRun（异步，忙态与 turn
      共用；完成后回执由 loop 每拍经 TakeWorkflowResult 取走）。
      行文一律经 SetCopyHint（与 /mcps 同一条反馈通路）。 }
    efWorkflowList, efWorkflowStatus, efWorkflowRun,
    { T-32 rewind 两效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。
      efRewindInfo：Payload 空 → IRewindPort.RewindUserTurns，回显计数 +
      `/rewind <n>` 用法；efRewindApply：Payload = n → RewindToTurn，
      回执（成功行/忙/越界原因）经 SetCopyHint 同一条反馈通路。 }
    efRewindInfo, efRewindApply,
    { P2-165 主题面两效果（末位追加，既有序号不动；枚举为内存序、非持久化
      ABI）。efThemePreview：Payload=主题别名 → loop 热切换（不落盘）；
      efThemeCommit：Payload=主题别名 → 热切换 + 写用户配置（成功/失败回执
      经 SetCopyHint，与 /model 同一条反馈通路）。 }
    efThemePreview, efThemeCommit,
    { P2-163 终端 doctor 两效果（末位追加，既有序号不动；枚举为内存序、
      非持久化 ABI）。efDoctorDiag：Payload 空 → loop 探测 env/caps 并
      DoctorOpen（纯诊断；opened=False 时回 ok 行）；efDoctorApply：
      Payload 空 → 重算诊断 + 原子写 tmux 持久配置（默认拒绝写只在
      面板 y/Enter 后走到这里），回执经 SetCopyHint。 }
    efDoctorDiag, efDoctorApply,
    { T6.3 B2：编辑器 LSP 命令（命令面板 Enter 派发，Payload = 命令名）。
      与 agent slash 命令**解耦**：不走 TuiCommandParse/SlashPush，由
      keyroute 按名字前缀识别后直接派发，loop 转 FSession.EditorLspCommand。
      末位追加，既有序号不动；枚举为内存序、非持久化 ABI。 }
    efEditorLspCommand);
  TTuiEffect = record
    Kind: TTuiEffectKind;
    Payload: string;
  end;

const
  { 对话模态动作索引（TREE.md §3.2 动作栏；FH-D2-①：会话级 fork/xdiff 前置，
    上下文门控 locate/diff 殿后；尾部隐藏规则不变，值域 9/8/7） }
  kModalActCopy = 0;
  kModalActExport = 1;
  kModalActSearch = 2;   { S43：子树搜索（常显） }
  kModalActFold = 3;
  { P3-bptui：kModalActBreakpoint = 4（调用选择设点；fold 后一位，
    与 fold 内容组相邻；恒显，尾部隐藏只动末两项；close/fork/xdiff/
    locate/diff 后移一位，kModalActCount 9→10）。 }
  kModalActBreakpoint = 4;
  kModalActClose = 5;
  kModalActFork = 6;     { FH-D2-①：会话分叉 picker（恒可见；空候选诚实空态） }
  kModalActXDiff = 7;    { FH-D2-①：跨会话 diff picker（恒可见；空候选诚实空态） }
  kModalActJumpFail = CODE888_TUI_MODAL_ACT_JUMPFAIL; { S39：定位子树首个失败工具（无失败时按掩码隐藏，可见时 no-op） }
  kModalActDiff = CODE888_TUI_MODAL_ACT_DIFF; { S44：子树对比（RootCount<2 时按掩码隐藏） }
  kModalActCount = CODE888_TUI_MODAL_ACT_COUNT;

  { 滚动输入流（刀 20，锚 grok-build `input/mouse.rs`）：分帧 cadence 16ms
    （对齐 grok 重绘 cadence 默认）、同向流合并 gap 80ms（对齐 grok
    STREAM_GAP_MS=80）。单源 CODE888_TUI_SCROLL_FRAME/GAP_SEC。 }
  kScrollFrameSec = CODE888_TUI_SCROLL_FRAME_SEC;
  kScrollGapSec = CODE888_TUI_SCROLL_GAP_SEC;

type
  { slash 命令（CONTRACT §4.1：help/new/resume/continue/cancel/quit/status/compact/panels…） }
  { t13j：tcAnimations 末位追加（既有序号不动）。}
  { P3-bptui：tcBreakpoint 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { P2-10：tcJobs 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { T-23：tcModel 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { T-24：tcMcps 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { T-31：tcWorkflow 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { T-32：tcRewind 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { P2-165：tcTheme 末位追加（既有序号不动；parity 门测自动覆盖）。}
  { P2-166：tcSessions 末位追加（既有序号不动；parity 门测自动覆盖）。}
  TTuiCommand = (tcUnknown, tcHelp, tcNew, tcResume, tcContinue, tcCancel,
    tcQuit, tcStatus, tcCompact, tcPanels, tcOptimize, tcTodo, tcPlan,
    tcMermaid, tcReview, tcAnimations, tcMemo, tcBreakpoint, tcJobs,
    tcModel, tcMcps, tcWorkflow, tcRewind, tcTheme, tcSessions,
    { P2-163：tcDoctor 末位追加（既有序号不动；parity 门测自动覆盖）。 }
    tcDoctor,
    { R-B37：tcPermissions 末位追加（既有序号不动）。 }
    tcPermissions,
    { R-B75：tcPalette 末位追加——命令面板的通用入口（Ctrl+Shift+P 在无
      kitty/modifyOtherKeys 的终端不可送达，见 CONTRACT §126）。 }
    tcPalette);

{ slash 解析：/name [args] → 命令 + 参数（未知命令返回 tcUnknown） }
function TuiCommandParse(const ALine: string): TTuiCommand;

{ 命令 → slash 菜单项文本 }
function TuiCommandName(ACmd: TTuiCommand): string;

{ T-23：/model 参数解析（纯函数，reducer 内单点）。
  语法：`/model`（列清单，由调用方单独识别空参）、`/model <name>`、
  `/model effort <low|medium|high|default>`、`/model <name> effort <...>`。
  令牌 `default` = 清空该层选择并回落下一级来源（CLI > 会话 > 配置/env）。
  返回 False = 语法错误（调用方回 usage 行）；True = 载荷可用
  （AModel/AEffort 可同时为空 = 全部回落）。AResetModel=True 表示清除
  模型选择（`/model default`）；AModel 为空且 AResetModel=False = 只改 effort；
  AEffortGiven=False = 保留当前强度。 }
function TuiModelArgsParse(const AArgs: string; out AModel, AEffort: string;
  out AResetModel, AEffortGiven: Boolean): Boolean;

{ R-B78：`/model` 的「列清单」子式判定（纯函数，reducer 内单点）。
  与 `/jobs list`、`/mcps list`、`/workflow list`、`/breakpoint list` 的
  词表一致：空参 / `list` / `status` 都表示「列出当前与可选」，**不当作
  模型名**。旧实现把 `list` 当模型名静默切换（状态行变成 `model=list`）；
  同一个词在别的命令里是「列清单」、在这里是「切换」，是 CLI 面不一致的
  真坑。真模型名 → False（仍走 TuiModelArgsParse）。 }
function TuiModelListRequested(const AArgs: string): Boolean;

{ T-23：选择载荷编解码（model#10effort#10reset#10effort_given；各段可空，
  故不用逗号分隔）。 }
function TuiModelSelectPayloadBuild(const AModel, AEffort: string;
  AResetModel, AEffortGiven: Boolean): string;
procedure TuiModelSelectPayloadParse(const APayload: string;
  out AModel, AEffort: string; out AResetModel, AEffortGiven: Boolean);

{ T-31：/workflow 子命令解析（纯函数，reducer 内单点）。
  语法：`list`、`status`、`status <name>`、`run <name>`；未知/多词 = False
  （调用方回 usage 行）。空参由调用方单独识别为 list。 }
function TuiWorkflowArgsParse(const AArgs: string; out ASub, AName: string):
  Boolean;

{ T-32：/rewind 参数解析（纯函数）。语法：非负整数 n（保留前 n 个 user
  turn；0 = 丢弃全部 turn）；空/非整数/负数 = False（调用方回 usage 行）。 }
function TuiRewindArgParse(const AArgs: string; out ATurn: Integer): Boolean;

{ 状态条/剪贴板/计时单源见状态域单元（经 uses 直用） }

{ 初始状态 }
function TuiStateInit: TTuiState;

{ t10 强类型消息（加法；规范入口载荷）。Text 为固定段托管串载荷
  （str 类动作；空串零分配无堆拷）；variant 段为 ordinal 联合体载荷
  （int 类动作各 case 同址共享 8 字节，零堆零拷；别名按 ta* 语义命名）。
  string 不进 variant：托管串入 union 会误释（资源安全）。
  构造一律经下方 TuiMsg* 助手（按 ta* 分载荷，编译期配对）；
  裸字段仅 TuiMsgFromLegacy（COMPAT 桥）与 TuiDispatchMsg（规范实现）读写。 }
type
  TTuiMsg = record
  Action: TTuiAction;
  Text: string;
  case Integer of
    0: (Arg: Int64);
    1: (Delta: Int64);
    2: (Row: Int64);
    3: (Size: Int64);
    4: (Dir: Int64);
    5: (Index: Int64);
    6: (Count: Int64);
    7: (Act: Int64);
end;

{ 分域访问器（值快照读 + Apply 回写；引用计数浅拷无深拷；统一经此处拿域切面） }
function TuiNavDomain(const AState: TTuiState): TTuiNavDomain; inline;
procedure TuiNavDomainApply(var AState: TTuiState; const ADomain: TTuiNavDomain); inline;
function TuiEditDomain(const AState: TTuiState): TTuiEditDomain; inline;
procedure TuiEditDomainApply(var AState: TTuiState; const ADomain: TTuiEditDomain); inline;
function TuiDialogDomain(const AState: TTuiState): TTuiDialogDomain; inline;
procedure TuiDialogDomainApply(var AState: TTuiState; const ADomain: TTuiDialogDomain); inline;
function TuiStatusDomain(const AState: TTuiState): TTuiStatusDomain; inline;
procedure TuiStatusDomainApply(var AState: TTuiState; const ADomain: TTuiStatusDomain); inline;

{ 强类型构造（各载荷类一一对应；const 串零堆拷，空串 nil） }
function TuiMsgSimple(AAction: TTuiAction): TTuiMsg; inline;
function TuiMsgScrollBy(ADelta: Int64): TTuiMsg; inline;
function TuiMsgScrollToRow(ARow: Int64): TTuiMsg; inline;
function TuiMsgWrapWidth(AWidth: Int64): TTuiMsg; inline;
function TuiMsgLayout(AHeight: Int64): TTuiMsg; inline;
function TuiMsgComposerMove(ADir: Int64): TTuiMsg; inline;
function TuiMsgToggleFold(AIndex: Int64): TTuiMsg; inline;
function TuiMsgSlashNext(ACount: Int64): TTuiMsg; inline;
function TuiMsgSlashPrev(ACount: Int64): TTuiMsg; inline;
function TuiMsgModalSelNext(ACount: Int64): TTuiMsg; inline;
function TuiMsgModalSelPrev(ACount: Int64): TTuiMsg; inline;
function TuiMsgModalAction(AAct: Int64): TTuiMsg; inline;
function TuiMsgRecentSelNext(ACount: Int64): TTuiMsg; inline;
function TuiMsgRecentSelPrev(ACount: Int64): TTuiMsg; inline;
function TuiMsgTreeSelNext(ACount: Int64): TTuiMsg; inline;
function TuiMsgTreeSelPrev(ACount: Int64): TTuiMsg; inline;
function TuiMsgTreeHome(ACount: Int64): TTuiMsg; inline;
function TuiMsgTreeEnd(ACount: Int64): TTuiMsg; inline;
function TuiMsgTreeToggleProject(const AKey: string): TTuiMsg; inline;
function TuiMsgTreeSelAt(AIndex: Int64): TTuiMsg; inline;
{ SESSION-TREE 搜索：设过滤串（Text 载荷；空串 = 清空）}
function TuiMsgTreeFilterSet(const AFilter: string): TTuiMsg; inline;
function TuiMsgFilePaneNext: TTuiMsg; inline;
function TuiMsgFilePanePrev: TTuiMsg; inline;
function TuiMsgTypeChar(const ACh: string): TTuiMsg; inline;
function TuiMsgSlashTab(const AName: string): TTuiMsg; inline;
function TuiMsgSlashCommand(const ACmd: string): TTuiMsg; inline;
function TuiMsgToggleTreeFold(const AId: string): TTuiMsg; inline;
function TuiMsgModalOpen(const ARoot: string): TTuiMsg; inline;
function TuiMsgRecentAction(const AId: string): TTuiMsg; inline;
{ 旧载荷 → 强类型（t10 COMPAT 桥单源；int/str/none 按动作类分流；未知类默认空） }
function TuiMsgFromLegacy(AAction: TTuiAction; AArg: Int64; const AArgStr: string): TTuiMsg;

{ Dispatch：Action → 同步状态 + Effects（纯函数；无 IO）。
  效果数组最大 4（调用方保证容量）。返回 effect 数。
  ANowSec < 0 = 立即模式（不滚动流，直接改 offset；测试直调/动画禁用）；
  ANowSec >= 0 = 滚动输入流模式（taScrollBy/taScrollToRow 进流，16ms 分帧）。 }
function TuiDispatchMsg(var AState: TTuiState; const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer;

{ 滚动流推进（刀 20，纯函数）：按 16ms cadence 分帧逼近 Target（半视口/帧
  上限）；剩余 ≤ 1 cadence → 落地。返回 offset 是否变化。loop 每 tick 调；
  流结束（Active=false）后不再推进。 }
function TuiAdvanceScroll(var AState: TTuiState; ANowSec: Double): Boolean;
{ B14：模态子态清零单源（Open/Close 共用；Root/Sel 归属调用方） }
procedure ResetModalState(var AModal: TTuiModalState);

implementation

function TuiCommandParse(const ALine: string): TTuiCommand;
var
  LName: string;
  LPos: Integer;
begin
  Result := tcUnknown;
  if (System.Length(ALine) = 0) or (ALine[1] <> '/') then
    Exit;
  LPos := 2;
  while (LPos <= System.Length(ALine)) and (ALine[LPos] <> ' ') do
    Inc(LPos);
  LName := System.Copy(ALine, 2, LPos - 2);
  if LName = 'palette' then Result := tcPalette
  else if LName = 'help' then Result := tcHelp
  else if LName = 'new' then Result := tcNew
  else if LName = 'resume' then Result := tcResume
  else if LName = 'continue' then Result := tcContinue
  else if LName = 'cancel' then Result := tcCancel
  else if LName = 'quit' then Result := tcQuit
  else if LName = 'status' then Result := tcStatus
  else if LName = 'compact' then Result := tcCompact
  else if LName = 'panels' then Result := tcPanels
  else if LName = 'optimize' then Result := tcOptimize
  else if LName = 'todo' then Result := tcTodo
  else if LName = 'plan' then Result := tcPlan
  else if LName = 'mermaid' then Result := tcMermaid
  else if LName = 'review' then Result := tcReview
  else if LName = 'animations' then Result := tcAnimations
  else if LName = 'memo' then Result := tcMemo
  else if LName = 'breakpoint' then Result := tcBreakpoint
  else if LName = 'jobs' then Result := tcJobs
  else if LName = 'model' then Result := tcModel
  else if LName = 'mcps' then Result := tcMcps
  else if LName = 'workflow' then Result := tcWorkflow
  else if LName = 'rewind' then Result := tcRewind
  else if LName = 'theme' then Result := tcTheme
  else if LName = 'sessions' then Result := tcSessions
  else if LName = 'doctor' then Result := tcDoctor
  else if LName = 'permissions' then Result := tcPermissions;
end;

function TuiModelListRequested(const AArgs: string): Boolean;
var
  L: string;
begin
  { T7：`System.Delete` 不在 check-modules 的内建白名单，用 Copy 切片。 }
  L := AArgs;
  while (System.Length(L) > 0) and (L[1] = ' ') do
    L := System.Copy(L, 2, System.Length(L) - 1);
  while (System.Length(L) > 0) and (L[System.Length(L)] = ' ') do
    L := System.Copy(L, 1, System.Length(L) - 1);
  Result := (L = '') or (L = 'list') or (L = 'status');
end;

function TuiModelArgsParse(const AArgs: string; out AModel,
  AEffort: string; out AResetModel, AEffortGiven: Boolean): Boolean;
var
  LTok: TStringArray;
  LCount: Integer;

  { 'default' = 回落下一级来源（空串语义）；其余原样交给端口校验。 }
  function Normalize(const AValue: string): string;
  begin
    if AValue = 'default' then
      Result := ''
    else
      Result := AValue;
  end;

begin
  AModel := '';
  AEffort := '';
  AResetModel := False;
  AEffortGiven := False;
  Result := False;
  LTok := StringsSplit(Trim(AArgs), ' ', True);
  LCount := System.Length(LTok);
  if LCount = 0 then
    Exit;
  if LTok[0] = 'effort' then
  begin
    if LCount <> 2 then
      Exit;
    AEffort := Normalize(LTok[1]);
    AEffortGiven := True;
  end
  else
  begin
    if Normalize(LTok[0]) = '' then
      AResetModel := True
    else
      AModel := Normalize(LTok[0]);
    if (LCount >= 2) and (LTok[1] = 'effort') then
    begin
      if LCount <> 3 then
        Exit;
      AEffort := Normalize(LTok[2]);
      AEffortGiven := True;
    end
    else if LCount = 2 then
    begin
      AEffort := Normalize(LTok[1]);
      AEffortGiven := True;
    end
    else if LCount > 2 then
      Exit;
  end;
  Result := True;
end;

function TuiWorkflowArgsParse(const AArgs: string; out ASub,
  AName: string): Boolean;
var
  LTok: TStringArray;
  LCount: Integer;
begin
  ASub := '';
  AName := '';
  Result := False;
  LTok := StringsSplit(Trim(AArgs), ' ', True);
  LCount := System.Length(LTok);
  if LCount = 1 then
  begin
    if LTok[0] = 'list' then
      ASub := 'list'
    else if LTok[0] = 'status' then
      ASub := 'status'
    else
      Exit;
  end
  else if LCount = 2 then
  begin
    if LTok[0] = 'status' then
    begin
      ASub := 'status';
      AName := LTok[1];
    end
    else if LTok[0] = 'run' then
    begin
      ASub := 'run';
      AName := LTok[1];
    end
    else
      Exit;
  end
  else
    Exit;
  Result := True;
end;

function TuiRewindArgParse(const AArgs: string; out ATurn: Integer): Boolean;
var
  S: string;
  N, E: Integer;
begin
  ATurn := 0;
  S := Trim(AArgs);
  if S = '' then
    Exit(False);
  N := 0;
  Val(S, N, E);
  if (E <> 0) or (N < 0) then
    Exit(False);
  ATurn := N;
  Result := True;
end;

function TuiModelSelectPayloadBuild(const AModel, AEffort: string;
  AResetModel, AEffortGiven: Boolean): string;
begin
  Result := AModel + #10 + AEffort + #10;
  if AResetModel then
    Result := Result + '1'
  else
    Result := Result + '0';
  if AEffortGiven then
    Result := Result + '1'
  else
    Result := Result + '0';
end;

procedure TuiModelSelectPayloadParse(const APayload: string;
  out AModel, AEffort: string; out AResetModel, AEffortGiven: Boolean);
var
  LPos: Integer;
  LRest, LFlags: string;
begin
  AModel := '';
  AEffort := '';
  AResetModel := False;
  AEffortGiven := False;
  LRest := APayload;
  LPos := System.Pos(#10, LRest);
  if LPos = 0 then
  begin
    AModel := LRest;
    Exit;
  end;
  AModel := System.Copy(LRest, 1, LPos - 1);
  LRest := System.Copy(LRest, LPos + 1, MaxInt);
  LPos := System.Pos(#10, LRest);
  if LPos = 0 then
  begin
    AEffort := LRest;
    Exit;
  end;
  AEffort := System.Copy(LRest, 1, LPos - 1);
  LFlags := System.Copy(LRest, LPos + 1, MaxInt);
  AResetModel := (System.Length(LFlags) >= 1) and (LFlags[1] = '1');
  AEffortGiven := (System.Length(LFlags) >= 2) and (LFlags[2] = '1');
end;

function TuiCommandName(ACmd: TTuiCommand): string;
begin
  case ACmd of
    tcPalette: Result := '/palette';
    tcHelp: Result := '/help';
    tcNew: Result := '/new';
    tcResume: Result := '/resume <session>';
    tcSessions: Result := '/sessions';
    tcContinue: Result := '/continue';
    tcCancel: Result := '/cancel';
    tcQuit: Result := '/quit';
    tcStatus: Result := '/status';
    tcCompact: Result := '/compact';
    tcPanels: Result := '/panels';
    tcOptimize: Result := '/optimize';
    tcTodo: Result := '/todo';
    tcPlan: Result := '/plan';
    tcMermaid: Result := '/mermaid [auto|on|off]';
    tcReview: Result := '/review';
    tcMemo: Result := '/memo';
    tcAnimations: Result := '/animations [on|off]';
    tcBreakpoint: Result := '/breakpoint [list|clear <id>]';
    tcJobs: Result := '/jobs [list]';
    tcPermissions: Result := '/permissions [list|clear <n|all>]';
    tcModel: Result := '/model [name] [effort low|medium|high]';
    tcMcps: Result := '/mcps [list|status]';
    tcWorkflow: Result := '/workflow [list|status [name]|run <name>]';
    tcRewind: Result := '/rewind <n>';
    tcTheme: Result := '/theme [list|<name>]';
    tcDoctor: Result := '/doctor';
    else Result := 'unknown';
  end;
end;

{ 状态域封装经 uses 直用（无本单元转发） }

function TuiStateInit: TTuiState;
begin
  Result := Default(TTuiState);
  Result.Snap := TuiSnapHandleInit();
  Result.View.Mode := smFollow;
  Result.Composer.Input := TInputState.Empty;
  Result.Composer.Active := True;
  Result.Subview := svComposer;
  Result.Mode := tmNormal;
  { K76：写侧单源——并入 runtime 词表（AgentStateToStr 'Idle'） }
  Result.Status.State := 'Idle';
  Result.PanelsVisible := True;
  { t13j：Default() 把 Boolean 归零，动画默认**开**（UX §1.1 建议默认开），
    必须显式置位——忘了就是「默认关」的静默回归。 }
  Result.AnimationsEnabled := True;
  { T-34：同一条零值陷阱——鼠标默认开、滚轮默认 3 行，必须显式置位。 }
  Result.MouseEnabled := True;
  Result.ScrollWheelLines := CODE888_TUI_SCROLL_WHEEL_LINES;
  Result.Tree.Sel := 0;
  Result.Tree.Filter := '';
  { P2-165：launch 在会话创建后按配置解析终值覆写 Current；此处给可用的
    缺省名，保证未走 launch 的单测/嵌入装配下 /theme 判据也自洽。 }
  Result.Theme.Current := TuiThemeName(ttGrokNight);
  { K102：状态行运行时态初值——builtin + 空 items（渲染层默认全套兜底） }
  Result.StatusLine.Mode := slmBuiltin;
  Result.StatusLine.Padding := 0;
end;

{ 滚动推进委托视图域（无本单元包装；值语义） }

{ t10 加法实现（纯函数；无堆分配；值复制） }
function TuiSnapHandleInit: TTuiSnapHandle;
begin
  Result.Id := 0;
  Result.Gen := 0;
end;

function TuiSnapHandleIsEmpty(const AHandle: TTuiSnapHandle): Boolean;
begin
  Result := AHandle.Id = 0;
end;

function TuiSnapHandleFromId(AId: UInt64; AGen: Int64 = 0): TTuiSnapHandle;
begin
  Result.Id := AId;
  Result.Gen := AGen;
end;

function TuiSnapHandleToId(const AHandle: TTuiSnapHandle): UInt64;
begin
  Result := AHandle.Id;
end;

function TuiNavDomain(const AState: TTuiState): TTuiNavDomain;
begin
  Result.View := AState.View;
  Result.Fold := AState.Fold;
  Result.Mermaid := AState.Mermaid;
  Result.PanelsVisible := AState.PanelsVisible;
  Result.Tree := AState.Tree;
end;

procedure TuiNavDomainApply(var AState: TTuiState; const ADomain: TTuiNavDomain);
begin
  AState.View := ADomain.View;
  AState.Fold := ADomain.Fold;
  AState.Mermaid := ADomain.Mermaid;
  AState.PanelsVisible := ADomain.PanelsVisible;
  AState.Tree := ADomain.Tree;
end;

function TuiEditDomain(const AState: TTuiState): TTuiEditDomain;
begin
  Result.Composer := AState.Composer;
  Result.Slash := AState.Slash;
  Result.Mode := AState.Mode;
  Result.Subview := AState.Subview;
end;

procedure TuiEditDomainApply(var AState: TTuiState; const ADomain: TTuiEditDomain);
begin
  AState.Composer := ADomain.Composer;
  AState.Slash := ADomain.Slash;
  AState.Mode := ADomain.Mode;
  AState.Subview := ADomain.Subview;
end;

function TuiDialogDomain(const AState: TTuiState): TTuiDialogDomain;
begin
  Result.Modal := AState.Modal;
  Result.Recent := AState.Recent;
  Result.Side := AState.Side;
end;

procedure TuiDialogDomainApply(var AState: TTuiState; const ADomain: TTuiDialogDomain);
begin
  AState.Modal := ADomain.Modal;
  AState.Recent := ADomain.Recent;
  AState.Side := ADomain.Side;
end;

function TuiStatusDomain(const AState: TTuiState): TTuiStatusDomain;
begin
  Result.Status := AState.Status;
  Result.StatusLine := AState.StatusLine;
end;

procedure TuiStatusDomainApply(var AState: TTuiState; const ADomain: TTuiStatusDomain);
begin
  AState.Status := ADomain.Status;
  AState.StatusLine := ADomain.StatusLine;
end;

function TuiMsgSimple(AAction: TTuiAction): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := AAction;
end;

function TuiMsgScrollBy(ADelta: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taScrollBy;
  Result.Delta := ADelta;
end;

function TuiMsgScrollToRow(ARow: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taScrollToRow;
  Result.Row := ARow;
end;

function TuiMsgWrapWidth(AWidth: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taWrapWidth;
  Result.Size := AWidth;
end;

function TuiMsgLayout(AHeight: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taLayout;
  Result.Size := AHeight;
end;

function TuiMsgComposerMove(ADir: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taComposerMove;
  Result.Dir := ADir;
end;

function TuiMsgToggleFold(AIndex: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taToggleFold;
  Result.Index := AIndex;
end;

function TuiMsgSlashNext(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taSlashNext;
  Result.Count := ACount;
end;

function TuiMsgSlashPrev(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taSlashPrev;
  Result.Count := ACount;
end;

function TuiMsgModalSelNext(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taModalSelNext;
  Result.Count := ACount;
end;

function TuiMsgModalSelPrev(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taModalSelPrev;
  Result.Count := ACount;
end;

function TuiMsgModalAction(AAct: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taModalAction;
  Result.Act := AAct;
end;

function TuiMsgRecentSelNext(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taRecentSelNext;
  Result.Count := ACount;
end;

function TuiMsgRecentSelPrev(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taRecentSelPrev;
  Result.Count := ACount;
end;

function TuiMsgTreeSelNext(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeSelNext;
  Result.Count := ACount;
end;

function TuiMsgTreeSelPrev(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeSelPrev;
  Result.Count := ACount;
end;

function TuiMsgTreeHome(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeHome;
  Result.Count := ACount;
end;

function TuiMsgTreeEnd(ACount: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeEnd;
  Result.Count := ACount;
end;

function TuiMsgTreeToggleProject(const AKey: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeToggleProject;
  Result.Text := AKey;
end;

function TuiMsgTreeSelAt(AIndex: Int64): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeSelAt;
  Result.Index := AIndex;
end;

function TuiMsgTreeFilterSet(const AFilter: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTreeFilterSet;
  Result.Text := AFilter;
end;

function TuiMsgFilePaneNext: TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taFilePaneNext;
end;

function TuiMsgFilePanePrev: TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taFilePanePrev;
end;

function TuiMsgTypeChar(const ACh: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taTypeChar;
  Result.Text := ACh;
end;

function TuiMsgSlashTab(const AName: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taSlashTab;
  Result.Text := AName;
end;

function TuiMsgSlashCommand(const ACmd: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taSlashCommand;
  Result.Text := ACmd;
end;

function TuiMsgToggleTreeFold(const AId: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taToggleTreeFold;
  Result.Text := AId;
end;

function TuiMsgModalOpen(const ARoot: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taModalOpen;
  Result.Text := ARoot;
end;

function TuiMsgRecentAction(const AId: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := taRecentAction;
  Result.Text := AId;
end;

function TuiMsgFromLegacy(AAction: TTuiAction; AArg: Int64; const AArgStr: string): TTuiMsg;
begin
  Result := Default(TTuiMsg);
  Result.Action := AAction;
  case AAction of
    taScrollBy, taScrollToRow, taWrapWidth, taLayout, taComposerMove,
    taToggleFold, taSlashNext, taSlashPrev, taModalSelNext, taModalSelPrev,
    taModalAction, taRecentSelNext, taRecentSelPrev,
    taTreeSelNext, taTreeSelPrev, taTreeHome, taTreeEnd, taTreeSelAt:
      Result.Arg := AArg;
    taTypeChar, taSlashTab, taSlashCommand, taToggleTreeFold, taModalOpen,
    taRecentAction, taTreeToggleProject, taTreeFilterSet:
      Result.Text := AArgStr;
  end;
end;

{ B14：模态子态清零单源（Open/Close 共用；Root/Sel 归属调用方——Open 置根
  选首项，Close 清根保选中，新子态只加此处一处）。 }
procedure ResetModalState(var AModal: TTuiModalState);
begin
  { R-B66：滚动偏移必须归零——否则上一个模态的页位置会漏到下一个根上
    （门 `reopen starts at top` 守这条）。 }
  AModal.Top := 0;
  AModal.Search := '';
  AModal.SearchSel := 0;
  AModal.SearchOpen := False;
  AModal.DiffOpen := False;
  AModal.DiffResult := False;
  AModal.DiffSel := 0;
  AModal.DiffResSel := 0;
  AModal.ForkOpen := False;
  AModal.ForkSel := 0;
  AModal.BpOpen := False;
  AModal.BpSel := 0;
  AModal.XOpen := False;
  AModal.XSel := 0;
  AModal.XResult := False;
  AModal.XResSel := 0;
end;

function TuiAdvanceScroll(var AState: TTuiState; ANowSec: Double): Boolean;
begin
  Result := ViewAdvanceScroll(AState.View, ANowSec);
end;

function TuiDispatchMsg(var AState: TTuiState; const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect; ANowSec: Double = -1): Integer;

  procedure Push(const AKind: TTuiEffectKind; const APayload: string);
  begin
    if Result < System.Length(AEffects) then
    begin
      AEffects[Result].Kind := AKind;
      AEffects[Result].Payload := APayload;
    end;
    Inc(Result);
  end;

  { R-B75：命令面板开/关单源（taCommandPalette 与 /palette 共用）。 }
  procedure PaletteOpen(var AState: TTuiState);
  begin
    AState.Command.Open := True;
    AState.Command.Filter := '';
    AState.Command.Sel := 0;
    AState.Command.HelpOpen := False;
  end;

  { S27：slash 命令统一执行点（Enter 提交 / 菜单选定共用） }
  procedure SlashPush(const ACmd: string; out AKeepMenu: Boolean);
  var
    LArg: string;
    LToks: TStringArray;
    LItems: TStatusLineItemArray;
    LParsedTok: TStatusLineItem;
    LNames: string;
    LValid: Boolean;
    LI2: Integer;
    LModel: string;
    LEffort: string;
    LResetModel: Boolean;
    LEffortGiven: Boolean;
    LSub, LWorkflowName: string;
    LRewindTurn: Integer;
    LPermOp: code888.tui.port.TTuiPermissionsOp;
    LPermIndex: Integer;
    LThemeId: TTuiThemeId;
  begin
    AKeepMenu := False;
    case TuiCommandParse(ACmd) of
      tcQuit: Push(efQuit, '');
      tcStatus:
        { K102：状态行运行时切换（挂账「交互 toggle」清偿；无参切换范式
          对齐刀 38 /mermaid）。会话唯一真源=AState.StatusMode/Items；
          反馈经 efStatusNote → loop SetCopyHint 状态行前插段。旧「无参=
          RequestStatus 刷新」退役：可见性切换后快照数据即时在屏，刷新由
          既有快照推送承担。段集宽容解析复用刀 40 ParseStatusLineItems；
          全未知保持现段集并回合法名单。 }
        begin
          LArg := System.Copy(ACmd, 8, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
          begin
            if AState.StatusLine.Mode = slmBuiltin then
            begin
              AState.StatusLine.Mode := slmOff;
              Push(efStatusNote, 'status line off');
            end
            else
            begin
              AState.StatusLine.Mode := slmBuiltin;
              Push(efStatusNote, 'status line on');
            end;
          end
          else if LArg = 'off' then
          begin
            AState.StatusLine.Mode := slmOff;
            Push(efStatusNote, 'status line off');
          end
          else if (LArg = 'on') or (LArg = 'builtin') then
          begin
            AState.StatusLine.Mode := slmBuiltin;
            Push(efStatusNote, 'status line on');
          end
          else
          begin
            LToks := StringsSplit(LArg, ',', True);
            for LI2 := 0 to System.Length(LToks) - 1 do
              LToks[LI2] := Trim(LToks[LI2]);
            { 全未知前置门：清单解析对空结果有「默认全套」兜底（刀 40 TOML 语义），不能当无效信号——有效性以单 token 判定为准 }
            LValid := False;
            for LI2 := 0 to System.Length(LToks) - 1 do
              if TryParseStatusLineItem(LToks[LI2], LParsedTok) then
                LValid := True;
            if LValid then
            begin
              LItems := ParseStatusLineItems(LToks);
              AState.StatusLine.Mode := slmBuiltin;
              AState.StatusLine.Items := LItems;
              LNames := '';
              for LI2 := 0 to System.Length(LItems) - 1 do
              begin
                if LI2 > 0 then
                  LNames := LNames + ' ';
                LNames := LNames + StatusLineItemName(LItems[LI2]);
              end;
              Push(efStatusNote, 'status: ' + LNames);
            end
            else
              Push(efStatusNote, 'status: unknown segment(s) — state|' +
                'session|cwd|ws|budget|timer|command');
          end;
        end;
      tcResume:
        { S24：`/resume`（无参）→ 会话 picker；带参直接恢复 }
        if System.Copy(ACmd, 9, MaxInt) = '' then
          Push(efListSessions, '')
        else
          Push(efResumeSession, System.Copy(ACmd, 9, MaxInt));
      tcSessions:
        { P2-166：只读名册；载荷标模式，loop 据此选 roster 注入面 }
        Push(efListSessions, 'roster');
      tcContinue: Push(efContinueRun, '');
      tcNew: Push(efNewSession, '');
      tcCancel: Push(efCancelRun, '');
      tcOptimize:
        { S33b：参数 = 被优化文本（剥 '/optimize' 前缀）；空 → 仅提示 }
        begin
          LArg := System.Copy(ACmd, 10, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
            AState.Composer.OptimizeHint := '优化先输入内容'
          else
          begin
            AState.Composer.Optimizing := True;
            AState.Composer.OptimizeHint := '';
            Push(efOptimizePrompt, LArg);
          end;
        end;
      tcCompact:
        { S37：一键折叠全部（S12 折叠语义；清展开集 = 全部收起） }
        AState.Fold.Expanded := nil;
      tcPanels: AState.PanelsVisible := not AState.PanelsVisible;
      tcTodo: AState.Subview := svTodo;   { 刀 22: /todo 直达待办视图 }
      tcPlan: AState.Subview := svPlan;   { 刀 22: /plan 直达计划视图 }
      tcMermaid:
        { 刀 38：/mermaid [auto|on|off]——render_mermaid 设置（锚 grok
          settings `[ui].render_mermaid` 枚举 auto/on/off）。无参 = auto↔off
          切换（on ≡ auto 显示同效，循环经 on 无感知收益）；带参显式三值。
          reducer 改状态即时生效（后续投影随新设置）；efMermaidSetting 触发
          既有块重投影（off 去 affordance 行）。 }
        begin
          LArg := System.Copy(ACmd, 9, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
          begin
            if AState.Mermaid.Render = rmAuto then
              AState.Mermaid.Render := rmOff
            else
              AState.Mermaid.Render := rmAuto;
          end
          else
            AState.Mermaid.Render := ParseRenderMermaid(LArg);
          Push(efMermaidSetting, RenderMermaidToStr(AState.Mermaid.Render));
        end;
      tcReview:
        { Wave 4 刀 13：/review 开变更复核 overlay（effect 经 loop 直调
          OpenReviewDiff；session-accept 记忆命中时只开空态提示行） }
        Push(efReviewOpen, '');
      tcTheme:
        { P2-165：裸 /theme 开 picker（Enter=应用并保存 / Esc=还原）；
          list 列当前+全集；具名走 commit（落盘 + 回执）。 }
        begin
          LArg := System.Copy(ACmd, 7, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
          begin
            if not TuiThemeIdOfAlias(AState.Theme.Current, LThemeId) then
              LThemeId := ttGrokNight;
            AState.Theme.PickerSel := TuiThemeIndexOf(LThemeId);
            AState.Theme.Original := TuiThemeName(LThemeId);
            AState.Recent.Open := False;
            AState.Theme.PickerOpen := True;
          end
          else if LArg = 'list' then
          begin
            LNames := 'theme: ' + AState.Theme.Current;
            for LI2 := 0 to TuiThemeCount - 1 do
              LNames := LNames + ' | ' + TuiThemeName(TuiThemeAt(LI2));
            Push(efStatusNote, LNames);
          end
          else if TuiThemeIdOfAlias(LArg, LThemeId) then
            Push(efThemeCommit, TuiThemeName(LThemeId))
          else
            Push(efStatusNote, 'usage: /theme [list|<name>]');
        end;
      tcMemo:
        { M-memo：/memo 开备忘录 overlay（effect 经 loop 转会话 memo 控制器；
          reducer 只发效果，不持任何 memo 态——memo 态全在 memoctl 瞬态；
          命令枚举末位，既有命令语义不动） }
        Push(efMemoOpen, '');
      tcDoctor:
        { P2-163：/doctor 只做预览（loop 探测 env/caps 后开面板）；
          文件写入必须由面板 y/Enter 再发 efDoctorApply——reducer 不碰 IO。 }
        Push(efDoctorDiag, '');
      tcBreakpoint:
        { P3-bptui：/breakpoint 参数式（裸词 ≡ list；`set` 开调用选择器；
          `clear <id>` 幂等清除）。
          set 不走参数式（tool+input 原文手输必错形）→ 只开 Bp picker
          （候选在 session 分发后重建，与 fork 同形；须先开某条对话，
          否则回执指引）。
          list/clear 发窄口效果（loop 转运行/快照端口；失败回执经
          efStatusNote，与 /status 同一条反馈通路）；未知子式给用法行。 }
        begin
          LArg := System.Copy(ACmd, 12, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = 'set' then
          begin
            if AState.Modal.Root <> '' then
            begin
              AState.Modal.SearchOpen := False;
              AState.Modal.Search := '';
              AState.Modal.SearchSel := 0;
              AState.Modal.DiffOpen := False;
              AState.Modal.DiffResult := False;
              AState.Modal.DiffSel := 0;
              AState.Modal.DiffResSel := 0;
              AState.Modal.ForkOpen := False;
              AState.Modal.ForkSel := 0;
              AState.Modal.BpOpen := False;
              AState.Modal.BpSel := 0;
              AState.Modal.XOpen := False;
              AState.Modal.XResult := False;
              AState.Modal.XSel := 0;
              AState.Modal.XResSel := 0;
              AState.Modal.BpOpen := True;
              AState.Modal.BpSel := 0;
            end
            else
              Push(efStatusNote, 'breakpoint: open a dialog first');
          end
          else if (LArg = '') or (LArg = 'list') then
            Push(efBreakpointList, '')
          else if System.Copy(LArg, 1, 6) = 'clear ' then
          begin
            System.Delete(LArg, 1, 6);
            while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
              System.Delete(LArg, 1, 1);
            if LArg = '' then
              Push(efStatusNote, 'usage: /breakpoint [list|clear <id>]')
            else
              Push(efBreakpointClear, LArg);
          end
          else
            Push(efStatusNote, 'usage: /breakpoint [list|clear <id>]');
        end;
      tcPermissions:
        { R-B37：本会话 always 授权驾驶舱。裸词/list 列举；
          clear <n|all> 撤销；语法错给用法行（不静默）。 }
        begin
          LArg := Trim(System.Copy(ACmd, 13, MaxInt));
          if not code888.tui.port.TuiPermissionsArgsParse(LArg, LPermOp,
            LPermIndex) then
            Push(efStatusNote,
              'usage: /permissions [list|clear <n|all>|accept [all|<n>]|revoke [all|<n>]]')
          else if LPermOp = code888.tui.port.plList then
            Push(efPermissionsList, '')
          else if LPermOp = code888.tui.port.plAccept then
            { R-B53：接受前必须审阅。`accept <n>` / `accept all` 原本直接
              写盘生效，而状态栏是单行按列截断的——用户看着被 `…` 切掉的
              半条规则就给出跨会话持久放行，等于盲授权。
              这里改为先开审阅面板（键位独占），Enter/y 才真正发 effect。
              `accept`（裸词）仍是纯列举，不写盘。 }
            if LArg = 'accept' then
              Push(efPermissionsAccept, '')
            else
            begin
              { 正文由 loop 侧用待接受清单填充（app 是纯 reducer，不碰
                运行时窄口）。这里只标记「要审阅第 n 条 / 全部」。 }
              if LArg = 'accept all' then
                Push(efPermissionsReview, 'all')
              else
                Push(efPermissionsReview, IntToStr(LPermIndex));
            end
          else if LPermOp = code888.tui.port.plRevoke then
            { R-B52：撤销已接受（'' 列出，'all' → 'all'，n → n）。 }
            if code888.tui.port.TuiPermissionsRevokeWantsPanel(LArg) then
              { R-B58：裸词开可滚动面板——状态栏截断会让用户看不到第 6 条
                以后，无从选择要撤销哪条（`revoke all` / `<n>` 仍走原路）。
                判定单源在 tui.port（可直测）。 }
              Push(efPermissionsRevokeList, '')
            else if LArg = 'revoke all' then
              Push(efPermissionsRevoke, 'all')
            else
              Push(efPermissionsRevoke, IntToStr(LPermIndex))
          else
            Push(efPermissionsClear, IntToStr(LPermIndex));
        end;
      tcJobs:
        { P2-10：/jobs 只读面参数式（裸词/`list` ≡ 快照只读；未知子式
          给用法行；与 /breakpoint list 同一条反馈通路）。 }
        begin
          LArg := System.Copy(ACmd, 6, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if (LArg = '') or (LArg = 'list') then
            Push(efJobsList, '')
          else
            Push(efStatusNote, 'usage: /jobs [list]');
        end;
      tcModel:
        { T-23：`/model`（无参）列当前 provider/model/effort + 族内可用清单；
          带参切换（模型名与/或 effort）。校验在端口侧单源（含族不匹配与
          非法 effort 的 fail-fast 文案），本 reducer 只做语法切分。 }
        begin
          LArg := Trim(System.Copy(ACmd, 7, MaxInt));
          { R-B78：空参 / list / status 都走清单；`list` 不再被当模型名。 }
          if TuiModelListRequested(LArg) then
            Push(efModelChoices, '')
          else if not TuiModelArgsParse(LArg, LModel, LEffort, LResetModel,
            LEffortGiven) then
            Push(efStatusNote,
              'usage: /model [name] [effort low|medium|high]')
          else
            Push(efModelSelect,
              TuiModelSelectPayloadBuild(LModel, LEffort, LResetModel,
                LEffortGiven));
        end;
      tcMcps:
        { T-24：`/mcps` 无参/status 列 server 状态；`/mcps list` 列工具。
          数据源为本进程装配 store 快照（窄口只读；不触 wire）。 }
        begin
          LArg := Trim(System.Copy(ACmd, 6, MaxInt));
          if (LArg = '') or (LArg = 'status') then
            Push(efMcpsList, 'status')
          else if LArg = 'list' then
            Push(efMcpsList, 'list')
          else
            Push(efStatusNote, 'usage: /mcps [list|status]');
        end;
      tcWorkflow:
        { T-31：`/workflow` 无参/list 列规格；status [name] 读当前会话最近
          一次（或指定 name）run；run <name> 异步执行（忙态/取消与 turn 共用）。
          语法切分纯函数单点，效果落窄口，行文经 SetCopyHint。 }
        begin
          LArg := Trim(System.Copy(ACmd, 10, MaxInt));
          if (LArg = '') or (LArg = 'list') then
            Push(efWorkflowList, '')
          else if not TuiWorkflowArgsParse(LArg, LSub, LWorkflowName) then
            Push(efStatusNote,
              'usage: /workflow [list|status [name]|run <name>]')
          else if LSub = 'status' then
            Push(efWorkflowStatus, LWorkflowName)
          else
            Push(efWorkflowRun, LWorkflowName);
        end;
      tcRewind:
        { T-32：`/rewind` 无参 = 当前会话 user turn 计数 + 用法；带参 =
          保留前 n 个 turn 回滚（忙/越界/无可回滚由端口回执原因）。 }
        begin
          LArg := Trim(System.Copy(ACmd, 8, MaxInt));
          if LArg = '' then
            Push(efRewindInfo, '')
          else if not TuiRewindArgParse(LArg, LRewindTurn) then
            Push(efStatusNote, 'usage: /rewind <n>')
          else
            Push(efRewindApply, IntToStr(LRewindTurn));
        end;
      tcAnimations:
        { t13j：/animations [on|off]——动画运行时开关（UX §1.1）。无参 = 切换，
          带参 = 显式三态之外的二值（on/off）。范式对齐刀 38 /mermaid 与 K102
          /status 的「无参切换 + 显式值」。

          **为什么不需要 effect**：动画开关的**单源就是本 reducer 的
          AState.AnimationsEnabled**——渲染侧（状态行动画门、TuiAppLoop.Render
          的布帧点）直读它，不存在需要回灌的镜像。/mermaid 之所以要
          efMermaidSetting，是因为它还要触发 scrollback 块重投影；本命令只改
          一个布尔，reducer 返回后下一帧即为新形态。反馈复用 efStatusNote
          （loop 转 SetCopyHint，与 /status 同一条通路）。

          **关闭后的形态已核实**（UX §1.1）：唯一调用点是状态行，关掉后画纯
          Dim 文本、无 spinner 字形、无 shimmer 扫描带、无 ▍ 光标——与 codex
          状态行逐字一致（ReducedMotionIndicator::Hidden + MotionMode::Reduced
          纯文本）。静态回退**按调用点**给，不做单一全局回退（三仓共识）。 }
        begin
          LArg := System.Copy(ACmd, 12, MaxInt);
          while (System.Length(LArg) > 0) and (LArg[1] = ' ') do
            System.Delete(LArg, 1, 1);
          if LArg = '' then
            AState.AnimationsEnabled := not AState.AnimationsEnabled
          else if LArg = 'on' then
            AState.AnimationsEnabled := True
          else if LArg = 'off' then
            AState.AnimationsEnabled := False
          else
          begin
            Push(efStatusNote, 'usage: /animations [on|off]');
            Exit;
          end;
          if AState.AnimationsEnabled then
            Push(efStatusNote, 'animations on')
          else
            Push(efStatusNote, 'animations off');
        end;
      tcPalette:
        { R-B75：/palette 打开命令面板。与 taCommandPalette 的「开」分支
          同源（PaletteOpen）；AKeepMenu 保持 False，slash 菜单让位。 }
        PaletteOpen(AState);
      tcHelp:
        { S37：打开命令菜单（slash 菜单即帮助中心；保持菜单态不清空） }
        begin
          AKeepMenu := True;
          AState.Composer.Input := TInputState.Empty;
          AState.Composer.Input.InsertStr('/');
          AState.Slash.Filter := '';
          AState.Slash.Expanded := True;
          AState.Composer.SlashMode := True;
          AState.Mode := tmSlashMenu;
          { R-B28：/help 走 12 行 overlay（覆盖 scrollback），不占工作台
            子视图区；否则 composer 态还留 4 行空白。 }
          AState.Subview := svComposer;
        end;
      tcUnknown: ; { 未知命令无动作（解析层已兜底） }
    end;
  end;

var
  LFound: Boolean;
  LI: Integer;
  LKeepMenu: Boolean;
  LEsc: TEscapeState;
  { t10 规范载荷：Msg 按 ta* 分类（ordinal 联合体走 AMsg.Arg/别名，
    str 段走 AMsg.Text；无载荷动作两边双零；
    与 TuiMsgFromLegacy 同映射，语义恒等） }
  LAction: TTuiAction;
  LArg: Int64;
  LArgStr: string;

begin
  LFound := False;
  LI := 0;
  Result := 0;
  LAction := AMsg.Action;
  case LAction of
    taScrollBy, taScrollToRow, taWrapWidth, taLayout, taComposerMove,
    taToggleFold, taSlashNext, taSlashPrev, taModalSelNext, taModalSelPrev,
    taModalAction, taRecentSelNext, taRecentSelPrev,
    taTreeSelNext, taTreeSelPrev, taTreeHome, taTreeEnd, taTreeSelAt:
    begin
      LArg := AMsg.Arg;
      LArgStr := '';
    end;
    taTypeChar, taSlashTab, taSlashCommand, taToggleTreeFold, taModalOpen,
    taRecentAction, taTreeToggleProject, taTreeFilterSet:
    begin
      LArg := 0;
      LArgStr := AMsg.Text;
    end;
  else
    begin
      LArg := 0;
      LArgStr := '';
    end;
  end;
  case LAction of
    taAppendUser, taAppendAgent, taAppendTool:
      begin
        { 内容到达 → 保持末尾跟随；follow 模式无需重定位 }
      end;
    taScrollTop:
      begin
        { 立即动作必须断流：否则流激活中途回顶，下个 tick 会继续
          推进旧流目标，画面自走（刀 20 正确性） }
        AState.View.ScrollStream.Active := False;
        AState.View.Mode := smFixed;
        AState.View.Offset := 0;
      end;
    taScrollBottom:
      begin
        AState.View.ScrollStream.Active := False;
        AState.View.Mode := smFollow;
        AState.View.Offset := 0;
      end;
    taScrollBy:
      begin
        if LArg <> 0 then
        begin
          if ANowSec < 0 then
          begin
            { 立即模式（动画禁用/测试直调）：保持历史语义 }
            AState.View.ScrollStream.Active := False;
            AState.View.Mode := smFixed;
            if AState.View.Offset + LArg < 0 then
              AState.View.Offset := 0
            else
              Inc(AState.View.Offset, LArg);
          end
          else
            ViewScrollStreamPush(AState.View, LArg, ANowSec);
        end;
      end;
    taScrollToRow:
      begin
        { S39 绝对定位：smFixed + 行号（负数 → 顶；上界由渲染层
          ViewRow0 钳到 LMax——与 taScrollBy 同语义，dispatch 不越权） }
        if ANowSec < 0 then
        begin
          AState.View.ScrollStream.Active := False;
          AState.View.Mode := smFixed;
          if LArg < 0 then
            AState.View.Offset := 0
          else
            AState.View.Offset := LArg;
        end
        else
        begin
          { 滚动流模式：绝对跳转替换在飞目标（B2；相对增量进流会连发累加飞过头） }
          ViewScrollStreamToRow(AState.View, LArg, ANowSec);
        end;
      end;
    taWrapWidth:
      begin
        if LArg > 0 then
          AState.View.Width := LArg;
      end;
    taLayout:
      begin
        if LArg > 0 then
          AState.View.Height := LArg;
      end;
    taTypeChar:
      begin
        if LArgStr = '/' then
        begin
          AState.Composer.Input.InsertStr(LArgStr);
          AState.Composer.SlashMode := True;
          AState.Mode := tmSlashMenu;
        end
        else if AState.Composer.SlashMode then
        begin
          AState.Composer.Input.InsertStr(LArgStr);
          if LArgStr = ' ' then
            AState.Mode := tmNormal
          else
          begin
            AState.Slash.Filter := AState.Slash.Filter + LArgStr;
            AState.Slash.Sel := 0;
          end;
        end
        else
          AState.Composer.Input.InsertStr(LArgStr);
      end;
    taBackspace:
      begin
        AState.Composer.Input.DeleteBack;
        if AState.Composer.SlashMode then
        begin
          if System.Length(AState.Composer.Input.Text) = 0 then
          begin
            AState.Composer.SlashMode := False;
            AState.Mode := tmNormal;
            AState.Slash.Filter := '';
            AState.Slash.Expanded := False;
          end
          else if System.Length(AState.Slash.Filter) > 0 then
          begin
            System.Delete(AState.Slash.Filter, System.Length(AState.Slash.Filter), 1);
            AState.Slash.Sel := 0;
          end;
        end;
      end;
    taComposerMove:
      begin
        if LArg < 0 then
          AState.Composer.Input.MoveLeft
        else
          AState.Composer.Input.MoveRight;
      end;
    taEnter:
      begin
        if AState.Mode = tmSlashMenu then
        begin
          { S27：菜单态 Enter 执行已选命令（空 filter 退菜单）；
            S33b：用户直接键入带参整行（'/optimize 文本'）→ 整行执行，
            不丢参数（'/optimize' == Text 时才走纯命令语义）；
            slash 残影修复：菜单提交与直输分支一致关闭 SlashMode，
            否则 popup 滞留且后续键入误入过滤态（smoke round5 余影）。 }
          AState.Mode := tmNormal;
          AState.Composer.SlashMode := False;
          AState.Slash.Expanded := False;
          if AState.Slash.Filter <> '' then
          begin
            if AState.Composer.Input.Text = '/' + AState.Slash.Filter then
              SlashPush('/' + AState.Slash.Filter, LKeepMenu)
            else
              SlashPush(AState.Composer.Input.Text, LKeepMenu);
          end;
          AState.Slash.Filter := '';
          AState.Composer.Input := TInputState.Empty;
        end
        else if AState.Composer.SlashMode then
        begin
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
          { 直输 Enter：带完整文本（含参数）执行——`/optimize 帮我…`、
            `/resume 42` 等带参命令生效；菜单态 Enter 走上一分支（已选命令名） }
          SlashPush(AState.Composer.Input.Text, LKeepMenu);
          AState.Slash.Filter := '';
          AState.Composer.Input := TInputState.Empty;
        end
        else if AState.Composer.Input.Text <> '' then
        begin
          Push(efRunRequest, AState.Composer.Input.Text);
          AState.Composer.Input := TInputState.Empty;
        end;
      end;
    taCancel:
      Push(efCancelRun, '');
    taEscape:
      begin
        { D36 写死顺序经纯函数（modal > task > composer；确认门 Esc=拒绝
          在 session 确认分支内先行消费，不到此处） }
        LEsc.ModalOpen := AState.Composer.SlashMode;
        LEsc.TaskActive := TuiTurnActive(AState.Status.State);
        LEsc.ComposerDirty := (AState.Composer.Input.Text <> '') or
          (AState.Subview <> svComposer);
        case ResolveEscapeTarget(LEsc) of
          etModal:
          begin
            AState.Composer.SlashMode := False;
            AState.Mode := tmNormal;
            AState.Slash.Expanded := False;
          end;
          etTask:
            Push(efCancelRun, '');
          etComposer:
          begin
            AState.Composer.Input := TInputState.Empty;
            if AState.Subview <> svComposer then
              AState.Subview := svComposer;
            { t13o：镜像清了还不够——真编辑器在 session 侧。必须同时出
              效果让 session 清它，否则字留在屏上、而本行的判据已经变假
              （详见 TTuiEffectKind.efComposerClear 的注）。 }
            Push(efComposerClear, '');
          end;
          etNone: ;
        end;
      end;
    taTogglePanels:
      AState.PanelsVisible := not AState.PanelsVisible;
    taFilePaneNext, taFilePanePrev:
      { FM-A：页签切换落会话文件窗控制器（reducer 不持页签态；
        会话侧 ApplyMsg 转调，与左树 NavKeyOp 同构）。 } ;
    taCommandPalette:
      { T4.5：命令面板开合。开=重置查询/选中，并与帮助互斥（同一时刻只有
        一个 chrome overlay 吃键）；关=清查询。纯状态翻转，零 effect。
        R-B75：开路径与 /palette 共用 PaletteOpen 单源。 }
      begin
        if AState.Command.Open then
        begin
          AState.Command.Open := False;
          AState.Command.Filter := '';
          AState.Command.Sel := 0;
        end
        else
          PaletteOpen(AState);
      end;
    taHelpOverlay:
      { T4.5：帮助 overlay 开合（内容由命令目录 + 键位表机械生成）。 }
      begin
        AState.Command.HelpOpen := not AState.Command.HelpOpen;
        AState.Command.HelpTop := 0;
        if AState.Command.HelpOpen then
          AState.Command.Open := False;
      end;
    taToggleFold:
      if LArg >= 0 then
      begin
        LFound := False;
        for LI := 0 to System.Length(AState.Fold.Expanded) - 1 do
          if AState.Fold.Expanded[LI] = LArg then
          begin
            System.Delete(AState.Fold.Expanded, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.Fold.Expanded,
            System.Length(AState.Fold.Expanded) + 1);
          AState.Fold.Expanded[System.Length(AState.Fold.Expanded) - 1] := LArg;
        end;
      end;
    taSlashNext:
      if LArg > 0 then
        AState.Slash.Sel := (AState.Slash.Sel + 1) mod LArg;
    taSlashPrev:
      if LArg > 0 then
        AState.Slash.Sel := (AState.Slash.Sel + LArg - 1) mod LArg;
    taSlashTab:
      if LArgStr <> '' then
        AState.Slash.Filter := LArgStr;
    taSubviewNext:
      if AState.Subview = High(TTuiSubview) then
        AState.Subview := Low(TTuiSubview)
      else
        AState.Subview := Succ(AState.Subview);
    taSlashCommand:
      begin
        SlashPush(LArgStr, LKeepMenu);
        if not LKeepMenu then
        begin
          AState.Composer.Input := TInputState.Empty;
          AState.Composer.SlashMode := False;
          AState.Mode := tmNormal;
        end;
      end;
    taToggleTreeFold:
      if LArgStr <> '' then
      begin
        LFound := False;
        for LI := 0 to System.Length(AState.Fold.Tree) - 1 do
          if AState.Fold.Tree[LI] = LArgStr then
          begin
            System.Delete(AState.Fold.Tree, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.Fold.Tree, System.Length(AState.Fold.Tree) + 1);
          AState.Fold.Tree[System.Length(AState.Fold.Tree) - 1] := LArgStr;
        end;
      end;
    taModalOpen:
      if LArgStr <> '' then
      begin
        AState.Modal.Root := LArgStr;
        AState.Modal.Sel := 0;
        ResetModalState(AState.Modal);
      end;
    taModalClose:
      begin
        AState.Modal.Root := '';
        ResetModalState(AState.Modal);
      end;
    taRecentSelNext:
      { 不回绕：默认选中第一个有历史会话（S31），回绕会把它环回空会话 }
      if (LArg > 0) and (AState.Recent.Sel < LArg - 1) then
        Inc(AState.Recent.Sel);
    taRecentSelPrev:
      if (LArg > 0) and (AState.Recent.Sel > 0) then
        Dec(AState.Recent.Sel);
    taTreeSelNext:
      { 钳制不回绕（同 taRecentSel*；回绕会跨档跳变，见 SESSION-TREE.md §7） }
      if (LArg > 0) and (AState.Tree.Sel < LArg - 1) then
        Inc(AState.Tree.Sel);
    taTreeSelPrev:
      if (LArg > 0) and (AState.Tree.Sel > 0) then
        Dec(AState.Tree.Sel);
    taTreeHome:
      AState.Tree.Sel := 0;
    taTreeEnd:
      if LArg > 0 then
        AState.Tree.Sel := LArg - 1;
    taTreeSelAt:
      { 鼠标点按落点直接选中（index 由调用方按 TreeHitTest 结果给，
        已在上表边界内；越界钳制到 0 不抛） }
      if LArg >= 0 then
        AState.Tree.Sel := LArg;
    taTreeFilterSet:
      { SESSION-TREE 搜索过滤串（Text 载荷；空串 = 清空）。可见树由会话
        侧 TreeRefilter 从未过滤源重算（纯函数，零 I/O）}
      AState.Tree.Filter := LArgStr;
    taTreeToggleProject:
      { 折叠键集：命中则删、否则加（与 taToggleTreeFold 同语义） }
      if LArgStr <> '' then
      begin
        LFound := False;
        for LI := System.Length(AState.Tree.Collapsed) - 1 downto 0 do
          if AState.Tree.Collapsed[LI] = LArgStr then
          begin
            System.Delete(AState.Tree.Collapsed, LI, 1);
            LFound := True;
            Break;
          end;
        if not LFound then
        begin
          System.SetLength(AState.Tree.Collapsed,
            System.Length(AState.Tree.Collapsed) + 1);
          AState.Tree.Collapsed[
            System.Length(AState.Tree.Collapsed) - 1] := LArgStr;
        end;
        { S45b 折叠态落盘：效果出队（efTreeFoldSave + 归一后的折叠集
          JSON）。reducer 是唯一持有 Collapsed 的地方，归一 + 序列化都在
          这条纯路径上完成（可门测）；桥侧只落盘。折叠是用户动作，
          每次切换恰好落一次，稳态零 I/O。 }
        Push(efTreeFoldSave,
          TuiFoldIdsToJson(TuiFoldSetNormalize(AState.Tree.Collapsed)));
      end;
    taRecentClose:
      AState.Recent.Open := False;
    taRecentAction:
      begin
        { 恢复选中会话：效果出队（efResumeSession + id），随后关闭 picker }
        if LArgStr <> '' then
        begin
          AState.Recent.Open := False;
          Push(efResumeSession, LArgStr);
        end;
      end;
    taModalSelNext:
      if LArg > 0 then
        AState.Modal.Sel := (AState.Modal.Sel + 1) mod LArg;
    taModalSelPrev:
      if LArg > 0 then
        AState.Modal.Sel := (AState.Modal.Sel + LArg - 1) mod LArg;
    taModalAction:
      begin
        { 0 拷贝 / 1 导出：IO 载荷在 session 层完成（这里只切纯状态） }
        if (LArg = kModalActCopy) or (LArg = kModalActExport) then
          Exit(0)
        else if LArg = kModalActSearch then
        begin
          { S43：进入搜索子模态（清查询；命中实时派生） }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := True;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.BpOpen := False;
            AState.Modal.BpSel := 0;
          end;
        end
        else if LArg = kModalActFold then
        begin
          { 折叠开关：按根 Id 切换（与 taToggleTreeFold 同语义） }
          if AState.Modal.Root <> '' then
          begin
            LFound := False;
            for LI := 0 to System.Length(AState.Fold.Tree) - 1 do
              if AState.Fold.Tree[LI] = AState.Modal.Root then
              begin
                System.Delete(AState.Fold.Tree, LI, 1);
                LFound := True;
                Break;
              end;
            if not LFound then
            begin
              System.SetLength(AState.Fold.Tree, System.Length(AState.Fold.Tree) + 1);
              AState.Fold.Tree[System.Length(AState.Fold.Tree) - 1] := AState.Modal.Root;
            end;
          end;
        end
        else if LArg = kModalActClose then
          begin
            AState.Modal.Root := '';
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.SearchOpen := False;
            AState.Modal.DiffOpen := False;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
            AState.Modal.ForkOpen := False;
            AState.Modal.ForkSel := 0;
            AState.Modal.BpOpen := False;
            AState.Modal.BpSel := 0;
            AState.Modal.XOpen := False;
            AState.Modal.XSel := 0;
            AState.Modal.XResult := False;
            AState.Modal.XResSel := 0;
          end
        else if LArg = kModalActBreakpoint then
        begin
          { P3-bptui：进入断点调用选择器（候选在 session 分发后重建；
            与其余子模态互斥；Root 为空不开——动作栏无此分支可达，
            属防御）。 }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := False;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.DiffOpen := False;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
            AState.Modal.ForkOpen := False;
            AState.Modal.ForkSel := 0;
            AState.Modal.XOpen := False;
            AState.Modal.XResult := False;
            AState.Modal.XSel := 0;
            AState.Modal.XResSel := 0;
            AState.Modal.BpOpen := True;
            AState.Modal.BpSel := 0;
          end;
        end
        else if LArg = kModalActFork then
        begin
          { FH-D2-①：进入 fork picker（候选在 session 分发后重建；与其余子模态互斥） }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := False;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.DiffOpen := False;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
            AState.Modal.XOpen := False;
            AState.Modal.XResult := False;
            AState.Modal.XSel := 0;
            AState.Modal.XResSel := 0;
            AState.Modal.ForkOpen := True;
            AState.Modal.ForkSel := 0;
            AState.Modal.BpOpen := False;
            AState.Modal.BpSel := 0;
          end;
        end
        else if LArg = kModalActXDiff then
        begin
          { FH-D2-①：进入跨会话 diff picker（候选在 session 分发后重建；与其余子模态互斥） }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := False;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.DiffOpen := False;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
            AState.Modal.ForkOpen := False;
            AState.Modal.ForkSel := 0;
            AState.Modal.BpOpen := False;
            AState.Modal.BpSel := 0;
            AState.Modal.XOpen := True;
            AState.Modal.XResult := False;
            AState.Modal.XSel := 0;
            AState.Modal.XResSel := 0;
          end;
        end
        else if LArg = kModalActDiff then
        begin
          { S44：进入对比子模态（picker 根选择；候选在 session 分发后重建） }
          if AState.Modal.Root <> '' then
          begin
            AState.Modal.SearchOpen := False;
            AState.Modal.Search := '';
            AState.Modal.SearchSel := 0;
            AState.Modal.DiffOpen := True;
            AState.Modal.DiffResult := False;
            AState.Modal.DiffSel := 0;
            AState.Modal.DiffResSel := 0;
            AState.Modal.ForkOpen := False;
            AState.Modal.ForkSel := 0;
            AState.Modal.BpOpen := False;
            AState.Modal.BpSel := 0;
            AState.Modal.XOpen := False;
            AState.Modal.XResult := False;
            AState.Modal.XSel := 0;
            AState.Modal.XResSel := 0;
          end;
        end;
      end;
    taNone: ; { 无动作 }
  end;
end;

end.
