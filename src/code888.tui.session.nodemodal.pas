{ S45f —— 节点操作模态控制器（组合面）：S22 对话模态的**动作编排面**。
  归属：从 `code888.tui.session` 搬出的**模态整块**——子树根定位与动作数、
  失败工具定位、S43 子树搜索（命中缓存 / 选中 / 跳转）、S44 对话对比
  （候选重建 / 差异计算 / 结果跳转）、模态载荷（块拼接 / Markdown）、
  mermaid 命中 latch、单击根块入口（开模态 / 折叠切换 / 复制 affordance）、
  Alt+↑/↓ 根级导航、模态动作消息派发与覆盖层渲染。

  持有什么：两件**模态派生缓存**（FCache 搜索命中 / 对比候选 / 对比记录 /
    统计四件同生共灭；FHit 上一帧 mermaid/节点命中 latch）——它们不进
    reducer（快照派生、随帧自愈）。
  不持有什么：reducer 状态（在 `FState`，模态域 `Modal` 只读借用）；只读
    投影源 FModel 与渲染器 FRenderer（类实例借用）；响应树 FTree（**record
    按指针借**——SetSnapshot 每帧整体重投影，按值拷会永远停在旧树）；主题
    FTheme（构造期一次性传值，主题不可变）；视口 FViewport（**record 按
    指针借**——SessionViewFrameRender 每帧经 var 形参重写）与主列左缘
    FMainX（布局面产出，按指针借）；以及四条跨关注点调用（视口首行查询 /
    消息派发 / 剪贴板发射 / 折叠切换）——按 `of object` 回调窄口注入，
    本单元只发调用，不持有对方状态。

  纯度：根定位 / 动作数 / 命中构造 / 跳转行 / 差异计算 / 候选构造 / 单击
    命中 / 动作派发 / 覆盖层渲染的决策单源在
    `code888.tui.session.export`、`code888.tui.session.view.modal` / `.hover` /
    `.confirm`、
    `code888.tui.session.state` 与 `code888.tui.tree`——本单元只执行、
    只编排。
}
unit code888.tui.session.nodemodal;

interface

uses
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.event,
  nextpas.core.text.unicode,
  code888.tui.app,
  code888.tui.port,
  code888.tui.theme,
  code888.tui.layout,
  code888.tui.modal,
  code888.tui.tree,
  code888.session.export,
  code888.tui.session.state,
  code888.tui.session.export,
  code888.tui.session.view.fold,
  code888.tui.session.view.hover,
  code888.tui.session.view.modal,
  code888.tui.render,
  code888.tui.scrollback.model;

type
  TSessionModel = code888.tui.scrollback.model.TScrollbackModel;
  TSessionRenderer = code888.tui.render.TScrollbackRenderer;
  TSessionResponseTree = code888.tui.tree.TResponseTree;
  TSessionTheme = code888.tui.theme.TTuiTheme;
  TSessionCompareStats = code888.session.export.TSessionCompareStats;
  TSessionCompareItems = code888.session.export.TSessionCompareItems;


type
  TSessionLayout = code888.tui.layout.TTuiLayout;
  PTuiState = ^TTuiState;
  PTSessionResponseTree = ^TSessionResponseTree;
  PTSessionViewport = ^TSessionViewport;
  TSessionDiffStats = code888.tui.tree.TuiDiffStats;
  { 视口首行纯查询（单击根块入口的装配参数；随视口高度取参） }
  TViewRow0Fn = function(AHeight: Integer): Int64 of object;
  { 视口首行所在块索引（跟随/导航面；Alt+↑/↓ 根级导航取当前根用） }
  TBlockIndexAtRow0Fn = function: Integer of object;
  { 消息派发（reducer 面；模态开合与滚动跳转统一走本窄口，时标由会话侧
    的 ScrollNowSec 单源给出，本单元不自行推算） }
  TDispatchMsgFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  { 裸 reducer 派发（动作派发面）。必须与 TDispatchMsgFn 分开注入：
    动作派发把 taModalAction 交回会话的装配派发，而那条路会再经
    @MsgModalCb 回到本单元——两条口混同即成无限递归（实测段错误）。 }
  TDispatchRawFn = function(const AMsg: TTuiMsg;
    out AEffects: array of TTuiEffect): Integer of object;
  { 剪贴板发射（剪贴片面；模态复制动作与 affordance 命中共用） }
  TCopyTextFn = procedure(const AText: string) of object;
  { 折叠切换（折叠面；affordance 未命中时切整图折叠，模态面不持折叠策略） }
  TToggleFoldFn = procedure(const ASource: string) of object;
  { 根块折叠切换（折叠面；单击命中折叠摘要行时展开，返回切换后折叠态） }
  TFoldRootFn = function(AId: string): Boolean of object;

  { T9 全局会话内容搜索（状态机面；触发与展示在 TUI，全量表经门面单快照
    内存过滤，真源不动。渲染/键路不接：接入点由后续装配（PhaseText +
    Visible 纯面），本刀锁定状态机 + 门测；类侧仅持 FGlobalSearch 状态）。 }
  TGlobalSearchPhase = (gsEmpty, gsLoading, gsDone, gsError);
  TGlobalSearchHits = array of Integer;
  { F-series Wave 3b: 命中来源（会话下标 vs 树节点下标分类型分守卫；
    旧同一数组双语义到此终结，会话→树映射未立不再复用一数组）。 }
  TGlobalSearchSource = (gsSrcNone, gsSrcSessions, gsSrcNodes);
  TGlobalSearchState = record
    Query: string;
    Hits: TGlobalSearchHits;
    { 会话源平行会话 id（与 Hits 等长；仅 gsSrcSessions 有效，供跨会话跳转与后缀） }
    SessionIds: array of string;
    Sel: Integer;
    Phase: TGlobalSearchPhase;
    Source: TGlobalSearchSource;
    ErrMsg: string;
    { F-series Wave 3a: 防抖两态（O(1) 入队语义；取数面仍同步纯函数，见 PollFetch） }
    Pending: Boolean;
    LastKeyMs: Int64;
  end;

const
  { U1 防抖沿 T5 口径：与 complete.pas TUI_COMPLETE_SUBSTRING_DEBOUNCE_MS=50 同值 }
  kGlobalSearchDebounceMs = 50;
  { R-B66：状态侧滚动上界的余量（行）。真实行数 = 节点数 + 失败原因折行数；
    折行数只有渲染期拿到 ContentW 才算得出，故状态侧用「节点数 + 余量」防跑飞，
    精确钳制留给渲染侧。64 行足够覆盖常规错误串（4KB 在 60 列下约 80 行，
    超出时尾部会差最后一屏——已知边界，登记在 CONTRACT §117）。 }
  kModalScrollSlack = 64;
  { R-B67：滚轮步进（行/格）。锚 grok `agent_view/viewer.rs:1179`
    `viewer.handle_scroll(-3)`——3 行/格，与页翻不同粒度。 }
  kModalWheelLines = 3;

function GlobalSearchInit: TGlobalSearchState;
procedure GlobalSearchSetQuery(var S: TGlobalSearchState; const AQuery: string);
procedure GlobalSearchDone(var S: TGlobalSearchState;
  const AIds: array of Integer);
{ F-series Wave 3b: 会话源 Done（AIds 为会话 id，与 Hits 位置对齐；Source=sessions） }
procedure GlobalSearchDoneSessions(var S: TGlobalSearchState;
  const AIds: array of string);
{ F-series Wave 3b: 会话源选中 id（Source=sessions 且 Sel 合法即 SessionIds[Sel]，否则 ''） }
function GlobalSearchSessionId(const S: TGlobalSearchState; ASel: Integer): string;
procedure GlobalSearchFail(var S: TGlobalSearchState; const AErr: string);
procedure GlobalSearchSelMove(var S: TGlobalSearchState; ADelta: Integer);
{ F-series Wave 3a: 防抖 O(1) 入队（搜索态才标记；gsEmpty 下 no-op） +
  取数就绪判据（Pending 且超 kGlobalSearchDebounceMs；调用方 tick/键路续接 Poll） }
procedure GlobalSearchNoteKey(var S: TGlobalSearchState; ANowMs: Int64);
function GlobalSearchShouldFetch(const S: TGlobalSearchState; ANowMs: Int64): Boolean;
function GlobalSearchVisible(const S: TGlobalSearchState;
  AMax: Integer): TGlobalSearchHits;
function GlobalSearchVisibleRows(AAreaH: Integer; ADefault: Integer = 6): Integer;
function GlobalSearchPhaseText(const S: TGlobalSearchState): string;
function GlobalSearchFallback(const AMessages: array of string;
  const AQuery: string): TGlobalSearchHits;
function GlobalSearchFetchIds(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchHits;
{ U1 取数装配：按 S.Query 调 FetchIds，命中>0 则 Done，否则 Fallback 全量扫后
  Done（空亦 Done 由展示面画空态；空查询保持 gsEmpty 不进取数） }
procedure GlobalSearchRun(var S: TGlobalSearchState; const AHome,
  AWorkspaceKey: string; const AMessages: array of string);
{ G17 会话级 hits→树节点映射纯函数：范围过滤 [0,ANodeCount) 保序；
  nil/空/ANodeCount<=0 即空；不扫目录、不碰树/模型，只认计数 }
function GlobalSearchMapToNodes(const AHits: TGlobalSearchHits;
  ANodeCount: Integer): TGlobalSearchHits;
{ G17 跳转目标纯函数：取 Hits[Sel] 原值再做范围复核（所见即所跳；
  高亮项落视图外即 -1 不跳，不钳到其他节点；-1 = 不跳）。
  替换旧钳尾语义（见补刀 B-D1：展示窗切 Hits 原数组，钳尾会跳到非高亮项）。 }
function GlobalSearchJumpNode(const AHits: TGlobalSearchHits; ASel,
  ANodeCount: Integer): Integer;
{ G17 显式无结果态纯面：非 gsDone 委托 PhaseText；Done+空委托（无匹配）；
  Done+非空但映射空即显式视图外文本（非静默，仍零 effect 不滚动）；
  映射非空委托（N 个匹配） }
function GlobalSearchPhaseTextMapped(const S: TGlobalSearchState;
  ANodeCount: Integer): string;
{ F-series Wave 3d/3b: 选中命中后缀纯面（所见即所跳；节点源取高亮节点号，
  会话源取高亮会话 id；无选中即 ''） }
function GlobalSearchSelectedSuffix(const S: TGlobalSearchState;
  ANodeCount: Integer): string;

type
  TNodeModalCtl = class
  public
    constructor Create(AState: PTuiState; ATree: PTSessionResponseTree;
      AModel: TSessionModel; ARenderer: TSessionRenderer;
      const ATheme: TSessionTheme; AViewport: PTSessionViewport;
      AMainX: PInteger; AViewRow0: TViewRow0Fn; ABlockIndex0: TBlockIndexAtRow0Fn;
      ADispatch: TDispatchMsgFn; ADispatchRaw: TDispatchRawFn;
      ACopyText: TCopyTextFn;
      AToggleFold: TToggleFoldFn; AFoldRoot: TFoldRootFn);
    { P2-165 热切换：模态/picker 渲染配色换装（缓存只存文本，样式渲染期现取）。 }
    procedure SetTheme(const ATheme: TSessionTheme);
    destructor Destroy; override;

    { S22 模态开合与根定位 }
    function ModalOpenRoot(const AId: string): Boolean;
    function ModalSel: Integer;
    function ModalNodes: Integer;
    function RootNode: Integer;
    function ActCount: Integer;
    { R-B72：可见序（0 基）→ 规范动作 id（kModalAct*）；越界 -1。
      渲染/键路/鼠标三处都必须经它，Sel 只当**可见序**用。 }
    function ActAt(AIdx: Integer): Integer;

    { S39 失败工具定位 / Alt+↑/↓ 根级导航 }
    procedure JumpToFail(out AEffects: array of TTuiEffect);
    function NavigateRoot(ADelta: Integer;
      out AEffects: array of TTuiEffect): Integer;
    { R-B65：开**视口首行所在根**的对话模态（键盘单键入口）。与鼠标
      `ModalActionAtRow` 同源判据（都经 `FBlockIndex0` → `RootOf`），差别只在
      取值方式：鼠标给坐标，键盘给「当前视口首行」这一选中对象——
      grok-build `OpenBlockViewer`（`When::ScrollbackFocused` + 选中块）同构。
      返回真值 = 确实开了模态（块下标无效 / 无根 / 根不存在 → False，零副作用）。 }
    function ModalOpenRootAtRow0: Boolean;
    { R-B66：内容翻页（ADelta 单位 = 页；PageUp=-1 / PageDown=+1）。
      语义与 codex `pager_overlay` 的 page_height 步进同形；页高取
      `视口高 - 6`（与 view.modal 的 LAvail 同口径）。上界用
      `ModalNodes + kModalScrollSlack` 防跑飞（精确钳制在渲染侧：
      `LTop ≤ rows - ViewH`，因为只有渲染期才知道真实行数与内容宽）。 }
    procedure ScrollPage(ADelta: Integer);
    { R-B67：滚轮翻 3 行/格（`kModalWheelLines`）；与 ScrollPage 共用
      `ScrollBy` 的钳制——键盘与滚轮写**同一份** `Top`（grok 滚动条/滚轮
      共用 list_state 偏移的同构）。 }
    procedure ScrollWheel(ADelta: Integer);
    { R-B68：模态盒内点击归属。返回 True = 本事件已被模态消费（不再落到
      背后滚动区）。语义：`[x]` → 关；动作栏 → 选中并执行（与键盘 Enter
      同一条 `MsgModalCb` 派发）；其余框内 → 吞掉。框几何来自**本帧渲染**
      （`FModalBox`），与绘制同源；本帧未渲染过（空盒）→ 一律不消费。 }
    function BoxClick(AKind: TMouseEventKind; const AHome, AWorkspaceKey: string;
      AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;

    { S43 子树搜索 }
    procedure RebuildSearchHits;
    function SearchCount: Integer;
    function SearchHits(out V: array of Integer): Integer;
    function SearchSelIndex: Integer;
    procedure SearchJump(out AEffects: array of TTuiEffect);

    { T9 全局搜索状态机（薄透传；渲染/键路由调用方既有模态通道复用，
      本刀不接；展示接入点见 GlobalSearchPhaseText/GlobalSearchVisible 纯面） }
    procedure GlobalSearchOpen(const AQuery: string);
    procedure GlobalSearchClose;
    procedure GlobalSearchFinish(const AIds: array of Integer);
    procedure GlobalSearchFinishSessions(const AIds: array of string);
    procedure GlobalSearchError(const AErr: string);
    procedure GlobalSearchMove(ADelta: Integer);
    function GlobalSearchState: TGlobalSearchState;
    { U1 取数薄包装：按当前 Query 跑 GlobalSearchRun（空查询 no-op） }
    procedure GlobalSearchRunQuery(const AHome, AWorkspaceKey: string;
      const AMessages: array of string);
    { F-series Wave 3a: 防抖续接（键路字符分支 NoteKey 置 pending，tick/下键 PollFetch；
      经过憎水 clock，ANowMs 为调用方 ms 时钟） }
    procedure GlobalSearchNoteKey(ANowMs: Int64);
    function GlobalSearchShouldFetch(ANowMs: Int64): Boolean;
    function GlobalSearchPollFetch(const AQuery, AHome, AWorkspaceKey: string;
      const AMessages: array of string; ANowMs: Int64): Boolean;
    { F-series Wave 3c: 当前会话 id 注入（会话 SetSnapshot 转调；跨会话跳转选中自身时空转） }
    procedure SetCurrentSessionId(const AId: string);
    { F-series Wave 3d: 独立搜索行渲染（模态关时 FrameOverlaysCb 直调；
      gsEmpty 不画；行位/截断与 RenderOverlay 搜索行同源） }
    procedure RenderSearchRow(ABuf: TBuffer; const ALayout: TSessionLayout);
    { U1 跳转：gsDone 且 Sel 合法时经 FDispatch 滚到命中行；hits 为会话/
      消息位置非节点号，仅落入树节点范围才跳，否则诚实 no-op 不硬跳 }
    procedure GlobalSearchJumpToSel(out AEffects: array of TTuiEffect);

    { 设置展示态（HelpRows 装配：Ctrl+, 开关，Esc 关；与搜索态正交，
      状态放本类不进 session.state） }
    procedure SettingsOpen;
    procedure SettingsClose;
    procedure SettingsToggle;
    function SettingsIsOpen: Boolean;

    { S44 对话对比 }
    procedure RebuildDiffTarget;
    procedure DiffJump(out AEffects: array of TTuiEffect);
    function DiffCandidateCount: Integer;
    function DiffCandidates(out V: array of Integer): Integer;
    function DiffSelIndex: Integer;
    function DiffItemCount: Integer;
    function DiffStatsGetter: TSessionDiffStats;
    function DiffResSelIndex: Integer;
    { F-series Wave 4a/4c: 会话 fork 候选（用户消息 id 倒序，供 fork picker；
      与 TUI SearchJump 同源 ModalJumpRow 定位） }
    procedure RebuildForkCands;
    function ForkCandidateCount: Integer;
    function ForkCandidates(out V: array of string): Integer;
    function ForkSelIndex: Integer;
    { F-series Wave 4c: 跨会话 diff（结构 rkTool + 文本双面；候选为异会话 id；
      picker→result 复用 S44 两阶段语义，result 文本行为 TuiDiffSessionsText 面） }
    procedure RebuildCrossDiff(const AHome, AWorkspaceKey, AOtherId: string);
    function CrossDiffItemCount: Integer;
    function CrossDiffStats: TSessionDiffStats;
    function CrossDiffOther: string;
    function CrossDiffRows(out V: array of string): Integer;
    { F-series Wave 4a: fork 执行（候选下标→message id→ForkSessionEx 命名 fork；
      失败 fail-closed 留原会话，成功经 efResumeSession 跳新会话；
      FH-D：失败原因经 ForkLastError 只读探针透出，键路永不抛） }
    function ForkRun(const AHome, AWorkspaceKey: string; AIndex: Integer;
      const ATitle: string; out AEffects: array of TTuiEffect): Boolean;
    { FH-D：上次 ForkRun 失败原因（''=上次成功或未运行；纯内存，reducer 外纯面） }
    function ForkLastError: string;
    { D-T5：上次 RebuildCrossDiff 失败原因（''=上次成功或未运行；与 ForkLastError 同形，空/坏会话记因不抛） }
    function CrossLastError: string;

    { 模态载荷（块拼接 / Markdown / 上一帧命中 latch） }
    function CopyPayload: AnsiString;
    function ExportPayload: AnsiString;
    function MermaidPayload: string;
    function NodePayload: string;

    { S22 单击根块入口（开模态 / 折叠切换 / affordance 复制） }
    procedure ActionAtRow(AX, AY: Integer);

    { 模态动作消息派发（ApplyMsg 的 @MsgModalCb 落点） }
    function MsgModalCb(const AMsg: TTuiMsg;
      out AEffects: array of TTuiEffect): Integer;

    { 模态覆盖层渲染（帧装配的 overlay 段） }
    procedure RenderOverlay(ABuf: TBuffer;
      const ALayout: TSessionLayout);

    { ApplyEvent 键路直读的三件派生计数/清零（不新增 public 面） }
    function CacheSearchCount: Integer;
    function CacheDiffCandsCount: Integer;
    function CacheDiffItemsCount: Integer;
    procedure ClearSearchHits;
    procedure ClearDiffCache;
    { FH-D2-①：fork/cross 键路装配（AHome 由 keyroute 线程带入；游标走模态态纯面） }
    function CacheForkCandCount: Integer;
    function CacheCrossCandCount: Integer;
    function CacheCrossItemCount: Integer;
    procedure ClearForkCache;
    procedure ClearCrossCache;
    { R-B66/R-B67：滚动核心（键盘页步进与滚轮共用的唯一钳制点）。 }
    procedure ScrollBy(ADelta: Integer);
    { R-B72：可见动作 id 序（单源见 session.export 的逐项掩码）。 }
    function Acts: TSessionModalActArray;
    { R-B69：当前是否处在某个子模态（search/diff/fork/X/bp）。 }
    function SubModalOpen: Boolean;
    { R-B69：关闭当前子模态（`[x]` 语义 = 关闭；Esc 的「后退一级」仍走键路）。
      R-B71 起「释放沿不派发」成为统一规则（见 BoxClick），原先的
      「关后清盒」不再需要，已删。 }
    procedure CloseSubModal;
    { R-B71：当前子模态的底栏文本（与各渲染面的 ModalRenderFooter 实参同源）。 }
    function SubModalFooterText: string;
    { R-B71：底栏按钮分发（按标签文字，不按序号——各子模态按钮数/文案不同）。 }
    procedure RunSubModalButton(const ALabel, AHome, AWorkspaceKey: string;
      out AEffects: array of TTuiEffect);
    { P3-bptui：断点调用选择器装配（候选由会话经 SetBpCands 注入——
      tool/input 原文来自快照消息，nodemodal 不扫消息；
      游标走模态态 BpSel 纯面；与 fork 同形）。 }
    function CacheBpCandCount: Integer;
    procedure ClearBpCache;
    procedure SetBpCands(const ACands: TBreakpointCandArray);
    procedure BpSetAtSel(out AEffects: array of TTuiEffect);
    { P2-50：Space 设禁用点（与 BpSetAtSel 同形，唯载荷经 BuildEx(off)；
      loop 经 ParseEx 直出 False 落本地/跟随双表 off）。 }
    procedure BpSetAtSelDisabled(out AEffects: array of TTuiEffect);
    procedure ForkCandsToCache;
    procedure ForkRunAtSel(const AHome, AWorkspaceKey: string;
      out AEffects: array of TTuiEffect);
    procedure CrossBuildAtSel(const AHome, AWorkspaceKey: string;
      out AEffects: array of TTuiEffect);
    procedure CrossJumpToSel(out AEffects: array of TTuiEffect);
  private
    FState: PTuiState;
    FTree: PTSessionResponseTree;
    FCurrentSessionId: string;
    { F-series Wave 4a/4c: 会话 fork 候选（用户消息 id 倒序）与跨会话 diff 结果
      （结构+文本双面行文，result 选中经 DiffResSel 同源）；FCache.Diff* 语义不动 }
    FForkCands: array of string;
    FCrossItems: array of TuiDiffItem;
    FCrossStats: TuiDiffStats;
    FCrossOther: string;
    { FH-D：上次 ForkRun 失败原因（ForkLastError 只读探针；入口清零，失败记因） }
    FForkLastError: string;
    { D-T5：上次跨会话 diff 失败原因（CrossLastError 只读探针；入口清零，失败记因不抛） }
    FCrossLastError: string;
    FModel: TSessionModel;
    FRenderer: TSessionRenderer;
    FTheme: TSessionTheme;
    FViewport: PTSessionViewport;
    PMainX: PInteger;
    FViewRow0: TViewRow0Fn;
    FBlockIndex0: TBlockIndexAtRow0Fn;
    FDispatch: TDispatchMsgFn;
    FDispatchRaw: TDispatchRawFn;
    FCopyText: TCopyTextFn;
    FToggleFold: TToggleFoldFn;
    FFoldRoot: TFoldRootFn;
    FCache: TSessionModalCache;
    FHit: TSessionModalHit;
    FGlobalSearch: TGlobalSearchState;
    FSettingsOpen: Boolean;
    { R-B68：本帧模态盒几何（渲染写入、鼠标命中读取；同一帧一致）。
      空盒（BoxW=0）= 本帧没画基础模态 → 点击不归模态。 }
    FModalBox: TModalGeom;

  public
    { 单击根查询三回调（view ClickAction 装配注入；原为会话的 public 面，
      此处只转调同一纯面，供主类转发保形） }
    function ClickRoot(ABlock: Integer): Integer;
    function ClickRootId(ARoot: Integer): string;
    function ClickFolded(const AId: string): Boolean;
    { 动作派发两条子回调（view ModalActionDispatch 注入） }
    procedure CloseScroll(ARoot: Integer);
    procedure DiffCands(ARoot: Integer);
    { FH-D2-①：分发后装配（taModalAction fork/xdiff 落点后调，session 侧转调） }
    procedure AfterModalAction(const AHome, AWorkspaceKey: string; AAct: Integer);
  end;

implementation

uses
  nextpas.core.exception,
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  code888.session,
  code888.tui.filepane,
  code888.tui.settings,
  code888.version;

constructor TNodeModalCtl.Create(AState: PTuiState;
  ATree: PTSessionResponseTree; AModel: TSessionModel;
  ARenderer: TSessionRenderer; const ATheme: TSessionTheme;
  AViewport: PTSessionViewport; AMainX: PInteger; AViewRow0: TViewRow0Fn;
  ABlockIndex0: TBlockIndexAtRow0Fn; ADispatch: TDispatchMsgFn;
  ADispatchRaw: TDispatchRawFn; ACopyText: TCopyTextFn;
  AToggleFold: TToggleFoldFn; AFoldRoot: TFoldRootFn);
begin
  inherited Create;
  FState := AState;
  FTree := ATree;
  FModel := AModel;
  FRenderer := ARenderer;
  FTheme := ATheme;
  FViewport := AViewport;
  PMainX := AMainX;
  FViewRow0 := AViewRow0;
  FBlockIndex0 := ABlockIndex0;
  FDispatch := ADispatch;
  FDispatchRaw := ADispatchRaw;
  FCopyText := ACopyText;
  FToggleFold := AToggleFold;
  FFoldRoot := AFoldRoot;
  SessionModalCacheInit(FCache);
  SessionModalHitInit(FHit);
  FGlobalSearch := GlobalSearchInit;
end;

procedure TNodeModalCtl.SetTheme(const ATheme: TSessionTheme);
begin
  FTheme := ATheme;
end;

destructor TNodeModalCtl.Destroy;
begin
  inherited Destroy;
end;

function TNodeModalCtl.ModalOpenRoot(const AId: string): Boolean;
var
  LI: Integer;
  Fx: array[0..3] of TTuiEffect;
begin
  Result := False;
  for LI := 0 to System.Length(FTree^.Nodes) - 1 do
    if (FTree^.Nodes[LI].Kind = rkRoot) and
      (FTree^.Nodes[LI].Id = AId) then
    begin
      FDispatch(TuiMsgModalOpen(AId), Fx);
      Exit(True);
    end;
end;

function TNodeModalCtl.ModalSel: Integer;
begin
  Result := FState^.Modal.Sel;
end;

{ R-B65：键盘单键开模态。取值链与鼠标 `ModalActionAtRow` 同源
  （`FBlockIndex0` → `RootOf` → 根 Id → `ModalOpenRoot`），只是起点是
  「视口首行」而非点击坐标——有鼠标时点哪算哪，没鼠标时当前视口首行就是
  「选中对象」。空 Id / 无效块一律收敛 False（零 effect、零状态写）。 }
function TNodeModalCtl.ModalOpenRootAtRow0: Boolean;
var
  LBlock, LRoot: Integer;
begin
  Result := False;
  LBlock := FBlockIndex0();
  if LBlock < 0 then
    Exit;
  LRoot := FTree^.RootOf(LBlock);
  if (LRoot < 0) or (LRoot >= System.Length(FTree^.Nodes)) then
    Exit;
  Result := ModalOpenRoot(FTree^.Nodes[LRoot].Id);
end;

function TNodeModalCtl.SubModalOpen: Boolean;
begin
  Result := FState^.Modal.SearchOpen or FState^.Modal.DiffOpen or
    FState^.Modal.ForkOpen or FState^.Modal.XOpen or FState^.Modal.BpOpen;
end;

procedure TNodeModalCtl.CloseSubModal;
begin
  if FState^.Modal.SearchOpen then
  begin
    SessionModalSearchClose(FState^.Modal);
    ClearSearchHits;
    Exit;
  end;
  if FState^.Modal.DiffOpen then
  begin
    SessionModalDiffClose(FState^.Modal);
    ClearDiffCache;
    Exit;
  end;
  if FState^.Modal.ForkOpen then
  begin
    SessionModalForkClose(FState^.Modal);
    ClearForkCache;
    Exit;
  end;
  if FState^.Modal.XOpen then
  begin
    SessionModalXClose(FState^.Modal);
    ClearCrossCache;
    Exit;
  end;
  if FState^.Modal.BpOpen then
  begin
    SessionModalBpClose(FState^.Modal);
    ClearBpCache;
    Exit;
  end;
end;

procedure TNodeModalCtl.ScrollBy(ADelta: Integer);
var
  LMaxTop, LNew: Integer;
begin
  if FState^.Modal.Root = '' then
    Exit;
  LMaxTop := ModalNodes + kModalScrollSlack;
  if LMaxTop < 0 then
    LMaxTop := 0;
  LNew := FState^.Modal.Top + ADelta;
  if LNew < 0 then
    LNew := 0;
  if LNew > LMaxTop then
    LNew := LMaxTop;
  FState^.Modal.Top := LNew;
end;

procedure TNodeModalCtl.ScrollPage(ADelta: Integer);
var
  LAvail: Integer;
begin
  if FState^.Modal.Root = '' then
    Exit;
  LAvail := FViewport^.H - 6;      { 与 view.modal 的 LAvail = H - 6 同口径 }
  if LAvail < 1 then
    LAvail := 1;
  ScrollBy(ADelta * LAvail);
end;

procedure TNodeModalCtl.ScrollWheel(ADelta: Integer);
begin
  ScrollBy(ADelta * kModalWheelLines);
end;

function TNodeModalCtl.SubModalFooterText: string;
begin
  if FState^.Modal.SearchOpen then
    Result := ' [jump]  [close] '
  else if FState^.Modal.DiffOpen then
  begin
    if FState^.Modal.DiffResult then
      Result := ' [jump]  [close] '
    else
      Result := ' [select]  [close] ';
  end
  else if FState^.Modal.ForkOpen then
    Result := ' [select]  [close] '
  else if FState^.Modal.XOpen then
  begin
    if FState^.Modal.XResult then
      Result := ' [jump]  [close] '
    else
      Result := ' [select]  [close] ';
  end
  else if FState^.Modal.BpOpen then
    Result := ' [select]  [space=off]  [close] '
  else
    Result := '';
end;

procedure TNodeModalCtl.RunSubModalButton(const ALabel, AHome,
  AWorkspaceKey: string; out AEffects: array of TTuiEffect);
begin
  if ALabel = 'close' then
  begin
    CloseSubModal;
    Exit;
  end;
  if ALabel = 'jump' then
  begin
    if FState^.Modal.SearchOpen then
      SearchJump(AEffects)
    else if FState^.Modal.DiffOpen then
      DiffJump(AEffects)
    else if FState^.Modal.XOpen then
      CrossJumpToSel(AEffects);
    Exit;
  end;
  if ALabel = 'select' then
  begin
    if FState^.Modal.DiffOpen then
      RebuildDiffTarget
    else if FState^.Modal.XOpen then
      CrossBuildAtSel(AHome, AWorkspaceKey, AEffects)
    else if FState^.Modal.ForkOpen then
      ForkRunAtSel(AHome, AWorkspaceKey, AEffects)
    else if FState^.Modal.BpOpen then
      BpSetAtSel(AEffects);
    Exit;
  end;
  if ALabel = 'space=off' then
    BpSetAtSelDisabled(AEffects);
end;

function TNodeModalCtl.BoxClick(AKind: TMouseEventKind;
  const AHome, AWorkspaceKey: string;
  AX, AY: Integer; out AEffects: array of TTuiEffect): Boolean;
var
  LIdx: Integer;
  LLabel: string;
  LActs: TSessionModalActArray;
begin
  Result := False;
  { 释放沿：按下落在框内 → 本释放也归模态（即使按下已关掉模态）。 }
  if FState^.Modal.Root = '' then
    Exit;
  if FModalBox.BoxW <= 0 then
    Exit;
  if (AX < FModalBox.X) or (AX >= FModalBox.X + FModalBox.BoxW) or
    (AY < FModalBox.Y) or (AY >= FModalBox.Y + FModalBox.BoxH) then
    Exit;
  Result := True;                       { 框内：无论命中什么都归模态 }
  { R-B71：**只在按下沿派发**。释放沿必须只消费、不动作——否则动作栏
    按下开子模态后，同一次点击的释放会用**上一帧的盒几何**去命中新子模态
    的底栏（实测：点 breakpoint 会在释放时直接设上断点）。 }
  if AKind <> mkDown then
    Exit;
  { R-B69：子模态先判——`[x]` 只关子模态（回基础模态），其余框内吞掉。 }
  if SubModalOpen then
  begin
    if (AY = FModalBox.Y + 1) and
      (AX >= FModalBox.X + FModalBox.BoxW - 4) then
    begin
      CloseSubModal;
      Exit;
    end;
    { R-B71：底栏按钮（[close] / [jump] / [select] / [space=off]）——
      命中按标签分发；空隙/截断区不响应。 }
    if AY = FModalBox.Y + 3 + FModalBox.ViewH + 1 then
    begin
      LIdx := ModalFooterButtonHit(SubModalFooterText, FModalBox.BoxW - 2,
        AX - (FModalBox.X + 1), LLabel);
      if LIdx >= 0 then
        RunSubModalButton(LLabel, AHome, AWorkspaceKey, AEffects);
    end;
    Exit;
  end;
  { [x] 关闭（标题行右端 3 列，与 ModalRenderBox 的 CloseX = X1-3 同源）。 }
  if (AY = FModalBox.Y + 1) and
    (AX >= FModalBox.X + FModalBox.BoxW - 4) then
  begin
    FDispatch(TuiMsgSimple(taModalClose), AEffects);
    Exit;
  end;
  { 动作栏（ActY = Y + 3 + ViewH + 1，与 ModalRenderFooter 同源）。 }
  if AY = FModalBox.Y + 3 + FModalBox.ViewH + 1 then
  begin
    LActs := Acts;
    LIdx := SessionExportModalActionHit(FState^.Modal.Sel, LActs,
      SessionModalActionNames, FModalBox.BoxW - 2,
      AX - (FModalBox.X + 1));
    if (LIdx >= 0) and (LIdx < System.Length(LActs)) then
    begin
      FState^.Modal.Sel := LIdx;
      { 与键盘 Enter **完全同一条**派发：FDispatch = 会话 ApplyMsg，会走到
        会话层 MsgModalCb（含 AfterModalAction 的 diff/fork/断点候选装配）。
        此前的直调 nodemodal.MsgModalCb 绕过了那层，鼠标点 diff/fork 不建
        候选——R-B71 写门时抓到。 }
      FDispatch(TuiMsgModalAction(LActs[LIdx]), AEffects);
    end;
  end;
end;

{ 模态子树节点数（测试/渲染用） }
function TNodeModalCtl.ModalNodes: Integer;
var
  LRoot: Integer;
  LEmpty: array of Integer;
begin
  Result := 0;
  LRoot := RootNode;
  if LRoot < 0 then
    Exit;
  LEmpty := nil;
  Result := FTree^.SubtreeOf(LRoot, LEmpty);
end;

{ 子树根定位单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.RootNode: Integer;
begin
  Result := SessionExportRootNode(FTree^, FState^.Modal.Root);
end;

{ R-B72：动作栏可见集改为**逐项掩码**（单源见 session.export 的
  SessionExportVisibleActs）：无失败隐「locate ✗」、根数<2 隐「diff」，
  两个开关独立。ActCount 只报可见数；Sel 是**可见序**，派发前必须经
  ActAt 换成规范 id。 }
function TNodeModalCtl.Acts: TSessionModalActArray;
begin
  Result := SessionExportVisibleActs(FTree^, RootNode, kModalActCount);
end;

function TNodeModalCtl.ActCount: Integer;
begin
  Result := System.Length(Acts);
end;

function TNodeModalCtl.ActAt(AIdx: Integer): Integer;
var
  LActs: TSessionModalActArray;
begin
  Result := -1;
  LActs := Acts;
  if (AIdx >= 0) and (AIdx < System.Length(LActs)) then
    Result := LActs[AIdx];
end;

{ S39 定位子树首个失败工具：关模态 + 滚动到失败工具块首行 }
procedure TNodeModalCtl.JumpToFail(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree^, RootNode);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面；与搜索/对比跳转同源）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S39 Alt+↑/↓ 根级树导航：以视口首行所在根为当前根，跳前一/后一根
  （边界不回绕；无根/越界 → 0） }
function TNodeModalCtl.NavigateRoot(ADelta: Integer;
  out AEffects: array of TTuiEffect): Integer;
var
  LCurBlock, LRootNode, LCurPos, LI, LTarget: Integer;
  LRow: Int64;
begin
  Result := 0;
  if FTree^.RootCount = 0 then
    Exit;
  LCurBlock := FBlockIndex0();
  if LCurBlock < 0 then
    Exit;
  LRootNode := FTree^.RootOf(LCurBlock);
  if LRootNode < 0 then
    Exit;
  { 根位查找单源见 session.state（LocateRoot 纯函数；-1 未命中）。 }
  LCurPos := SessionNavLocateRoot(FTree^.RootIndex, LRootNode);
  if LCurPos < 0 then
    Exit;
  LTarget := LCurPos + ADelta;
  if (LTarget < 0) or (LTarget >= FTree^.RootCount) then
    Exit;
  LRow := FModel.BlockStartRow(
    FTree^.Nodes[FTree^.RootIndex[LTarget]].BlockFirst);
  { B3a 附带：如实返回出队数（taScrollToRow 纯状态零 effect；此前硬编码 1
    致 loop 消费未填充 Fx——Alt+↑ 真机 EAccessViolation，门禁侥幸放行） }
  Result := FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ S43 按当前查询重建命中缓存（查询/根变更后调用；无效根 → 清空）。
  命中构造单源见 session.export（SessionExportSearchHits 纯构造）；
  本方法仅持锁执行（整体赋回）。 }
procedure TNodeModalCtl.RebuildSearchHits;
begin
  FCache.SearchHits := SessionExportSearchHits(FTree^, RootNode,
    FState^.Modal.Search);
end;

{ S43 命中总数（缓存；测试/渲染计数） }
function TNodeModalCtl.SearchCount: Integer;
begin
  Result := System.Length(FCache.SearchHits);
end;

{ S43 命中下标拷贝（测试镜像；返回命中总数） }
function TNodeModalCtl.SearchHits(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FCache.SearchHits) - 1 do
    if LI < System.Length(V) then
      V[LI] := FCache.SearchHits[LI];
  Result := System.Length(FCache.SearchHits);
end;

{ S43 选中索引 getter（测试） }
function TNodeModalCtl.SearchSelIndex: Integer;
begin
  Result := FState^.Modal.SearchSel;
end;

{ S43 搜索跳转（单键原子，同构 JumpToFail）：复位搜索态 → 关模态 → 滚动到
  命中节点块首行；零命中/空查询/游标越界 → no-op（零 effect）。
  节点挑选单源见 session.export（SearchJumpNode 纯挑选；-1 = 无）。 }
procedure TNodeModalCtl.SearchJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportSearchJumpNode(FCache.SearchHits, FState^.Modal.SearchSel);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面：节点→块→首行）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  { 搜索态复位单源见 session.state（SearchClose 纯面；与旧内联四赋值一致）。 }
  SessionModalSearchClose(FState^.Modal);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ T9 全局搜索状态机纯面（数据源装配见 GlobalSearchFetchIds，经门面单快照
  内存过滤，真源不动；渲染/键路不接，接入点由后续装配，本刀锁定状态机）。
  位置有效性由 GlobalSearchJumpNode 原值范围复核保证，偏离即 -1 不跳，
  绝不错跳。 }
function GlobalSearchInit: TGlobalSearchState;
begin
  Result.Query := '';
  Result.Hits := nil;
  Result.SessionIds := nil;
  Result.Sel := 0;
  Result.Phase := gsEmpty;
  Result.Source := gsSrcNone;
  Result.ErrMsg := '';
  Result.Pending := False;
  Result.LastKeyMs := 0;
end;

procedure GlobalSearchSetQuery(var S: TGlobalSearchState; const AQuery: string);
begin
  if Trim(AQuery) = '' then
  begin
    S := GlobalSearchInit;
    Exit;
  end;
  S.Query := AQuery;
  S.Hits := nil;
  S.SessionIds := nil;
  S.Sel := 0;
  S.Phase := gsLoading;
  S.Source := gsSrcNone;
  S.ErrMsg := '';
  S.Pending := False;
  S.LastKeyMs := 0;
end;

procedure GlobalSearchDone(var S: TGlobalSearchState;
  const AIds: array of Integer);
var
  LI: Integer;
begin
  { 空 hits 仍 gsDone，由展示面画空态（见 GlobalSearchPhaseText）。 }
  System.SetLength(S.Hits, System.Length(AIds));
  for LI := 0 to System.Length(AIds) - 1 do
    S.Hits[LI] := AIds[LI];
  S.SessionIds := nil;
  S.Sel := 0;
  S.Phase := gsDone;
  S.Source := gsSrcNodes;
  S.ErrMsg := '';
  S.Pending := False;
end;

{ F-series Wave 3b: 会话源 Done（Hits 为 SessionIds 下标位置 0..n-1，
  跳转走会话 resume，不走树节点守卫）。 }
procedure GlobalSearchDoneSessions(var S: TGlobalSearchState;
  const AIds: array of string);
var
  LI: Integer;
begin
  System.SetLength(S.Hits, System.Length(AIds));
  System.SetLength(S.SessionIds, System.Length(AIds));
  for LI := 0 to System.Length(AIds) - 1 do
  begin
    S.Hits[LI] := LI;
    S.SessionIds[LI] := AIds[LI];
  end;
  S.Sel := 0;
  S.Phase := gsDone;
  S.Source := gsSrcSessions;
  S.ErrMsg := '';
  S.Pending := False;
end;

{ F-series Wave 3b: 会话源选中 id（非会话源/越界/空 id 即 ''，调用方 no-op）。 }
function GlobalSearchSessionId(const S: TGlobalSearchState; ASel: Integer): string;
begin
  Result := '';
  if S.Source <> gsSrcSessions then
    Exit;
  if S.Phase <> gsDone then
    Exit;
  if (ASel < 0) or (ASel >= System.Length(S.SessionIds)) then
    Exit;
  Result := S.SessionIds[ASel];
end;

procedure GlobalSearchFail(var S: TGlobalSearchState; const AErr: string);
begin
  S.Hits := nil;
  S.SessionIds := nil;
  S.Sel := 0;
  S.Phase := gsError;
  S.Source := gsSrcNone;
  S.ErrMsg := AErr;
  S.Pending := False;
end;

{ F-series Wave 3a: 防抖 O(1) 入队（仅 gsDone/gsLoading 标记；其余态 no-op，
  行为变化仅 pending 置位，取数仍经 PollFetch 显式触发）。 }
procedure GlobalSearchNoteKey(var S: TGlobalSearchState; ANowMs: Int64);
begin
  if (S.Phase <> gsDone) and (S.Phase <> gsLoading) then
    Exit;
  S.Pending := True;
  S.LastKeyMs := ANowMs;
end;

{ F-series Wave 3a: 取数就绪判据（pending 且超 50ms 防抖；时钟倒退钳零不取）。 }
function GlobalSearchShouldFetch(const S: TGlobalSearchState; ANowMs: Int64): Boolean;
begin
  Result := S.Pending and (ANowMs - S.LastKeyMs >= kGlobalSearchDebounceMs);
end;

procedure GlobalSearchSelMove(var S: TGlobalSearchState; ADelta: Integer);
var
  LNew: Integer;
begin
  if (S.Phase <> gsDone) or (System.Length(S.Hits) = 0) then
    Exit;
  LNew := S.Sel + ADelta;
  if LNew < 0 then
    LNew := 0;
  if LNew > System.Length(S.Hits) - 1 then
    LNew := System.Length(S.Hits) - 1;
  S.Sel := LNew;
end;

function GlobalSearchVisible(const S: TGlobalSearchState;
  AMax: Integer): TGlobalSearchHits;
var
  LCount, LStart, LTake, LI: Integer;
begin
  Result := nil;
  { 可视上限与补全 picker 同口径：grok 三套补全下拉 MAX_VISIBLE_ROWS=6，
    本面默认亦按 6 行（调用方传 AMax；此处只切片不定值）。 }
  if (S.Phase <> gsDone) or (AMax <= 0) then
    Exit;
  LCount := System.Length(S.Hits);
  if LCount = 0 then
    Exit;
  LStart := S.Sel - AMax + 1;
  if LStart > LCount - AMax then
    LStart := LCount - AMax;
  if LStart < 0 then
    LStart := 0;
  LTake := LCount - LStart;
  if LTake > AMax then
    LTake := AMax;
  System.SetLength(Result, LTake);
  for LI := 0 to LTake - 1 do
    Result[LI] := S.Hits[LStart + LI];
end;

{ L4 视口驱动行数：缺省 ADefault 行（=6，grok MAX_VISIBLE_ROWS 同口径），
  高屏按可视区放大、矮屏收缩；行数/可视/滚动同一 (len,sel,area) 推导，
  此处只给行数，窗口切片仍走 GlobalSearchVisible。 }
function GlobalSearchVisibleRows(AAreaH: Integer; ADefault: Integer = 6): Integer;
begin
  if ADefault < 1 then
    ADefault := 1;
  if AAreaH <= 0 then
    Exit(ADefault);
  Result := AAreaH - 2;
  if Result < 1 then
    Result := 1;
  if Result > ADefault + 4 then
    Result := ADefault + 4;
  if Result > ADefault then
  begin
    if AAreaH >= 20 then
      { 高屏才放大，矮屏保持缺省 }
    else
      Result := ADefault;
  end;
end;

function GlobalSearchPhaseText(const S: TGlobalSearchState): string;
begin
  case S.Phase of
    gsEmpty:
      Result := '搜索会话内容 · 输入关键字';
    gsLoading:
      Result := '搜索中…';
    gsError:
      Result := '搜索失败：' + S.ErrMsg;
    gsDone:
      if System.Length(S.Hits) = 0 then
        Result := '无匹配 · 换个关键字'
      else
        Result := IntToStr(System.Length(S.Hits)) + ' 个匹配';
  end;
end;

function GlobalSearchFallback(const AMessages: array of string;
  const AQuery: string): TGlobalSearchHits;
var
  LNeedle: string;
  LCap, LI, N: Integer;
begin
  Result := nil;
  LNeedle := UTF8ToLower(Trim(AQuery));
  if LNeedle = '' then
    Exit;
  LCap := FtsCapHits(System.Length(AMessages));
  N := 0;
  System.SetLength(Result, System.Length(AMessages));
  for LI := 0 to System.Length(AMessages) - 1 do
    if Pos(LNeedle, UTF8ToLower(AMessages[LI])) > 0 then
    begin
      Result[N] := LI;
      N := N + 1;
      if N >= LCap then
        Break;
    end;
  System.SetLength(Result, N);
end;

{ 数据源装配（W2 单入口 + W7 单快照 + G17 跳转守卫：经门面 GlobalSearchSessionHits
  取全量表下标（门面内 ListSessions 单快照 + SessionIndexFind 同谓词内存过滤，
  不另读 index.json 派生缓存）；阈值只选路不抑制结果（Y-T2 后未达阈真源直扫），
  空参/零命中即返回空数组由调用方回退
  GlobalSearchFallback 全量扫。hits 为全量表下标，会话→树映射未立前
  仅展示计数。位置有效性由 GlobalSearchJumpNode 原值范围复核保证，
  偏离即 -1 不跳，绝不错跳）。 }
function GlobalSearchFetchIds(const AHome, AWorkspaceKey,
  AQuery: string): TGlobalSearchHits;
var
  LFacade: TGlobalSearchSessionHits;
  LI: Integer;
begin
  Result := nil;
  LFacade := GlobalSearchSessionHits(AHome, AWorkspaceKey, AQuery);
  System.SetLength(Result, System.Length(LFacade));
  for LI := 0 to System.Length(LFacade) - 1 do
    Result[LI] := LFacade[LI];
end;

{ U1 取数装配（F-series Wave 3b/3e：索引简表命中>0 即会话源 Done，
  否则回退 Fallback 全量扫后节点源 Done；空查询保持 gsEmpty；
  取数异常收敛 gsError，不抛穿键路）。 }
procedure GlobalSearchRun(var S: TGlobalSearchState; const AHome,
  AWorkspaceKey: string; const AMessages: array of string);
var
  LBack: TGlobalSearchHits;
  LBriefs: TSessionBriefArray;
  LIds: array of string;
  LErr: string;
  LI: Integer;
begin
  if Trim(S.Query) = '' then
  begin
    S := GlobalSearchInit;
    Exit;
  end;
  try
    LBriefs := GlobalSearchSessionBriefs(AHome, AWorkspaceKey, S.Query, LErr);
  except
    on E: Exception do
    begin
      GlobalSearchFail(S, '取数异常');
      Exit;
    end;
  end;
  if LErr <> '' then
  begin
    GlobalSearchFail(S, LErr);
    Exit;
  end;
  if System.Length(LBriefs) > 0 then
  begin
    System.SetLength(LIds, System.Length(LBriefs));
    for LI := 0 to System.Length(LBriefs) - 1 do
      LIds[LI] := LBriefs[LI].Id;
    GlobalSearchDoneSessions(S, LIds);
  end
  else
  begin
    LBack := GlobalSearchFallback(AMessages, S.Query);
    GlobalSearchDone(S, LBack);
  end;
end;

procedure TNodeModalCtl.GlobalSearchRunQuery(const AHome, AWorkspaceKey: string;
  const AMessages: array of string);
begin
  GlobalSearchRun(FGlobalSearch, AHome, AWorkspaceKey, AMessages);
end;

{ F-series Wave 3a: 防抖续接薄包装（O(1) 入队 + 就绪判据 + 到时取数；
  取数仍经 GlobalSearchRun 同路径，query 取调用方当前 composer 文本）。 }
procedure TNodeModalCtl.GlobalSearchNoteKey(ANowMs: Int64);
begin
  code888.tui.session.nodemodal.GlobalSearchNoteKey(FGlobalSearch, ANowMs);
end;

function TNodeModalCtl.GlobalSearchShouldFetch(ANowMs: Int64): Boolean;
begin
  Result := code888.tui.session.nodemodal.GlobalSearchShouldFetch(FGlobalSearch, ANowMs);
end;

function TNodeModalCtl.GlobalSearchPollFetch(const AQuery, AHome, AWorkspaceKey: string;
  const AMessages: array of string; ANowMs: Int64): Boolean;
begin
  Result := False;
  if not code888.tui.session.nodemodal.GlobalSearchShouldFetch(FGlobalSearch, ANowMs) then
    Exit;
  GlobalSearchOpen(AQuery);
  GlobalSearchRunQuery(AHome, AWorkspaceKey, AMessages);
  Result := True;
end;

{ F-series Wave 3c: 当前会话 id 注入（空串不覆盖，避免快照缺 id 时误清）。 }
procedure TNodeModalCtl.SetCurrentSessionId(const AId: string);
begin
  if AId = '' then
    Exit;
  FCurrentSessionId := AId;
end;

{ G17 hits→树节点映射纯函数（保序范围过滤；只认计数，不持树/模型）。 }
function GlobalSearchMapToNodes(const AHits: TGlobalSearchHits;
  ANodeCount: Integer): TGlobalSearchHits;
var
  LI, N: Integer;
begin
  Result := nil;
  if ANodeCount <= 0 then
    Exit;
  N := 0;
  System.SetLength(Result, System.Length(AHits));
  for LI := 0 to System.Length(AHits) - 1 do
    if (AHits[LI] >= 0) and (AHits[LI] < ANodeCount) then
    begin
      Result[N] := AHits[LI];
      N := N + 1;
    end;
  System.SetLength(Result, N);
end;

{ F-series Wave 3d/3b: 选中命中后缀（所见即所跳：节点源取高亮节点号，
  会话源取高亮会话 id；无选中即 ''；展示与跳转同目标）。 }
function GlobalSearchSelectedSuffix(const S: TGlobalSearchState;
  ANodeCount: Integer): string;
var
  LNode: Integer;
  LId: string;
begin
  Result := '';
  if S.Phase <> gsDone then
    Exit;
  if System.Length(S.Hits) = 0 then
    Exit;
  if S.Source = gsSrcSessions then
  begin
    LId := GlobalSearchSessionId(S, S.Sel);
    if LId <> '' then
      Result := ' · ' + LId;
    Exit;
  end;
  LNode := GlobalSearchJumpNode(S.Hits, S.Sel, ANodeCount);
  if LNode >= 0 then
    Result := ' · #' + IntToStr(LNode);
end;

{ G17 显式无结果态（非静默：Done+非空但全落视图外即诚实文本，仍零 effect）。 }
function GlobalSearchPhaseTextMapped(const S: TGlobalSearchState;
  ANodeCount: Integer): string;
var
  LMapped: TGlobalSearchHits;
begin
  if S.Phase <> gsDone then
    Exit(GlobalSearchPhaseText(S));
  if System.Length(S.Hits) = 0 then
    Exit(GlobalSearchPhaseText(S));
  LMapped := GlobalSearchMapToNodes(S.Hits, ANodeCount);
  if System.Length(LMapped) = 0 then
    Exit(IntToStr(System.Length(S.Hits)) + ' 个匹配 · 视图外无结果 · 换个关键字');
  Result := GlobalSearchPhaseText(S);
end;

{ G17 跳转目标：Hits[Sel] 原值（所见即所跳：只对所选下标做范围复核；
  高亮项落视图外即 -1，绝不跳到非高亮项）。 }
function GlobalSearchJumpNode(const AHits: TGlobalSearchHits; ASel,
  ANodeCount: Integer): Integer;
begin
  Result := -1;
  if (ASel < 0) or (ASel >= System.Length(AHits)) then
    Exit;
  if ANodeCount <= 0 then
    Exit;
  if (AHits[ASel] < 0) or (AHits[ASel] >= ANodeCount) then
    Exit;
  Result := AHits[ASel];
end;

{ G17 跳转闭环（F-series Wave 3c：会话源经 efResumeSession 跨会话跳转，
  选中当前会话空转，失败留计数；节点源经 ModalJumpRow 同源行号滚动；
  映射空/坏块/树空/模型空/高亮落视图外一律零 effect 不滚动；
  绝不硬编码假跳转，绝不跳到非高亮项）。 }
procedure TNodeModalCtl.GlobalSearchJumpToSel(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
  LMapped: TGlobalSearchHits;
  LId: string;
begin
  if FGlobalSearch.Phase <> gsDone then
    Exit;
  if System.Length(FGlobalSearch.Hits) = 0 then
    Exit;
  if (FGlobalSearch.Sel < 0) or
    (FGlobalSearch.Sel >= System.Length(FGlobalSearch.Hits)) then
    Exit;
  if FGlobalSearch.Source = gsSrcSessions then
  begin
    { 会话源：会话 id 跳转（同 picker 换绑 restoration；与 input.pas
      SessionInputEmitTreeResume 同一窄口形状）。 }
    LId := GlobalSearchSessionId(FGlobalSearch, FGlobalSearch.Sel);
    if LId = '' then
      Exit;
    if (FCurrentSessionId <> '') and (LId = FCurrentSessionId) then
      Exit;
    if System.Length(AEffects) < 1 then
      Exit;
    AEffects[0].Kind := efResumeSession;
    AEffects[0].Payload := LId;
    Exit;
  end;
  if FTree = nil then
    Exit;
  LMapped := GlobalSearchMapToNodes(FGlobalSearch.Hits,
    System.Length(FTree^.Nodes));
  if System.Length(LMapped) = 0 then
    Exit;
  LNode := GlobalSearchJumpNode(FGlobalSearch.Hits, FGlobalSearch.Sel,
    System.Length(FTree^.Nodes));
  if LNode < 0 then
    Exit;
  if FTree^.Nodes[LNode].BlockFirst < 0 then
    Exit;
  if FModel = nil then
    Exit;
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  if not Assigned(FDispatch) then
    Exit;
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ F-series Wave 3c: Esc 关搜索——可打印字符只跑键路续接 PollFetch，
  退格键由键路翻译层归一为 #8 可打印字符先置 pending 再清字符。 }
procedure TNodeModalCtl.GlobalSearchOpen(const AQuery: string);
begin
  GlobalSearchSetQuery(FGlobalSearch, AQuery);
end;

procedure TNodeModalCtl.GlobalSearchClose;
begin
  FGlobalSearch := GlobalSearchInit;
end;

procedure TNodeModalCtl.GlobalSearchFinish(const AIds: array of Integer);
begin
  GlobalSearchDone(FGlobalSearch, AIds);
end;

{ F-series Wave 3b: 会话源 Finish 薄包装（测试/装配经此进入 sessions 源）。 }
procedure TNodeModalCtl.GlobalSearchFinishSessions(const AIds: array of string);
begin
  GlobalSearchDoneSessions(FGlobalSearch, AIds);
end;

procedure TNodeModalCtl.GlobalSearchError(const AErr: string);
begin
  GlobalSearchFail(FGlobalSearch, AErr);
end;

procedure TNodeModalCtl.GlobalSearchMove(ADelta: Integer);
begin
  GlobalSearchSelMove(FGlobalSearch, ADelta);
end;

function TNodeModalCtl.GlobalSearchState: TGlobalSearchState;
begin
  Result := FGlobalSearch;
end;

{ 设置展示态三薄方法 + 只读查询（仿 GlobalSearchOpen/Close 形状；
  类字段零初值即 False，构造期免显式复位） }
procedure TNodeModalCtl.SettingsOpen;
begin
  FSettingsOpen := True;
end;

procedure TNodeModalCtl.SettingsClose;
begin
  FSettingsOpen := False;
end;

procedure TNodeModalCtl.SettingsToggle;
begin
  FSettingsOpen := not FSettingsOpen;
end;

function TNodeModalCtl.SettingsIsOpen: Boolean;
begin
  Result := FSettingsOpen;
end;

{ S44 按候选选中算一次差异并进结果区：空候选/游标越界 → no-op 留在 picker；
  结果区记录选中回 0。差异计算单源见 session.export（整体赋回+统计落账）。 }
procedure TNodeModalCtl.RebuildDiffTarget;
var
  LTarget: Integer;
begin
  if System.Length(FCache.DiffCands) = 0 then
    Exit;
  LTarget := FState^.Modal.DiffSel;
  if (LTarget < 0) or (LTarget >= System.Length(FCache.DiffCands)) then
    Exit;
  FCache.DiffItems := SessionExportDiffItems(FTree^, RootNode,
    FCache.DiffCands[LTarget], FCache.DiffStats);
  { 进结果区单源见 session.state（DiffShowResult 纯面）。 }
  SessionModalDiffShowResult(FState^.Modal);
end;

{ S44 对比跳转（同构 SearchJump）：结果区选中差异步对应节点 → 复位对比态 →
  关模态 → 滚动到该节点块首行；无记录或无差异（全同）→ no-op（零 effect）。
  节点挑选单源见 session.export（DiffJumpNode 纯挑选；-1 = 无）。 }
procedure TNodeModalCtl.DiffJump(out AEffects: array of TTuiEffect);
var
  LNode: Integer;
  LRow: Int64;
begin
  LNode := SessionExportDiffJumpNode(FCache.DiffItems, FState^.Modal.DiffResSel,
    FCache.DiffStats.Dropped, FCache.DiffStats.Added);
  if LNode < 0 then
    Exit;
  { 跳转行单源见 session.export（ModalJumpRow 纯面）。 }
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  { 对比态复位单源见 session.state（DiffClose 纯面；与旧内联五赋值一致；
    候选/记录缓存清零留此）。 }
  SessionModalDiffClose(FState^.Modal);
  System.SetLength(FCache.DiffCands, 0);
  System.SetLength(FCache.DiffItems, 0);
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
  FDispatch(TuiMsgScrollToRow(LRow), AEffects);
end;

{ F-series Wave 4c: 跨会话 diff（结构 rkTool 面经会话 export 双面比较，
  文本面经 TuiDiffSessionsText；他会话坏/空即空结果 + 统计全零，不抛；
  失败语义由调用方经 CrossDiffItemCount=0 画无差异态；
  FH-F：结果以内层文本面为准（items/stats 皆文本面），结构面只计数
  （CrossDiffStats.LeftTools=工具面总数，RightTools 恒 0）；自比/缺席/空三腿见
  TestFCrossDiffFlow + TestFCrossDiffSelfEmpty。 }
procedure TNodeModalCtl.RebuildCrossDiff(const AHome, AWorkspaceKey, AOtherId: string);
var
  LToolStats, LTextStats: TSessionCompareStats;
  LToolItems: TSessionCompareItems;
  LTextItems: TSessionCompareItems;
  LTextsA: TStringArray;
  LErr: string;
  LI: Integer;
begin
  FCrossItems := nil;
  FCrossStats := Default(TuiDiffStats);
  FCrossOther := AOtherId;
  FCrossLastError := '';
  if (FTree = nil) or (AOtherId = '') then
  begin
    if AOtherId = '' then
      FCrossLastError := 'SessionOpFailed: cross target is empty'
    else
      FCrossLastError := 'SessionOpFailed: cross tree not bound';
    Exit;
  end;
  LTextsA := TreeNodeFirstLines(FTree^);
  if not SessionCompareSessionsByTexts(AHome, LTextsA,
    AOtherId, LToolStats, LTextStats, LToolItems, LTextItems, LErr) then
  begin
    if LErr <> '' then
      FCrossLastError := LErr
    else
      FCrossLastError := 'SessionOpFailed: cross compare failed';
    Exit;
  end;
  { 结果以内层文本面为准（结构面经调用方 S44 既有路径复用 TuiDiffSubtree，
    此处只装配跨会话文本行；统计取文本面总数）。 }
  { D-T7 冻结：sco→do 单向转换单调用点故意内联（抽出增 API 无复用；
    口径注记归 D-T3，见上）。 }
  FCrossStats.Total := LTextStats.Total;
  FCrossStats.Kept := LTextStats.Kept;
  FCrossStats.Dropped := LTextStats.Dropped;
  FCrossStats.Added := LTextStats.Added;
  FCrossStats.LeftTools := LToolStats.Total;
  FCrossStats.RightTools := 0;
  System.SetLength(FCrossItems, System.Length(LTextItems));
  for LI := 0 to System.Length(LTextItems) - 1 do
  begin
    case LTextItems[LI].Op of
      scoKeep: FCrossItems[LI].Op := doKeep;
      scoDrop: FCrossItems[LI].Op := doDrop;
    else
      FCrossItems[LI].Op := doAdd;
    end;
    FCrossItems[LI].ToolName := LTextItems[LI].Text;
    FCrossItems[LI].Ok := True;
    FCrossItems[LI].Node := -1;
  end;
end;

function TNodeModalCtl.CrossDiffItemCount: Integer;
begin
  Result := System.Length(FCrossItems);
end;

function TNodeModalCtl.CrossDiffStats: TSessionDiffStats;
begin
  Result := FCrossStats;
end;

function TNodeModalCtl.CrossDiffOther: string;
begin
  Result := FCrossOther;
end;

{ F-series Wave 4a: fork 执行（message id→预览→ForkSessionEx→resume；
  预览失败/分支点非法/finish 失败一律 False 留原会话，不抛；
  成功且会话 id 有效即 efResumeSession 跳新会话；
  FH-D：四失败点分类记因经 ForkLastError 透出（下标越界/空 id/预览失败/
  ForkSessionEx 抛错）；D-T3：空槽即 False 且不落盘（先验槽长再 ForkSessionEx）；
  键路永不抛（foreign 记类名不重抛）。 }
function TNodeModalCtl.ForkRun(const AHome, AWorkspaceKey: string; AIndex: Integer;
  const ATitle: string; out AEffects: array of TTuiEffect): Boolean;
var
  LMsgId: string;
  P: TForkPreview;
  LForked: TSession;
begin
  Result := False;
  FForkLastError := '';
  LForked := nil;
  { D-T3 空槽先验：调用方必须传 ≥1 长数组；空槽即 False 且不落盘（无副作用）。 }
  if System.Length(AEffects) < 1 then
  begin
    FForkLastError := 'SessionOpFailed: fork done but AEffects empty (caller must pass >=1 slot)';
    Exit;
  end;
  if (AIndex < 0) or (AIndex >= System.Length(FForkCands)) then
  begin
    FForkLastError := 'SessionOpFailed: fork candidate index out of range';
    Exit;
  end;
  LMsgId := FForkCands[AIndex];
  if LMsgId = '' then
  begin
    FForkLastError := 'SessionOpFailed: fork candidate is empty';
    Exit;
  end;
  if not ForkPreview(AHome, FCurrentSessionId, LMsgId, P) then
  begin
    FForkLastError := P.Err;
    if FForkLastError = '' then
      FForkLastError := 'SessionOpFailed: fork preview failed';
    Exit;
  end;
  if not P.Found then
  begin
    FForkLastError := P.Err;
    if FForkLastError = '' then
      FForkLastError := 'SessionOpFailed: fork point ' + LMsgId + ' not found in ' + FCurrentSessionId;
    Exit;
  end;
  try
    LForked := ForkSessionEx(AHome, FCurrentSessionId, LMsgId, ATitle);
  except
    on E: ESessionError do
      FForkLastError := E.Message;
    on E: ECore do
      FForkLastError := 'SessionOpFailed: fork io: ' + E.Message;
    on E: ENextPasError do
      FForkLastError := 'SessionOpFailed: fork io: ' + E.Message;
    on E: Exception do
      FForkLastError := 'SessionOpFailed: fork failed (' + E.ClassName + ')';
  end;
  if FForkLastError <> '' then
    Exit;
  try
    if LForked = nil then
    begin
      FForkLastError := 'SessionOpFailed: fork returned nil session';
      Exit;
    end;
    if LForked.Id = '' then
    begin
      FForkLastError := 'SessionOpFailed: fork returned empty id';
      Exit;
    end;
    AEffects[0].Kind := efResumeSession;
    AEffects[0].Payload := LForked.Id;
    Result := True;
  finally
    LForked.Free;
  end;
end;

{ FH-D：上次 ForkRun 失败原因只读探针。 }
function TNodeModalCtl.ForkLastError: string;
begin
  Result := FForkLastError;
end;

{ D-T5：上次跨会话 diff 失败原因只读探针（与 ForkLastError 同形）。 }
function TNodeModalCtl.CrossLastError: string;
begin
  Result := FCrossLastError;
end;

function TNodeModalCtl.CrossDiffRows(out V: array of string): Integer;
var
  LI: Integer;
begin
  { 形复用非调用复用：'= ▸ '/'- ▸ '/'+ ▸ '与真源同形，无✗/tok后缀因跨无Node/token；真源见session.export.pas:454-468。 }
  for LI := 0 to System.Length(FCrossItems) - 1 do
    if LI < System.Length(V) then
      case FCrossItems[LI].Op of
        doKeep: V[LI] := '= ▸ ' + FCrossItems[LI].ToolName;
        doDrop: V[LI] := '- ▸ ' + FCrossItems[LI].ToolName;
        doAdd: V[LI] := '+ ▸ ' + FCrossItems[LI].ToolName;
      end;
  Result := System.Length(FCrossItems);
end;

{ F-series Wave 4a: 会话 fork 候选（当前树用户消息 id 倒序最新在前；
  空树/无用户消息即空；与 opencode dialog-fork 倒序同形，搜索 autofocus 由调用方装配）。 }
procedure TNodeModalCtl.RebuildForkCands;
var
  LI, N: Integer;
begin
  SetLength(FForkCands, 0);
  if FTree = nil then
    Exit;
  N := 0;
  SetLength(FForkCands, System.Length(FTree^.Nodes));
  for LI := System.Length(FTree^.Nodes) - 1 downto 0 do
    if FTree^.Nodes[LI].Kind = rkRoot then
    begin
      FForkCands[N] := FTree^.Nodes[LI].Id;
      Inc(N);
    end;
  SetLength(FForkCands, N);
end;

function TNodeModalCtl.ForkCandidateCount: Integer;
begin
  Result := System.Length(FForkCands);
end;

function TNodeModalCtl.ForkCandidates(out V: array of string): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FForkCands) - 1 do
    if LI < System.Length(V) then
      V[LI] := FForkCands[LI];
  Result := System.Length(FForkCands);
end;

function TNodeModalCtl.ForkSelIndex: Integer;
begin
  { 游标复用模态 DiffSel（fork picker 独立打开时 DiffSel 为 0，首项即最新；
    调用方按需置位，本函数只读）。 }
  Result := 0;
  if FState <> nil then
    Result := FState^.Modal.DiffSel;
  if Result < 0 then
    Result := 0;
  if (Result >= System.Length(FForkCands)) and (System.Length(FForkCands) > 0) then
    Result := System.Length(FForkCands) - 1;
  if System.Length(FForkCands) = 0 then
    Result := 0;
end;

function TNodeModalCtl.DiffCandidateCount: Integer;
begin
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.DiffCandidates(out V: array of Integer): Integer;
var
  LI: Integer;
begin
  for LI := 0 to System.Length(FCache.DiffCands) - 1 do
    if LI < System.Length(V) then
      V[LI] := FCache.DiffCands[LI];
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.DiffSelIndex: Integer;
begin
  Result := FState^.Modal.DiffSel;
end;

function TNodeModalCtl.DiffItemCount: Integer;
begin
  Result := System.Length(FCache.DiffItems);
end;

function TNodeModalCtl.DiffStatsGetter: TSessionDiffStats;
begin
  Result := FCache.DiffStats;
end;

function TNodeModalCtl.DiffResSelIndex: Integer;
begin
  Result := FState^.Modal.DiffResSel;
end;

{ 块拼接/拷贝载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.CopyPayload: AnsiString;
begin
  Result := SessionExportCopyPayload(FTree^, FModel, RootNode);
end;

{ Markdown 导出载荷单源见 code888.tui.session.export；本方法薄转发保门测面。 }
function TNodeModalCtl.ExportPayload: AnsiString;
begin
  Result := SessionExportMarkdownPayload(FTree^, FModel, RootNode);
end;

{ 刀 37：mermaid affordance 命中源码（'' = 未命中；测试/复制共用） }
function TNodeModalCtl.MermaidPayload: string;
begin
  Result := FHit.MermaidSource;
end;

{ 刀 47：mermaid 节点单击命中的标签（'' = 未命中；测试/复制共用） }
function TNodeModalCtl.NodePayload: string;
begin
  Result := FHit.NodeLabel;
end;

function TNodeModalCtl.ClickRoot(ABlock: Integer): Integer;
begin
  Result := FTree^.RootOf(ABlock);
end;

function TNodeModalCtl.ClickRootId(ARoot: Integer): string;
begin
  Result := '';
  if (ARoot < 0) or (ARoot >= System.Length(FTree^.Nodes)) then
    Exit;
  Result := FTree^.Nodes[ARoot].Id;
end;

function TNodeModalCtl.ClickFolded(const AId: string): Boolean;
begin
  Result := SessionViewFoldContains(FState^.Fold.Tree, AId);
end;

{ 单击定位（AX/AY = 视口坐标）：mermaid affordance [Copy Source] →
  复制该图源码；根块 → 折叠摘要行展开 / 其余打开模态 }
procedure TNodeModalCtl.ActionAtRow(AX, AY: Integer);
var
  LMermaid, LFoldToggle, LNode, LRootOpen: string;
  LRootFolded, LClear: Boolean;
begin
  { 单击定位装配单源见 session.view（ClickAction 纯装配；根查询经三回调
    注入，与旧内联一致；AClear = 全 miss/kind 守卫退出亦清 latch）。 }
  case SessionViewClickAction(FViewRow0(FViewport^.H), FViewport^.H,
    FModel, FRenderer, AX, AY, @ClickRoot, @ClickRootId,
    @ClickFolded, LMermaid, LFoldToggle, LNode, LRootOpen,
    LRootFolded, LClear, PMainX^) of
    scaCopyMermaid:
      begin
        SessionModalHitSetMermaid(FHit, LMermaid);
        FCopyText(FHit.MermaidSource);
      end;
    scaAffordMiss:
      begin
        SessionModalHitClear(FHit);
        if LFoldToggle <> '' then
          FToggleFold(LFoldToggle);
      end;
    scaCopyNode:
      begin
        SessionModalHitSetNode(FHit, LNode);
        FCopyText(FHit.NodeLabel);
      end;
    scaAllMiss:
      begin
        SessionModalHitClear(FHit);
        if LRootFolded then
          FFoldRoot(LRootOpen)
        else
          ModalOpenRoot(LRootOpen);
      end;
    scaNone:
      begin
        { kind 守卫退出亦清载荷（旧先清后判）；纯定位失败无操作。 }
        if LClear then
          SessionModalHitClear(FHit);
      end;
  end;
end;

procedure TNodeModalCtl.CloseScroll(ARoot: Integer);
var
  Fx: array[0..3] of TTuiEffect;
  LNode: Integer;
  LRow: Int64;
begin
  LNode := FirstFailedTool(FTree^, ARoot);
  if LNode < 0 then
    Exit;
  LRow := SessionExportModalJumpRow(FTree^, FModel, LNode);
  FDispatch(TuiMsgSimple(taModalClose), Fx);
  FDispatch(TuiMsgScrollToRow(LRow), Fx);
end;

procedure TNodeModalCtl.DiffCands(ARoot: Integer);
begin
  SessionExportDiffCands(FTree^, ARoot, FCache.DiffCands, FState^.Modal.DiffSel);
end;

{ FH-D2-①：fork/cross 分发后装配（taModalAction 的 FDispatchRaw 落点之后调；
  S44 的 DiffCands 同形；AHome/AWorkspaceKey 由调用方 session 侧带入）。 }
procedure TNodeModalCtl.AfterModalAction(const AHome, AWorkspaceKey: string;
  AAct: Integer);
var
  LMetas: TSessionMetaArray;
  LI, LN: Integer;
begin
  if FState = nil then
    Exit;
  if AAct = kModalActBreakpoint then
  begin
    { P3-bptui：调用方会话侧已 SetBpCands 注入（快照派生源 FMsgs 同代）；
      此处仅镜像开关已由 reducer 置位，无候选即诚实空态。 }
    Exit;
  end;
  if AAct = kModalActFork then
  begin
    RebuildForkCands;
    ForkCandsToCache;
    Exit;
  end;
  if AAct = kModalActXDiff then
  begin
    { 候选沿ListSessionsRecent RECENT_MAX=12直取Id/Title，Brief投影/过滤框随hub后继D-O1。 }
    LMetas := ListSessionsRecent(AHome, AWorkspaceKey,
      CODE888_TUI_PICKER_RECENT_MAX, False);
    LN := 0;
    System.SetLength(FCache.CrossCands, System.Length(LMetas));
    for LI := 0 to System.Length(LMetas) - 1 do
    begin
      if LMetas[LI].Id = FCurrentSessionId then
        Continue;
      if LMetas[LI].Hidden then
        Continue;
      FCache.CrossCands[LN].Id := LMetas[LI].Id;
      FCache.CrossCands[LN].Title := LMetas[LI].Title;
      Inc(LN);
    end;
    System.SetLength(FCache.CrossCands, LN);
    Exit;
  end;
end;

function TNodeModalCtl.MsgModalCb(const AMsg: TTuiMsg;
  out AEffects: array of TTuiEffect): Integer;
begin
  Result := SessionViewModalActionDispatch(FState^.Modal.Sel, ActCount,
    CopyPayload, ExportPayload, RootNode,
    FCopyText, @CloseScroll, FDispatchRaw,
    @DiffCands, AMsg, AEffects);
end;

{ S22 对话模态（TREE.md §3.2）：子树节点摘要 + 动作栏；覆盖层绘制，
  输入在 ApplyEvent 拦截（↑↓/Enter/Esc）。数据全部来自 FTree（零计算）。
  U1 追加：Phase<>gsEmpty 时在模态覆盖层后追加一行 PhaseText（首命中可选），
  行位取 Scrollback 底上一行（模态盒底与 Bottom 间 1 行空隙，不重叠）。
  FH-D2-①：fork/X 独立段优先（S44 段互斥，同一时刻只一 open 位）。 }
procedure TNodeModalCtl.RenderOverlay(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LText: string;
  LX, LY, LContentW: Integer;
  LRows: TSettingsHelpRows;
  LFileRows: TStringArray;
  LShow, LI, LRowY: Integer;
begin
  { 整块单源见 session.view（ModalRender 纯编排；与旧内联逐字节一致；
    根下标与动作数经 export 现解，与旧 RootNode/ActCount 同源）。 }
  FModalBox := Default(TModalGeom);
  if (FState <> nil) and (FTree <> nil) then
  begin
    if FState^.Modal.ForkOpen then
      SessionViewModalRenderFork(ABuf, ALayout, FState^.Modal, FCache,
        FTree^, FModel, FTheme, FModalBox)
    else if FState^.Modal.BpOpen then
      SessionViewModalRenderBp(ABuf, ALayout, FState^.Modal, FCache, FTheme,
        FModalBox)
    else if FState^.Modal.XOpen then
      SessionViewModalRenderCross(ABuf, ALayout, FState^.Modal, FCache, FTheme,
        FModalBox)
    else
      SessionViewModalRender(ABuf, ALayout, FState^.Modal, FCache,
        FTree^, FModel, FTheme, FModalBox);
  end;
  if (FGlobalSearch.Phase = gsEmpty) and (not FSettingsOpen) then
    Exit;
  LX := Integer(ALayout.Scrollback.X) + 1;
  LY := Integer(ALayout.Scrollback.Bottom) - 1;
  if LY < Integer(ALayout.Scrollback.Y) then
    Exit;
  if (LX < 0) or (LY < 0) or (LX >= ABuf.Width) or (LY >= ABuf.Height) then
    Exit;
  LContentW := Integer(ALayout.Scrollback.Width) - 2;
  if LX + LContentW > ABuf.Width then
    LContentW := ABuf.Width - LX;
  if LContentW < 1 then
    Exit;
  if FGlobalSearch.Phase <> gsEmpty then
  begin
    if (FTree <> nil) then
      LText := GlobalSearchPhaseTextMapped(FGlobalSearch,
        System.Length(FTree^.Nodes)) +
        GlobalSearchSelectedSuffix(FGlobalSearch, System.Length(FTree^.Nodes))
    else
      LText := GlobalSearchPhaseText(FGlobalSearch) +
        GlobalSearchSelectedSuffix(FGlobalSearch, 0);
    SessionViewModalPopupRow(ABuf, LX, LY, LText, LContentW, False, False,
      FTheme);
  end;
  if not FSettingsOpen then
    Exit;
  { 设置行：搜索行之上向上叠（底行让给搜索态；gsEmpty 时占底行），
    上限 8 + 超量一行省略号，上越界即停保 modal 盒。 }
  LRows := SettingsHelpRows(DefaultSettings);
  LShow := System.Length(LRows);
  if LShow > 8 then
    LShow := 8;
  for LI := 0 to LShow - 1 do
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LI
    else
      LRowY := LY - LI;
    if LRowY < Integer(ALayout.Scrollback.Y) then
      Break;
    if (LRowY < 0) or (LRowY >= ABuf.Height) then
      Continue;
    SessionViewModalPopupRow(ABuf, LX, LRowY, LRows[LI], LContentW,
      False, False, FTheme);
  end;
  if System.Length(LRows) > 8 then
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LShow
    else
      LRowY := LY - LShow;
    if (LRowY >= Integer(ALayout.Scrollback.Y)) and (LRowY >= 0) and
      (LRowY < ABuf.Height) then
      SessionViewModalPopupRow(ABuf, LX, LRowY, '…', LContentW,
        False, False, FTheme);
  end;
  { FM-I：文件窗帮助行接在设置行之上（同向上叠；上越界即停保 modal 盒）。 }
  LFileRows := FilePaneHelpRows;
  for LI := 0 to System.Length(LFileRows) - 1 do
  begin
    if FGlobalSearch.Phase <> gsEmpty then
      LRowY := LY - 1 - LShow - 1 - LI
    else
      LRowY := LY - LShow - 1 - LI;
    if LRowY < Integer(ALayout.Scrollback.Y) then
      Break;
    if (LRowY < 0) or (LRowY >= ABuf.Height) then
      Continue;
    SessionViewModalPopupRow(ABuf, LX, LRowY, LFileRows[LI], LContentW,
      False, False, FTheme);
  end;
end;

{ F-series Wave 3d: 独立搜索行渲染（与 RenderOverlay 搜索行同几何同文案，
  不含模态/设置/文件行；gsEmpty 不画，供 FrameOverlaysCb 模态关时直调）。 }
procedure TNodeModalCtl.RenderSearchRow(ABuf: TBuffer;
  const ALayout: TSessionLayout);
var
  LText: string;
  LX, LY, LContentW: Integer;
begin
  if FGlobalSearch.Phase = gsEmpty then
    Exit;
  LX := Integer(ALayout.Scrollback.X) + 1;
  LY := Integer(ALayout.Scrollback.Bottom) - 1;
  if LY < Integer(ALayout.Scrollback.Y) then
    Exit;
  if (LX < 0) or (LY < 0) or (LX >= ABuf.Width) or (LY >= ABuf.Height) then
    Exit;
  LContentW := Integer(ALayout.Scrollback.Width) - 2;
  if LX + LContentW > ABuf.Width then
    LContentW := ABuf.Width - LX;
  if LContentW < 1 then
    Exit;
  if (FTree <> nil) then
    LText := GlobalSearchPhaseTextMapped(FGlobalSearch,
      System.Length(FTree^.Nodes)) +
      GlobalSearchSelectedSuffix(FGlobalSearch, System.Length(FTree^.Nodes))
  else
    LText := GlobalSearchPhaseText(FGlobalSearch) +
      GlobalSearchSelectedSuffix(FGlobalSearch, 0);
  SessionViewModalPopupRow(ABuf, LX, LY, LText, LContentW, False, False,
    FTheme);
end;

function TNodeModalCtl.CacheSearchCount: Integer;
begin
  Result := System.Length(FCache.SearchHits);
end;

function TNodeModalCtl.CacheDiffCandsCount: Integer;
begin
  Result := System.Length(FCache.DiffCands);
end;

function TNodeModalCtl.CacheDiffItemsCount: Integer;
begin
  Result := System.Length(FCache.DiffItems);
end;

procedure TNodeModalCtl.ClearSearchHits;
begin
  System.SetLength(FCache.SearchHits, 0);
end;

procedure TNodeModalCtl.ClearDiffCache;
begin
  System.SetLength(FCache.DiffCands, 0);
  System.SetLength(FCache.DiffItems, 0);
end;

{ FH-D2-①：fork/cross 缓存派生（FForkCands/FCross* 为真源，FCache 为渲染镜像）。 }
function TNodeModalCtl.CacheForkCandCount: Integer;
begin
  Result := System.Length(FForkCands);
end;

function TNodeModalCtl.CacheCrossCandCount: Integer;
begin
  Result := System.Length(FCache.CrossCands);
end;

function TNodeModalCtl.CacheCrossItemCount: Integer;
begin
  Result := System.Length(FCache.CrossRows);
end;

procedure TNodeModalCtl.ClearForkCache;
begin
  System.SetLength(FForkCands, 0);
  System.SetLength(FCache.ForkCands, 0);
end;

{ P3-bptui：断点候选缓存装配（会话侧经 SetBpCands 注入快照派生候选；
  渲染/键路直读 FCache.BpCands，FForkCands 式双份不建）。 }
function TNodeModalCtl.CacheBpCandCount: Integer;
begin
  Result := System.Length(FCache.BpCands);
end;

procedure TNodeModalCtl.ClearBpCache;
begin
  FCache.BpCands := nil;
end;

procedure TNodeModalCtl.SetBpCands(const ACands: TBreakpointCandArray);
var
  LI: Integer;
begin
  System.SetLength(FCache.BpCands, System.Length(ACands));
  for LI := 0 to System.Length(ACands) - 1 do
    FCache.BpCands[LI] := ACands[LI];
end;

{ P3-bptui：断点设点执行（游标位候选 → efBreakpointSet 载荷；
  成功关 picker 回动作栏（选中落 breakpoint）；空候选/越界游标静默
  no-op（AEffects 不动，调用方判零 effect）；键路永不抛）。
  P2-52 收敛：Enter 启用点改走 BuildEx(True) 显式 on（与 Space 禁用点
  BuildEx(False) 同形；loop 经 ParseEx 直出 True，wire 与旧缺省逐字节
  同形——见 test_rpc 缺省无键腿；旧二段仍兼容，见 P2-49）。 }
procedure TNodeModalCtl.BpSetAtSel(out AEffects: array of TTuiEffect);
var
  LSel, LN: Integer;
begin
  if (FState = nil) or not FState^.Modal.BpOpen then
    Exit;
  LN := System.Length(FCache.BpCands);
  if LN = 0 then
    Exit;
  LSel := FState^.Modal.BpSel;
  if (LSel < 0) or (LSel >= LN) then
    Exit;
  if System.Length(AEffects) = 0 then
    Exit;
  AEffects[0].Kind := efBreakpointSet;
  AEffects[0].Payload := TuiBreakpointSetPayloadBuildEx(
    FCache.BpCands[LSel].Tool, FCache.BpCands[LSel].Input, True);
  SessionModalBpClose(FState^.Modal);
  ClearBpCache;
end;

{ P2-50 Space 设禁用点实现（见上注；空候选/越界/关态静默 no-op 同形）。 }
procedure TNodeModalCtl.BpSetAtSelDisabled(out AEffects: array of TTuiEffect);
var
  LSel, LN: Integer;
begin
  if (FState = nil) or not FState^.Modal.BpOpen then
    Exit;
  LN := System.Length(FCache.BpCands);
  if LN = 0 then
    Exit;
  LSel := FState^.Modal.BpSel;
  if (LSel < 0) or (LSel >= LN) then
    Exit;
  if System.Length(AEffects) = 0 then
    Exit;
  AEffects[0].Kind := efBreakpointSet;
  AEffects[0].Payload := TuiBreakpointSetPayloadBuildEx(
    FCache.BpCands[LSel].Tool, FCache.BpCands[LSel].Input, False);
  SessionModalBpClose(FState^.Modal);
  ClearBpCache;
end;

procedure TNodeModalCtl.ClearCrossCache;
begin
  FCrossItems := nil;
  FCrossStats := Default(TuiDiffStats);
  FCrossOther := '';
  FCache.CrossCands := nil;
  FCache.CrossRows := nil;
  FCache.CrossStats := Default(TuiDiffStats);
end;

procedure TNodeModalCtl.ForkCandsToCache;
var
  LI: Integer;
begin
  System.SetLength(FCache.ForkCands, System.Length(FForkCands));
  for LI := 0 to System.Length(FForkCands) - 1 do
    FCache.ForkCands[LI] := FForkCands[LI];
end;

{ FH-D2-①：fork 执行（游标位→ForkRun；成功走 ForkRun 内 efResumeSession，
  失败 `efStatusNote` 载 ForkLastError（FH-D 通道用户可见），会话不动；
  空候选游标腿静默 no-op 与 S44 `no targets` 同形；键路永不抛）。 }
procedure TNodeModalCtl.ForkRunAtSel(const AHome, AWorkspaceKey: string;
  out AEffects: array of TTuiEffect);
var
  LSel, LN: Integer;
begin
  if (FState = nil) or not FState^.Modal.ForkOpen then
    Exit;
  LN := System.Length(FForkCands);
  if LN = 0 then
    Exit;
  LSel := FState^.Modal.ForkSel;
  if (LSel < 0) or (LSel >= LN) then
    Exit;
  if ForkRun(AHome, AWorkspaceKey, LSel, '', AEffects) then
  begin
    SessionModalForkClose(FState^.Modal);
    ClearForkCache;
    Exit;
  end;
  if (System.Length(AEffects) >= 1) and (ForkLastError <> '') then
  begin
    AEffects[0].Kind := efStatusNote;
    AEffects[0].Payload := ForkLastError;
  end;
end;

{ FH-D2-①：跨会话构建（游标位→RebuildCrossDiff→X 结果视图；候选 id
  来自 FCache.CrossCands，落盘坏/空即空结果 + 统计全零（RebuildCrossDiff
  语义），视图画 'no differences'；空候选静默 no-op；
  D-T3：失败经 efStatusNote 载 CrossLastError（与 ForkRunAtSel 同形），成功不动）。 }
procedure TNodeModalCtl.CrossBuildAtSel(const AHome, AWorkspaceKey: string;
  out AEffects: array of TTuiEffect);
var
  LSel, LN, LI: Integer;
  LRows: array of string;
begin
  if (FState = nil) or not FState^.Modal.XOpen then
    Exit;
  LN := System.Length(FCache.CrossCands);
  if LN = 0 then
    Exit;
  LSel := FState^.Modal.XSel;
  if (LSel < 0) or (LSel >= LN) then
    Exit;
  RebuildCrossDiff(AHome, AWorkspaceKey, FCache.CrossCands[LSel].Id);
  if (System.Length(AEffects) >= 1) and (CrossLastError <> '') then
  begin
    AEffects[0].Kind := efStatusNote;
    AEffects[0].Payload := CrossLastError;
  end;
  System.SetLength(LRows, System.Length(FCrossItems));
  CrossDiffRows(LRows);
  System.SetLength(FCache.CrossRows, System.Length(LRows));
  for LI := 0 to System.Length(LRows) - 1 do
    FCache.CrossRows[LI] := LRows[LI];
  FCache.CrossStats := FCrossStats;
  SessionModalXShowResult(FState^.Modal);
end;

{ FH-D2-①：跨结果跳转（与 DiffJump 同构：结果区选中差异步对应根 →
  复位 X 态 → 关模态 → 滚动到该根块首行；本会话树内跨行号不可跨会话定位，
  故只关模态回动作栏（选中落 xdiff），不发滚动；无记录或无差异 no-op）。 }
procedure TNodeModalCtl.CrossJumpToSel(out AEffects: array of TTuiEffect);
begin
  if (FState = nil) or not FState^.Modal.XResult then
    Exit;
  if SessionExportModalNoDiff(FCrossStats.Dropped, FCrossStats.Added) then
    Exit;
  if System.Length(FCrossItems) = 0 then
    Exit;
  SessionModalXClose(FState^.Modal);
  ClearCrossCache;
  FDispatch(TuiMsgSimple(taModalClose), AEffects);
end;

end.
